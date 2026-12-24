import Foundation

/// L'unico punto dell'app che rimuove file. Non cancella mai: sposta nel Cestino,
/// così ogni operazione si può annullare dal Finder ("Rimetti al suo posto").
public struct SafeRemover: Sendable {
    public struct Report: Sendable {
        public var moved: [URL] = []
        /// Per ogni file spostato: dove stava e dove si trova ora nel Cestino.
        public var trashMoves: [OperationRecord.Move] = []
        public var skipped: [(url: URL, reason: String)] = []
        public var bytes: Int64 = 0
        /// Identificativo dell'operazione in Cronologia (per il tasto «Ripristina»).
        public var operationID: String?
    }

    public let policy: SafetyPolicy
    public init(policy: SafetyPolicy) { self.policy = policy }

    /// - Parameters:
    ///   - kind: nome dell'operazione in Cronologia ("Pulizia disco", "Duplicati"…).
    ///   - log: false quando chi chiama registra l'operazione insieme ad altro (es. il riordino).
    /// - Parameter checkContent: false solo per cartelle che si ricostruiscono già riconosciute
    ///   (node_modules, .build, emulatori…): dentro hanno legittimamente .git o chiavi di esempio.
    public func moveToTrash(_ items: [DiskItem], kind: String = "Cestino", log: Bool = true,
                            logFolder: URL = OperationLog.folder, checkContent: Bool = true) -> Report {
        var r = Report()
        // Il record si scrive subito e si aggiorna man mano: se l'app si chiude a metà,
        // ciò che è già nel Cestino resta ripristinabile dalla Cronologia.
        var record = OperationRecord(kind: kind, summary: L("operazione in corso…"))
        var lastSaved = 0
        func saveRecord() {
            guard log, !r.trashMoves.isEmpty else { return }
            record.moves = r.trashMoves
            record.bytes = r.bytes
            let movedCount = r.moved.count
            let bytesText = Bytes.format(r.bytes)
            record.summary = L("\(movedCount) elementi nel Cestino (\(bytesText))")
            OperationLog.save(record, in: logFolder)
        }

        for item in items {
            if policy.isProtected(item.url) {
                r.skipped.append((url: item.url, reason: L("protetto dalle regole")))
                continue
            }
            // Le regole sui percorsi valgono anche per ciò che sta dentro: la cartella non si cestina intera.
            if let found = policy.protectedDescendant(of: item.url) {
                r.skipped.append((url: item.url, reason: L("contiene «\(found)», che non si tocca")))
                continue
            }
            // Una cartella con dentro un repository, una chiave di firma o un file di segreti non si cestina intera.
            if checkContent, let found = policy.protectedContent(in: item.url) {
                r.skipped.append((url: item.url, reason: L("contiene «\(found)», che non si tocca")))
                continue
            }
            guard FileManager.default.fileExists(atPath: item.url.path) else {
                r.skipped.append((url: item.url, reason: L("non c'è più")))
                continue
            }
            do {
                var inTrash: NSURL?
                try FileManager.default.trashItem(at: item.url, resultingItemURL: &inTrash)
                r.moved.append(item.url)
                r.bytes += item.bytes
                if let dest = inTrash?.path {
                    r.trashMoves.append(.init(from: item.url.path, to: dest))
                }
            } catch let error where FinderBridge.isPermissionError(error) {
                // Es. il Cestino di iCloud Drive: ci pensa il Finder, che ha il permesso.
                do {
                    let dest = try FinderBridge.trash(item.url)
                    r.moved.append(item.url)
                    r.bytes += item.bytes
                    if let dest { r.trashMoves.append(.init(from: item.url.path, to: dest)) }
                } catch {
                    r.skipped.append((url: item.url, reason: error.localizedDescription))
                }
            } catch {
                r.skipped.append((url: item.url, reason: error.localizedDescription))
            }
            if r.trashMoves.count == 1 || r.trashMoves.count >= lastSaved + 25, r.trashMoves.count != lastSaved {
                saveRecord()
                lastSaved = r.trashMoves.count
            }
        }
        Journal.append(r)
        saveRecord()
        if log && !r.trashMoves.isEmpty { r.operationID = record.id }
        return r
    }
}

/// Registro delle operazioni: ~/Library/Application Support/OmniTools/registro.log
public enum Journal {
    public static var fileURL: URL {
        SafetyPolicy.defaultFileURL.deletingLastPathComponent().appendingPathComponent("registro.log")
    }

    static func append(_ r: SafeRemover.Report) {
        append(lines: r.moved.map { "CESTINO\t\($0.path)" }
               + r.skipped.map { "SALTATO\t\($0.url.path)\t\($0.reason)" })
    }

    /// Oltre questa dimensione il registro viene archiviato in registro.1.log e si riparte da capo.
    static let maxBytes: Int64 = 5 * 1024 * 1024

    public static func append(lines: [String]) {
        append(lines: lines, to: fileURL)
    }

    /// Come sopra, ma su un file a scelta (serve ai test). `maxBytes` è la soglia della rotazione.
    static func append(lines: [String], to url: URL, maxBytes: Int64 = Journal.maxBytes) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let stamped = lines.map { "\(stamp)\t\($0)" }
        guard !stamped.isEmpty, let data = (stamped.joined(separator: "\n") + "\n").data(using: .utf8) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        rotateIfNeeded(url, maxBytes: maxBytes)
        if !fm.fileExists(atPath: url.path) {
            // Il registro contiene percorsi completi dei file: lo legge solo l'utente.
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: data)
        } else {
            try? data.write(to: url)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    /// Dove finisce il registro vecchio: «registro.log» → «registro.1.log» (uno solo, il precedente si sovrascrive).
    static func archiveURL(for url: URL) -> URL {
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        return url.deletingLastPathComponent().appendingPathComponent(ext.isEmpty ? base + ".1" : base + ".1." + ext)
    }

    static func rotateIfNeeded(_ url: URL, maxBytes: Int64 = Journal.maxBytes) {
        let fm = FileManager.default
        guard let size = ((try? fm.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value,
              size > maxBytes else { return }
        let old = archiveURL(for: url)
        try? fm.removeItem(at: old)
        try? fm.moveItem(at: url, to: old)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: old.path)
    }
}
