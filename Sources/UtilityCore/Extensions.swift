#if os(macOS)
import Foundation

/// Un'estensione o un plugin installato sul Mac: un pezzo aggiunto a Safari, a un browser,
/// al Finder o al sistema da un'altra app.
public struct ExtensionItem: Identifiable, Hashable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case safari = "Estensioni di Safari"
        case browser = "Estensioni degli altri browser"
        case system = "Estensioni di sistema"
        case app = "Estensioni delle app (Finder, condivisione, widget)"
        case quickLook = "Plugin di Anteprima rapida (QuickLook)"
        case spotlight = "Plugin di Spotlight"
        case prefPane = "Pannelli delle preferenze"
        case audio = "Plugin audio"

        public var explanation: String {
            switch self {
            case .safari: L("Aggiungono funzioni a Safari (blocco pubblicità, password, traduzioni). Possono leggere le pagine che visiti: tieni solo quelle che riconosci. «Disattiva» si annulla con «Riattiva».")
            case .browser: L("Estensioni di Chrome, Firefox e simili. Si attivano e si tolgono solo dal browser: qui trovi l'elenco e le istruzioni.")
            case .system: L("Componenti che lavorano in profondità nel sistema (antivirus, VPN, schede audio virtuali). Si tolgono disinstallando l'app che le ha portate.")
            case .app: L("Pezzi che le app aggiungono al Finder, al menu Condividi, ai widget e ad altre parti di macOS. «Disattiva» li nasconde senza toccare l'app; si annulla con «Riattiva».")
            case .quickLook: L("Permettono di vedere l'anteprima di alcuni tipi di file premendo la barra spaziatrice.")
            case .spotlight: L("Permettono a Spotlight di cercare dentro alcuni tipi di file.")
            case .prefPane: L("Pannelli aggiunti alle Impostazioni di Sistema da programmi di terze parti.")
            case .audio: L("Schede audio virtuali installate da programmi (videochiamate, registrazione, mixer).")
            }
        }
    }

    public enum Status: String, Sendable {
        case active = "attiva"
        case inactive = "disattivata"
        /// Né attivata né disattivata a mano: decide macOS (o l'app che la contiene).
        case automatic = "decide macOS"
        case unknown = "stato non leggibile"
    }

    public enum Action: Hashable, Sendable {
        /// Estensione di un'app: si disattiva e si riattiva con «pluginkit» (reversibile).
        case pluginKit(id: String)
        /// Estensione di un browser: si gestisce solo dal browser. `address` è la pagina da aprire lì dentro.
        case browser(name: String, bundleID: String, address: String)
        /// Plugin in una cartella dell'utente: si può spostare nel Cestino (ripristinabile).
        case trash(URL)
        /// Solo informazione: si toglie dall'app che la contiene o serve la password di amministratore.
        case info(hint: String)
    }

    public let id: String
    public let kind: Kind
    public let name: String
    /// L'app (o il browser) che contiene l'estensione.
    public let container: String
    /// Tipo in parole semplici («Estensione del Finder», «Widget»…).
    public let type: String
    /// Chi l'ha firmata («Apple», «Sviluppatore ABCDE12345», «non firmato»…).
    public let signature: String
    public let status: Status
    public let path: String?
    public let action: Action

    public init(id: String, kind: Kind, name: String, container: String, type: String, signature: String,
                status: Status, path: String?, action: Action) {
        self.id = id
        self.kind = kind
        self.name = name
        self.container = container
        self.type = type
        self.signature = signature
        self.status = status
        self.path = path
        self.action = action
    }

    /// L'identificativo da passare a pluginkit, se l'estensione si gestisce così.
    public var pluginKitID: String? {
        if case .pluginKit(let id) = action { return id }
        return nil
    }

    public var trashURL: URL? {
        if case .trash(let url) = action { return url }
        return nil
    }
}

public enum Extensions {
    static let pluginkit = "/usr/bin/pluginkit"
    static let systemextensionsctl = "/usr/bin/systemextensionsctl"

    // MARK: - Analisi

