import Foundation

/// Programmi che macOS avvia da solo (LaunchAgents / LaunchDaemons). Le azioni sono in fondo al file.
public struct StartupItem: Identifiable, Hashable, Sendable {
    public enum Scope: String, Sendable {
        case user = "Utente"
        case allUsersAgent = "Tutti gli utenti"
        case systemDaemon = "Servizio di sistema"
    }
    public let plist: URL
    public let label: String
    /// Il programma che viene eseguito (chiave Program, oppure il primo dei ProgramArguments).
    public let program: String?
    /// Tutti i ProgramArguments, così come sono scritti nel file (il primo è di solito il programma).
    public let arguments: [String]
    public let scope: Scope
    public let runAtLoad: Bool
    /// Stato reale: tiene conto di quello che dice launchctl, non solo del file.
    public let disabled: Bool
    /// Quello che dice la chiave Disabled del file (può essere superato da launchctl).
    public let plistDisabled: Bool
    public var id: URL { plist }

    public init(plist: URL, label: String, program: String?, arguments: [String] = [], scope: Scope,
                runAtLoad: Bool, disabled: Bool, plistDisabled: Bool? = nil) {
        self.plist = plist
        self.label = label
        self.program = program
        self.arguments = arguments
        self.scope = scope
        self.runAtLoad = runAtLoad
        self.disabled = disabled
        self.plistDisabled = plistDisabled ?? disabled
    }

    /// Vero se il programma è un interprete di comandi (sh, python, osascript…): conta quello che gli si fa eseguire.
    public var isInterpreter: Bool {
        guard let program else { return false }
        return StartupItems.isInterpreter(program)
    }

    /// Se il programma è un interprete, lo script che esegue (il primo argomento che è un file esistente).
    public var target: String? {
        guard let program else { return nil }
        return StartupItems.scriptTarget(program: program, arguments: arguments)
    }

    /// Vero se i comandi sono scritti direttamente tra gli argomenti (sh -c "…", osascript -e "…").
    public var inlineCode: Bool {
        guard let program else { return false }
        return StartupItems.hasInlineCode(program: program, arguments: arguments)
    }

    /// La riga di comando completa, su una sola riga e accorciata.
    public func commandLine(limit: Int = 200) -> String {
        var parts = Array(arguments.dropFirst())
        if let first = program ?? arguments.first { parts.insert(first, at: 0) }
        let joined = parts.joined(separator: " ")
        let oneLine = joined.split(whereSeparator: { $0.isNewline }).joined(separator: " ")
        guard limit > 0, oneLine.count > limit else { return oneLine }
        return String(oneLine.prefix(limit)) + "…"
    }
}

public enum StartupItems {
    /// - Parameter realState: se vero (su Mac) chiede a launchctl quali elementi sono davvero disattivati.
    public static func list(home: String = NSHomeDirectory(), realState: Bool = true) -> [StartupItem] {
        let sources: [(String, StartupItem.Scope)] = [
            (home + "/Library/LaunchAgents", .user),
            ("/Library/LaunchAgents", .allUsersAgent),
            ("/Library/LaunchDaemons", .systemDaemon),
        ]
        var gui: [String: Bool] = [:]
        var system: [String: Bool] = [:]
        #if os(macOS)
        if realState {
            gui = disabledOverrides(domain: "gui/\(getuid())")
            system = disabledOverrides(domain: "system")
        }
        #endif
        var out: [StartupItem] = []
        for (dir, scope) in sources {
            let urls = (try? FileManager.default.contentsOfDirectory(
                at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)) ?? []
            for url in urls where url.pathExtension == "plist" {
                guard let data = try? Data(contentsOf: url),
                      let dict = try? PropertyListSerialization.propertyList(from: data, format: nil)
                        as? [String: Any] else { continue }
                let arguments = (dict["ProgramArguments"] as? [Any] ?? []).compactMap { $0 as? String }
                let program = dict["Program"] as? String ?? arguments.first
                let label = dict["Label"] as? String ?? url.deletingPathExtension().lastPathComponent
                let plistDisabled = dict["Disabled"] as? Bool ?? false
                out.append(StartupItem(plist: url, label: label, program: program,
                                       arguments: arguments.isEmpty ? (program.map { [$0] } ?? []) : arguments,
                                       scope: scope,
                                       runAtLoad: dict["RunAtLoad"] as? Bool ?? false,
                                       disabled: effectiveDisabled(label: label, plistDisabled: plistDisabled,
                                                                   gui: gui, system: system),
                                       plistDisabled: plistDisabled))
            }
        }
        return out.sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
    }

