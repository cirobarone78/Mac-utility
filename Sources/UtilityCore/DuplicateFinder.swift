import Foundation
import CryptoKit

public struct DuplicateGroup: Identifiable, Hashable, Sendable {
    public let id = UUID()
    public let bytesEach: Int64
    /// Ordinati dal più vecchio: il primo è quello proposto da tenere.
    public let files: [DiskItem]
    public var wasted: Int64 { bytesEach * Int64(files.count - 1) }

    public init(bytesEach: Int64, files: [DiskItem]) {
        self.bytesEach = bytesEach
        self.files = files
    }
}

/// Trova file identici: prima per dimensione, poi per impronta di tre campioni (inizio, metà, fine),
/// infine per impronta completa.
///
/// Non conta come doppioni: i collegamenti allo stesso file (hard link) e le copie che macOS già
/// condivide sul disco (cloni APFS), perché cestinarli non libera spazio; i file che stanno solo
/// su iCloud o su un altro cloud (leggerli li scaricherebbe); l'interno di repository e cartelle
/// di dipendenze, dove i file uguali sono voluti.
public struct DuplicateFinder: Sendable {
    public var minBytes: Int64

    public init(minBytes: Int64 = 1_000_000) { self.minBytes = minBytes }

    /// Cartelle in cui non si cercano doppioni.
    static let skippedFolders: Set<String> = [".git", ".svn", ".hg", "node_modules", "Pods", ".build",
                                              "DerivedData", ".gradle", ".Trash"]

    public func find(under root: URL, policy: SafetyPolicy,
                     progress: (String) -> Void = { _ in },
                     isCancelled: () -> Bool = { false }) -> [DuplicateGroup] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey,
                                      .creationDateKey, .contentModificationDateKey, .fileResourceIdentifierKey,
                                      .ubiquitousItemDownloadingStatusKey]
        var bySize: [Int64: [DiskItem]] = [:]
        var seenFiles = Set<String>()
        let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                               options: [.skipsPackageDescendants],
                                               errorHandler: { _, _ in true })
        var seen = 0
        while let url = e?.nextObject() as? URL {
            if isCancelled() { return [] }
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if v.isDirectory == true {
                // La Libreria si salta solo quella della home (dati delle app, non file dell'utente).
                let isHomeLibrary = url.standardizedFileURL.path == NSHomeDirectory() + "/Library"
                if url != root, Self.skippedFolders.contains(url.lastPathComponent) || isHomeLibrary
                    || policy.isProtected(url) {
                    e?.skipDescendants()
                }
                continue
            }
            guard v.isRegularFile == true, v.isSymbolicLink != true,
                  let size = v.fileSize, Int64(size) >= minBytes,
                  !Self.isCloudOnly(url, status: v.ubiquitousItemDownloadingStatus),
                  !policy.isProtected(url) else { continue }
            // Hard link: lo stesso file con due nomi conta una volta sola.
            if let rid = v.fileResourceIdentifier.map({ "\($0)" }) {
                if seenFiles.contains(rid) { continue }
                seenFiles.insert(rid)
            }
            bySize[Int64(size), default: []].append(
                DiskItem(url: url, bytes: Int64(size), isDirectory: false,
                         modified: v.creationDate ?? v.contentModificationDate))
            seen += 1
            if seen % 500 == 0 { progress(L("\(seen) file esaminati")) }
        }

        var groups: [DuplicateGroup] = []
        for (size, items) in bySize where items.count > 1 {
            if isCancelled() { return [] }
            for partial in Dictionary(grouping: items, by: { Self.sampleHash($0.url, size: size) }).values
            where partial.count > 1 {
                for full in Dictionary(grouping: partial, by: { Self.hash($0.url, limit: nil) })
                where full.key != nil && full.value.count > 1 {
                    // Cloni APFS: copie che condividono gli stessi blocchi. Se ne tiene una per gruppo.
                    let distinct = Self.dropClones(full.value)
                    guard distinct.count > 1 else { continue }
                    let sorted = distinct.sorted { ($0.modified ?? .distantFuture) < ($1.modified ?? .distantFuture) }
                    groups.append(DuplicateGroup(bytesEach: size, files: sorted))
                }
            }
        }
        return groups.sorted { $0.wasted > $1.wasted }
    }

    /// true se il file non è sul Mac (solo iCloud o «solo online» di Google Drive / OneDrive).
    static func isCloudOnly(_ url: URL, status: URLUbiquitousItemDownloadingStatus?) -> Bool {
        if let status, status != .current { return true }
        var st = stat()
        // SF_DATALESS (0x40000000): il contenuto non è sul disco, leggerlo lo scaricherebbe.
        if lstat(url.path, &st) == 0, st.st_flags & 0x4000_0000 != 0 { return true }
        return false
    }

    /// Toglie i cloni APFS (stessi blocchi su disco): cestinarli non libererebbe nulla.
    static func dropClones(_ items: [DiskItem]) -> [DiskItem] {
        var seen = Set<String>()
        var out: [DiskItem] = []
        for item in items {
            if #available(macOS 11, iOS 14, *),
               let v = try? item.url.resourceValues(forKeys: [.fileContentIdentifierKey, .mayShareFileContentKey]),
               v.mayShareFileContent == true, let id = v.fileContentIdentifier {
                if seen.contains("\(id)") { continue }
                seen.insert("\(id)")
            }
            out.append(item)
        }
        return out
    }

    /// Prima di cestinare: la copia da tenere c'è ancora ed è identica a ognuna di quelle da togliere.
    /// Restituisce solo le copie da togliere che risultano ancora uguali.
    public static func verify(keep: DiskItem, remove: [DiskItem]) -> [DiskItem] {
        guard FileManager.default.fileExists(atPath: keep.url.path),
              let reference = hash(keep.url, limit: nil) else { return [] }
        return remove.filter { $0.url != keep.url && hash($0.url, limit: nil) == reference }
    }

    /// Impronta di tre campioni da 64 KB: inizio, metà e fine (file uguali all'inizio ma diversi
    /// in fondo, come video o archivi, si separano subito).
    static func sampleHash(_ url: URL, size: Int64) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        let chunk = 65_536
        for offset in [Int64(0), max(0, size / 2 - Int64(chunk / 2)), max(0, size - Int64(chunk))] {
            try? h.seek(toOffset: UInt64(offset))
            guard let data = try? h.read(upToCount: chunk) else { return nil }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// SHA-256 del file (o dei suoi primi `limit` byte). nil se non leggibile.
    static func hash(_ url: URL, limit: Int?) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        var remaining = limit ?? Int.max
        while remaining > 0 {
            let chunk = try? h.read(upToCount: min(1 << 20, remaining))
            guard let data = chunk, !data.isEmpty else { break }
            hasher.update(data: data)
            remaining -= data.count
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
