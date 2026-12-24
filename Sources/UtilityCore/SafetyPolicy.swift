import Foundation

/// Regole di sicurezza: cosa l'app non deve MAI toccare, nemmeno su richiesta.
/// Salvate in ~/Library/Application Support/OmniTools/regole.json, modificabili dall'utente.
public struct SafetyPolicy: Codable, Equatable, Sendable {
    /// Percorsi intoccabili (anche tutto ciò che contengono). Accetta "~" per la home.
    public var neverTouchPaths: [String]
    /// Nomi di file o cartelle intoccabili ovunque si trovino (es. ".git").
    public var neverTouchNames: [String]
    /// Eccezioni dentro un percorso protetto: qui si può lavorare (es. i file di iCloud Drive,
    /// che stanno dentro ~/Library/Mobile Documents). La cartella in sé resta intoccabile.
    public var allowedPaths: [String]

    public static let defaultAllowedPaths = ["~/Library/Mobile Documents/com~apple~CloudDocs"]

    public init(neverTouchPaths: [String], neverTouchNames: [String],
                allowedPaths: [String] = SafetyPolicy.defaultAllowedPaths) {
        self.neverTouchPaths = neverTouchPaths
        self.neverTouchNames = neverTouchNames
        self.allowedPaths = allowedPaths
    }

    enum CodingKeys: String, CodingKey { case neverTouchPaths, neverTouchNames, allowedPaths }

