#if os(macOS)
import Foundation
import Security
import CryptoKit
import CoreGraphics
import SystemConfiguration
import Darwin

/// Il giudizio della Sorveglianza usa gli stessi quattro livelli del Controllo sicurezza:
/// a posto / da sapere / attenzione / sospetto.
public typealias GuardianLevel = SecurityFinding.Level

// MARK: - Tipi

/// Una riga generica da mostrare (e da spiegare con l'AI): tastiera, certificati, rete, processi.
public struct GuardianNote: Identifiable, Hashable, Sendable {
    public let id: String
    public let level: GuardianLevel
    public let title: String
    public let detail: String
    public let path: String?
    /// Fatti calcolati in locale da OmniTools: di questi ci si può fidare.
    public let facts: [String]
    /// Dati scelti da chi ha creato l'elemento (nomi, percorsi, comandi): possono essere ingannevoli.
    public let raw: [String]

    public init(id: String, level: GuardianLevel, title: String, detail: String, path: String? = nil,
                facts: [String] = [], raw: [String] = []) {
        self.id = id
        self.level = level
        self.title = title
        self.detail = detail
        self.path = path
        self.facts = facts
        self.raw = raw
    }

    /// Titolo ripulito, da usare come oggetto della domanda all'AI.
    public var aiSubject: String { SecurityAudit.sanitizeForAI(title, limit: 120) }

    /// Contesto per «Chiedi all'AI cos'è»: prima i fatti calcolati qui, poi i dati grezzi tra delimitatori.
    public var aiContext: String {
        let own = ["Sorveglianza di un Mac (programmi che partono da soli, tastiera, certificati, rete, processi).",
                   "Livello assegnato da OmniTools: \(level.label).",
                   "Giudizio di OmniTools: \(detail)"]
        return SecurityAudit.aiContext(facts: own + facts, raw: raw.isEmpty ? ["Titolo: \(title)"] : raw)
    }
}

/// Un elemento «persistente»: qualcosa che fa partire un programma da solo, senza che tu lo apra.
public struct GuardianItem: Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case launchAgentUser, launchAgentAll, launchDaemon, privilegedHelper, authPlugin, startupItem
        case kernelExtension, systemExtension, quickLook, spotlight, cron, loginHook, shellFile, dyldInsert
        case appLoginItem

        /// Nome in italiano semplice.
        public var title: String {
            switch self {
            case .launchAgentUser: L("Avvio automatico (solo tu)")
            case .launchAgentAll: L("Avvio automatico (tutti gli utenti)")
            case .launchDaemon: L("Servizio di sistema")
            case .privilegedHelper: L("Programma di aiuto con privilegi")
            case .authPlugin: L("Plugin della finestra di accesso")
            case .startupItem: L("Vecchio elemento di avvio")
            case .kernelExtension: L("Estensione del kernel")
            case .systemExtension: L("Estensione di sistema")
            case .quickLook: L("Plugin di anteprima (QuickLook)")
            case .spotlight: L("Plugin di ricerca (Spotlight)")
            case .cron: L("Attività pianificata (crontab)")
            case .loginHook: L("Gancio di login")
            case .shellFile: L("Riga nei file del Terminale")
            case .dyldInsert: L("Libreria iniettata (DYLD)")
            case .appLoginItem: L("Elemento di login di un'app")
            }
        }

        /// Vero per gli elementi gestiti da launchd, gli unici che si possono disattivare da qui.
        public var isLaunchd: Bool {
            self == .launchAgentUser || self == .launchAgentAll || self == .launchDaemon
        }
    }

    public let kind: Kind
    /// Identificativo stabile, usato per il confronto con la linea di base (di solito il percorso).
    public let key: String
    /// Dove si trova (un percorso, oppure una descrizione quando non c'è un file da mostrare).
    public let path: String
    /// Il file da mostrare nel Finder, se c'è.
    public let finderPath: String?
    public let name: String
    /// Il programma (o il comando) che viene eseguito.
    public let program: String?
    public let signature: CodeSignature?
    public let level: GuardianLevel
    /// Il motivo del giudizio, in italiano.
    public let reason: String
    /// Etichetta launchd (solo per avvio automatico e servizi di sistema).
    public let label: String?
    /// Impronta SHA-256 di ciò che conta (file dell'elemento + programma): se cambia, l'elemento è cambiato.
    public let fingerprint: String
    public let facts: [String]
    public let raw: [String]

    public var id: String { key }

    public init(kind: Kind, key: String? = nil, path: String, reveal: String? = nil, name: String,
                program: String? = nil, signature: CodeSignature? = nil, level: GuardianLevel, reason: String,
                label: String? = nil, fingerprint: String, facts: [String] = [], raw: [String] = []) {
        self.kind = kind
        self.key = key ?? path
        self.path = path
        self.finderPath = reveal ?? (path.hasPrefix("/") ? path : nil)
        self.name = name
        self.program = program
        self.signature = signature
        self.level = level
        self.reason = reason
        self.label = label
        self.fingerprint = fingerprint
        self.facts = facts
        self.raw = raw
    }

    /// Testo breve della firma, per le tabelle e le notifiche.
    public var signatureLabel: String { signature?.shortLabel ?? L("firma non applicabile") }

    /// Si può disattivare da OmniTools: solo launchd, e solo con un'etichetta fatta di caratteri sicuri.
    public var canDisable: Bool {
        guard kind.isLaunchd, let label else { return false }
        return Guardian.isValidLabel(label)
    }

    public var note: GuardianNote {
        var own = ["Tipo: \(kind.title)."]
        if let signature, facts.isEmpty { own += signature.facts(of: "programma") }
        var data = raw
        if data.isEmpty {
            data = ["Nome: \(name)", "Percorso: \(path)"]
            if let program { data.append("Programma o comando: \(program)") }
        }
        return GuardianNote(id: key, level: level, title: name, detail: reason, path: finderPath,
                            facts: own + facts, raw: data)
    }
}

/// La «linea di base»: la fotografia di ciò che l'utente considera normale sul suo Mac.
public struct GuardianBaseline: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Hashable, Identifiable {
        public var key: String
        public var path: String
        public var kind: String
        public var name: String
        /// Impronta SHA-256 al momento del salvataggio.
        public var fingerprint: String
        public var date: Date
        public var id: String { key }

        public init(key: String, path: String, kind: String, name: String, fingerprint: String, date: Date = Date()) {
            self.key = key
            self.path = path
            self.kind = kind
            self.name = name
            self.fingerprint = fingerprint
            self.date = date
        }