    public static func scan(home: String = NSHomeDirectory(), progress: (String) -> Void = { _ in },
                            isCancelled: () -> Bool = { false }) -> [ExtensionItem] {
        var out: [ExtensionItem] = []
        progress(L("Estensioni di Safari…"))
        var safariEntries: [PluginKitEntry] = []
        for point in ["com.apple.Safari.web-extension", "com.apple.Safari.extension", "com.apple.Safari.content-blocker"] {
            safariEntries += parsePluginKit(Shell.run(pluginkit, ["-mAvvv", "-p", point], timeout: 30).output)
        }
        if isCancelled() { return out }
        progress(L("Estensioni delle app…"))
        let all = parsePluginKit(Shell.run(pluginkit, ["-mAvvv"], timeout: 60).output)
        let safariState = safariEnabledStates(home: home)
        var seen = Set<String>()
        for entry in safariEntries + all where !isApple(entry) {
            if isCancelled() { return out }
            let key = entry.id + "|" + (entry.path ?? "")
            guard seen.insert(key).inserted else { continue }
            out.append(item(for: entry, safariState: safariState))
        }
        if isCancelled() { return out }
        progress(L("Estensioni dei browser…"))
        out += chromiumExtensions(home: home) + firefoxExtensions(home: home)
        if isCancelled() { return out }
        progress(L("Estensioni di sistema…"))
        out += parseSystemExtensions(Shell.run(systemextensionsctl, ["list"], timeout: 30).output).map { item(for: $0) }
        if isCancelled() { return out }
        progress(L("Plugin e pannelli…"))
        out += bundles(home: home)
        return out.sorted {
            ($0.kind.rawValue, $0.name.lowercased(), $0.id) < ($1.kind.rawValue, $1.name.lowercased(), $1.id)
        }
    }

    // MARK: - pluginkit

    /// Una voce dell'elenco di «pluginkit -mAvvv».
    struct PluginKitEntry: Equatable, Sendable {
        /// Il segno davanti al nome: «+» attivata dall'utente, «-» disattivata, nil = decide macOS.
        var election: Character?
        var id: String
        var version: String
        var path: String?
        var sdk: String?
        var parentBundle: String?
        var displayName: String?
        var shortName: String?
        var parentName: String?
    }

    /// true se il testo è un identificativo sicuro da passare a pluginkit (lettere, numeri, punto, trattino).
    public static func isValidIdentifier(_ id: String) -> Bool {
        !id.isEmpty && !id.hasPrefix("-") && id.count <= 255
            && id.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil
    }