    // MARK: - Interpreti e script

    /// Interpreti il cui nome può finire con un numero di versione (python3.12, perl5.34…).
    static let versionedInterpreters = ["python", "pythonw", "perl", "ruby", "node"]
    static let plainInterpreters: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "csh", "tcsh", "fish",
                                                 "osascript", "env", "php", "tclsh", "deno", "bun"]

    /// Vero se il percorso è un interprete di comandi o di script.
    public static func isInterpreter(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        if plainInterpreters.contains(name) { return true }
        for base in versionedInterpreters where name.hasPrefix(base) {
            let rest = name.dropFirst(base.count)
            if rest.allSatisfy({ $0.isNumber || $0 == "." }) { return true }
        }
        return false
    }

    static func isRegularFile(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    /// Lo script eseguito da un interprete: il primo argomento successivo che è un file esistente.
    /// Guarda anche dentro gli argomenti con spazi (sh -c "/percorso/script.sh --opzione").
    public static func scriptTarget(program: String, arguments: [String]) -> String? {
        guard isInterpreter(program) else { return nil }
        for argument in arguments.dropFirst() {
            var candidates = [argument]
            if argument.contains(where: { $0.isWhitespace }) {
                candidates += argument.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            }
            for candidate in candidates
            where candidate.hasPrefix("/") && !isInterpreter(candidate) && isRegularFile(candidate) {
                return candidate
            }
        }
        return nil
    }

    /// Vero se a un interprete vengono passati i comandi direttamente (-c, -e, anche uniti come -lc).
    public static func hasInlineCode(program: String, arguments: [String]) -> Bool {
        guard isInterpreter(program) else { return false }
        return arguments.dropFirst().contains { argument in
            if argument == "--eval" || argument == "--command" { return true }
            guard argument.hasPrefix("-"), !argument.hasPrefix("--"), argument.count >= 2, argument.count <= 4,
                  let last = argument.last else { return false }
            return last == "c" || last == "e"
        }
    }

    // MARK: - Stato reale (launchctl)

    /// Legge l'output di `launchctl print-disabled`: etichetta → vero se disattivato.
    /// Gestisce i due formati: `"etichetta" => true/false` e `"etichetta" => disabled/enabled`.
    public static func parseDisabled(_ output: String) -> [String: Bool] {
        var out: [String: Bool] = [:]
        for line in output.split(whereSeparator: { $0.isNewline }) {
            let parts = String(line).components(separatedBy: "=>")
            guard parts.count == 2 else { continue }
            let label = parts[0].trimmingCharacters(in: CharacterSet(charactersIn: "\" \t"))
            let value = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: " \t,;")).lowercased()
            guard !label.isEmpty else { continue }
            switch value {
            case "true", "disabled": out[label] = true
            case "false", "enabled": out[label] = false
            default: continue
            }
        }
        return out
    }

    /// Combina il file e launchctl: disattivato se uno dei due ambiti lo dice; se launchctl dice
    /// esplicitamente «attivo» vince sul file; se launchctl non dice nulla vale la chiave Disabled.
    public static func effectiveDisabled(label: String, plistDisabled: Bool,
                                         gui: [String: Bool], system: [String: Bool]) -> Bool {
        if gui[label] == true || system[label] == true { return true }
        if gui[label] == false || system[label] == false { return false }
        return plistDisabled
    }

    #if os(macOS)
    /// Quello che launchctl sa di un ambito ("gui/<uid>" oppure "system"): etichetta → vero se disattivato.
    public static func disabledOverrides(domain: String) -> [String: Bool] {
        parseDisabled(Shell.run("/bin/launchctl", ["print-disabled", domain]).output)
    }
    #endif
}

