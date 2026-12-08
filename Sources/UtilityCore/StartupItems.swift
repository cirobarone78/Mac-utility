import Foundation

/// Programmi che macOS avvia da solo (LaunchAgents / LaunchDaemons). Solo lettura per ora.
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
