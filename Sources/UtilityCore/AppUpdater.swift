#if os(macOS)
import AppKit
import Foundation
import CryptoKit
import Security

/// Da dove scaricare la versione nuova di un'app (dal catalogo pubblico di Homebrew).
public struct AppDownload: Hashable, Sendable {
    public let url: URL
    /// Impronta SHA-256 attesa, se il catalogo la pubblica.
    public let sha256: String?
    /// Nome dell'app dentro l'archivio, es. «Blender.app».
    public let appName: String

    public init(url: URL, sha256: String?, appName: String) {
        self.url = url
        self.sha256 = sha256
        self.appName = appName
    }
}

/// Aggiorna un'app da sola: scarica, controlla, sostituisce. La versione vecchia va nel Cestino.
///
/// Prima di installare controlla che:
/// - il file scaricato sia quello annunciato (impronta SHA-256, quando il catalogo la dà);
/// - la nuova app sia firmata dallo **stesso sviluppatore** di quella installata e abbia lo stesso identificativo;
/// - Gatekeeper la accetti (firma valida e controllata da Apple).
/// Se una sola di queste cose non torna, si ferma e non tocca nulla.
public enum AppUpdater {
    public enum Failure: Error, LocalizedError, Equatable {
        case notHTTPS, tooBig, badChecksum, unsupportedArchive(String), appNotFound(String)
        case differentDeveloper, differentApp, notAccepted(String), notNewer(String), cannotReplace(String), tool(String)

        public var errorDescription: String? {
            switch self {
            case .notHTTPS: return L("L'indirizzo di download non è sicuro (non https): aggiornamento annullato.")
            case .tooBig: return L("Il file da scaricare è troppo grande: aggiornamento annullato.")
            case .badChecksum: return L("Il file scaricato non corrisponde a quello annunciato: potrebbe essere stato alterato. Non è stato installato nulla.")
            case .unsupportedArchive(let k): return L("Questa app si installa con un programma di installazione (\(k)): scaricala dal sito dello sviluppatore.")
            case .appNotFound(let n): return L("Nel file scaricato non c'è «\(n)».")
            case .differentDeveloper: return L("La nuova versione non è firmata dallo stesso sviluppatore di quella installata. Per sicurezza non è stata installata.")
            case .differentApp: return L("Il file scaricato contiene un'app diversa da quella installata. Non è stata installata.")
            case .notAccepted(let m): return L("macOS non considera sicura la nuova versione (\(m)). Non è stata installata.")
            case .notNewer(let v): return L("La versione scaricata (\(v)) non è più recente di quella installata.")
            case .cannotReplace(let m): return L("Non riesco a sostituire l'app: \(m)")
            case .tool(let m): return m
            }
        }
    }

    public static let downloadLimit: Int64 = 4_000_000_000

