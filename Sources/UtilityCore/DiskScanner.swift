import Foundation

/// Misura lo spazio occupato. Non segue i collegamenti simbolici.
/// Nota: con APFS i cloni e i link fisici possono far sembrare le cartelle più grandi del reale.
public struct DiskScanner: Sendable {
    public init() {}

    static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey,
        .fileAllocatedSizeKey, .fileSizeKey, .contentModificationDateKey,
    ]

    static func allocatedSize(_ v: URLResourceValues) -> Int64 {
        Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? v.fileSize ?? 0)
    }

    /// Dimensione totale di un file o di una cartella (ricorsiva).
    public func size(of url: URL, isCancelled: () -> Bool = { false }) -> Int64 {
        measure(of: url, isCancelled: isCancelled).bytes
    }

    /// Dimensione e data di modifica più recente trovata dentro (file e sottocartelle).
    /// Serve perché la data di una cartella cambia solo per i file direttamente dentro:
    /// una cache con file usati ieri in profondità non deve sembrare «vecchia».
    func measure(of url: URL, isCancelled: () -> Bool = { false }) -> (bytes: Int64, newest: Date?) {
        guard let v = try? url.resourceValues(forKeys: Set(Self.keys)) else { return (0, nil) }
        if v.isSymbolicLink == true { return (0, nil) }
        guard v.isDirectory == true else { return (Self.allocatedSize(v), v.contentModificationDate) }

        var total: Int64 = 0
        var newest = v.contentModificationDate
        let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Self.keys,
                                               options: [], errorHandler: { _, _ in true })
        while let child = e?.nextObject() as? URL {
            if isCancelled() { break }
            guard let cv = try? child.resourceValues(forKeys: Set(Self.keys)),
                  cv.isSymbolicLink != true else { continue }
            if let d = cv.contentModificationDate, d > (newest ?? .distantPast) { newest = d }
            guard cv.isDirectory != true else { continue }
            total += Self.allocatedSize(cv)
        }
        return (total, newest)
    }

    /// Le voci direttamente dentro `root`, dalla più pesante.
    public func children(of root: URL, isCancelled: () -> Bool = { false }) -> [DiskItem] {
        let fm = FileManager.default
        guard let list = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: Self.keys,
                                                     options: []) else { return [] }
        var out: [DiskItem] = []
        for url in list {
            if isCancelled() { break }
            let v = try? url.resourceValues(forKeys: Set(Self.keys))
            if v?.isSymbolicLink == true { continue }
            let m = measure(of: url, isCancelled: isCancelled)
            out.append(DiskItem(url: url, bytes: m.bytes,
                                isDirectory: v?.isDirectory == true,
                                modified: m.newest ?? v?.contentModificationDate))
        }
        return out.sorted { $0.bytes > $1.bytes }
    }

    /// I file più grandi sotto `root`.
    /// - Parameter olderThan: se indicata, solo i file non modificati da allora (file grandi e vecchi).
    public func largeFiles(under root: URL, minBytes: Int64 = 200_000_000, limit: Int = 100,
                           olderThan: Date? = nil,
                           isCancelled: () -> Bool = { false }) -> [DiskItem] {
        var found: [DiskItem] = []
        let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Self.keys,
                                               options: [], errorHandler: { _, _ in true })
        while let url = e?.nextObject() as? URL {
            if isCancelled() { break }
            guard let v = try? url.resourceValues(forKeys: Set(Self.keys)),
                  v.isSymbolicLink != true, v.isDirectory != true else { continue }
            let s = Self.allocatedSize(v)
            if s >= minBytes, olderThan.map({ (v.contentModificationDate ?? .distantPast) < $0 }) ?? true {
                found.append(DiskItem(url: url, bytes: s, isDirectory: false,
                                      modified: v.contentModificationDate))
            }
        }
        return Array(found.sorted { $0.bytes > $1.bytes }.prefix(limit))
    }
}