    /// I file di regole salvati prima che esistessero le eccezioni le ricevono predefinite.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        neverTouchPaths = try c.decode([String].self, forKey: .neverTouchPaths)
        neverTouchNames = try c.decode([String].self, forKey: .neverTouchNames)
        allowedPaths = try c.decodeIfPresent([String].self, forKey: .allowedPaths) ?? Self.defaultAllowedPaths
    }

    public static let `default` = SafetyPolicy(
        neverTouchPaths: [
            "/System", "/bin", "/sbin", "/usr", "/private", "/Library/Apple",
            "~/Library/Keychains", "~/Library/Mobile Documents", "~/Library/Mail",
            "~/Library/Messages", "~/Library/Photos", "~/Pictures/Photos Library.photoslibrary",
            "~/.ssh", "~/.gnupg",
        ],
        neverTouchNames: [".git", ".ssh", ".gnupg", "config.php", "config_local.php"]
    )

    /// Protezioni sempre attive, anche se il file delle regole è vecchio o modificato a mano:
    /// segreti di sviluppo, configurazioni, cartelle di sistema e i dati di OmniTools stessa.
    public static let builtInPaths = [
        "~/.ssh", "~/.gnupg", "~/.aws", "~/.config", "~/.docker", "~/.kube", "~/.npmrc", "~/.netrc", "~/.gitconfig",
        "~/.zshrc", "~/.zprofile", "~/.zshenv", "~/.bashrc", "~/.bash_profile", "~/.profile",
        "~/Library/MobileDevice", "~/Library/Developer/Xcode/UserData/Provisioning Profiles",
        "~/Library/Application Support/OmniTools", "~/.Trash",
    ]

    /// Nomi protetti ovunque. "*.jks" = finisce per .jks; ".env*" = comincia per .env.
    public static let builtInNames = [
        ".git", ".svn", ".hg", ".ssh", ".gnupg", ".env", ".env.*",
        "*.jks", "*.keystore", "*.p12", "*.pfx", "*.p8", "*.mobileprovision", "*.provisionprofile",
        "*.cer", "*.pem", "*.keychain-db",
        "google-services.json", "GoogleService-Info.plist", "local.properties", "gradle.properties",
    ]

    /// Cartelle che non si cestinano mai intere se contengono uno di questi elementi
    /// (un progetto con la sua storia git, una chiave di firma, un file di segreti).
    public static let containmentNames = [
        ".git", ".svn", ".hg", ".env", "*.jks", "*.keystore", "*.p12", "*.p8", "*.mobileprovision",
        "google-services.json", "GoogleService-Info.plist",
    ]

    /// Cartelle della Libreria che non si toccano come tali (il loro contenuto sì, con le altre regole).
    static let libraryRoots = [
        "Library", "Library/Application Support", "Library/Caches", "Library/Preferences", "Library/Containers",
        "Library/Group Containers", "Library/Developer", "Library/Logs", "Library/LaunchAgents", "Pictures",
        "Library/CloudStorage",
    ]

    /// Confronto di un nome con uno schema semplice ("*.jks", ".env*", ".git"), senza maiuscole.
    public static func nameMatches(_ name: String, _ pattern: String) -> Bool {
        let n = name.lowercased(), p = pattern.lowercased()
        if p.hasPrefix("*") { return n.hasSuffix(String(p.dropFirst())) }
        if p.hasSuffix("*") { return n.hasPrefix(String(p.dropLast())) }
        return n == p
    }

    public static func expand(_ path: String, home: String) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + String(path.dropFirst(1)) }
        return path
    }

    /// true se `url` è protetto e quindi non può essere spostato nel Cestino.
    /// Controlla sia il percorso scritto sia quello reale (collegamenti simbolici risolti),
    /// senza distinguere maiuscole e minuscole (il disco del Mac non le distingue).
    public func isProtected(_ url: URL, home: String = NSHomeDirectory()) -> Bool {
        let std = url.standardizedFileURL
        let resolved = std.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(std.lastPathComponent)
        let homeURL = URL(fileURLWithPath: home).standardizedFileURL
        let homeResolved = homeURL.resolvingSymlinksInPath()
        if check(std, homeURL: homeURL) { return true }
        if resolved.path != std.path, check(resolved, homeURL: homeResolved) { return true }
        return false
    }

    private func check(_ std: URL, homeURL: URL) -> Bool {
        let path = std.path.lowercased()
        let homePath = homeURL.path.lowercased()

        // La radice, /Users, /Applications e la home stessa non si toccano mai.
        let roots: Set<String> = ["/", "/users", "/applications", "/library", "/volumes", "/system", homePath]
        if roots.contains(path) { return true }
        // La radice di ogni disco esterno (/Volumes/NomeDisco) non si tocca mai come tale.
        if std.deletingLastPathComponent().path.lowercased() == "/volumes" { return true }
        // Le cartelle di primo livello della home (Documenti, Scrivania...) nemmeno.
        if std.deletingLastPathComponent().path.lowercased() == homePath && !std.lastPathComponent.hasPrefix(".") {
            return true
        }
        // Le cartelle principali della Libreria come tali.
        if Self.libraryRoots.contains(where: { path == homePath + "/" + $0.lowercased() }) { return true }

        func resolve(_ raw: String) -> String {
            URL(fileURLWithPath: Self.expand(raw, home: homeURL.path)).standardizedFileURL.path.lowercased()
        }
        func isInside(_ p: String, _ root: String) -> Bool {
            p == root || p.hasPrefix(root.hasSuffix("/") ? root : root + "/")
        }

        // Cartelle dei servizi cloud: il contenitore (es. «Google Drive», «Il mio Drive») non si tocca,
        // i file dentro sì.
        let cloudStorage = homePath + "/library/cloudstorage"
        if isInside(path, cloudStorage) && std.pathComponents.count <= cloudStorage.split(separator: "/").count + 3 {
            return true
        }

        let allowed = allowedPaths.map(resolve)
        if allowed.contains(path) { return true }                 // la radice di iCloud Drive
        let allowedRoot = allowed.first { isInside(path, $0) } ?? Self.attachmentExceptionRoot(std, homePath: homePath)

        for raw in neverTouchPaths + Self.builtInPaths {
            let p = resolve(raw)
            // Una regola più ampia dell'eccezione (es. tutto Mobile Documents) non vale dentro l'eccezione;
            // una regola più specifica (una cartella dentro iCloud Drive) sì.
            if let root = allowedRoot, isInside(root, p) { continue }
            if isInside(path, p) { return true }
        }
        let names = neverTouchNames + Self.builtInNames
        return std.pathComponents.contains { component in names.contains { Self.nameMatches(component, $0) } }
    }

    /// Dentro Mail e Messaggi si possono cestinare SOLO i file di allegato: questa funzione riconosce
    /// il percorso-radice dell'eccezione (minuscolo), o nil se il file non è un allegato rimovibile.
    /// Vale solo nella home indicata: ~/Library/Messages/Attachments/<qualcosa> e
    /// ~/Library/Mail/V<n>/…/Attachments/<qualcosa>. Messaggi e indici di Mail (.emlx, Envelope Index),
    /// database (chat.db), impostazioni (.plist), i dati delle app di Messaggi e le cartelle
    /// Attachments in sé restano protetti. L'eccezione è scritta nel codice, come le protezioni
    /// predefinite: una regola dell'utente su ~/Library/Mail o ~/Library/Messages non la annulla
    /// (comportamento voluto); chi non vuole toccare un allegato semplicemente non lo seleziona.
    /// Le regole sui nomi (.git, chiavi…) continuano a valere anche qui.
    /// L'eccezione copre anche la radice di un documento-pacchetto (es. tesi.pages), mentre i suoi file interni restano protetti.
    static func attachmentExceptionRoot(_ std: URL, homePath: String) -> String? {
        let name = std.lastPathComponent.lowercased()
        let blockedExt: Set<String> = ["emlx", "emlxpart", "plist", "db", "db-wal", "db-shm", "sqlite",
                                       "sqlite-wal", "sqlite-shm", "sqlitedb", "pluginpayloadattachment",
                                       "lock", "json", "xml"]
        guard !blockedExt.contains(std.pathExtension.lowercased()), !name.hasPrefix("envelope index") else { return nil }
        let p = std.path.lowercased()
        // Messaggi: strettamente dentro ~/Library/Messages/Attachments.
        let msgRoot = homePath + "/library/messages/attachments"
        if p.hasPrefix(msgRoot + "/") { return msgRoot }
        // Mail: ~/Library/Mail/v<cifre>/…/attachments/<almeno un altro livello>.
        let mailRoot = homePath + "/library/mail/"
        guard p.hasPrefix(mailRoot) else { return nil }
        let rel = p.dropFirst(mailRoot.count).split(separator: "/").map(String.init)
        guard rel.count >= 3, let version = rel.first, version.count > 1, version.hasPrefix("v"),
              version.dropFirst().allSatisfy({ $0 >= "0" && $0 <= "9" }),
              let attIdx = rel.indices.dropFirst().first(where: { rel[$0] == "attachments" }),
              attIdx < rel.count - 1 else { return nil }
        return mailRoot + rel[0...attIdx].joined(separator: "/")
    }

    /// Il primo percorso protetto dalle regole che si trova DENTRO questa cartella (nil se nessuno):
    /// chi protegge ~/Documents/Lavoro/Importante non vuole perderlo cestinando ~/Documents/Lavoro.
    /// Contano solo i percorsi che esistono davvero, scritti o raggiunti con un collegamento simbolico.
    public func protectedDescendant(of url: URL, home: String = NSHomeDirectory()) -> String? {
        let std = url.standardizedFileURL
        // Come in isProtected: si risolvono i collegamenti nella strada, non nell'elemento stesso
        // (cestinare un collegamento non tocca ciò a cui punta).
        let resolved = std.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(std.lastPathComponent)
        let parents = Set([std.path, resolved.path].map { $0.lowercased() + "/" })
        for raw in neverTouchPaths + Self.builtInPaths {
            let rule = URL(fileURLWithPath: Self.expand(raw, home: home)).standardizedFileURL
            let paths = [rule.path, rule.resolvingSymlinksInPath().path].map { $0.lowercased() }
            guard paths.contains(where: { path in parents.contains { path.hasPrefix($0) } }),
                  FileManager.default.fileExists(atPath: rule.path) else { continue }
            return rule.lastPathComponent
        }
        return nil
    }

    /// Se la cartella contiene un repository, una chiave di firma o un file di segreti, restituisce
    /// il primo trovato: in quel caso la cartella non si cestina intera. Non scende dentro i pacchetti
    /// (.app…) e si ferma dopo `limit` elementi (oltre, per prudenza, la considera protetta).
    public func protectedContent(in url: URL, limit: Int = 300_000, home: String = NSHomeDirectory()) -> String? {
        // Le app (.app) e le cartelle di cache e strumenti, che si rigenerano, non contengono progetti
        // né chiavi dell'utente: non serve esplorarle (e sono enormi).
        if url.pathExtension.lowercased() == "app" { return nil }
        let regenerable = ["Library/Caches", "Library/Developer", "Library/Logs", ".gradle", ".npm", ".cache",
                           ".android/avd", "Library/Android/sdk"].map { home + "/" + $0 + "/" }
        if regenerable.contains(where: { url.standardizedFileURL.path.hasPrefix($0) }) { return nil }
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
              let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil,
                                                     options: [.skipsPackageDescendants, .producesRelativePathURLs],
                                                     errorHandler: { _, _ in true }) else { return nil }
        let names = Self.containmentNames + neverTouchNames
        var count = 0
        while let item = e.nextObject() as? URL {
            count += 1
            if count > limit { return L("troppi file per verificarla") }
            if names.contains(where: { Self.nameMatches(item.lastPathComponent, $0) }) {
                return item.relativePath
            }
        }
        return nil
    }

    // MARK: - Salvataggio

    public static var defaultFileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OmniTools", isDirectory: true)
            .appendingPathComponent("regole.json")
    }

    /// Carica le regole; se il file non c'è lo crea con quelle predefinite. Se c'è ma non si legge
    /// (es. un errore scrivendolo a mano) NON lo sovrascrive: usa le predefinite e segnala il problema.
    public static func load(from url: URL = defaultFileURL) -> SafetyPolicy {
        if let data = try? Data(contentsOf: url) {
            if let policy = try? JSONDecoder().decode(SafetyPolicy.self, from: data) { return policy }
            loadProblem = L("Il file delle regole non si legge: uso le regole predefinite e non lo modifico. Correggilo o cancellalo.")
            return .default
        }
        try? SafetyPolicy.default.save(to: url)
        return .default
    }

    /// Messaggio per l'utente se il file delle regole esiste ma non è valido.
    public static var loadProblem: String?

    public func save(to url: URL = defaultFileURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(self).write(to: url, options: .atomic)
    }
}