    /// Aggiorna l'app in `installed` con il file indicato da `download`.
    /// Restituisce la versione installata. `progress` riceve messaggi brevi da mostrare.
    public static func update(installed: URL, download: AppDownload,
                              progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> String {
        guard download.url.scheme?.lowercased() == "https" else { throw Failure.notHTTPS }
        guard let old = AppUninstaller.app(at: installed) else { throw Failure.cannotReplace(L("l'app installata non si legge")) }
        let policy = SafetyPolicy.load()
        guard !policy.isProtected(installed), policy.protectedDescendant(of: installed) == nil else {
            throw Failure.cannotReplace(L("protetto dalle regole"))
        }

        let work = FileManager.default.temporaryDirectory.appendingPathComponent("OmniTools-aggiornamento-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        progress(L("Scarico \(old.name)…"))
        let file = try await fetch(download.url, into: work, progress: progress)

        if let expected = download.sha256?.lowercased(), expected.count == 64 {
            progress(L("Controllo che il file sia integro…"))
            guard try sha256(of: file) == expected else { throw Failure.badChecksum }
        }

        progress(L("Apro il file…"))
        let (newApp, cleanup) = try extract(file, appName: download.appName, in: work)
        defer { cleanup() }

        progress(L("Controllo la firma…"))
        try verify(newApp: newApp, against: installed, oldBundleID: old.bundleID)
        guard let fresh = AppUninstaller.app(at: newApp) else { throw Failure.appNotFound(download.appName) }
        let newerVersion = Versions.isNewer(fresh.version, than: old.version)
            || (fresh.version == old.version && Versions.isNewer(fresh.build, than: old.build))
        guard newerVersion else { throw Failure.notNewer(fresh.version) }

        progress(L("Installo \(fresh.version)…"))
        try replace(installed, with: newApp, oldVersion: old.version, newVersion: fresh.version)
        return fresh.version
    }

    // MARK: - Download

    static func fetch(_ url: URL, into folder: URL, progress: @escaping @Sendable (String) -> Void) async throws -> URL {
        var request = URLRequest(url: url, timeoutInterval: 120)
        request.setValue("OmniTools", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard response.url?.scheme?.lowercased() == "https" else { throw Failure.notHTTPS }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw Failure.tool(L("Il sito ha risposto con l'errore \(http.statusCode)."))
        }
        let total = response.expectedContentLength
        if total > downloadLimit { throw Failure.tooBig }

        let name = archiveName(response.suggestedFilename, url: response.url ?? url)
        let target = folder.appendingPathComponent(name)
        FileManager.default.createFile(atPath: target.path, contents: nil)
        let handle = try FileHandle(forWritingTo: target)
        defer { try? handle.close() }

        var buffer = Data()
        buffer.reserveCapacity(1 << 20)
        var written: Int64 = 0
        var lastShown = -1
        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count >= 1 << 20 {
                try handle.write(contentsOf: buffer)
                written += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                if written > downloadLimit { throw Failure.tooBig }
                if total > 0 {
                    let pct = Int(written * 100 / total)
                    // Il segno di percentuale va dentro il testo interpolato (niente % letterale nella chiave).
                    if pct != lastShown { lastShown = pct; let pctText = "\(pct)%"; progress(L("Scarico… \(pctText)")) }
                } else {
                    let size = Bytes.format(written)
                    progress(L("Scarico… \(size)"))
                }
            }
        }
        if !buffer.isEmpty { try handle.write(contentsOf: buffer) }
        return target
    }

    /// Un nome di file sicuro per l'archivio scaricato (niente percorsi), con l'estensione giusta.
    static func archiveName(_ suggested: String?, url: URL) -> String {
        let raw = (suggested?.isEmpty == false ? suggested! : url.lastPathComponent)
        let clean = (raw as NSString).lastPathComponent.replacingOccurrences(of: "/", with: "_")
        return clean.isEmpty || clean.hasPrefix(".") ? "download" : clean
    }

    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Estrazione

    enum ArchiveKind: Equatable { case dmg, zip, unsupported(String) }

    static func kind(of file: URL) -> ArchiveKind {
        // Si guarda il contenuto, non solo l'estensione (alcuni indirizzi non ce l'hanno).
        if let h = try? FileHandle(forReadingFrom: file) {
            defer { try? h.close() }
            if let head = try? h.read(upToCount: 4), head == Data([0x50, 0x4B, 0x03, 0x04]) { return .zip }
        }
        switch file.pathExtension.lowercased() {
        case "dmg": return .dmg
        case "zip": return .zip
        case "pkg", "mpkg": return .unsupported("pkg")
        case "": return .dmg   // hdiutil riconosce da solo il formato; se non è un'immagine disco fallirà
        default: return .unsupported(file.pathExtension)
        }
    }

    /// Estrae l'app. Restituisce dove si trova e cosa fare a fine lavoro (es. smontare l'immagine disco).
    static func extract(_ file: URL, appName: String, in work: URL) throws -> (URL, () -> Void) {
        switch kind(of: file) {
        case .zip:
            let out = work.appendingPathComponent("estratto")
            let r = Shell.run("/usr/bin/ditto", ["-x", "-k", file.path, out.path], timeout: 600)
            guard r.ok else { throw Failure.tool(L("Non riesco ad aprire l'archivio zip.")) }
            guard let app = findApp(named: appName, in: out) else { throw Failure.appNotFound(appName) }
            return (app, {})
        case .dmg:
            let mount = work.appendingPathComponent("volume")
            try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
            // «Y» accetta l'eventuale licenza mostrata dall'immagine disco.
            let r = Shell.run("/usr/bin/hdiutil",
                              ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, file.path],
                              input: Data("Y\n".utf8), timeout: 600)
            guard r.ok else { throw Failure.tool(L("Non riesco ad aprire l'immagine disco scaricata.")) }
            let detach = { _ = Shell.run("/usr/bin/hdiutil", ["detach", "-force", mount.path], timeout: 60) }
            guard let app = findApp(named: appName, in: mount) else { detach(); throw Failure.appNotFound(appName) }
            return (app, detach)
        case .unsupported(let k):
            throw Failure.unsupportedArchive(k)
        }
    }