        public init(_ item: GuardianItem, date: Date = Date()) {
            self.init(key: item.key, path: item.path, kind: item.kind.rawValue, name: item.name,
                      fingerprint: item.fingerprint, date: date)
        }
    }

    public var saved: Date
    public var entries: [String: Entry]

    public init(saved: Date = Date(), entries: [String: Entry] = [:]) {
        self.saved = saved
        self.entries = entries
    }

    /// Linea di base da un inventario intero («Salva come normale»).
    public init(items: [GuardianItem], date: Date = Date()) {
        var map: [String: Entry] = [:]
        for item in items { map[item.key] = Entry(item, date: date) }
        self.init(saved: date, entries: map)
    }

    /// «Accetta come normale» per una singola voce (nuova o cambiata).
    public mutating func accept(_ item: GuardianItem, date: Date = Date()) {
        entries[item.key] = Entry(item, date: date)
    }

    /// Toglie una voce che non c'è più sul Mac.
    public mutating func forget(_ key: String) {
        entries[key] = nil
    }

    /// ~/Library/Application Support/OmniTools/sorveglianza.json
    public static var defaultURL: URL {
        SafetyPolicy.defaultFileURL.deletingLastPathComponent().appendingPathComponent("sorveglianza.json")
    }

    /// nil se la linea di base non è mai stata salvata (o il file non si legge).
    public static func load(from url: URL = defaultURL) -> GuardianBaseline? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(GuardianBaseline.self, from: data)
    }

    /// Salva il file leggibile solo dall'utente (0600): contiene i percorsi dei programmi del Mac.
    public func save(to url: URL = defaultURL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        if !fm.fileExists(atPath: url.path) {
            // Il file nasce già chiuso agli altri utenti, poi si riempie.
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        try data.write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// Differenze tra l'inventario di adesso e la linea di base.
public struct GuardianDiff: Sendable {
    /// Elementi che nella linea di base non c'erano.
    public var added: [GuardianItem] = []
    /// Elementi che c'erano, ma con un contenuto diverso (file o programma modificati).
    public var changed: [GuardianItem] = []
    /// Elementi della linea di base che non ci sono più.
    public var removed: [GuardianBaseline.Entry] = []

    public init(added: [GuardianItem] = [], changed: [GuardianItem] = [], removed: [GuardianBaseline.Entry] = []) {
        self.added = added
        self.changed = changed
        self.removed = removed
    }

    public var isEmpty: Bool { added.isEmpty && changed.isEmpty && removed.isEmpty }
}

/// Un programma che riceve gli eventi di tastiera o mouse prima delle app («event tap»).
public struct GuardianTap: Identifiable, Hashable, Sendable {
    public let pid: Int32
    public let name: String
    public let path: String?
    public let signature: CodeSignature?
    /// Riceve i tasti premuti.
    public let keyboard: Bool
    /// Può anche modificare o bloccare gli eventi (non solo ascoltarli).
    public let active: Bool
    /// Il tap è acceso in questo momento.
    public let enabled: Bool
    /// Quanti tap ha aperto questo processo.
    public let count: Int
    /// Permessi di Privacy collegati (Monitoraggio dell'input, Accessibilità…).
    public let permissions: [String]
    public let level: GuardianLevel
    public let reason: String
    public var id: Int32 { pid }

    public var note: GuardianNote {
        let what: String = keyboard ? "tastiera" : "mouse o sistema"
        let mode: String = active ? "può anche modificare o bloccare gli eventi." : "solo ascolto."
        let state: String = enabled ? "acceso." : "spento in questo momento."
        var facts: [String] = ["Tipo: programma che intercetta gli eventi di \(what) (event tap).",
                               "Modalità: \(mode)",
                               "Stato: \(state)",
                               "Numero di tap aperti dal processo: \(count)."]
        if let signature { facts += signature.facts(of: "programma") }
        let granted: String = permissions.isEmpty ? "nessuno (o registro non leggibile)." : permissions.joined(separator: ", ") + "."
        facts.append("Permessi di Privacy trovati: \(granted)")
        return GuardianNote(id: "tap-\(pid)", level: level, title: name, detail: reason, path: path, facts: facts,
                            raw: ["Nome del processo: \(name)", "Percorso: \(path ?? "non leggibile")"])
    }
}

/// Un certificato aggiunto a mano (o da un programma) tra quelli di cui il Mac si fida.
public struct GuardianCertificate: Identifiable, Hashable, Sendable {
    public enum Trust: String, Sendable {
        /// Considerato affidabile per tutto.
        case always
        /// Affidabile solo per alcuni usi.
        case custom
        /// Segnato come «non fidarti mai».
        case denied
        /// Nessuna scelta particolare.
        case unspecified
    }

    public let id: String
    public let name: String
    /// «Solo il tuo utente» oppure «Tutti gli utenti».
    public let domain: String
    public let expires: Date?
    /// Vero per i certificati radice (emessi da sé stessi).
    public let selfSigned: Bool
    public let trust: Trust
    public let level: GuardianLevel
    public let reason: String

    public var note: GuardianNote {
        let root: String = selfSigned ? "sì." : "no."
        var facts: [String] = ["Tipo: certificato con impostazioni di fiducia aggiunte (\(domain)).",
                               "Certificato radice (emesso da sé stesso): \(root)"]
        switch trust {
        case .always: facts.append("Fiducia: considerato affidabile per tutti gli usi.")
        case .custom: facts.append("Fiducia: affidabile solo per alcuni usi (impostazioni personalizzate).")
        case .denied: facts.append("Fiducia: segnato come non affidabile.")
        case .unspecified: facts.append("Fiducia: nessuna scelta particolare.")
        }
        if let expires {
            let expired: String = expires < Date() ? " (scaduto)." : "."
            facts.append("Scadenza: " + ISO8601DateFormatter().string(from: expires) + expired)
        }
        return GuardianNote(id: id, level: level, title: name, detail: reason, path: nil, facts: facts,
                            raw: ["Nome del certificato: \(name)"])
    }
}

/// Impostazioni dei proxy di sistema.
public struct ProxySettings: Hashable, Sendable {
    public var http: String?
    public var https: String?
    public var socks: String?
    /// Indirizzo del file di configurazione automatica (PAC).
    public var pacURL: String?
    /// Ricerca automatica del proxy sulla rete (WPAD).
    public var autoDiscovery = false
    public var exceptions: [String] = []

    public init() {}

    /// Vero se nessun proxy fisso o file PAC è impostato.
    public var isClean: Bool { http == nil && https == nil && socks == nil && pacURL == nil }
}

/// Un blocco «resolver» di `scutil --dns`.
public struct DNSResolver: Hashable, Sendable {
    public var number: Int
    /// Vale solo per una certa interfaccia di rete («scoped queries»).
    public var scoped: Bool
    /// Dominio per cui vale questo resolver (nil = tutti).
    public var domain: String?
    public var searchDomains: [String] = []
    public var nameservers: [String] = []
    public var options: String?
    public var interface: String?

    public init(number: Int, scoped: Bool) {
        self.number = number
        self.scoped = scoped
    }
}

/// Una riga non standard di /etc/hosts.
public struct HostsEntry: Hashable, Sendable {
    public let line: Int
    public let address: String
    public let names: [String]

    public init(line: Int, address: String, names: [String]) {
        self.line = line
        self.address = address
        self.names = names
    }
}

public struct GuardianNetworkReport: Sendable {
    public var proxy = ProxySettings()
    public var resolvers: [DNSResolver] = []
    public var hosts: [HostsEntry] = []
    public var notes: [GuardianNote] = []

    public init() {}
}

/// Un programma in esecuzione (i processi con lo stesso file sono raggruppati).
public struct GuardianProcess: Identifiable, Hashable, Sendable {
    public let path: String
    public let name: String
    public let pids: [Int32]
    public let signature: CodeSignature?
    /// Il file del programma non c'è più sul disco.
    public let deleted: Bool
    public let level: GuardianLevel
    public let reason: String
    public var id: String { path }

    public var note: GuardianNote {
        let word: String = pids.count == 1 ? "processo" : "processi"
        let present: String = deleted ? "no." : "sì."
        var facts: [String] = ["Tipo: programma in esecuzione in questo momento (\(pids.count) \(word)).",
                               "File del programma presente sul disco: \(present)"]
        if let signature { facts += signature.facts(of: "programma") }
        return GuardianNote(id: "proc-" + path, level: level, title: name, detail: reason, path: deleted ? nil : path,
                            facts: facts, raw: ["Nome: \(name)", "Percorso: \(path)"])
    }
}

/// Un'app senza il contrassegno di quarantena e non autenticata da Apple.
public struct GuardianApp: Identifiable, Hashable, Sendable {
    public let path: String
    public let name: String
    public let signature: CodeSignature
    /// Sito da cui risulta scaricata (solo il nome del sito), se macOS lo ha annotato.
    public let origin: String?
    public let level: GuardianLevel
    public let reason: String
    public var id: String { path }

    public var note: GuardianNote {
        var facts: [String] = ["Tipo: app senza il contrassegno di quarantena e non autenticata (notarizzata) da Apple."]
        facts += signature.facts(of: "app")
        let from: String = origin.map { "scaricata da \($0)." } ?? "nessuna."
        facts.append("Provenienza annotata da macOS: \(from)")
        return GuardianNote(id: "app-" + path, level: level, title: name, detail: reason, path: path, facts: facts,
                            raw: ["Nome: \(name)", "Percorso: \(path)"])
    }
}

/// Sorveglianza: inventario di tutto ciò che può far partire un programma da solo, più tastiera,
/// certificati, rete e processi. Non usa Endpoint Security: guarda e avvisa, non blocca.
public enum Guardian {
    /// I limiti, detti chiaramente all'utente.
    public static let limitsText = L("La Sorveglianza avvisa subito dopo che un programma si è aggiunto all'avvio: non può bloccarlo prima, perché per farlo serve un permesso speciale che Apple concede solo ai produttori di antivirus. Non è un antivirus e non analizza il contenuto dei file.")

    // MARK: - Impronte

    static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    static func sha256(_ text: String) -> String {
        hex(SHA256.hash(data: Data(text.utf8)))
    }

    /// SHA-256 di un file. Oltre `maxBytes` si ferma e aggiunge la dimensione (i file enormi non servono interi).
    /// nil se non è un file leggibile.
    static func sha256(ofFile path: String, maxBytes: Int = 256 * 1024 * 1024) -> String? {
        guard StartupItems.isRegularFile(path), let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        var remaining = maxBytes
        while remaining > 0 {
            let chunk = try? handle.read(upToCount: min(1 << 20, remaining))
            guard let data = chunk, !data.isEmpty else { break }
            hasher.update(data: data)
            remaining -= data.count
        }
        if remaining <= 0 {
            let size = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0
            hasher.update(data: Data("dimensione:\(size)".utf8))
        }
        return hex(hasher.finalize())
    }

    /// Impronta di un elemento: l'insieme delle impronte dei suoi file (un file che manca conta come «assente»).
    static func fingerprint(files: [String], extra: String = "") -> String {
        var hasher = SHA256()
        for path in files {
            let part = sha256(ofFile: path) ?? "assente"
            hasher.update(data: Data((part + "\n").utf8))
        }
        hasher.update(data: Data(extra.utf8))
        return hex(hasher.finalize())
    }

    static func isDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    /// Il programma principale di un pacchetto (.app, .kext, .bundle…), se c'è.
    static func bundleExecutable(_ path: String) -> String? {
        guard isDirectory(path) else { return nil }
        return Bundle(path: path)?.executablePath
    }

    /// I file che contano per l'impronta di un file o di un pacchetto.
    static func fingerprintFiles(for path: String) -> [String] {
        guard isDirectory(path) else { return [path] }
        if let executable = bundleExecutable(path) {
            return [path + "/Contents/Info.plist", executable]
        }
        // Cartella semplice (es. un vecchio StartupItem): i file che contiene direttamente.
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted().prefix(50)
        return names.map { path + "/" + $0 }
    }

    static func entries(of dir: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
            .filter { !$0.hasPrefix(".") }
            .sorted()
            .map { dir + "/" + $0 }
    }

    // MARK: - Giudizio dalla firma

    /// Giudizio di base dalla firma di un programma.
    /// - Parameters:
    ///   - developerLevel: livello per un programma firmato da uno sviluppatore riconosciuto, con firma integra.
    ///   - unsignedLevel: livello per un programma non firmato o senza sviluppatore riconosciuto.
    static func signatureVerdict(_ signature: CodeSignature, developerLevel: GuardianLevel = .ok,
                                 unsignedLevel: GuardianLevel = .suspicious) -> (level: GuardianLevel, text: String) {
        switch signature.kind {
        case .apple:
            return (.ok, L("Firmato da Apple."))
        case .developer:
            if signature.valid {
                return (developerLevel, L("Firmato dallo sviluppatore \(signature.teamID ?? "—" as String)")
                    + (signature.notarized ? L(" e autenticato da Apple.") : "."))
            }
            return (max(developerLevel, .warning),
                    L("La firma non è valida: il programma potrebbe essere stato modificato dopo l'installazione."))
        case .noDeveloper:
            return (unsignedLevel, L("Firmato senza uno sviluppatore riconosciuto")
                + (signature.adhoc ? L(" (firma «ad-hoc», che chiunque può creare).") : "."))
        case .unsigned:
            return (unsignedLevel, L("Non è firmato: non si sa chi l'ha creato."))
        }
    }

    // MARK: - Inventario della persistenza

    /// Tutto ciò che può far partire un programma da solo.
    /// - Parameter kinds: se indicato, solo questi tipi (serve al monitor in tempo reale per rifare solo una parte).
    public static func inventory(home: String = NSHomeDirectory(), only kinds: Set<GuardianItem.Kind>? = nil,
                                 progress: (String) -> Void = { _ in },
                                 isCancelled: () -> Bool = { false }) -> [GuardianItem] {
        func wants(_ group: [GuardianItem.Kind]) -> Bool {
            guard let kinds else { return true }
            return group.contains { kinds.contains($0) }
        }
        var out: [GuardianItem] = []

        if wants([.launchAgentUser, .launchAgentAll, .launchDaemon]) {
            progress(L("Programmi che partono da soli…"))
            out += launchItems(home: home)
        }
        if isCancelled() { return finish(out, kinds) }
        if wants([.privilegedHelper]) {
            progress(L("Programmi di aiuto con privilegi…"))
            for path in entries(of: "/Library/PrivilegedHelperTools") {
                out.append(fileItem(kind: .privilegedHelper, path: path,
                                    explain: L("Programma di aiuto che gira con i massimi privilegi: lo installa un'app, dopo aver chiesto la password di amministratore."),
                                    developerLevel: .ok, unsignedLevel: .suspicious, systemOwned: true))
            }
        }
        if wants([.authPlugin]) {
            for path in entries(of: "/Library/Security/SecurityAgentPlugins") {
                out.append(fileItem(kind: .authPlugin, path: path,
                                    explain: L("Si inserisce nella finestra di accesso del Mac, dove scrivi la password. Lo usano pochi programmi (di solito aziendali)."),
                                    developerLevel: .info, unsignedLevel: .suspicious, systemOwned: true))
            }
        }
        if wants([.startupItem]) {
            for path in entries(of: "/Library/StartupItems") {
                out.append(fileItem(kind: .startupItem, path: path,
                                    explain: L("Vecchio sistema di avvio che macOS non usa più da anni: nessun programma recente dovrebbe metterci qualcosa. Di solito è un residuo e si può togliere."),
                                    developerLevel: .warning, unsignedLevel: .warning, minimum: .warning,
                                    judgeSignature: false))
            }
        }
        if wants([.kernelExtension]) {
            progress(L("Estensioni del kernel…"))
            for path in entries(of: "/Library/Extensions") where path.hasSuffix(".kext") {
                out.append(fileItem(kind: .kernelExtension, path: path,
                                    explain: L("Estensione del kernel: lavora nel cuore di macOS con i massimi privilegi. La installano driver, antivirus e programmi di virtualizzazione."),
                                    developerLevel: .info, unsignedLevel: .suspicious, systemOwned: true))
            }
        }
        if isCancelled() { return finish(out, kinds) }
        if wants([.systemExtension]) {
            progress(L("Estensioni di sistema…"))
            out += systemExtensionItems()
        }
        if wants([.quickLook]) {
            progress(L("Plugin di anteprima e di ricerca…"))
            for dir in [home + "/Library/QuickLook", "/Library/QuickLook"] {
                for path in entries(of: dir) {
                    out.append(fileItem(kind: .quickLook, path: path,
                                        explain: L("Plugin per l'anteprima dei file (quella della barra spaziatrice): macOS lo carica quando guardi un file di quel tipo."),
                                        developerLevel: .ok, unsignedLevel: .warning))
                }
            }
        }
        if wants([.spotlight]) {
            for dir in [home + "/Library/Spotlight", "/Library/Spotlight"] {
                for path in entries(of: dir) {
                    out.append(fileItem(kind: .spotlight, path: path,
                                        explain: L("Plugin che legge il contenuto dei file per la ricerca Spotlight: macOS lo carica da solo."),
                                        developerLevel: .ok, unsignedLevel: .warning))
                }
            }
        }
        if isCancelled() { return finish(out, kinds) }
        if wants([.cron]) {
            progress(L("Attività pianificate…"))
            out += cronItems()
        }
        if wants([.loginHook]) {
            out += loginHookItems()
        }
        if wants([.shellFile]) {
            progress(L("File del Terminale…"))
            out += shellItems(home: home)
        }
        if wants([.dyldInsert]) {
            progress(L("Librerie iniettate…"))
            out += dyldItems(home: home)
        }
        if isCancelled() { return finish(out, kinds) }
        if wants([.appLoginItem]) {
            progress(L("Elementi di login delle app…"))
            out += appLoginItems(home: home, isCancelled: isCancelled)
        }
        return finish(out, kinds)
    }

    /// Filtra per tipo, toglie i doppioni e mette in ordine: prima ciò che preoccupa di più.
    private static func finish(_ items: [GuardianItem], _ kinds: Set<GuardianItem.Kind>?) -> [GuardianItem] {
        var seen = Set<String>()
        var out: [GuardianItem] = []
        for item in items {
            if let kinds, !kinds.contains(item.kind) { continue }
            if seen.insert(item.key).inserted { out.append(item) }
        }
        return out.sorted {
            $0.level != $1.level ? $0.level > $1.level
                : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    static let launchFolders = ["/Library/LaunchAgents", "/Library/LaunchDaemons"]

    static func launchItems(home: String) -> [GuardianItem] {
        StartupItems.list(home: home).map { item -> GuardianItem in
            let signature = SecurityAudit.startupSignature(of: item)
            let finding = SecurityAudit.startupFinding(for: item, signature: signature)
            let kind: GuardianItem.Kind
            switch item.scope {
            case .user: kind = .launchAgentUser
            case .allUsersAgent: kind = .launchAgentAll
            case .systemDaemon: kind = .launchDaemon
            }
            var files = [item.plist.path]
            if let subject = item.target ?? item.program, subject.hasPrefix("/") { files.append(subject) }
            return GuardianItem(kind: kind, path: item.plist.path, name: item.label,
                                program: item.target ?? item.program, signature: signature,
                                level: finding.level, reason: finding.detail, label: item.label,
                                fingerprint: fingerprint(files: files), facts: finding.facts, raw: finding.raw)
        }
    }

    /// Un elemento fatto di un file o di un pacchetto (programma di aiuto, kext, plugin…).
    static func fileItem(kind: GuardianItem.Kind, path: String, explain: String,
                         developerLevel: GuardianLevel, unsignedLevel: GuardianLevel,
                         minimum: GuardianLevel = .ok, systemOwned: Bool = false,
                         judgeSignature: Bool = true, key: String? = nil, name: String? = nil) -> GuardianItem {
        let signature = SecurityAudit.signature(of: path)
        var level = GuardianLevel.ok
        var notes = [explain]
        if judgeSignature {
            let verdict = signatureVerdict(signature, developerLevel: developerLevel, unsignedLevel: unsignedLevel)
            level = verdict.level
            notes.append(verdict.text)
        }
        var facts = signature.facts(of: "programma") + SecurityAudit.fileFacts(path, what: "elemento")
        // Ciò che sta in una cartella di sistema e gira con privilegi deve essere di root e non modificabile da altri.
        if systemOwned, let owner = SecurityAudit.ownership(of: path),
           SecurityAudit.weakOwnership(owner: owner.owner, permissions: owner.permissions) {
            level = .suspicious
            notes.append(L("Sta in una cartella di sistema ma ")
                + (owner.owner != 0 ? L("non appartiene a root") : L("può essere modificato da altri utenti"))
                + L(": un programma qualsiasi potrebbe sostituirlo senza chiedere la password."))
        }
        if level < minimum { level = minimum }
        if level == .suspicious { notes.append(L("Se non lo riconosci, chiedi all'AI cos'è prima di toccarlo.")) }
        let reason = notes.joined(separator: " ")
        facts.append("Giudizio di OmniTools (\(level.label)): \(reason)")
        let shown = name ?? (path as NSString).lastPathComponent
        return GuardianItem(kind: kind, key: key, path: path, name: shown,
                            program: bundleExecutable(path) ?? path, signature: signature, level: level,
                            reason: reason, fingerprint: fingerprint(files: fingerprintFiles(for: path)),
                            facts: facts, raw: ["Nome: \(shown)", "Percorso: \(path)"])
    }

    // MARK: Estensioni di sistema

    /// Una riga dell'elenco di `systemextensionsctl list`.
    public struct SystemExtensionInfo: Hashable, Sendable {
        public let category: String
        public let enabled: Bool
        public let active: Bool
        public let teamID: String
        public let bundleID: String
        public let version: String
        public let name: String
        public let state: String
    }

    /// Legge l'output di `systemextensionsctl list` (colonne separate da tabulazioni).
    public static func parseSystemExtensions(_ output: String) -> [SystemExtensionInfo] {
        var out: [SystemExtensionInfo] = []
        var category = ""
        for line in output.split(whereSeparator: { $0.isNewline }).map(String.init) {
            if line.hasPrefix("--- ") {
                category = String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces)
                continue
            }
            let cols = line.components(separatedBy: "\t").map { $0.trimmingCharacters(in: .whitespaces) }
            guard cols.count >= 6, cols[2] != "teamID", !cols[2].isEmpty, !cols[3].isEmpty else { continue }
            var bundleID = cols[3]
            var version = ""
            if let opening = cols[3].range(of: " (") {
                bundleID = String(cols[3][..<opening.lowerBound])
                version = String(cols[3][opening.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: ")"))
            }
            out.append(SystemExtensionInfo(category: category, enabled: cols[0] == "*", active: cols[1] == "*",
                                           teamID: cols[2], bundleID: bundleID, version: version, name: cols[4],
                                           state: cols[5].trimmingCharacters(in: CharacterSet(charactersIn: "[]"))))
        }
        return out
    }

    static func systemExtensionCategory(_ raw: String) -> String {
        if raw.contains("network_extension") { return L("estensione di rete (può vedere o filtrare il traffico)") }
        if raw.contains("endpoint_security") { return L("estensione di sicurezza (vede cosa fanno i programmi)") }
        if raw.contains("driver_extension") { return L("driver di una periferica") }
        return L("estensione di sistema")
    }

    static func systemExtensionItems() -> [GuardianItem] {
        let result = Shell.run("/usr/bin/systemextensionsctl", ["list"], timeout: 20)
        return parseSystemExtensions(result.output).map { ext -> GuardianItem in
            let leaving = ext.state.contains("uninstall") || ext.state.contains("terminated")
            let level: GuardianLevel = leaving ? .ok : .info
            let what = systemExtensionCategory(ext.category)
            let reason: String = L("È una \(what), dello sviluppatore \(ext.teamID) (identificativo dato da macOS). ")
                + (leaving ? L("Risulta in fase di rimozione.")
                           : L("Le installano antivirus, VPN, filtri di rete e driver. Si gestisce da Impostazioni di Sistema › Generali › Elementi login ed estensioni."))
            return GuardianItem(kind: .systemExtension, key: "sysext:\(ext.teamID):\(ext.bundleID)",
                                path: L("Estensioni di sistema (gestite da macOS)"), name: ext.name.isEmpty ? ext.bundleID : ext.name,
                                program: ext.bundleID, signature: nil, level: level, reason: reason,
                                fingerprint: sha256(ext.bundleID + "|" + ext.version + "|" + ext.state),
                                facts: ["Categoria: \(what).", "Team ID dello sviluppatore (dato da macOS): \(ext.teamID).",
                                        "Stato: \(ext.state).", "Giudizio di OmniTools (\(level.label)): \(reason)"],
                                raw: ["Nome: \(ext.name)", "Identificativo: \(ext.bundleID)", "Versione: \(ext.version)"])
        }
    }

    // MARK: Crontab

    /// I comandi di un crontab: salta righe vuote, commenti e variabili (NOME=valore).
    /// Restituisce il comando senza i campi dell'orario.
    public static func cronCommands(_ text: String) -> [String] {
        var out: [String] = []
        for raw in text.split(whereSeparator: { $0.isNewline }) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.range(of: #"^[A-Za-z_][A-Za-z0-9_]*\s*="#, options: .regularExpression) != nil { continue }
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            // «@reboot comando» ha un solo campo di orario, le righe normali ne hanno cinque.
            let skip = line.hasPrefix("@") ? 1 : 5
            guard fields.count > skip else { continue }
            out.append(fields.dropFirst(skip).joined(separator: " "))
        }
        return out
    }

    static func cronItems() -> [GuardianItem] {
        let result = Shell.run("/usr/bin/crontab", ["-l"], timeout: 15)
        guard result.ok else { return [] }
        return cronCommands(result.output).map { command -> GuardianItem in
            let hits = SecurityAudit.suspiciousCode(in: command)
            var level = GuardianLevel.info
            var reason = L("Comando che il Mac esegue da solo a orari fissi (crontab). Lo usano soprattutto sviluppatori e amministratori: se non l'hai messo tu, controlla.")
            if !hits.isEmpty {
                level = .suspicious
                reason = L("Comando eseguito da solo a orari fissi che usa \(hits.joined(separator: ", ")): è il modo tipico con cui un malware scarica ed esegue altro codice.")
            } else if SecurityAudit.isUnusualPlace(command) {
                level = .suspicious
                reason = L("Comando eseguito da solo a orari fissi che avvia qualcosa da una cartella insolita (temporanea, nascosta o condivisa).")
            }
            let short = command.count > 80 ? String(command.prefix(80)) + "…" : command
            return GuardianItem(kind: .cron, key: "cron:" + String(sha256(command).prefix(16)), path: L("crontab dell'utente"),
                                name: short, program: command, signature: nil, level: level, reason: reason,
                                fingerprint: sha256(command),
                                facts: ["Giudizio di OmniTools (\(level.label)): \(reason)"],
                                raw: ["Comando: \(command)"])
        }
    }

    // MARK: Ganci di login

    static func loginHookItems() -> [GuardianItem] {
        var out: [GuardianItem] = []
        for domain in ["com.apple.loginwindow", "/Library/Preferences/com.apple.loginwindow"] {
            for hook in ["LoginHook", "LogoutHook"] {
                guard let value = SecurityAudit.defaultsValue(domain, hook), !value.isEmpty else { continue }
                let unusual = SecurityAudit.isUnusualPlace(value)
                let level: GuardianLevel = unusual ? .suspicious : .warning
                let reason: String = L("Script che macOS esegue come amministratore a ogni ")
                    + (hook == "LoginHook" ? L("accesso") : L("uscita"))
                    + L(". È un meccanismo vecchio che i programmi normali non usano più")
                    + (unusual ? L(", e lo script sta in una cartella insolita.") : L(": se non l'hai messo tu (o la tua azienda), fallo controllare."))
                let exists = FileManager.default.fileExists(atPath: value)
                out.append(GuardianItem(kind: .loginHook, key: "loginhook:\(domain):\(hook)", path: value,
                                        reveal: exists && value.hasPrefix("/") ? value : nil,
                                        name: hook, program: value, signature: nil, level: level, reason: reason,
                                        fingerprint: fingerprint(files: [value], extra: value),
                                        facts: ["Lo script esiste sul disco: " + (exists ? "sì." : "no."),
                                                "Giudizio di OmniTools (\(level.label)): \(reason)"],
                                        raw: ["Script: \(value)"]))
            }
        }
        return out
    }

    // MARK: File del Terminale

    /// Una riga di un file della shell che scarica o esegue codice.
    public struct ShellFinding: Hashable, Sendable {
        /// Numero della riga nel file (la prima è 1).
        public let line: Int
        public let text: String
        /// Cosa è stato trovato (curl, eval, base64…).
        public let hits: [String]
        public let level: GuardianLevel
        public let reason: String
    }

    static let shellPatterns: [(name: String, regex: String)] = [
        ("curl", #"\bcurl\b"#),
        ("wget", #"\bwget\b"#),
        ("base64", #"\bbase64\b"#),
        ("eval", #"\beval\b"#),
        ("osascript", #"\bosascript\b"#),
        ("python -c", #"\bpython[0-9.]*\s+-c\b"#),
        ("| sh", #"\|\s*(sudo\s+)?(/bin/|/usr/bin/|/usr/local/bin/|/opt/homebrew/bin/)?(sh|bash|zsh|dash)\b"#),
        ("/dev/tcp", #"/dev/tcp/"#),
    ]

    /// La riga tipica con cui Homebrew, pyenv, rbenv, direnv, starship… si attivano nel Terminale.
    static let benignEval = #"^\s*eval\s+"?\$\(\s*[^\s|;&]+\s+(shellenv|init|hook|completion|completions|env)\b[^|;&]*\)"?\s*$"#

    /// Una semplice assegnazione (PATH=…, export NOME=…) senza comandi dentro: non esegue nulla.
    static let plainAssignment = #"^\s*(export\s+)?[A-Za-z_][A-Za-z0-9_]*=[^;|&`]*$"#

    /// Le righe di un file della shell (.zshrc, .bash_profile…) che scaricano o eseguono codice.
    /// I commenti e le semplici assegnazioni di variabili non contano.
    public static func suspiciousShellLines(_ text: String) -> [ShellFinding] {
        var out: [ShellFinding] = []
        let lines = text.components(separatedBy: .newlines)
        for (index, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.range(of: plainAssignment, options: .regularExpression) != nil, !line.contains("$(") { continue }
            let hits = shellPatterns
                .filter { line.range(of: $0.regex, options: [.regularExpression, .caseInsensitive]) != nil }
                .map { $0.name }
            guard !hits.isEmpty else { continue }
            let has = { (name: String) in hits.contains(name) }
            let downloads = has("curl") || has("wget")
            var level = GuardianLevel.warning
            var reason = L("Riga che usa \(hits.joined(separator: ", ")): viene eseguita ogni volta che apri il Terminale. Controlla di riconoscerla.")
            if has("| sh") || has("/dev/tcp") || (downloads && has("eval")) || (has("base64") && has("eval")) {
                level = .suspicious
                reason = L("Riga che scarica o decodifica del codice e lo esegue subito (\(hits.joined(separator: ", "))), ogni volta che apri il Terminale: è il modo tipico con cui un malware resta sul Mac.")
            } else if hits == ["eval"], line.range(of: benignEval, options: [.regularExpression, .caseInsensitive]) != nil {
                level = .ok
                reason = L("Riga tipica degli strumenti di sviluppo (Homebrew, pyenv, direnv e simili) per attivarsi nel Terminale.")
            }
            out.append(ShellFinding(line: index + 1, text: line, hits: hits, level: level, reason: reason))
        }
        return out
    }

    static func shellFiles(home: String) -> [String] {
        [".zshrc", ".zprofile", ".zshenv", ".zlogin", ".bash_profile", ".bashrc", ".profile"].map { home + "/" + $0 }
    }

    static func shellItems(home: String) -> [GuardianItem] {
        var out: [GuardianItem] = []
        for path in shellFiles(home: home) {
            guard let data = FileManager.default.contents(atPath: path), data.count < 2_000_000 else { continue }
            let file = (path as NSString).lastPathComponent
            for finding in suspiciousShellLines(String(decoding: data, as: UTF8.self)) {
                let short = finding.text.count > 300 ? String(finding.text.prefix(300)) + "…" : finding.text
                out.append(GuardianItem(kind: .shellFile, key: path + "#" + String(sha256(finding.text).prefix(16)), path: path,
                                        name: L("\(file), riga \(finding.line)"), program: short, signature: nil,
                                        level: finding.level, reason: finding.reason,
                                        fingerprint: sha256(finding.text),
                                        facts: ["File del Terminale: \(file), riga \(finding.line).",
                                                "Elementi trovati da OmniTools: \(finding.hits.joined(separator: ", ")).",
                                                "Giudizio di OmniTools (\(finding.level.label)): \(finding.reason)"],
                                        raw: ["Riga: \(short)"]))
            }
        }
        return out
    }

    // MARK: Librerie iniettate

    /// Il valore di DYLD_INSERT_LIBRARIES in un file di avvio (EnvironmentVariables) o di un'app (LSEnvironment).
    public static func dyldInsert(in plist: [String: Any]) -> String? {
        for key in ["EnvironmentVariables", "LSEnvironment"] {
            if let env = plist[key] as? [String: Any],
               let value = env["DYLD_INSERT_LIBRARIES"] as? String, !value.isEmpty {
                return value
            }
        }
        return nil
    }

    static func plist(at path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    static func appBundles(home: String) -> [String] {
        ["/Applications", home + "/Applications"].flatMap { dir in entries(of: dir).filter { $0.hasSuffix(".app") } }
    }

    static func dyldItems(home: String) -> [GuardianItem] {
        var sources: [String] = []
        for dir in [home + "/Library/LaunchAgents"] + launchFolders {
            sources += entries(of: dir).filter { $0.hasSuffix(".plist") }
        }
        sources += appBundles(home: home).map { $0 + "/Contents/Info.plist" }
        var out: [GuardianItem] = []
        for source in sources {
            guard let dict = plist(at: source), let value = dyldInsert(in: dict) else { continue }
            let library = value.split(separator: ":").first.map(String.init) ?? value
            let exists = FileManager.default.fileExists(atPath: library)
            let signature: CodeSignature? = exists ? SecurityAudit.signature(of: library) : nil
            var level = GuardianLevel.suspicious
            var reason = L("Fa caricare una libreria esterna dentro al programma che parte (DYLD_INSERT_LIBRARIES): così del codice estraneo gira «travestito» da un altro programma. È una tecnica usata dai malware; i programmi normali non ne hanno quasi mai bisogno.")
            if let signature, signature.hasKnownDeveloper, signature.valid {
                level = .warning
                reason += L(" La libreria è firmata da \(signature.shortLabel): potrebbe essere uno strumento legittimo, ma controlla di riconoscerlo.")
            } else if !exists {
                level = .warning
                reason += L(" La libreria indicata non esiste più sul disco.")
            }
            let owner = source.hasSuffix("/Contents/Info.plist")
                ? ((source as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
                : source
            out.append(GuardianItem(kind: .dyldInsert, key: source + "#dyld", path: source,
                                    name: (owner as NSString).lastPathComponent, program: library,
                                    signature: signature, level: level, reason: reason,
                                    fingerprint: fingerprint(files: [source, library], extra: value),
                                    facts: (signature?.facts(of: "libreria") ?? ["La libreria esiste sul disco: no."])
                                        + ["Giudizio di OmniTools (\(level.label)): \(reason)"],
                                    raw: ["File: \(source)", "Libreria indicata: \(value)"]))
        }
        return out
    }

    // MARK: Elementi di login delle app

    static func appLoginItems(home: String, isCancelled: () -> Bool) -> [GuardianItem] {
        var out: [GuardianItem] = []
        for app in appBundles(home: home) {
            if isCancelled() { break }
            let appName = ((app as NSString).lastPathComponent as NSString).deletingPathExtension
            for path in entries(of: app + "/Contents/Library/LoginItems") where path.hasSuffix(".app") {
                let helper = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
                out.append(fileItem(kind: .appLoginItem, path: path,
                                    explain: L("Programma di aiuto dentro «\(appName)» che può partire da solo all'accesso, se l'app lo ha attivato (lo vedi in Impostazioni di Sistema › Generali › Elementi login)."),
                                    developerLevel: .ok, unsignedLevel: .suspicious,
                                    name: "\(helper) (in \(appName))"))
            }
        }
        return out
    }

    // MARK: - Linea di base e differenze

    /// Confronta l'inventario con la linea di base.
    /// - Parameter kinds: se indicato, il confronto vale solo per questi tipi (inventario parziale).
    public static func compare(_ items: [GuardianItem], with baseline: GuardianBaseline,
                               kinds: Set<GuardianItem.Kind>? = nil) -> GuardianDiff {
        var diff = GuardianDiff()
        var present = Set<String>()
        for item in items {
            if let kinds, !kinds.contains(item.kind) { continue }
            present.insert(item.key)
            if let known = baseline.entries[item.key] {
                if known.fingerprint != item.fingerprint { diff.changed.append(item) }
            } else {
                diff.added.append(item)
            }
        }
        for entry in baseline.entries.values where !present.contains(entry.key) {
            if let kinds {
                guard let kind = GuardianItem.Kind(rawValue: entry.kind), kinds.contains(kind) else { continue }
            }
            diff.removed.append(entry)
        }
        diff.removed.sort { $0.path != $1.path ? $0.path < $1.path : $0.key < $1.key }
        return diff
    }

    static func names(_ list: [String]) -> String {
        let shown = list.prefix(3).map { SecurityAudit.sanitizeForAI($0, limit: 40) }.joined(separator: ", ")
        return list.count > 3 ? shown + "…" : shown
    }

    /// Righe brevi per il controllo periodico e per le notifiche.
    public static func reportLines(for diff: GuardianDiff) -> [String] {
        var lines: [String] = []
        if !diff.added.isEmpty {
            let n = diff.added.count
            lines.append((n == 1 ? L("1 nuovo elemento all'avvio") : L("\(n) nuovi elementi all'avvio"))
                + " (" + names(diff.added.map(\.name)) + ")")
        }
        if !diff.changed.isEmpty {
            let n = diff.changed.count
            lines.append((n == 1 ? L("1 elemento all'avvio modificato") : L("\(n) elementi all'avvio modificati"))
                + " (" + names(diff.changed.map(\.name)) + ")")
        }
        if !diff.removed.isEmpty {
            let n = diff.removed.count
            lines.append(n == 1 ? L("1 elemento all'avvio non c'è più") : L("\(n) elementi all'avvio non ci sono più"))
        }
        return lines
    }

    /// Per il controllo periodico: le differenze rispetto alla linea di base, in righe brevi.
    /// Nessuna riga se la linea di base non è mai stata salvata o se non è cambiato nulla.
    public static func periodicReport(home: String = NSHomeDirectory(),
                                      baselineURL: URL = GuardianBaseline.defaultURL) -> [String] {
        guard let baseline = GuardianBaseline.load(from: baselineURL) else { return [] }
        return reportLines(for: compare(inventory(home: home), with: baseline))
    }

    /// Testo della notifica quando un elemento compare o cambia.
    public static func notificationBody(for item: GuardianItem, changed: Bool) -> String {
        let name = SecurityAudit.sanitizeForAI(item.name, limit: 80)
        let prefix = changed ? L("Un programma che parte da solo è stato modificato: ")
                             : L("Un programma si è aggiunto all'avvio: ")
        return prefix + "\(name) (\(item.signatureLabel))"
    }

    // MARK: - Cartelle da sorvegliare

    /// Una cartella (o un file) da tenere d'occhio e i tipi di elementi che contiene.
    public struct WatchPoint: Hashable, Sendable {
        public let path: String
        public let kinds: Set<GuardianItem.Kind>
    }

    /// I posti dove un programma può aggiungersi all'avvio e che si possono sorvegliare in tempo reale.
    /// (Crontab, estensioni di sistema ed elementi di login delle app si vedono solo con «Analizza tutto».)
    public static func watchPoints(home: String = NSHomeDirectory()) -> [WatchPoint] {
        var out = [
            WatchPoint(path: home + "/Library/LaunchAgents", kinds: [.launchAgentUser, .dyldInsert]),
            WatchPoint(path: "/Library/LaunchAgents", kinds: [.launchAgentAll, .dyldInsert]),
            WatchPoint(path: "/Library/LaunchDaemons", kinds: [.launchDaemon, .dyldInsert]),
            WatchPoint(path: "/Library/PrivilegedHelperTools", kinds: [.privilegedHelper]),
            WatchPoint(path: "/Library/Security/SecurityAgentPlugins", kinds: [.authPlugin]),
            WatchPoint(path: "/Library/StartupItems", kinds: [.startupItem]),
            WatchPoint(path: "/Library/Extensions", kinds: [.kernelExtension]),
            WatchPoint(path: home + "/Library/QuickLook", kinds: [.quickLook]),
            WatchPoint(path: "/Library/QuickLook", kinds: [.quickLook]),
            WatchPoint(path: home + "/Library/Spotlight", kinds: [.spotlight]),
            WatchPoint(path: "/Library/Spotlight", kinds: [.spotlight]),
        ]
        out += shellFiles(home: home).map { WatchPoint(path: $0, kinds: [.shellFile]) }
        return out
    }

    /// I tipi di elementi da ricontrollare quando cambia qualcosa in questo percorso.
    public static func kinds(forChangedPath path: String, home: String = NSHomeDirectory()) -> Set<GuardianItem.Kind> {
        var out = Set<GuardianItem.Kind>()
        // FSEvents può dare il percorso «vero» (/private/…): si confrontano entrambe le forme.
        let candidates = [path, URL(fileURLWithPath: path).resolvingSymlinksInPath().path]
        for point in watchPoints(home: home) {
            let roots = [point.path, URL(fileURLWithPath: point.path).resolvingSymlinksInPath().path]
            let inside = candidates.contains { candidate in
                roots.contains { candidate == $0 || candidate.hasPrefix($0 + "/") }
            }
            if inside { out.formUnion(point.kinds) }
        }
        return out
    }

    // MARK: - Disattivare un elemento di avvio

    /// Un'etichetta launchd è accettata solo se fatta di lettere, cifre, punto, trattino e trattino basso.
    /// È l'unico dato che finisce in un comando eseguito con privilegi: niente spazi, virgolette o altro.
    public static func isValidLabel(_ label: String) -> Bool {
        guard !label.isEmpty, label.count <= 200 else { return false }
        // \A e \z: inizio e fine veri del testo (con ^ e $ passerebbe anche un «a capo» finale).
        return label.range(of: #"\A[A-Za-z0-9._-]+\z"#, options: .regularExpression) != nil
    }

    /// Il bersaglio di `launchctl bootout` per un elemento, e se serve la password di amministratore.
    public static func bootoutTarget(for item: GuardianItem, uid: UInt32 = getuid()) -> (target: String, needsAdmin: Bool)? {
        guard item.kind.isLaunchd, let label = item.label, isValidLabel(label) else { return nil }
        if item.kind == .launchDaemon { return ("system/\(label)", true) }
        return ("gui/\(uid)/\(label)", false)
    }

    /// Lo script che chiede la password di amministratore e ferma un servizio di sistema.
    /// nil se il bersaglio non ha esattamente la forma attesa.
    static func adminBootoutScript(target: String) -> String? {
        guard target.range(of: #"\Asystem/[A-Za-z0-9._-]+\z"#, options: .regularExpression) != nil else { return nil }
        return "do shell script \"/bin/launchctl bootout \(target)\" with administrator privileges"
    }

    public struct DisableResult: Sendable {
        public var ok: Bool
        public var message: String
        /// Identificativo dell'operazione in Cronologia (per «Ripristina»).
        public var operationID: String?
    }

    /// Ferma un elemento di avvio (launchctl bootout) e sposta il suo file nel Cestino.
    /// Non tocca il programma: si torna indietro da Cronologia › Ripristina, più un riavvio.
    public static func disable(_ item: GuardianItem, policy: SafetyPolicy, home: String = NSHomeDirectory()) -> DisableResult {
        guard let target = bootoutTarget(for: item) else {
            return DisableResult(ok: false, message: L("Questo elemento non si può disattivare da qui: la sua etichetta contiene caratteri non ammessi. Non è stato modificato nulla."))
        }
        // Si sposta solo un file .plist che sta davvero in una delle tre cartelle di avvio.
        let url = URL(fileURLWithPath: item.path).standardizedFileURL
        let folder = url.deletingLastPathComponent().path
        let allowed = [home + "/Library/LaunchAgents"] + launchFolders
        guard url.pathExtension == "plist", allowed.contains(folder) else {
            return DisableResult(ok: false, message: L("Il file di questo elemento non sta in una cartella di avvio: non è stato modificato nulla."))
        }

        var notes: [String] = []
        if target.needsAdmin {
            guard let script = adminBootoutScript(target: target.target) else {
                return DisableResult(ok: false, message: L("Etichetta non valida: non è stato modificato nulla."))
            }
            do {
                _ = try FinderBridge.run(script)
            } catch {
                // -128 = l'utente ha premuto «Annulla» alla richiesta della password.
                if (error as NSError).code == -128 {
                    return DisableResult(ok: false, message: L("Annullato: non è stato modificato nulla."))
                }
                notes.append(L("macOS non ha fermato il servizio (forse non era in funzione)."))
            }
        } else if !Shell.run("/bin/launchctl", ["bootout", target.target], timeout: 20).ok {
            notes.append(L("Il programma non risultava in funzione."))
        }

        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
        let report = SafeRemover(policy: policy)
            .moveToTrash([DiskItem(url: url, bytes: size, isDirectory: false)], kind: "Sorveglianza")
        guard !report.moved.isEmpty else {
            let why = report.skipped.first?.reason ?? L("motivo sconosciuto")
            return DisableResult(ok: false, message: L("Il file dell'elemento non è stato spostato nel Cestino (\(why)): ripartirà al prossimo riavvio. ")
                + notes.joined(separator: " "))
        }
        let label = item.label ?? item.name
        return DisableResult(ok: true,
                             message: L("«\(label)» disattivato: il suo file è nel Cestino e il programma non partirà più da solo. Per tornare indietro: Cronologia › Ripristina, poi riavvia il Mac. ")
                                 + notes.joined(separator: " "),
                             operationID: report.operationID)
    }

    // MARK: - Tastiera (event tap)

    /// I tasti: premuto (10), rilasciato (11), tasti modificatori (12).
    static let keyboardMask: UInt64 = (1 << 10) | (1 << 11) | (1 << 12)

    /// Vero se la maschera degli eventi comprende la tastiera.
    public static func isKeyboardMask(_ mask: UInt64) -> Bool { mask & keyboardMask != 0 }

    struct RawTap {
        let pid: Int32
        let mask: UInt64
        let listenOnly: Bool
        let enabled: Bool
    }

    static func rawEventTaps() -> [RawTap] {
        var count: UInt32 = 0
        guard CGGetEventTapList(0, nil, &count) == .success, count > 0 else { return [] }
        let buffer = UnsafeMutablePointer<CGEventTapInformation>.allocate(capacity: Int(count))
        defer { buffer.deallocate() }
        var filled: UInt32 = 0
        guard CGGetEventTapList(count, buffer, &filled) == .success else { return [] }
        return (0..<Int(min(filled, count))).map { index -> RawTap in
            let info = buffer[index]
            return RawTap(pid: info.tappingProcess, mask: info.eventsOfInterest,
                          listenOnly: info.options == .listenOnly, enabled: info.enabled)
        }
    }

    /// Percorso vero del programma con questo numero di processo, chiesto a macOS.
    public static func processPath(pid: Int32) -> String? {
        guard pid > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    /// Le cartelle «.app» che contengono il programma, dalla più esterna alla più interna.
    static func enclosingApps(of path: String) -> [String] {
        let parts = (path as NSString).pathComponents
        var out: [String] = []
        for (index, part) in parts.enumerated() where part.lowercased().hasSuffix(".app") {
            out.append(NSString.path(withComponents: Array(parts[...index])))
        }
        return out
    }

    /// Nome da mostrare: quello dell'app più esterna, altrimenti il nome del file.
    static func displayName(forExecutable path: String) -> String {
        if let app = enclosingApps(of: path).first {
            return ((app as NSString).lastPathComponent as NSString).deletingPathExtension
        }
        return (path as NSString).lastPathComponent
    }

    /// Giudizio su un event tap.
    /// - Parameter kind: chi ha firmato il programma; nil se il programma non si riesce a leggere.
    static func tapVerdict(keyboard: Bool, kind: CodeSignature.Kind?, valid: Bool) -> (level: GuardianLevel, text: String) {
        guard let kind else {
            return (.warning, L("Un programma riceve gli eventi di ") + (keyboard ? L("tastiera") : L("mouse"))
                + L(", ma non si riesce a leggere quale sia. Riprova con «Analizza tutto»; se resta così, fallo controllare."))
        }
        switch kind {
        case .apple:
            return (.ok, L("È un componente di macOS."))
        case .developer:
            if !valid {
                return (.warning, L("Riceve gli eventi di ") + (keyboard ? L("tastiera") : L("mouse"))
                    + L(" e la sua firma non è valida: potrebbe essere stato modificato dopo l'installazione."))
            }
            if keyboard {
                return (.info, L("Riceve i tasti che premi. È normale per i programmi di scorciatoie (Raycast, Alfred, BetterTouchTool), di accessibilità o di controllo remoto, e ha uno sviluppatore riconosciuto. Se non sai perché è installato, controlla."))
            }
            return (.ok, L("Riceve solo eventi del mouse o di sistema, non i tasti; ha uno sviluppatore riconosciuto."))
        case .noDeveloper, .unsigned:
            if keyboard {
                return (.suspicious, L("Riceve i tasti che premi (password comprese) e non ha uno sviluppatore riconosciuto: è il comportamento di un keylogger. Se non l'hai creato tu, chiedi all'AI cos'è e fallo controllare."))
            }
            return (.warning, L("Riceve eventi del mouse o di sistema e non ha uno sviluppatore riconosciuto. Controlla di riconoscerlo."))
        }
    }

    /// I programmi che intercettano tastiera o mouse in questo momento, uno per processo.
    /// - Parameter grants: i permessi di Privacy già letti (altrimenti si leggono qui).
    public static func eventTaps(grants known: [PrivacyGrant]? = nil) -> [GuardianTap] {
        let taps = rawEventTaps()
        guard !taps.isEmpty else { return [] }
        let grants = (known ?? PrivacyPermissions.list().grants).filter {
            $0.allowed && ["kTCCServiceListenEvent", "kTCCServiceAccessibility", "kTCCServicePostEvent"].contains($0.service)
        }
        var order: [Int32] = []
        var groups: [Int32: [RawTap]] = [:]
        for tap in taps {
            if groups[tap.pid] == nil { order.append(tap.pid) }
            groups[tap.pid, default: []].append(tap)
        }
        var out: [GuardianTap] = []
        for pid in order {
            let list = groups[pid] ?? []
            let keyboard = list.contains { isKeyboardMask($0.mask) }
            let path = processPath(pid: pid)
            let signature = path.map { SecurityAudit.signature(of: $0) }
            let verdict = tapVerdict(keyboard: keyboard, kind: signature?.kind, valid: signature?.valid ?? false)

            var clients = Set<String>()
            if let path {
                clients.insert(path.lowercased())
                for app in enclosingApps(of: path) {
                    if let id = Bundle(path: app)?.bundleIdentifier { clients.insert(id.lowercased()) }
                }
            }
            var permissions: [String] = []
            for grant in grants where clients.contains(grant.client.lowercased()) {
                if !permissions.contains(grant.serviceName) { permissions.append(grant.serviceName) }
            }
            out.append(GuardianTap(pid: pid, name: path.map(displayName(forExecutable:)) ?? L("Processo \(Int(pid))"),
                                   path: path, signature: signature, keyboard: keyboard,
                                   active: list.contains { !$0.listenOnly }, enabled: list.contains { $0.enabled },
                                   count: list.count, permissions: permissions,
                                   level: verdict.level, reason: verdict.text))
        }
        return out.sorted { $0.level != $1.level ? $0.level > $1.level : $0.name < $1.name }
    }

    // MARK: - Certificati aggiunti

    /// Che tipo di fiducia è stata data a un certificato, dalle sue impostazioni.
    /// Elenco vuoto = «fidati sempre, per tutto». Risultati: 1 e 2 = fidati, 3 = non fidarti, 4 = nessuna scelta.
    static func trustKind(settings: [[String: Any]]) -> GuardianCertificate.Trust {
        if settings.isEmpty { return .always }
        let results = settings.map { ($0["kSecTrustSettingsResult"] as? NSNumber)?.intValue ?? 1 }
        if results.allSatisfy({ $0 == 3 }) { return .denied }
        guard results.contains(where: { $0 == 1 || $0 == 2 }) else { return .unspecified }
        // Se ogni voce dice solo «fidati», senza limitarsi a un uso, vale per tutto.
        let unrestricted = settings.contains { entry in
            let result = (entry["kSecTrustSettingsResult"] as? NSNumber)?.intValue ?? 1
            return (result == 1 || result == 2) && entry.keys.allSatisfy { $0 == "kSecTrustSettingsResult" }
        }
        return unrestricted ? .always : .custom
    }

    static func certificateVerdict(trust: GuardianCertificate.Trust, selfSigned: Bool) -> (level: GuardianLevel, text: String) {
        let what = selfSigned ? L("Certificato radice") : L("Certificato")
        switch trust {
        case .always, .custom:
            return (.warning, L("\(what) aggiunto a mano o da un programma, e considerato affidabile")
                + (trust == .custom ? L(" per alcuni usi") : "")
                + L(": chi lo possiede può leggere e modificare anche le connessioni protette (https) senza che il browser avvisi. È normale per antivirus, VPN e proxy aziendali; lo usano anche adware e programmi che intercettano il traffico. Se non sai chi l'ha messo, aprilo in «Accesso Portachiavi» e toglilo."))
        case .denied:
            return (.info, L("\(what) segnato come «non fidarti mai»: qualcuno (tu, la tua azienda o un programma) ha scelto di rifiutarlo. Non è un pericolo."))
        case .unspecified:
            return (.info, L("\(what) con impostazioni di fiducia modificate, ma senza una scelta precisa: il Mac lo valuta come gli altri."))
        }
    }

    static func certificateExpiry(_ certificate: SecCertificate) -> Date? {
        let keys = [kSecOIDX509V1ValidityNotAfter] as CFArray
        guard let values = SecCertificateCopyValues(certificate, keys, nil) as? [String: Any],
              let entry = values[kSecOIDX509V1ValidityNotAfter as String] as? [String: Any],
              let number = entry[kSecPropertyKeyValue as String] as? NSNumber else { return nil }
        return Date(timeIntervalSinceReferenceDate: number.doubleValue)
    }

    /// I certificati a cui è stata data (o tolta) la fiducia a mano: per l'utente e per tutto il Mac.
    public static func addedCertificates() -> [GuardianCertificate] {
        let domains: [(SecTrustSettingsDomain, String)] = [(.user, "solo il tuo utente"), (.admin, "tutti gli utenti del Mac")]
        var out: [GuardianCertificate] = []
        var seen = Set<String>()
        for (domain, label) in domains {
            var array: CFArray?
            guard SecTrustSettingsCopyCertificates(domain, &array) == errSecSuccess,
                  let certificates = array as? [SecCertificate] else { continue }
            for certificate in certificates {
                let der = SecCertificateCopyData(certificate) as Data
                let id = hex(SHA256.hash(data: der)) + "-" + label
                guard seen.insert(id).inserted else { continue }
                var settingsArray: CFArray?
                _ = SecTrustSettingsCopyTrustSettings(certificate, domain, &settingsArray)
                let settings = (settingsArray as? [[String: Any]]) ?? []
                let issuer = SecCertificateCopyNormalizedIssuerSequence(certificate) as Data?
                let subject = SecCertificateCopyNormalizedSubjectSequence(certificate) as Data?
                let selfSigned = issuer != nil && issuer == subject
                let trust = trustKind(settings: settings)
                let verdict = certificateVerdict(trust: trust, selfSigned: selfSigned)
                let name = (SecCertificateCopySubjectSummary(certificate) as String?) ?? L("Certificato senza nome")
                out.append(GuardianCertificate(id: id, name: name, domain: L(String.LocalizationValue(label)),   // chiavi: "solo il tuo utente", "tutti gli utenti del Mac"
                                               expires: certificateExpiry(certificate), selfSigned: selfSigned,
                                               trust: trust, level: verdict.level, reason: verdict.text))
            }
        }
        return out.sorted { $0.level != $1.level ? $0.level > $1.level : $0.name < $1.name }
    }

    // MARK: - Rete: proxy

    /// Legge le impostazioni dei proxy dal dizionario di sistema.
    public static func proxySettings(from dict: [String: Any]) -> ProxySettings {
        func on(_ key: String) -> Bool { (dict[key] as? NSNumber)?.intValue == 1 }
        func endpoint(_ prefix: String) -> String? {
            guard on(prefix + "Enable"), let host = dict[prefix + "Proxy"] as? String, !host.isEmpty else { return nil }
            if let port = (dict[prefix + "Port"] as? NSNumber)?.intValue { return "\(host):\(port)" }
            return host
        }
        var settings = ProxySettings()
        settings.http = endpoint("HTTP")
        settings.https = endpoint("HTTPS")
        settings.socks = endpoint("SOCKS")
        if on("ProxyAutoConfigEnable"), let pac = dict["ProxyAutoConfigURLString"] as? String, !pac.isEmpty {
            settings.pacURL = pac
        }
        settings.autoDiscovery = on("ProxyAutoDiscoveryEnable")
        settings.exceptions = (dict["ExceptionsList"] as? [Any] ?? []).compactMap { $0 as? String }
        return settings
    }

    public static func currentProxies() -> ProxySettings {
        guard let dict = SCDynamicStoreCopyProxies(nil) as? [String: Any] else { return ProxySettings() }
        return proxySettings(from: dict)
    }

    static func isLocalHost(_ endpoint: String) -> Bool {
        endpoint.hasPrefix("127.") || endpoint.hasPrefix("localhost") || endpoint.hasPrefix("[::1]") || endpoint.hasPrefix("::1")
    }

    static func proxyNotes(_ proxy: ProxySettings) -> [GuardianNote] {
        var out: [GuardianNote] = []
        let exceptions = proxy.exceptions.isEmpty ? "nessuna" : proxy.exceptions.joined(separator: ", ")
        if let pac = proxy.pacURL {
            out.append(GuardianNote(id: "proxy-pac", level: .warning, title: L("Configurazione automatica del proxy (file PAC) attiva"),
                                    detail: L("Un file scaricato da un indirizzo decide per quali siti il traffico passa da un altro computer. Lo usano le reti aziendali; un adware può usarlo per spiare o deviare la navigazione. Se non l'hai impostato tu (o la tua azienda), toglilo in Impostazioni di Sistema › Rete › Dettagli › Proxy."),
                                    facts: ["Proxy automatico (PAC): attivo.", "Eccezioni: \(exceptions)."],
                                    raw: ["Indirizzo del file PAC: \(pac)"]))
        }
        let fixed: [(String, String?)] = [("siti web (HTTP)", proxy.http), ("siti protetti (HTTPS)", proxy.https), ("SOCKS", proxy.socks)]
        for (what, endpoint) in fixed {
            guard let endpoint else { continue }
            let local = isLocalHost(endpoint)
            let whatShown = L(String.LocalizationValue(what))   // chiavi: "siti web (HTTP)", "siti protetti (HTTPS)", "SOCKS"
            out.append(GuardianNote(id: "proxy-" + what, level: .warning, title: L("Proxy per \(whatShown): \(endpoint)"),
                                    detail: (local ? L("Il traffico passa da un programma su questo stesso Mac (succede con antivirus, filtri pubblicitari e strumenti di sviluppo). ")
                                                   : L("Il traffico passa da un altro computer prima di arrivare ai siti. "))
                                        + L("Se non l'hai impostato tu (o la tua azienda), toglilo in Impostazioni di Sistema › Rete › Dettagli › Proxy."),
                                    facts: ["Proxy fisso per \(what): attivo.", "Punta a questo stesso Mac: " + (local ? "sì." : "no."),
                                            "Eccezioni: \(exceptions)."],
                                    raw: ["Indirizzo del proxy: \(endpoint)"]))
        }
        if proxy.autoDiscovery {
            out.append(GuardianNote(id: "proxy-wpad", level: .info, title: L("Ricerca automatica del proxy attiva"),
                                    detail: L("Il Mac chiede alla rete a cui è collegato se c'è un proxy da usare. Su reti che non conosci (bar, hotel) conviene spegnerla: Impostazioni di Sistema › Rete › Dettagli › Proxy."),
                                    facts: ["Ricerca automatica del proxy (WPAD): attiva."]))
        }
        if out.isEmpty {
            out.append(GuardianNote(id: "proxy-none", level: .ok, title: L("Nessun proxy impostato"),
                                    detail: L("Il traffico va direttamente ai siti, senza passare da altri computer."),
                                    facts: ["Proxy: nessuno."]))
        }
        return out
    }

    // MARK: - Rete: DNS

    /// Legge l'output di `scutil --dns`: un elemento per ogni blocco «resolver».
    public static func parseScutilDNS(_ output: String) -> [DNSResolver] {
        var out: [DNSResolver] = []
        var current: DNSResolver?
        var scoped = false
        func flush() {
            if let resolver = current { out.append(resolver) }
            current = nil
        }
        for raw in output.split(whereSeparator: { $0.isNewline }) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("DNS configuration") {
                flush()
                scoped = line.contains("scoped")
                continue
            }
            if line.hasPrefix("resolver #") {
                flush()
                current = DNSResolver(number: Int(line.dropFirst("resolver #".count)) ?? 0, scoped: scoped)
                continue
            }
            guard current != nil, let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { continue }
            if key.hasPrefix("nameserver[") {
                if current?.nameservers.contains(value) == false { current?.nameservers.append(value) }
            } else if key.hasPrefix("search domain[") {
                current?.searchDomains.append(value)
            } else if key == "domain" {
                current?.domain = value
            } else if key == "options" {
                current?.options = value
            } else if key == "if_index" {
                // «15 (en0)» → en0
                if let opening = value.firstIndex(of: "("), let close = value.lastIndex(of: ")"), opening < close {
                    current?.interface = String(value[value.index(after: opening)..<close])
                }
            }
        }
        flush()
        return out
    }

    enum DNSServerKind: Equatable {
        /// Un programma su questo stesso Mac.
        case loopback
        /// Un indirizzo della rete di casa o dell'ufficio (di solito il router).
        case privateNetwork
        /// Un servizio pubblico molto conosciuto.
        case known(String)
        case other
    }

    static let knownDNS: [String: String] = [
        "1.1.1.1": "Cloudflare", "1.0.0.1": "Cloudflare", "1.1.1.2": "Cloudflare", "1.0.0.2": "Cloudflare",
        "2606:4700:4700::1111": "Cloudflare", "2606:4700:4700::1001": "Cloudflare",
        "8.8.8.8": "Google", "8.8.4.4": "Google", "2001:4860:4860::8888": "Google", "2001:4860:4860::8844": "Google",
        "9.9.9.9": "Quad9", "149.112.112.112": "Quad9", "2620:fe::fe": "Quad9", "2620:fe::9": "Quad9",
        "208.67.222.222": "OpenDNS", "208.67.220.220": "OpenDNS",
        "94.140.14.14": "AdGuard", "94.140.15.15": "AdGuard",
        "45.90.28.0": "NextDNS", "45.90.30.0": "NextDNS",
    ]

    static func dnsServerKind(_ address: String) -> DNSServerKind {
        // «fe80::1%en0» → senza l'interfaccia.
        let ip = (address.split(separator: "%").first.map(String.init) ?? address).lowercased()
        if ip.hasPrefix("127.") || ip == "::1" { return .loopback }
        if let name = knownDNS[ip] { return .known(name) }
        if ip.contains(":") {
            return ip.hasPrefix("fe80:") || ip.hasPrefix("fd") || ip.hasPrefix("fc") ? .privateNetwork : .other
        }
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return .other }
        if parts[0] == 10 || (parts[0] == 192 && parts[1] == 168) || (parts[0] == 169 && parts[1] == 254) { return .privateNetwork }
        if parts[0] == 172 && (16...31).contains(parts[1]) { return .privateNetwork }
        if parts[0] == 100 && (64...127).contains(parts[1]) { return .privateNetwork }
        return .other
    }

    static func dnsNotes(_ resolvers: [DNSResolver]) -> [GuardianNote] {
        var out: [GuardianNote] = []
        var servers: [String] = []
        for resolver in resolvers where resolver.options?.contains("mdns") != true {
            for server in resolver.nameservers where !servers.contains(server) { servers.append(server) }
        }
        if servers.isEmpty {
            out.append(GuardianNote(id: "dns-none", level: .info, title: L("Nessun server dei nomi (DNS) trovato"),
                                    detail: L("Il Mac non è collegato a una rete, oppure non è stato possibile leggere la configurazione."),
                                    facts: ["Server DNS: nessuno."]))
            return out
        }
        for server in servers {
            switch dnsServerKind(server) {
            case .loopback:
                out.append(GuardianNote(id: "dns-" + server, level: .info, title: L("I nomi dei siti li risolve un programma su questo Mac (\(server))"),
                                        detail: L("Succede con filtri pubblicitari, VPN e antivirus (AdGuard, Pi-hole locale, NextDNS…). Se non hai installato nulla del genere, controlla in Impostazioni di Sistema › Rete › Dettagli › DNS."),
                                        facts: ["Server DNS: indirizzo di questo stesso Mac."], raw: ["Server DNS: \(server)"]))
            case .privateNetwork:
                out.append(GuardianNote(id: "dns-" + server, level: .ok, title: L("Server dei nomi (DNS): \(server)"),
                                        detail: L("È un indirizzo della tua rete, di solito il router: è la situazione normale."),
                                        facts: ["Server DNS: indirizzo della rete locale."], raw: ["Server DNS: \(server)"]))
            case .known(let name):
                out.append(GuardianNote(id: "dns-" + server, level: .ok, title: L("Server dei nomi (DNS): \(server) (\(name))"),
                                        detail: L("È un servizio pubblico molto conosciuto."),
                                        facts: ["Server DNS: servizio pubblico noto (\(name))."], raw: ["Server DNS: \(server)"]))
            case .other:
                out.append(GuardianNote(id: "dns-" + server, level: .info, title: L("Server dei nomi (DNS): \(server)"),
                                        detail: L("Non è il router né uno dei servizi pubblici più noti. Spesso è semplicemente quello del tuo operatore telefonico; se però qualcuno l'ha cambiato di nascosto, può mandarti su siti falsi. Controlla in Impostazioni di Sistema › Rete › Dettagli › DNS."),
                                        facts: ["Server DNS: indirizzo pubblico non tra i più noti."], raw: ["Server DNS: \(server)"]))
            }
        }
        // Domini «delimitati»: solo per quel dominio le richieste vanno a un server diverso.
        var seenDomains = Set<String>()
        for resolver in resolvers {
            guard let domain = resolver.domain, !resolver.nameservers.isEmpty,
                  resolver.options?.contains("mdns") != true, seenDomains.insert(domain).inserted else { continue }
            out.append(GuardianNote(id: "dns-domain-" + domain, level: .info, title: L("Per il dominio «\(domain)» si usa un server dei nomi a parte"),
                                    detail: L("Le richieste per questo dominio vanno a \(resolver.nameservers.joined(separator: ", ")). È tipico di VPN e reti aziendali (o di Tailscale e simili). Se non usi nulla del genere, controlla."),
                                    facts: ["Resolver dedicato a un solo dominio: sì."],
                                    raw: ["Dominio: \(domain)", "Server: \(resolver.nameservers.joined(separator: ", "))"]))
        }
        return out
    }

    // MARK: - Rete: /etc/hosts

    /// Le righe non standard di /etc/hosts. Ignora commenti, localhost, broadcasthost e ::1.
    public static func parseHosts(_ text: String) -> [HostsEntry] {
        var out: [HostsEntry] = []
        let lines = text.components(separatedBy: .newlines)
        for (index, raw) in lines.enumerated() {
            let content = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            let fields = content.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard fields.count >= 2 else { continue }
            let names = fields.dropFirst().map { $0.lowercased() }
                .filter { $0 != "localhost" && $0 != "broadcasthost" && $0 != "localhost.localdomain" }
            guard !names.isEmpty else { continue }
            out.append(HostsEntry(line: index + 1, address: fields[0].lowercased(), names: names))
        }
        return out
    }

    /// Vero se l'indirizzo non porta da nessuna parte: la riga serve a bloccare il sito, non a deviarlo.
    static let blockAddresses: Set<String> = ["0.0.0.0", "::", "::1", "0:0:0:0:0:0:0:0", "0:0:0:0:0:0:0:1"]

    static func isBlockAddress(_ address: String) -> Bool {
        // Un insieme invece di una lunga catena di «||»: il compilatore la controlla molto più in fretta.
        blockAddresses.contains(address) || address.hasPrefix("127.")
    }

    static let appleDomains = ["apple.com", "icloud.com", "mzstatic.com", "apple-cloudkit.com", "cdn-apple.com", "me.com"]

    static let sensitiveDomains = appleDomains + [
        "google.com", "google.it", "googleapis.com", "gstatic.com", "gmail.com", "youtube.com",
        "microsoft.com", "live.com", "office.com", "microsoftonline.com", "outlook.com",
        "amazon.com", "amazon.it", "paypal.com", "facebook.com", "instagram.com", "whatsapp.com",
        "poste.it", "intesasanpaolo.com", "unicredit.it", "bancobpm.it", "bnl.it", "fineco.it", "finecobank.com",
        "ing.it", "mps.it", "bper.it", "credit-agricole.it", "mediolanum.it", "n26.com", "revolut.com", "hype.it",
        "satispay.com", "agenziaentrate.gov.it", "inps.it", "spid.gov.it",
    ]

    static func matches(_ name: String, _ domains: [String]) -> Bool {
        domains.contains { name == $0 || name.hasSuffix("." + $0) }
    }

    /// Vero per i siti dove un indirizzo falso farebbe più danni: Apple, Google, posta, banche, pagamenti.
    static func isSensitiveDomain(_ name: String) -> Bool {
        matches(name, sensitiveDomains) || name.contains("banca") || name.contains("bank")
    }

    static func hostsNotes(_ entries: [HostsEntry]) -> [GuardianNote] {
        var out: [GuardianNote] = []
        var blocked = 0
        var plainRedirects = 0
        for entry in entries {
            for name in entry.names {
                let block = isBlockAddress(entry.address)
                let raw = ["Riga \(entry.line) di /etc/hosts: \(entry.address) \(name)"]
                let id = "hosts-\(entry.line)-\(name)"
                if !block && isSensitiveDomain(name) {
                    out.append(GuardianNote(id: id, level: .suspicious, title: L("Il sito «\(name)» è deviato verso \(entry.address)"),
                                            detail: L("Nel file /etc/hosts c'è una riga che manda questo sito, molto usato, a un indirizzo scelto da qualcun altro: è un trucco per mostrarti un sito falso e rubare le credenziali. Se non l'hai scritta tu, falla controllare e toglila."),
                                            path: "/etc/hosts",
                                            facts: ["Tipo: riga di /etc/hosts che devia un dominio noto verso un altro indirizzo."], raw: raw))
                } else if block && matches(name, appleDomains) {
                    if out.count < 60 {
                        out.append(GuardianNote(id: id, level: .warning, title: L("Il sito Apple «\(name)» è bloccato"),
                                                detail: L("Nel file /etc/hosts c'è una riga che impedisce al Mac di raggiungere questo server Apple. Lo fanno alcuni programmi pirata e alcuni malware, per evitare controlli e aggiornamenti; a volte anche i blocchi pubblicitari. Se non l'hai messa tu, toglila."),
                                                path: "/etc/hosts",
                                                facts: ["Tipo: riga di /etc/hosts che blocca un server Apple."], raw: raw))
                    }
                } else if block {
                    blocked += 1
                } else {
                    plainRedirects += 1
                    if plainRedirects <= 40 {
                        out.append(GuardianNote(id: id, level: .info, title: L("«\(name)» punta a \(entry.address)"),
                                                detail: L("Riga aggiunta al file /etc/hosts. È normale per chi sviluppa siti o usa apparecchi di rete con un nome proprio; se non l'hai messa tu, controlla."),
                                                path: "/etc/hosts",
                                                facts: ["Tipo: riga di /etc/hosts che assegna un indirizzo a un nome."], raw: raw))
                    }
                }
            }
        }
        if plainRedirects > 40 {
            out.append(GuardianNote(id: "hosts-more", level: .info, title: L("Altre \(plainRedirects - 40) righe in /etc/hosts"),
                                    detail: L("Il file contiene molte altre righe che assegnano un indirizzo a un nome: aprilo per vederle tutte."),
                                    path: "/etc/hosts", facts: ["Righe non mostrate: \(plainRedirects - 40)."]))
        }
        if blocked > 0 {
            out.append(GuardianNote(id: "hosts-blocked", level: .info, title: blocked == 1 ? L("1 sito bloccato in /etc/hosts") : L("\(blocked) siti bloccati in /etc/hosts"),
                                    detail: L("Righe che impediscono di raggiungere alcuni siti. Di solito le aggiunge un blocco della pubblicità o del tracciamento; non sono un pericolo."),
                                    path: "/etc/hosts", facts: ["Righe di blocco (verso 0.0.0.0 o 127.0.0.1): \(blocked)."]))
        }
        if out.isEmpty {
            out.append(GuardianNote(id: "hosts-clean", level: .ok, title: L("File /etc/hosts senza righe aggiunte"),
                                    detail: L("Nessun sito è deviato o bloccato da questo file."), path: "/etc/hosts",
                                    facts: ["Righe non standard in /etc/hosts: nessuna."]))
        }
        return out
    }

    /// Proxy, server dei nomi e file hosts, con i giudizi.
    public static func network() -> GuardianNetworkReport {
        var report = GuardianNetworkReport()
        report.proxy = currentProxies()
        report.resolvers = parseScutilDNS(Shell.run("/usr/sbin/scutil", ["--dns"], timeout: 15).output)
        if let data = FileManager.default.contents(atPath: "/etc/hosts") {
            report.hosts = parseHosts(String(decoding: data, as: UTF8.self))
        }
        let notes = proxyNotes(report.proxy) + dnsNotes(report.resolvers) + hostsNotes(report.hosts)
        // Ordinamento stabile: prima ciò che preoccupa di più, a parità resta l'ordine proxy › DNS › hosts.
        report.notes = notes.enumerated()
            .sorted { $0.element.level != $1.element.level ? $0.element.level > $1.element.level : $0.offset < $1.offset }
            .map { $0.element }
        return report
    }

    // MARK: - Processi in esecuzione

    static func allPIDs() -> [Int32] {
        let expected = proc_listallpids(nil, 0)
        guard expected > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(expected) + 64)
        let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        guard got > 0 else { return [] }
        return pids.prefix(Int(got)).filter { $0 > 0 }
    }

    /// Vero per i programmi che stanno nella parte sigillata di macOS: nessuno può modificarli.
    static func isSystemPath(_ path: String) -> Bool {
        if path.hasPrefix("/System/Volumes/") { return false }
        if path.hasPrefix("/usr/local/") { return false }
        return ["/System/", "/usr/", "/bin/", "/sbin/", "/Library/Apple/"].contains { path.hasPrefix($0) }
    }

    /// Se il programma gira da una cartella dove di solito non stanno i programmi, dice quale.
    /// I programmi che macOS sposta apposta per sicurezza («AppTranslocation») non contano.
    public static func unusualLocation(_ path: String, home: String = NSHomeDirectory()) -> String? {
        if path.contains("/AppTranslocation/") { return nil }
        let places: [(String, String)] = [
            ("/tmp/", L("una cartella temporanea")), ("/private/tmp/", L("una cartella temporanea")),
            ("/var/tmp/", L("una cartella temporanea")), ("/private/var/tmp/", L("una cartella temporanea")),
            ("/Users/Shared/", L("la cartella condivisa tra tutti gli utenti")),
            (home + "/Library/Caches/", L("la cartella delle cache")),
            ("/private/var/folders/", L("una cartella temporanea di sistema")),
            ("/var/folders/", L("una cartella temporanea di sistema")),
            (home + "/Downloads/", L("la cartella Download")),
        ]
        return places.first { path.hasPrefix($0.0) }?.1
    }

    /// Giudizio su un programma in esecuzione.
    /// - Parameters:
    ///   - kind: chi l'ha firmato; nil se la firma non si può controllare (file sparito).
    ///   - unusual: descrizione della cartella insolita, se sta in una di quelle.
    static func processVerdict(path: String, deleted: Bool, kind: CodeSignature.Kind?, valid: Bool,
                               adhoc: Bool, unusual: String?) -> (level: GuardianLevel, text: String) {
        if deleted {
            if let unusual {
                return (.suspicious, L("Il programma è in funzione ma il suo file non c'è più sul disco, e stava in \(unusual): è un modo con cui un malware si nasconde. Se non sai cos'è, riavvia il Mac e ripeti l'analisi."))
            }
            return (.warning, L("Il programma è in funzione ma il suo file non c'è più sul disco. Succede dopo un aggiornamento o una disinstallazione (basta riavviare l'app o il Mac), ma è anche un modo con cui un malware si nasconde."))
        }
        switch kind {
        case .apple?:
            if let unusual { return (.info, L("È firmato da Apple ma gira da \(unusual): di solito è la copia di uno strumento di sistema fatta da un altro programma.")) }
            return (.ok, L("Firmato da Apple."))
        case .developer?:
            if !valid {
                return (.warning, L("Ha uno sviluppatore riconosciuto ma la firma non è valida: il programma potrebbe essere stato modificato (capita anche durante un aggiornamento)."))
            }
            if let unusual {
                return (.info, L("Ha uno sviluppatore riconosciuto ma gira da \(unusual). Capita con i programmi di aggiornamento e di installazione; se resta lì a lungo, controlla."))
            }
            return (.ok, L("Firmato da uno sviluppatore riconosciuto."))
        case .noDeveloper?:
            if let unusual {
                return (.suspicious, L("Gira da \(unusual) e non ha uno sviluppatore riconosciuto") + (adhoc ? L(" (firma «ad-hoc»)") : "") + L(": è il comportamento tipico di un malware. Se non l'hai avviato tu, chiedi all'AI cos'è."))
            }
            if path.hasPrefix("/opt/homebrew/") || path.hasPrefix("/usr/local/") || path.hasPrefix("/opt/local/") {
                return (.info, L("Firma «ad-hoc», senza sviluppatore: è normale per i programmi installati con Homebrew o compilati sul Mac."))
            }
            return (.warning, L("Non ha uno sviluppatore riconosciuto") + (adhoc ? L(" (firma «ad-hoc», che chiunque può creare)") : "") + L(". È normale per i programmi compilati in proprio; se non l'hai creato o installato tu, controlla."))
        case .unsigned?, nil:
            if let unusual {
                return (.suspicious, L("Gira da \(unusual) e non è firmato: è il comportamento tipico di un malware. Se non l'hai avviato tu, chiedi all'AI cos'è."))
            }
            return (.warning, L("Non è firmato: non si sa chi l'ha creato. Capita con vecchi programmi e script; se non lo riconosci, controlla."))
        }
    }

    /// I programmi in esecuzione, raggruppati per file, con firma e giudizio.
    public static func processes(home: String = NSHomeDirectory(), progress: (String) -> Void = { _ in },
                                 isCancelled: () -> Bool = { false }) -> [GuardianProcess] {
        var order: [String] = []
        var groups: [String: [Int32]] = [:]
        for pid in allPIDs() {
            guard let path = processPath(pid: pid) else { continue }
            if groups[path] == nil { order.append(path) }
            groups[path, default: []].append(pid)
        }
        var out: [GuardianProcess] = []
        for (index, path) in order.enumerated() {
            if isCancelled() { break }
            let pids = groups[path] ?? []
            let name = displayName(forExecutable: path)
            if isSystemPath(path) {
                // Parte sigillata di macOS: controllarne la firma una per una richiederebbe minuti e non aggiunge nulla.
                out.append(GuardianProcess(path: path, name: name, pids: pids, signature: nil, deleted: false,
                                           level: .ok, reason: L("Fa parte di macOS (volume di sistema sigillato).")))
                continue
            }
            if index % 10 == 0 { progress(L("Programmi in esecuzione (\(index) di \(order.count))…")) }
            let deleted = !FileManager.default.fileExists(atPath: path)
            let signature: CodeSignature? = deleted ? nil : SecurityAudit.signature(of: path)
            let verdict = processVerdict(path: path, deleted: deleted, kind: signature?.kind,
                                         valid: signature?.valid ?? false, adhoc: signature?.adhoc ?? false,
                                         unusual: unusualLocation(path, home: home))
            out.append(GuardianProcess(path: path, name: name, pids: pids, signature: signature, deleted: deleted,
                                       level: verdict.level, reason: verdict.text))
        }
        return out.sorted {
            $0.level != $1.level ? $0.level > $1.level
                : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    // MARK: - App senza quarantena

    static func hasExtendedAttribute(_ path: String, _ name: String) -> Bool {
        getxattr(path, name, nil, 0, 0, 0) >= 0
    }

    static func extendedAttribute(_ path: String, _ name: String) -> Data? {
        let size = getxattr(path, name, nil, 0, 0, 0)
        guard size > 0, size < 1_000_000 else { return nil }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, size, 0, 0) }
        guard read > 0 else { return nil }
        return Data(data.prefix(read))
    }

    /// Da dove è stato scaricato un file, secondo l'annotazione di macOS (kMDItemWhereFroms).
    static func whereFroms(_ path: String) -> [String] {
        guard let data = extendedAttribute(path, "com.apple.metadata:kMDItemWhereFroms"),
              let list = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [Any] else { return [] }
        return list.compactMap { $0 as? String }.filter { !$0.isEmpty }
    }

    /// Solo il nome del sito (non l'indirizzo completo, che può contenere dati personali).
    static func originHost(_ sources: [String]) -> String? {
        for source in sources {
            if let host = URL(string: source)?.host, !host.isEmpty { return host }
        }
        return nil
    }

    static func quarantineVerdict(kind: CodeSignature.Kind, valid: Bool, origin: String?) -> (level: GuardianLevel, text: String) {
        let known = (kind == .developer || kind == .apple) && valid
        if let origin {
            if known {
                return (.warning, L("Risulta scaricata da internet (\(origin)) ma non ha più il contrassegno di quarantena e non è autenticata da Apple: macOS non l'ha controllata alla prima apertura. Qualcuno o qualcosa ha tolto il contrassegno; se non sei stato tu, controlla."))
            }
            return (.suspicious, L("Risulta scaricata da internet (\(origin)), non ha uno sviluppatore riconosciuto e il contrassegno di quarantena è stato tolto: macOS non l'ha mai controllata. È il modo con cui si aggirano le protezioni del Mac. Se non l'hai fatto tu di proposito, valuta di rimuoverla."))
        }
        if known {
            return (.info, L("Non è autenticata da Apple e non ha il contrassegno di quarantena. Capita con app vecchie, installate da un pacchetto o copiate da un altro disco; lo sviluppatore è riconosciuto."))
        }
        return (.warning, L("Non ha uno sviluppatore riconosciuto, non è autenticata da Apple e non ha il contrassegno di quarantena: macOS non l'ha controllata. È normale per le app compilate in proprio; se non l'hai creata tu, controlla da dove viene."))
    }

    /// App in /Applications, ~/Applications e ~/Downloads senza contrassegno di quarantena e non autenticate da Apple.
    public static func unquarantinedApps(home: String = NSHomeDirectory(), isCancelled: () -> Bool = { false }) -> [GuardianApp] {
        var out: [GuardianApp] = []
        for dir in ["/Applications", home + "/Applications", home + "/Downloads"] {
            for path in entries(of: dir) where path.hasSuffix(".app") {
                if isCancelled() { return out }
                if hasExtendedAttribute(path, "com.apple.quarantine") { continue }
                // Le app del Mac App Store non hanno quarantena né notarizzazione: le controlla Apple prima.
                if FileManager.default.fileExists(atPath: path + "/Contents/_MASReceipt/receipt") { continue }
                let signature = SecurityAudit.signature(of: path)
                if signature.isApple || (signature.notarized && signature.valid) { continue }
                let origin = originHost(whereFroms(path))
                let verdict = quarantineVerdict(kind: signature.kind, valid: signature.valid, origin: origin)
                out.append(GuardianApp(path: path, name: ((path as NSString).lastPathComponent as NSString).deletingPathExtension,
                                       signature: signature, origin: origin, level: verdict.level, reason: verdict.text))
            }
        }
        return out.sorted {
            $0.level != $1.level ? $0.level > $1.level
                : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }
}
#endif