// MARK: - Azioni: disattiva, riattiva, scarica
//
// Disattivare o riattivare un elemento non passa dal Cestino: è un'«eccezione dichiarata».
// Chi chiama deve chiedere conferma e scrivere l'esito nel registro (vedi `StartupItems.journalLine`).

public enum StartupAction: String, Sendable {
    /// Ferma l'elemento e dice a macOS di non avviarlo più.
    case disable
    /// Toglie il blocco e lo fa ripartire.
    case enable
    /// Lo ferma soltanto (prima di spostare il suo file nel Cestino).
    case unload
}

public enum StartupActionError: Error, LocalizedError, Equatable {
    case invalidLabel(String)
    case invalidPlistPath(String)

    public var errorDescription: String? {
        switch self {
        case .invalidLabel:
            return L("Il nome di questo elemento contiene caratteri insoliti: per prudenza OmniTools non lo passa ai comandi di sistema.")
        case .invalidPlistPath:
            return L("Il file di questo elemento ha un nome o una posizione insoliti: per prudenza OmniTools non lo passa ai comandi di sistema.")
        }
    }
}

/// I comandi `launchctl` da eseguire per un'azione, già controllati.
public struct StartupCommandPlan: Equatable, Sendable {
    public struct Step: Equatable, Sendable {
        /// Gli argomenti di launchctl (senza il programma).
        public let arguments: [String]
        /// Se falso, un errore non conta (es. fermare un elemento che non era in funzione).
        public let required: Bool
    }

    public let action: StartupAction
    /// «gui/<utente>/<etichetta>» oppure «system/<etichetta>».
    public let target: String
    /// Vero per i servizi di sistema: serve la password di amministratore.
    public let needsAdmin: Bool
    public let steps: [Step]