    /// Cerca l'app per nome nell'archivio (fino a 3 livelli, senza seguire collegamenti).
    static func findApp(named name: String, in folder: URL, depth: Int = 3) -> URL? {
        let fm = FileManager.default
        let direct = folder.appendingPathComponent(name)
        if fm.fileExists(atPath: direct.appendingPathComponent("Contents/Info.plist").path),
           !isSymlink(direct) { return direct }
        guard depth > 0, let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return nil }
        for item in items where !isSymlink(item) && item.pathExtension != "app" {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: item.path, isDirectory: &isDir), isDir.boolValue,
               let found = findApp(named: name, in: item, depth: depth - 1) { return found }
        }
        return nil
    }

    static func isSymlink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }

    // MARK: - Controlli di sicurezza

    static func verify(newApp: URL, against installed: URL, oldBundleID: String) throws {
        // 1. Firma integra (tutte le parti dell'app).
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(newApp as CFURL, [], &code) == errSecSuccess, let code else {
            throw Failure.notAccepted(L("firma assente"))
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        guard SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess else {
            throw Failure.notAccepted(L("firma non valida"))
        }
        // 2. Stessa app e stesso sviluppatore.
        let newSig = AppUninstaller.signature(newApp)
        let oldSig = AppUninstaller.signature(installed)
        guard let newBundle = AppUninstaller.app(at: newApp)?.bundleID, newBundle == oldBundleID else {
            throw Failure.differentApp
        }
        guard let newTeam = newSig.team, !newTeam.isEmpty else { throw Failure.notAccepted(L("firma senza sviluppatore")) }
        if let oldTeam = oldSig.team, !oldTeam.isEmpty, oldTeam != newTeam { throw Failure.differentDeveloper }
        // 3. Gatekeeper: firma Developer ID e controllo di Apple (notarizzazione).
        let g = Shell.run("/usr/sbin/spctl", ["--assess", "--type", "execute", newApp.path], timeout: 120)
        guard g.ok else { throw Failure.notAccepted(L("Gatekeeper la rifiuta")) }
    }

    // MARK: - Ritorno alla versione di prima

    /// Tipo dell'operazione in Cronologia: è un identificatore, si traduce solo quando si mostra.
    static let recordKind = "Aggiornamento app"

    enum RestoreCheck: Equatable { case allowed, running(String), refused }

    /// Si può rimettere la versione vecchia al posto di quella attuale? Solo se viene dal Cestino,
    /// è la stessa app (stesso identificativo e stesso sviluppatore) e l'app è chiusa.
    static func restoreCheck(_ move: OperationRecord.Move, isRunning: (String) -> Bool = {
        !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
    }) -> RestoreCheck {
        let current = URL(fileURLWithPath: move.from), old = URL(fileURLWithPath: move.to)
        guard move.toTrash, current.pathExtension.lowercased() == "app", old.pathExtension.lowercased() == "app",
              let now = AppUninstaller.app(at: current), let before = AppUninstaller.app(at: old),
              now.bundleID == before.bundleID,
              AppUninstaller.signature(current).team == AppUninstaller.signature(old).team else { return .refused }
        return isRunning(now.bundleID) ? .running(now.name) : .allowed
    }

    // MARK: - Sostituzione

    static func replace(_ installed: URL, with newApp: URL, oldVersion: String, newVersion: String) throws {
        let fm = FileManager.default
        // Prima si copia la nuova accanto, poi si sposta la vecchia nel Cestino e si mette la nuova al suo posto:
        // se qualcosa va storto a metà, l'app vecchia torna dov'era.
        let staging = installed.deletingLastPathComponent()
            .appendingPathComponent(".omnitools-nuova-" + UUID().uuidString.prefix(8) + ".app")
        let copy = Shell.run("/usr/bin/ditto", [newApp.path, staging.path], timeout: 900)
        guard copy.ok else {
            try? fm.removeItem(at: staging)
            let folder = installed.deletingLastPathComponent().path
            throw Failure.cannotReplace(L("non posso scrivere in \(folder) (serve un account amministratore?)."))
        }
        var trashed: NSURL?
        do {
            try fm.trashItem(at: installed, resultingItemURL: &trashed)
        } catch {
            try? fm.removeItem(at: staging)
            throw Failure.cannotReplace(L("la versione vecchia non va nel Cestino (\(error.localizedDescription))."))
        }
        do {
            try fm.moveItem(at: staging, to: installed)
        } catch {
            if let back = trashed as URL? { try? fm.moveItem(at: back, to: installed) }
            try? fm.removeItem(at: staging)
            throw Failure.cannotReplace(error.localizedDescription)
        }
        let appName = installed.deletingPathExtension().lastPathComponent
        var record = OperationRecord(kind: recordKind,
                                     summary: L("\(appName) \(oldVersion) → \(newVersion). La versione vecchia è nel Cestino."))
        if let back = trashed as URL? {
            record.moves = [OperationRecord.Move(from: installed.path, to: back.path)]
        }
        OperationLog.save(record)
    }
}
#endif