    /// Legge l'output di «pluginkit -mAvvv». Ogni estensione comincia con una riga
    /// «[+|-|!] identificativo(versione)», seguita da righe «Chiave = valore».
    static func parsePluginKit(_ output: String) -> [PluginKitEntry] {
        var out: [PluginKitEntry] = []
        var current: PluginKitEntry?
        for raw in output.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if let eq = line.range(of: " = ") {
                guard current != nil else { continue }
                let key = line[..<eq.lowerBound].trimmingCharacters(in: .whitespaces)
                let value = line[eq.upperBound...].trimmingCharacters(in: .whitespaces)
                guard !value.isEmpty, value != "(null)" else { continue }
                switch key {
                case "Path": current?.path = value
                case "SDK": current?.sdk = value
                case "Parent Bundle": current?.parentBundle = value
                case "Display Name": current?.displayName = value
                case "Short Name": current?.shortName = value
                case "Parent Name": current?.parentName = value
                default: break
                }
                continue
            }
            guard let header = pluginKitHeader(line) else { continue }
            if let done = current { out.append(done) }
            current = PluginKitEntry(election: header.election, id: header.id, version: header.version)
        }
        if let done = current { out.append(done) }
        return out
    }

    /// «+    com.esempio.app.estensione(1.2.3)» → segno, identificativo e versione.
    static func pluginKitHeader(_ line: String) -> (election: Character?, id: String, version: String)? {
        var rest = Substring(line)
        var election: Character?
        if let first = rest.first, "+-!=?".contains(first) {
            election = first
            rest = rest.dropFirst()
        }
        let text = rest.trimmingCharacters(in: .whitespaces)
        guard text.hasSuffix(")"), let open = text.lastIndex(of: "(") else { return nil }
        let id = String(text[..<open])
        guard isValidIdentifier(id) else { return nil }
        let version = String(text[text.index(after: open)...].dropLast())
        return (election, id, version)
    }

    static func isApple(_ entry: PluginKitEntry) -> Bool {
        if entry.id.hasPrefix("com.apple.") { return true }
        if let path = entry.path, path.hasPrefix("/System/") { return true }
        return false
    }

    /// Il tipo di estensione in parole semplici, a partire dal «punto di estensione» di macOS.
    static func typeLabel(sdk: String?) -> String {
        guard let sdk, !sdk.isEmpty else { return L("Estensione di un'app") }
        let known: [(String, String)] = [
            ("com.apple.Safari.web-extension", L("Estensione web di Safari")),
            ("com.apple.Safari.content-blocker", L("Blocco dei contenuti di Safari")),
            ("com.apple.Safari.extension", L("Estensione di Safari")),
            ("com.apple.FinderSync", L("Estensione del Finder")),
            ("com.apple.share-services", L("Menu Condividi")),
            ("com.apple.widgetkit-extension", L("Widget")),
            ("com.apple.widget-extension", L("Widget")),
            ("com.apple.ui-services", L("Azione")),
            ("com.apple.services", L("Azione")),
            ("com.apple.quicklook.preview", L("Anteprima rapida")),
            ("com.apple.quicklook.thumbnail", L("Miniature dei file")),
            ("com.apple.spotlight.import", L("Ricerca Spotlight")),
            ("com.apple.spotlight.index", L("Ricerca Spotlight")),
            ("com.apple.fileprovider-nonui", L("Cartella cloud nel Finder")),
            ("com.apple.fileprovider-actionsui", L("Cartella cloud nel Finder")),
            ("com.apple.photo-editing", L("Modifica in Foto")),
            ("com.apple.usernotifications.service", L("Notifiche")),
            ("com.apple.usernotifications.content-extension", L("Notifiche")),
            ("com.apple.intents-service", L("Siri e Comandi rapidi")),
            ("com.apple.appintents-extension", L("Siri e Comandi rapidi")),
            ("com.apple.authentication-services-credential-provider-ui", L("Riempimento delle password")),
            ("com.apple.networkextension.packet-tunnel", L("VPN")),
            ("com.apple.email.extension", L("Estensione di Mail")),
        ]
        if let match = known.first(where: { sdk == $0.0 || sdk.hasPrefix($0.0) }) { return match.1 }
        return L("Altro (\(sdk))")
    }

    static func isSafari(sdk: String?) -> Bool { (sdk ?? "").hasPrefix("com.apple.Safari.") }

    /// Lo stato deciso dal segno di pluginkit («+» attiva, «-» disattivata).
    static func status(election: Character?) -> ExtensionItem.Status {
        if election == Character("+") { return .active }
        if election == Character("-") { return .inactive }
        return .automatic
    }

    /// Le estensioni attivate o spente dentro Safari (identificativo → attiva), lette dai suoi file.
    /// Serve l'Accesso completo al disco; se non si riesce a leggere, il dizionario resta vuoto.
    static func safariEnabledStates(home: String) -> [String: Bool] {
        var out: [String: Bool] = [:]
        let base = home + "/Library/Containers/com.apple.Safari/Data/Library/Safari"
        for file in ["/WebExtensions/Extensions.plist", "/AppExtensions/Extensions.plist"] {
            guard let data = FileManager.default.contents(atPath: base + file),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            else { continue }
            for (key, value) in plist {
                guard let enabled = (value as? [String: Any])?["Enabled"] as? Bool else { continue }
                // Le chiavi sono «identificativo (TEAMID)».
                let id = key.split(separator: " ").first.map(String.init) ?? key
                out[id] = enabled
            }
        }
        return out
    }

    static func item(for entry: PluginKitEntry, safariState: [String: Bool] = [:]) -> ExtensionItem {
        let safari = isSafari(sdk: entry.sdk)
        var state = Self.status(election: entry.election)
        // Se è stata disattivata da qui («-») resta «disattivata»; altrimenti per Safari vale ciò che dice Safari.
        if safari, state != .inactive, let enabled = safariState[entry.id] {
            state = enabled ? .active : .inactive
        }
        let name = entry.displayName ?? entry.shortName ?? entry.parentName ?? entry.id
        let container = entry.parentName
            ?? entry.parentBundle.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
            ?? "—"
        let signature = entry.path.map { SecurityAudit.signature(of: $0).shortLabel } ?? L("non verificabile")
        return ExtensionItem(id: "pk:\(entry.id)|\(entry.path ?? "")", kind: safari ? .safari : .app, name: name,
                             container: container, type: typeLabel(sdk: entry.sdk), signature: signature,
                             status: state, path: entry.path, action: .pluginKit(id: entry.id))
    }

    // MARK: - Estensioni di sistema

    struct SystemExtensionEntry: Equatable, Sendable {
        var category: String
        var enabled: Bool
        var active: Bool
        var teamID: String
        var bundleID: String
        var name: String
        var state: String
    }

    /// Legge «systemextensionsctl list»: righe con colonne separate da tabulazione
    /// (attiva, in uso, team, identificativo (versione), nome, [stato]) sotto righe «--- categoria».
    static func parseSystemExtensions(_ output: String) -> [SystemExtensionEntry] {
        var out: [SystemExtensionEntry] = []
        var category = ""
        for raw in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(raw)
            if line.hasPrefix("--- ") {
                // Dopo il nome macOS può aggiungere una spiegazione tra parentesi: conta solo la prima parola.
                category = line.dropFirst(4).split(separator: " ").first.map(String.init) ?? ""
                continue
            }
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard cols.count >= 6, cols[0] != "enabled" else { continue }
            let bundleID = cols[3].split(separator: " ").first.map(String.init) ?? cols[3]
            guard bundleID.contains("."), !cols[2].isEmpty else { continue }
            out.append(SystemExtensionEntry(category: category, enabled: cols[0] == "*", active: cols[1] == "*",
                                            teamID: cols[2], bundleID: bundleID, name: cols[4],
                                            state: cols[5].trimmingCharacters(in: CharacterSet(charactersIn: "[]"))))
        }
        return out
    }

    static func systemExtensionType(_ category: String) -> String {
        if category.contains("network_extension") { return L("Rete (VPN, filtro, firewall)") }
        if category.contains("endpoint_security") { return L("Sicurezza (antivirus, controllo)") }
        if category.contains("driver_extension") { return L("Driver di un dispositivo") }
        return category.isEmpty ? L("Estensione di sistema") : L("Estensione di sistema (\(category))")
    }

    static func item(for entry: SystemExtensionEntry) -> ExtensionItem {
        let waiting = entry.state.contains("waiting") || entry.state.contains("terminated")
        let state: ExtensionItem.Status = entry.enabled && entry.active && !waiting ? .active : .inactive
        return ExtensionItem(id: "sx:\(entry.bundleID)|\(entry.state)", kind: .system,
                             name: entry.name.isEmpty ? entry.bundleID : entry.name, container: entry.bundleID,
                             type: systemExtensionType(entry.category), signature: L("Sviluppatore \(entry.teamID)"),
                             status: state, path: nil,
                             action: .info(hint: L("Si toglie disinstallando l'app che l'ha installata, oppure da Impostazioni di Sistema › Generali › Elementi login ed estensioni.")))
    }

    // MARK: - Browser

    static let browserBundleIDs: [String: String] = [
        "Chrome": "com.google.Chrome",
        "Brave": "com.brave.Browser",
        "Edge": "com.microsoft.edgemac",
        "Vivaldi": "com.vivaldi.Vivaldi",
        "Arc": "company.thebrowser.Browser",
        "Chromium": "org.chromium.Chromium",
        "Firefox": "org.mozilla.firefox",
    ]

    /// La pagina delle estensioni di ogni browser Chromium (per gli altri «chrome://extensions»).
    static let extensionPages: [String: String] = [
        "Edge": "edge://extensions",
        "Brave": "brave://extensions",
        "Vivaldi": "vivaldi://extensions",
        "Arc": "arc://extensions",
    ]

    /// Lo stato di un'estensione letto dalle preferenze di un profilo Chromium
    /// (`extensions.settings.<id>`): disattivata se «state» è 0 o se c'è un motivo di disattivazione.
    static func chromiumStatus(id: String, settings: [String: Any]) -> ExtensionItem.Status {
        guard let entry = settings[id] as? [String: Any] else { return .unknown }
        if let reasons = entry["disable_reasons"] as? [Any], !reasons.isEmpty { return .inactive }
        if let reasons = (entry["disable_reasons"] as? NSNumber)?.intValue, reasons != 0 { return .inactive }
        if let state = (entry["state"] as? NSNumber)?.intValue { return state == 0 ? .inactive : .active }
        return .active
    }

    /// Le impostazioni delle estensioni di un profilo Chromium («Secure Preferences» e «Preferences»).
    static func chromiumSettings(profileDir: String) -> [String: Any] {
        var merged: [String: Any] = [:]
        for file in ["Preferences", "Secure Preferences"] {
            guard let data = FileManager.default.contents(atPath: profileDir + "/" + file), data.count < 50_000_000,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let settings = (json["extensions"] as? [String: Any])?["settings"] as? [String: Any] else { continue }
            merged.merge(settings) { _, new in new }
        }
        return merged
    }

    static func chromiumExtensions(home: String) -> [ExtensionItem] {
        let fm = FileManager.default
        var out: [ExtensionItem] = []
        for browser in SecurityAudit.chromiumBrowsers {
            let base = home + "/Library/Application Support/" + browser.folder
            let profiles = ((try? fm.contentsOfDirectory(atPath: base)) ?? [])
                .filter { $0 == "Default" || $0.hasPrefix("Profile ") }.sorted()
            for profile in profiles {
                let root = "\(base)/\(profile)/Extensions"
                let ids = ((try? fm.contentsOfDirectory(atPath: root)) ?? []).sorted()
                    .filter { !$0.hasPrefix(".") && !SecurityAudit.chromeComponentIDs.contains($0) }
                guard !ids.isEmpty else { continue }
                let settings = chromiumSettings(profileDir: "\(base)/\(profile)")
                for id in ids {
                    let versions = (try? fm.contentsOfDirectory(atPath: root + "/" + id)) ?? []
                    guard let version = SecurityAudit.highestVersion(versions) else { continue }
                    let dir = "\(root)/\(id)/\(version)"
                    guard let data = fm.contents(atPath: dir + "/manifest.json"),
                          let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                    let name = SecurityAudit.extensionName(manifest: manifest, versionDir: dir) ?? L("estensione senza nome leggibile")
                    // Una tabella invece di quattro «?:» annidati, lenti da controllare per il compilatore.
                    let address = extensionPages[browser.name] ?? "chrome://extensions"
                    out.append(ExtensionItem(id: "cr:\(root)/\(id)", kind: .browser, name: name,
                                             container: "\(browser.name) (\(profile))", type: L("Estensione del browser"),
                                             signature: L("non applicabile (dal negozio del browser)"),
                                             status: chromiumStatus(id: id, settings: settings), path: "\(root)/\(id)",
                                             action: .browser(name: browser.name,
                                                              bundleID: browserBundleIDs[browser.name] ?? "",
                                                              address: address)))
                }
            }
        }
        return out
    }

    static func firefoxExtensions(home: String) -> [ExtensionItem] {
        let fm = FileManager.default
        let base = home + "/Library/Application Support/Firefox/Profiles"
        var out: [ExtensionItem] = []
        for folder in ((try? fm.contentsOfDirectory(atPath: base)) ?? []).sorted() {
            let file = "\(base)/\(folder)/extensions.json"
            guard let data = fm.contents(atPath: file) else { continue }
            let profile = folder.split(separator: ".", maxSplits: 1).last.map(String.init) ?? folder
            for addon in SecurityAudit.parseFirefoxAddons(data) {
                out.append(ExtensionItem(id: "fx:\(folder)|\(addon.id)", kind: .browser, name: addon.name,
                                         container: "Firefox (\(profile))", type: L("Estensione del browser"),
                                         signature: L("non applicabile (dal negozio del browser)"),
                                         status: addon.active ? .active : .inactive, path: addon.path ?? file,
                                         action: .browser(name: "Firefox", bundleID: browserBundleIDs["Firefox"] ?? "",
                                                          address: "about:addons")))
            }
        }
        return out
    }

    // MARK: - Plugin e pannelli nelle cartelle

    /// Una cartella di plugin: dove si trova, che cosa contiene e con quali estensioni di file.
    struct BundleFolder {
        let folder: String
        let kind: ExtensionItem.Kind
        let extensions: Set<String>
        let type: String
    }

    /// Cartelle dei plugin: quelle dentro la home si possono spostare nel Cestino, le altre sono solo elencate.
    static func bundleFolders(home: String) -> [BundleFolder] {
        let quickLook = L("Plugin di Anteprima rapida"), spotlight = L("Plugin di Spotlight"), pane = L("Pannello delle preferenze")
        return [
            BundleFolder(folder: home + "/Library/QuickLook", kind: .quickLook, extensions: ["qlgenerator"], type: quickLook),
            BundleFolder(folder: "/Library/QuickLook", kind: .quickLook, extensions: ["qlgenerator"], type: quickLook),
            BundleFolder(folder: home + "/Library/Spotlight", kind: .spotlight, extensions: ["mdimporter"], type: spotlight),
            BundleFolder(folder: "/Library/Spotlight", kind: .spotlight, extensions: ["mdimporter"], type: spotlight),
            BundleFolder(folder: home + "/Library/PreferencePanes", kind: .prefPane, extensions: ["prefpane"], type: pane),
            BundleFolder(folder: "/Library/PreferencePanes", kind: .prefPane, extensions: ["prefpane"], type: pane),
            BundleFolder(folder: "/Library/Audio/Plug-Ins/HAL", kind: .audio, extensions: ["driver", "plugin"],
                         type: L("Scheda audio virtuale")),
        ]
    }

    static func bundles(home: String) -> [ExtensionItem] {
        let fm = FileManager.default
        var out: [ExtensionItem] = []
        for place in bundleFolders(home: home) {
            let folder = URL(fileURLWithPath: place.folder)
            let list = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey])) ?? []
            for url in list.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
            where place.extensions.contains(url.pathExtension.lowercased()) {
                let inHome = url.path.hasPrefix(home + "/")
                let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
                let name = (info?["CFBundleDisplayName"] as? String) ?? (info?["CFBundleName"] as? String)
                    ?? url.deletingPathExtension().lastPathComponent
                let action: ExtensionItem.Action = inHome ? .trash(url)
                    : .info(hint: L("È nella Libreria del Mac: per toglierlo serve la password di amministratore. Usa il programma di disinstallazione dell'app che lo ha installato, oppure spostalo nel Cestino dal Finder."))
                out.append(ExtensionItem(id: "bundle:\(url.path)", kind: place.kind, name: name,
                                         container: inHome ? L("la tua Libreria (solo per te)") : L("Libreria del Mac (per tutti gli utenti)"),
                                         type: place.type, signature: SecurityAudit.signature(of: url.path).shortLabel,
                                         status: .active, path: url.path, action: action))
            }
        }
        return out
    }

    // MARK: - Azioni

    public struct ActionResult: Sendable {
        public let ok: Bool
        public let message: String
    }

    /// Disattiva (`enable: false`) o riattiva un'estensione di un'app con «pluginkit -e ignore|use -i <id>».
    /// Non cancella nulla: si annulla con l'azione opposta.
    public static func setEnabled(_ enable: Bool, id: String, name: String) -> ActionResult {
        guard isValidIdentifier(id) else {
            return ActionResult(ok: false, message: L("Identificativo non valido: non è stato eseguito nulla."))
        }
        let r = Shell.run(pluginkit, ["-e", enable ? "use" : "ignore", "-i", id], timeout: 30)
        guard r.ok else {
            let detail = r.output.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200)
            let detailText = String(detail)
            let message: String
            if enable {
                message = detailText.isEmpty ? L("Non è stato possibile riattivare «\(name)».")
                    : L("Non è stato possibile riattivare «\(name)»: \(detailText)")
            } else {
                message = detailText.isEmpty ? L("Non è stato possibile disattivare «\(name)».")
                    : L("Non è stato possibile disattivare «\(name)»: \(detailText)")
            }
            return ActionResult(ok: false, message: message)
        }
        Journal.append(lines: ["ESTENSIONE\t\(id)\t" + (enable ? "riattivata" : "disattivata") + " (pluginkit, reversibile)"])
        return ActionResult(ok: true, message: enable
                            ? L("«\(name)» riattivata.")
                            : L("«\(name)» disattivata. Non è stata cancellata: torna con «Riattiva». Se era aperta, chiudi e riapri l'app che la usa."))
    }
}
#endif
