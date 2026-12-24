#if os(macOS)
import Foundation
import CryptoKit

/// Cassaforte: un'immagine disco cifrata AES-256 di macOS (sparsebundle APFS).
/// Si apre con la password come un disco nel Finder; chiusa, il contenuto è illeggibile.
/// OmniTools non conserva la password: se la perdi, i file non si recuperano.
public struct VaultInfo: Identifiable, Hashable, Sendable {
    public let url: URL
    public var mountPoint: String?
    public var bytes: Int64 = 0
    public var name: String { url.deletingPathExtension().lastPathComponent }
    public var isOpen: Bool { mountPoint != nil }
    public var exists: Bool { FileManager.default.fileExists(atPath: url.path) }
    public var id: URL { url }
}

public enum VaultError: LocalizedError {
    case failed(String)
    case wrongPassword
    public var errorDescription: String? {
        switch self {
        case .failed(let s): s.isEmpty ? L("Operazione non riuscita.") : s
        case .wrongPassword: L("Password sbagliata.")
        }
    }
}

public enum Vault {
    static let hdiutil = "/usr/bin/hdiutil"

    /// Crea la cassaforte. `sizeGB` è il massimo: il file occupa solo lo spazio dei documenti dentro.
    public static func create(in folder: URL, name: String, sizeGB: Int, password: String) throws -> URL {
        let clean = name.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespaces)
        let url = folder.appendingPathComponent((clean.isEmpty ? "Cassaforte" : clean) + ".sparsebundle")
        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw VaultError.failed(L("Esiste già una cassaforte con questo nome."))
        }
        let r = Shell.run(hdiutil, ["create", "-size", "\(max(1, sizeGB))g", "-type", "SPARSEBUNDLE", "-fs", "APFS",
                                    "-encryption", "AES-256", "-stdinpass", "-volname", clean.isEmpty ? "Cassaforte" : clean,
                                    url.path], input: Data(password.utf8))
        guard r.ok else { throw VaultError.failed(r.output.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return url
    }

    /// Apre la cassaforte e restituisce dove è montata (es. /Volumes/Cassaforte).
    public static func open(_ url: URL, password: String) throws -> String {
        let r = Shell.run(hdiutil, ["attach", "-stdinpass", "-plist", "-noautofsck", url.path], input: Data(password.utf8))
        guard r.ok else {
            if r.output.contains("Authentication error") || r.output.contains("authentication") { throw VaultError.wrongPassword }
            throw VaultError.failed(r.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let mount = mountPoints(inPlist: r.output).first { return mount }
        throw VaultError.failed(L("Aperta, ma non trovo dove è montata."))
    }

    /// true se la password è quella giusta per questa immagine: si leggono solo i metadati
    /// cifrati (`hdiutil imageinfo`), senza montare nulla. Serve ad attivare «Sblocca con Touch ID».
    public static func verifyPassword(_ url: URL, password: String) -> Bool {
        Shell.run(hdiutil, ["imageinfo", "-stdinpass", url.path], input: Data(password.utf8)).ok
    }

    public static func close(_ mountPoint: String, force: Bool = false) throws {
        let r = Shell.run(hdiutil, ["detach", mountPoint] + (force ? ["-force"] : []))
        guard r.ok else {
            throw VaultError.failed(r.output.contains("Resource busy")
                ? L("Qualche app sta usando un file della cassaforte: chiudilo e riprova.")
                : r.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// Per ogni cassaforte: è aperta? dove? quanto occupa?
    public static func status(_ urls: [URL]) -> [VaultInfo] {
        let info = Shell.run(hdiutil, ["info", "-plist"]).output
        var mounted: [String: String] = [:]
        if let plist = plist(info), let images = plist["images"] as? [[String: Any]] {
            for image in images {
                guard let path = image["image-path"] as? String else { continue }
                let mount = (image["system-entities"] as? [[String: Any]])?.compactMap { $0["mount-point"] as? String }.first
                if let mount { mounted[URL(fileURLWithPath: path).standardizedFileURL.path] = mount }
            }
        }
        let scanner = DiskScanner()
        return urls.map { u in
            VaultInfo(url: u, mountPoint: mounted[u.standardizedFileURL.path], bytes: scanner.size(of: u))
        }
    }

    static func plist(_ text: String) -> [String: Any]? {
        guard let start = text.range(of: "<?xml") else { return nil }
        let data = Data(text[start.lowerBound...].utf8)
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    static func mountPoints(inPlist text: String) -> [String] {
        ((plist(text)?["system-entities"] as? [[String: Any]]) ?? []).compactMap { $0["mount-point"] as? String }
    }

    /// Chiude tutte le cassaforti aperte tra quelle indicate. `force` (solo all'uscita dall'app):
    /// se una non si chiude perché un file è ancora aperto, la chiude comunque.
    @discardableResult
    public static func closeAll(_ urls: [URL], force: Bool = false) -> (closed: Int, errors: [String]) {
        guard !urls.isEmpty else { return (0, []) }
        var closed = 0
        var errors: [String] = []
        for v in status(urls) {
            guard let m = v.mountPoint else { continue }
            do {
                try close(m)
                closed += 1
            } catch {
                if force, (try? close(m, force: true)) != nil {
                    closed += 1
                } else {
                    errors.append("\(v.name): \(error.localizedDescription)")
                }
            }
        }
        return (closed, errors)
    }

    // MARK: - Copia verificata

    /// Impronta SHA-256 di un file, letta a blocchi (anche file molto grandi).
    static func sha256(of url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try h.read(upToCount: 4 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private enum ItemType { case file, folder, link, missing }

    private static func itemType(_ url: URL) -> ItemType {
        guard let t = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType else {
            return .missing
        }
        if t == .typeDirectory { return .folder }
        if t == .typeSymbolicLink { return .link }
        return .file
    }

    private static func fileSize(_ url: URL) -> Int64? {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value
    }

    /// Elenco di tutto ciò che c'è in una cartella: percorso relativo → dimensione
    /// (-1 per le sottocartelle, -2 per i collegamenti). nil se qualcosa non si legge.
    /// Per le cartelle il confronto è su nomi e dimensioni, non sul contenuto byte per byte.
    static func manifest(of folder: URL) -> [String: Int64]? {
        var failed = false
        guard let e = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [.producesRelativePathURLs], errorHandler: { _, _ in failed = true; return true }) else { return nil }
        var out: [String: Int64] = [:]
        while let item = e.nextObject() as? URL {
            // Il Finder scrive questi file quando si guarda una cartella: non fanno parte del contenuto.
            if item.lastPathComponent == ".DS_Store" { continue }
            let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard let values else { return nil }
            if values.isSymbolicLink == true {
                out[item.relativePath] = -2
            } else if values.isRegularFile == true {
                out[item.relativePath] = Int64(values.fileSize ?? 0)
            } else {
                out[item.relativePath] = -1
            }
        }
        return failed ? nil : out
    }

    /// Confronta la copia con l'originale. nil = sono uguali; altrimenti il motivo, da mostrare all'utente.
    /// File: stessa dimensione e stessa impronta SHA-256. Cartelle: stesso elenco di file, con le stesse dimensioni.
    static func verifyCopy(original: URL, copy: URL) -> String? {
        let kind = itemType(original)
        guard kind != .missing else { return L("l'originale non c'è più") }
        guard itemType(copy) == kind else { return L("la copia non è completa") }
        switch kind {
        case .folder:
            guard let a = manifest(of: original), let b = manifest(of: copy) else {
                return L("non riesco a leggere tutto il contenuto per il confronto")
            }
            if a.count != b.count { return L("la copia ha \(b.count) elementi invece di \(a.count)") }
            for (path, size) in a where b[path] != size {
                return L("«\(path)» nella copia è diverso dall'originale")
            }
            return nil
        case .link:
            let fm = FileManager.default
            let a = try? fm.destinationOfSymbolicLink(atPath: original.path)
            let b = try? fm.destinationOfSymbolicLink(atPath: copy.path)
            return a != nil && a == b ? nil : L("il collegamento copiato è diverso dall'originale")
        case .file:
            guard let a = fileSize(original), let b = fileSize(copy) else { return L("non riesco a leggere le dimensioni") }
            if a != b { return L("la copia ha una dimensione diversa (\(Int(b)) byte invece di \(Int(a)))") }
            guard let ha = try? sha256(of: original), let hb = try? sha256(of: copy) else {
                return L("non riesco a rileggere i file per il confronto")
            }
            return ha == hb ? nil : L("il contenuto della copia è diverso dall'originale")
        case .missing:
            return L("l'originale non c'è più")
        }
    }

    /// Copia `source` in `dest` e controlla che la copia sia identica. Se qualcosa non torna
    /// toglie la copia e lancia un errore: l'originale non viene mai toccato.
    static func copyVerified(_ source: URL, to dest: URL) throws {
        let fm = FileManager.default
        // Mai sopra qualcosa che c'è già (attributesOfItem vede anche i collegamenti interrotti).
        guard (try? fm.attributesOfItem(atPath: dest.path)) == nil else {
            throw VaultError.failed(L("nella cassaforte c'è già un elemento con questo nome"))
        }
        do {
            try fm.copyItem(at: source, to: dest)
        } catch {
            try? fm.removeItem(at: dest)   // una copia a metà non serve a nessuno
            throw error
        }
        if let problem = verifyCopy(original: source, copy: dest) {
            try? fm.removeItem(at: dest)
            throw VaultError.failed(L("copia non verificata (\(problem)): l'originale è rimasto dov'era"))
        }
    }

    /// Un nome libero nella cartella: «referto.pdf», «referto 2.pdf»…
    static func freeURL(for name: String, in folder: URL, taken: Set<String> = []) -> URL {
        let fm = FileManager.default
        var dest = folder.appendingPathComponent(name)
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var n = 2
        while fm.fileExists(atPath: dest.path) || taken.contains(dest.path) {
            let base = stem + " \(n)"
            dest = folder.appendingPathComponent(ext.isEmpty ? base : base + "." + ext)
            n += 1
        }
        return dest
    }

    /// true se il file sta in una cartella sincronizzata con un servizio cloud (iCloud Drive, Google Drive…):
    /// lì il Cestino è quello del servizio, che tiene i file ancora per un po'.
    public static func isCloudPath(_ url: URL, home: String = NSHomeDirectory()) -> Bool {
        let path = url.standardizedFileURL.path
        return path.hasPrefix(home + "/Library/Mobile Documents/") || path.hasPrefix(home + "/Library/CloudStorage/")
    }

    /// Mette i file nella cassaforte aperta, in tre passi: copia, controllo della copia
    /// (dimensione e impronta SHA-256; per le cartelle l'elenco completo con le dimensioni) e solo
    /// allora l'originale va nel Cestino. Niente viene cancellato: finché non svuoti il Cestino
    /// l'originale si recupera. «Ripristina» rimette l'originale al suo posto e sposta la copia
    /// nel Cestino della cassaforte stessa (resta cifrata).
    public static func moveIn(_ files: [URL], mountPoint: String, logFolder: URL = OperationLog.folder,
                              policy: SafetyPolicy = SafetyPolicy.load())
        -> (moved: Int, errors: [String], operationID: String?) {
        let fm = FileManager.default
        let vault = URL(fileURLWithPath: mountPoint, isDirectory: true)
        let vaultRoot = vault.standardizedFileURL.path
        // Il Cestino di un disco esterno (e la cassaforte lo è) sta in .Trashes/<numero utente>.
        let vaultTrash = vault.appendingPathComponent(".Trashes", isDirectory: true)
            .appendingPathComponent(String(getuid()), isDirectory: true)
        var record = OperationRecord(kind: "Cassaforte", summary: L("operazione in corso…"))
        var moves: [OperationRecord.Move] = []
        var reserved: Set<String> = []
        var errors: [String] = []
        var done: [String] = []

        for f in files {
            let name = f.lastPathComponent
            if policy.isProtected(f) {
                errors.append(L("\(name): protetto dalle regole, non si sposta"))
                continue
            }
            if let found = policy.protectedDescendant(of: f) {
                errors.append("\(name): " + L("contiene «\(found)», che non si tocca"))
                continue
            }
            guard fm.fileExists(atPath: f.path) else {
                errors.append(L("\(name): non c'è più"))
                continue
            }
            let std = f.standardizedFileURL.path
            if std == vaultRoot || std.hasPrefix(vaultRoot + "/") {
                errors.append(L("\(name): è già nella cassaforte"))
                continue
            }
            let dest = freeURL(for: name, in: vault)
            do {
                try copyVerified(f, to: dest)
            } catch {
                errors.append("\(name): \(error.localizedDescription)")
                continue
            }
            // La copia è buona: ora l'originale può andare nel Cestino (mai cancellato).
            var trashPath: String?
            do {
                var inTrash: NSURL?
                try fm.trashItem(at: f, resultingItemURL: &inTrash)
                trashPath = inTrash?.path
            } catch let error where FinderBridge.isPermissionError(error) {
                // Es. un file di iCloud Drive: il Cestino lo gestisce il Finder.
                do {
                    trashPath = try FinderBridge.trash(f)
                } catch {
                    try? fm.removeItem(at: dest)
                    errors.append(L("\(name): non riesco a mettere l'originale nel Cestino (\(error.localizedDescription)); è rimasto dov'era"))
                    continue
                }
            } catch {
                try? fm.removeItem(at: dest)
                errors.append(L("\(name): non riesco a mettere l'originale nel Cestino (\(error.localizedDescription)); è rimasto dov'era"))
                continue
            }
            if let trashPath {
                // Due mosse: l'originale nel Cestino (al ripristino torna al suo posto) e la copia
                // nella cassaforte (al ripristino va nel Cestino della cassaforte, se è aperta).
                let holding = freeURL(for: dest.lastPathComponent, in: vaultTrash, taken: reserved)
                reserved.insert(holding.path)
                moves.append(.init(from: f.path, to: trashPath))
                moves.append(.init(from: holding.path, to: dest.path))
            } else {
                // Non so dove il Cestino ha messo l'originale: al ripristino torna la copia della cassaforte.
                moves.append(.init(from: f.path, to: dest.path))
            }
            done.append(f.path)
            // Il record si salva subito: se l'app si chiude a metà, ciò che è fatto resta ripristinabile.
            record.moves = moves
            record.summary = done.count == 1 ? L("1 elemento nella cassaforte") : L("\(done.count) elementi nella cassaforte")
            OperationLog.save(record, in: logFolder)
        }
        if !done.isEmpty {
            Journal.append(lines: done.map { "CASSAFORTE\t\($0)\tcopia verificata, originale nel Cestino" })
        }
        return (done.count, errors, done.isEmpty ? nil : record.id)
    }
}
#endif