    /// Il comando unico da eseguire con i privilegi di amministratore.
    /// Ogni parola viene ricontrollata: se una sola non è sicura, niente comando.
    public var adminCommand: String? {
        var parts: [String] = []
        for step in steps {
            guard !step.arguments.isEmpty,
                  step.arguments.allSatisfy({ StartupItems.isSafeShellToken($0) }) else { return nil }
            let command = ([StartupItems.launchctlPath] + step.arguments).joined(separator: " ")
            parts.append(step.required ? command : "(" + command + " || true)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " && ")
    }
}

/// Esito di un'azione su un elemento di avvio.
public struct StartupActionOutcome: Sendable {
    public let ok: Bool
    /// L'utente ha annullato la richiesta della password.
    public let cancelled: Bool
    public let output: String

    public init(ok: Bool, cancelled: Bool = false, output: String = "") {
        self.ok = ok
        self.cancelled = cancelled
        self.output = output
    }
}

/// Nome e descrizione semplice di un elemento di avvio conosciuto.
public struct KnownStartupLabel: Equatable, Sendable {
    public let owner: String
    public let description: String

    public init(owner: String, description: String) {
        self.owner = owner
        self.description = description
    }
}

/// Un'app che porta con sé elementi di login o servizi (quelli «moderni», che non hanno un file
/// nelle cartelle LaunchAgents: si gestiscono da Impostazioni di Sistema).
public struct AppLoginHelpers: Identifiable, Hashable, Sendable {
    public let app: URL
    public let name: String
    /// Le piccole app dentro Contents/Library/LoginItems.
    public let loginItems: [String]
    /// I file dentro Contents/Library/LaunchAgents e LaunchDaemons.
    public let services: [String]
    public var id: URL { app }

    public init(app: URL, name: String, loginItems: [String], services: [String]) {
        self.app = app
        self.name = name
        self.loginItems = loginItems
        self.services = services
    }
}

extension StartupItem {
    /// Vero se il programma indicato (con percorso completo) non esiste più: di solito è il resto
    /// di un'app disinstallata.
    public var programMissing: Bool {
        guard let program, program.hasPrefix("/") else { return false }
        return !FileManager.default.fileExists(atPath: program)
    }
}

extension StartupItems {
    static let launchctlPath = "/bin/launchctl"

    private static func isPlainASCII(_ scalar: Unicode.Scalar, extra: String) -> Bool {
        switch scalar.value {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: return true
        default: return extra.unicodeScalars.contains(scalar)
        }
    }

    /// Equivale a `^[A-Za-z0-9._-]+$`, ma controllato carattere per carattere: così non passano
    /// né un «a capo» finale né cifre o lettere di altri alfabeti.
    public static func isValidLabel(_ label: String) -> Bool {
        let scalars = label.unicodeScalars
        guard !scalars.isEmpty, scalars.count <= 255 else { return false }
        return scalars.allSatisfy { isPlainASCII($0, extra: "._-") }
    }

    /// Un file di servizio in /Library/LaunchDaemons o /Library/LaunchAgents con un nome semplice
    /// (equivale a `^/Library/Launch(Agents|Daemons)/[A-Za-z0-9._-]+\.plist$`).
    public static func isValidSystemPlistPath(_ path: String) -> Bool {
        for folder in ["/Library/LaunchDaemons/", "/Library/LaunchAgents/"] where path.hasPrefix(folder) {
            let name = String(path.dropFirst(folder.count))
            return name.hasSuffix(".plist") && name.count > ".plist".count
                && !name.hasPrefix(".") && isValidLabel(name)
        }
        return false
    }

    /// Una parola che si può scrivere in un comando senza virgolette: lettere, cifre e «. _ / -».
    static func isSafeShellToken(_ token: String) -> Bool {
        let scalars = token.unicodeScalars
        guard let first = scalars.first, first != "-", scalars.count <= 1024 else { return false }
        return scalars.allSatisfy { isPlainASCII($0, extra: "._/-") }
    }

    /// I comandi per disattivare, riattivare o fermare un elemento.
    /// Gli elementi dell'utente e quelli «per tutti gli utenti» (/Library/LaunchAgents) girano
    /// nella sessione dell'utente (`gui/<uid>`) e non chiedono la password; i servizi di sistema
    /// (/Library/LaunchDaemons) stanno in `system` e la chiedono.
    public static func launchctlPlan(for item: StartupItem, action: StartupAction,
                                     uid: UInt32) throws -> StartupCommandPlan {
        guard isValidLabel(item.label) else { throw StartupActionError.invalidLabel(item.label) }
        let admin = item.scope == .systemDaemon
        let path = item.plist.path
        if admin, !isValidSystemPlistPath(path) { throw StartupActionError.invalidPlistPath(path) }
        let domain = admin ? "system" : "gui/\(uid)"
        let target = domain + "/" + item.label
        let steps: [StartupCommandPlan.Step]
        switch action {
        case .disable:
            steps = [.init(arguments: ["bootout", target], required: false),
                     .init(arguments: ["disable", target], required: true)]
        case .enable:
            steps = [.init(arguments: ["enable", target], required: true),
                     .init(arguments: ["bootstrap", domain, path], required: false)]
        case .unload:
            steps = [.init(arguments: ["bootout", target], required: false)]
        }
        return StartupCommandPlan(action: action, target: target, needsAdmin: admin, steps: steps)
    }

    /// La riga da scrivere nel registro per un'azione che non passa dal Cestino.
    public static func journalLine(_ plan: StartupCommandPlan, outcome: StartupActionOutcome) -> String {
        let what: String
        switch plan.action {
        case .disable: what = "disattivato"
        case .enable: what = "riattivato"
        case .unload: what = "fermato"
        }
        let result = outcome.cancelled ? "annullato" : outcome.ok ? "riuscito" : "non riuscito"
        return "ECCEZIONE\tAvvio e sfondo (launchctl)\t\(what)\t\(plan.target)\t\(result)"
    }

    #if os(macOS)
    /// Esegue i comandi che non chiedono la password. Quelli dei servizi di sistema vanno
    /// eseguiti con `AdminShell.run(plan.adminCommand)`.
    public static func run(_ plan: StartupCommandPlan) -> StartupActionOutcome {
        guard !plan.needsAdmin else {
            return StartupActionOutcome(ok: false, output: L("Serve la password di amministratore."))
        }
        for step in plan.steps {
            let result = Shell.run(launchctlPath, step.arguments, timeout: 30)
            if step.required && !result.ok {
                return StartupActionOutcome(ok: false,
                                            output: result.output.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        return StartupActionOutcome(ok: true)
    }
    #endif

    // MARK: - Etichette leggibili

    /// Se il percorso sta dentro un'app, il percorso dell'app (la più esterna).
    public static func owningApp(of path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        var built = ""
        for component in path.split(separator: "/") {
            built += "/" + String(component)
            if component.lowercased().hasSuffix(".app") && component.count > 4 { return built }
        }
        return nil
    }

    /// Elementi molto diffusi: inizio dell'etichetta (minuscolo) → chi è e cosa fa.
    static let knownLabels: [(prefixes: [String], owner: String, description: String)] = [
        (["com.google.keystone", "com.google.googleupdater"], "Google", L("Aggiornamento automatico di Google")),
        (["com.microsoft.update", "com.microsoft.autoupdate"], "Microsoft", L("Aggiornamento automatico di Microsoft")),
        (["com.microsoft.onedrive"], "OneDrive", L("Servizio di OneDrive")),
        (["com.microsoft.teams"], "Microsoft Teams", L("Servizio di Microsoft Teams")),
        (["com.microsoft.office.licensing"], "Microsoft Office", L("Licenza di Microsoft Office")),
        (["com.microsoft.edgeupdater", "com.microsoft.edgemac"], "Microsoft Edge", L("Aggiornamento automatico di Microsoft Edge")),
        (["com.adobe.armdc", "com.adobe.arm"], "Adobe", L("Aggiornamento automatico di Adobe Acrobat")),
        (["com.adobe.agsservice", "com.adobe.gc."], "Adobe", L("Controllo delle licenze di Adobe")),
        (["com.adobe."], "Adobe", L("Servizio di Adobe")),
        (["us.zoom."], "Zoom", L("Servizio di Zoom")),
        (["com.dropbox."], "Dropbox", L("Servizio di Dropbox")),
        (["com.docker."], "Docker", L("Servizio di Docker")),
        (["com.ollama", "ollama"], "Ollama", L("Servizio di Ollama (modelli AI in locale)")),
        (["com.spotify."], "Spotify", L("Servizio di Spotify")),
        (["com.valvesoftware.steam"], "Steam", L("Servizio di Steam")),
        (["com.teamviewer."], "TeamViewer", L("Servizio di TeamViewer (controllo remoto)")),
        (["com.anydesk.", "com.philandro.anydesk"], "AnyDesk", L("Servizio di AnyDesk (controllo remoto)")),
        (["com.jetbrains.toolbox"], "JetBrains", L("Servizio di JetBrains Toolbox")),
        (["com.oracle.java"], "Java", L("Aggiornamento automatico di Java")),
        (["org.virtualbox."], "VirtualBox", L("Servizio di VirtualBox")),
        (["com.vmware."], "VMware", L("Servizio di VMware")),
        (["com.parallels."], "Parallels", L("Servizio di Parallels")),
        (["com.logi.", "com.logitech."], "Logitech", L("Servizio di Logitech (mouse e tastiere)")),
        (["com.wacom."], "Wacom", L("Servizio della tavoletta Wacom")),
        (["com.backblaze."], "Backblaze", L("Backup di Backblaze")),
        (["com.malwarebytes."], "Malwarebytes", L("Protezione di Malwarebytes")),
        (["at.obdev.littlesnitch"], "Little Snitch", L("Servizio di Little Snitch")),
        (["com.cisco."], "Cisco", L("Servizio di Cisco (VPN o Webex)")),
        (["com.tailscale.", "io.tailscale."], "Tailscale", L("Servizio di Tailscale (VPN)")),
        (["com.nordvpn."], "NordVPN", L("Servizio di NordVPN")),
        (["com.1password.", "com.agilebits."], "1Password", L("Servizio di 1Password")),
        (["com.bjango.istatmenus"], "iStat Menus", L("Servizio di iStat Menus")),
        (["com.setapp."], "Setapp", L("Servizio di Setapp")),
        (["com.grammarly."], "Grammarly", L("Servizio di Grammarly")),
        (["com.epson."], "Epson", L("Servizio della stampante o dello scanner Epson")),
        (["com.hp."], "HP", L("Servizio della stampante HP")),
        (["com.canon."], "Canon", L("Servizio della stampante o dello scanner Canon")),
        (["com.brother."], "Brother", L("Servizio della stampante Brother")),
        (["org.xquartz.", "org.macosforge.xquartz"], "XQuartz", L("Servizio di XQuartz")),
        (["com.github.github"], "GitHub Desktop", L("Servizio di GitHub Desktop")),
        (["app.omnitools."], "OmniTools", L("OmniTools (questa app)")),
        (["com.apple."], "Apple", L("Servizio di Apple")),
    ]

    /// Chi è e cosa fa un elemento conosciuto, se lo riconosciamo dall'etichetta.
    public static func knownLabel(_ label: String) -> KnownStartupLabel? {
        let lower = label.lowercased()
        let homebrew = "homebrew.mxcl."
        if lower.hasPrefix(homebrew) {
            let formula = String(label.dropFirst(homebrew.count))
            return KnownStartupLabel(owner: "Homebrew",
                                     description: formula.isEmpty ? L("Servizio avviato con Homebrew")
                                                                  : L("Servizio «\(formula)» avviato con Homebrew"))
        }
        for entry in knownLabels where entry.prefixes.contains(where: { lower.hasPrefix($0) }) {
            return KnownStartupLabel(owner: entry.owner, description: entry.description)
        }
        return nil
    }

    // MARK: - Elementi di login dentro le app

    #if os(macOS)
    /// Comando fisso che fa elencare a macOS TUTTI gli elementi di login e in background che conosce.
    /// Legge soltanto, ma macOS lo permette solo all'amministratore: si esegue con `AdminShell.run`.
    public static let backgroundItemsDumpCommand = "/usr/bin/sfltool dumpbtm"

    /// Vero se su questo Mac c'è il programma che produce l'elenco completo.
    public static var backgroundItemsDumpAvailable: Bool {
        FileManager.default.isExecutableFile(atPath: "/usr/bin/sfltool")
    }

    /// Le app in /Applications e ~/Applications che contengono elementi di login o servizi propri.
    public static func appsWithLoginHelpers(home: String = NSHomeDirectory()) -> [AppLoginHelpers] {
        let fm = FileManager.default
        func names(_ folder: URL, ext: String) -> [String] {
            ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? [])
                .filter { ($0 as NSString).pathExtension.lowercased() == ext }
                .map { ($0 as NSString).deletingPathExtension }
                .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        }
        var out: [AppLoginHelpers] = []
        for folder in AppUninstaller.appFolders(home: home) {
            for app in AppUninstaller.appBundles(in: folder) {
                let library = app.appendingPathComponent("Contents/Library")
                let loginItems = names(library.appendingPathComponent("LoginItems"), ext: "app")
                let services = names(library.appendingPathComponent("LaunchAgents"), ext: "plist")
                    + names(library.appendingPathComponent("LaunchDaemons"), ext: "plist")
                guard !loginItems.isEmpty || !services.isEmpty else { continue }
                out.append(AppLoginHelpers(app: app, name: app.deletingPathExtension().lastPathComponent,
                                           loginItems: loginItems, services: services))
            }
        }
        return out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
    #endif
}
