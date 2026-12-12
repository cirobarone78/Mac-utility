#if os(macOS)
import Foundation

/// Esito di un comando di manutenzione.
public struct MaintenanceOutcome: Sendable {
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

/// Esegue un comando con i privilegi di amministratore: macOS mostra la sua finestra della password.
///
/// Il comando deve essere composto SOLO da stringhe fisse o da valori già controllati carattere
/// per carattere (vedi `StartupItems.isValidLabel`, `SystemMaintenance.isValidSnapshotDate`):
/// mai da testo scritto dall'utente o letto da un file.
public enum AdminShell {
    /// Il testo AppleScript che esegue il comando. Nil se il comando contiene caratteri di controllo
    /// (un «a capo» permetterebbe di aggiungere altri comandi).
    static func scriptSource(for command: String) -> String? {
        guard !command.isEmpty,
              !command.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return nil }
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "do shell script \"\(escaped)\" with administrator privileges"
    }

    /// Va chiamato sul thread principale: NSAppleScript non si può usare da più thread.
    /// Finché il comando non finisce la finestra resta ferma: mostrare prima un indicatore.
    @MainActor
    public static func run(_ command: String) -> MaintenanceOutcome {
        guard let source = scriptSource(for: command), let script = NSAppleScript(source: source) else {
            return MaintenanceOutcome(ok: false, output: L("Comando non valido."))
        }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if let error {
            let code = error[NSAppleScript.errorNumber] as? Int ?? 0
            let message = error[NSAppleScript.errorMessage] as? String ?? L("errore sconosciuto")
            // -128 = l'utente ha premuto «Annulla» nella finestra della password.
            return MaintenanceOutcome(ok: false, cancelled: code == -128, output: message)
        }
        return MaintenanceOutcome(ok: true, output: result.stringValue ?? "")
    }
}

/// Un'operazione di manutenzione, con le spiegazioni da mostrare.
public struct MaintenanceTask: Identifiable, Hashable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case flushDNS, reindexSpotlight, rebuildOpenWith, verifyDisk, restartDock, restartFinder, rebuildFontCache
    }

    public let kind: Kind
    public let title: String
    public let icon: String
    /// Che cosa fa, in parole semplici.
    public let explanation: String
    /// Quando ha senso usarla.
    public let whenUseful: String
    /// Quanto dura.
    public let duration: String
    public let needsAdmin: Bool
    /// Effetti da conoscere prima di confermare.
    public let warning: String?
    /// Che cosa dire quando è andata bene.
    public let doneMessage: String
    public var id: String { kind.rawValue }

    public init(kind: Kind, title: String, icon: String, explanation: String, whenUseful: String,
                duration: String, needsAdmin: Bool, warning: String? = nil, doneMessage: String) {
        self.kind = kind
        self.title = title
        self.icon = icon
        self.explanation = explanation
        self.whenUseful = whenUseful
        self.duration = duration
        self.needsAdmin = needsAdmin
        self.warning = warning
        self.doneMessage = doneMessage
    }
}

/// Un'istantanea locale di Time Machine (una «fotografia» del disco tenuta sul Mac stesso).
public struct LocalSnapshot: Identifiable, Hashable, Sendable {
    /// La data come la scrive tmutil: «2024-05-01-101530».
    public let stamp: String
    public var id: String { stamp }
    /// Il nome completo dell'istantanea.
    public var name: String { "com.apple.TimeMachine.\(stamp).local" }

    public init(stamp: String) { self.stamp = stamp }

    /// La data leggibile, se la sigla è una data vera.
    public var date: Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.date(from: stamp)
    }
}

/// Manutenzione di sistema «alla OnyX». Nessuna di queste operazioni passa dal Cestino: sono tutte
/// «eccezioni dichiarate», da confermare una per una e da scrivere nel registro (`record`).
public enum SystemMaintenance {
    static let lsregisterPath = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

    /// Un programma con i suoi argomenti (per le operazioni senza password).
    struct Invocation: Equatable {
        let path: String
        let arguments: [String]
        let timeout: TimeInterval
    }

    static let allTasks: [MaintenanceTask] = [
        MaintenanceTask(
            kind: .flushDNS, title: L("Svuota la cache DNS"), icon: "network",
            explanation: L("Il Mac ricorda per un po' l'indirizzo dei siti che visiti. Questa operazione gli fa dimenticare quegli appunti, così li chiede di nuovo a internet."),
            whenUseful: L("Un sito non si apre o porta alla pagina sbagliata, mentre su un altro dispositivo funziona."),
            duration: L("Un secondo."), needsAdmin: true,
            doneMessage: L("Cache DNS svuotata. Riprova ad aprire il sito.")),
        MaintenanceTask(
            kind: .reindexSpotlight, title: L("Reindicizza Spotlight"), icon: "magnifyingglass",
            explanation: L("Cancella l'indice della ricerca del Mac e lo fa ricostruire da capo."),
            whenUseful: L("La ricerca (Spotlight, Finder, Mail) non trova file che sai di avere."),
            duration: L("Il comando dura un attimo; la ricostruzione continua da sola per qualche ora."), needsAdmin: true,
            warning: L("Per qualche ora la ricerca sarà incompleta e il Mac lavorerà di più (ventole, batteria)."),
            doneMessage: L("Indice cancellato: macOS lo sta ricostruendo. Per qualche ora la ricerca sarà incompleta.")),
        MaintenanceTask(
            kind: .rebuildOpenWith, title: L("Ricostruisci il menu «Apri con»"), icon: "list.bullet.rectangle",
            explanation: L("Fa rifare a macOS l'elenco delle app e dei tipi di file che sanno aprire."),
            whenUseful: L("Nel menu «Apri con» ci sono app doppie o app che hai già eliminato, oppure le icone dei file sono sbagliate."),
            duration: L("Da qualche secondo a un paio di minuti."), needsAdmin: false,
            warning: L("macOS può chiederti di nuovo conferma la prima volta che apri alcune app. Per vedere il menu aggiornato riavvia il Finder."),
            doneMessage: L("Elenco ricostruito. Se il menu non cambia subito, riavvia il Finder qui sotto.")),
        MaintenanceTask(
            kind: .verifyDisk, title: L("Verifica il disco"), icon: "internaldrive",
            explanation: L("Controlla che la struttura del disco di avvio sia in ordine. Controlla soltanto: non modifica nulla."),
            whenUseful: L("Il Mac si blocca, alcuni file risultano danneggiati o dopo uno spegnimento improvviso."),
            duration: L("Di solito qualche minuto."), needsAdmin: false,
            warning: L("Durante il controllo il Mac può rallentare o sembrare fermo per qualche istante."),
            doneMessage: L("Controllo finito: il disco risulta in ordine.")),
        MaintenanceTask(
            kind: .restartDock, title: L("Riavvia il Dock"), icon: "dock.rectangle",
            explanation: L("Chiude il Dock; macOS lo riapre da solo in un attimo. Riparte anche Mission Control."),
            whenUseful: L("Il Dock è bloccato, mancano icone o le finestre in Mission Control si vedono male."),
            duration: L("Un paio di secondi."), needsAdmin: false,
            warning: L("Le finestre ridotte a icona tornano al loro posto; le app restano aperte."),
            doneMessage: L("Dock riavviato.")),
        MaintenanceTask(
            kind: .restartFinder, title: L("Riavvia il Finder"), icon: "macwindow",
            explanation: L("Chiude il Finder; macOS lo riapre da solo."),
            whenUseful: L("Il Finder è lento o bloccato, oppure la Scrivania non si aggiorna."),
            duration: L("Un paio di secondi."), needsAdmin: false,
            warning: L("Se il Finder sta copiando o spostando file, l'operazione viene interrotta: aspetta che finisca."),
            doneMessage: L("Finder riavviato.")),
        MaintenanceTask(
            kind: .rebuildFontCache, title: L("Ricostruisci la cache dei font"), icon: "textformat",
            explanation: L("Cancella gli appunti che macOS tiene sui caratteri del tuo utente. I font non vengono toccati."),
            whenUseful: L("Testi con caratteri sbagliati o illeggibili, oppure font che non compaiono nelle app."),
            duration: L("Un secondo, poi serve un riavvio del Mac."), needsAdmin: false,
            warning: L("Ha effetto solo dopo aver riavviato il Mac. Il primo avvio può essere un po' più lento."),
            doneMessage: L("Cache dei font cancellata. Riavvia il Mac per completare.")),
    ]

    /// Le operazioni disponibili su questo Mac: quelle il cui programma non esiste vengono nascoste.
    public static func availableTasks(fileExists: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) })
        -> [MaintenanceTask] {
        allTasks.filter { task in programs(for: task.kind).allSatisfy(fileExists) }
    }

    /// I programmi che un'operazione usa.
    static func programs(for kind: MaintenanceTask.Kind) -> [String] {
        switch kind {
        case .flushDNS: return ["/usr/bin/dscacheutil", "/usr/bin/killall"]
        case .reindexSpotlight: return ["/usr/bin/mdutil"]
        case .rebuildOpenWith: return [lsregisterPath]
        case .verifyDisk: return ["/usr/sbin/diskutil"]
        case .restartDock, .restartFinder: return ["/usr/bin/killall"]
        case .rebuildFontCache: return ["/usr/bin/atsutil"]
        }
    }

    /// Il comando (fisso) delle operazioni che chiedono la password. Nil per le altre.
    public static func adminCommand(for kind: MaintenanceTask.Kind) -> String? {
        switch kind {
        case .flushDNS: return "/usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder"
        case .reindexSpotlight: return "/usr/bin/mdutil -E /"
        default: return nil
        }
    }

    /// I comandi (fissi) delle operazioni senza password. Vuoto per le altre.
    static func invocations(for kind: MaintenanceTask.Kind) -> [Invocation] {
        switch kind {
        case .flushDNS, .reindexSpotlight:
            return []
        case .rebuildOpenWith:
            return [Invocation(path: lsregisterPath,
                               arguments: ["-kill", "-r", "-domain", "local", "-domain", "system", "-domain", "user"],
                               timeout: 600)]
        case .verifyDisk:
            return [Invocation(path: "/usr/sbin/diskutil", arguments: ["verifyVolume", "/"], timeout: 3600)]
        case .restartDock:
            return [Invocation(path: "/usr/bin/killall", arguments: ["Dock"], timeout: 20)]
        case .restartFinder:
            return [Invocation(path: "/usr/bin/killall", arguments: ["Finder"], timeout: 20)]
        case .rebuildFontCache:
            return [Invocation(path: "/usr/bin/atsutil", arguments: ["databases", "-removeUser"], timeout: 60)]
        }
    }

    /// Il comando così come verrà eseguito, da mostrare a chi vuole sapere cosa succede.
    public static func commandText(for kind: MaintenanceTask.Kind) -> String {
        if let admin = adminCommand(for: kind) { return admin }
        return invocations(for: kind)
            .map { ([($0.path as NSString).lastPathComponent] + $0.arguments).joined(separator: " ") }
            .joined(separator: "; ")
    }

    /// Esegue un'operazione che non chiede la password. Da chiamare fuori dal thread principale.
    public static func runWithoutPassword(_ kind: MaintenanceTask.Kind) -> MaintenanceOutcome {
        let commands = invocations(for: kind)
        guard !commands.isEmpty else { return MaintenanceOutcome(ok: false, output: L("Serve la password di amministratore.")) }
        var output: [String] = []
        for command in commands {
            let result = Shell.run(command.path, command.arguments, timeout: command.timeout)
            let text = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { output.append(text) }
            if result.timedOut {
                output.append(L("Interrotto: ha superato il tempo massimo."))
                return MaintenanceOutcome(ok: false, output: output.joined(separator: "\n"))
            }
            if result.status == -1 {
                output.append(L("Non è stato possibile avviare il comando."))
                return MaintenanceOutcome(ok: false, output: output.joined(separator: "\n"))
            }
            if !result.ok { return MaintenanceOutcome(ok: false, output: output.joined(separator: "\n")) }
        }
        return MaintenanceOutcome(ok: true, output: output.joined(separator: "\n"))
    }

    /// Le ultime righe di un output lungo (es. il risultato finale della verifica del disco).
    public static func tail(_ output: String, lines: Int = 12) -> String {
        let all = output.split(whereSeparator: { $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return all.suffix(max(1, lines)).joined(separator: "\n")
    }

    // MARK: - Istantanee locali di Time Machine

    static let tmutilPath = "/usr/bin/tmutil"

    /// Vero se su questo Mac c'è tmutil.
    public static var snapshotsSupported: Bool {
        FileManager.default.isExecutableFile(atPath: tmutilPath)
    }

    /// Equivale a `^\d{4}-\d{2}-\d{2}-\d{6}$` con sole cifre 0-9, controllato carattere per
    /// carattere: così non passano né un «a capo» finale né cifre di altri alfabeti.
    public static func isValidSnapshotDate(_ text: String) -> Bool {
        let scalars = Array(text.unicodeScalars)
        guard scalars.count == 17 else { return false }
        for (index, scalar) in scalars.enumerated() {
            if index == 4 || index == 7 || index == 10 {
                if scalar != "-" { return false }
            } else if scalar.value < 0x30 || scalar.value > 0x39 {
                return false
            }
        }
        return true
    }

    /// Legge l'output di `tmutil listlocalsnapshots /` (righe «com.apple.TimeMachine.<data>.local»)
    /// e anche quello di `tmutil listlocalsnapshotdates /` (righe con la sola data).
    /// Restituisce le istantanee dalla più vecchia alla più recente, senza doppioni.
    public static func parseSnapshots(_ output: String) -> [LocalSnapshot] {
        let prefix = "com.apple.TimeMachine."
        var stamps = Set<String>()
        for raw in output.split(whereSeparator: { $0.isNewline }) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let range = line.range(of: prefix) {
                let candidate = String(line[range.upperBound...].prefix(17))
                if isValidSnapshotDate(candidate) { stamps.insert(candidate) }
            } else if isValidSnapshotDate(line) {
                stamps.insert(line)
            }
        }
        return stamps.sorted().map { LocalSnapshot(stamp: $0) }
    }

    /// Le istantanee presenti ora. Non chiede la password. Da chiamare fuori dal thread principale.
    public static func listSnapshots() -> [LocalSnapshot] {
        let names = Shell.run(tmutilPath, ["listlocalsnapshots", "/"], timeout: 60).output
        let dates = Shell.run(tmutilPath, ["listlocalsnapshotdates", "/"], timeout: 60).output
        return parseSnapshots(names + "\n" + dates)
    }

    /// Chiede a macOS di liberare più spazio possibile togliendo le istantanee più vecchie (comando fisso).
    public static let thinSnapshotsCommand = "/usr/bin/tmutil thinlocalsnapshots / 9999999999999 4"

    /// Il comando che elimina un'istantanea. Nil se la data non ha esattamente la forma attesa.
    public static func deleteSnapshotCommand(stamp: String) -> String? {
        guard isValidSnapshotDate(stamp) else { return nil }
        return "/usr/bin/tmutil deletelocalsnapshots " + stamp
    }

    /// Lo spazio che macOS considera «liberabile da solo» sul disco di avvio (istantanee comprese,
    /// ma non solo): è una stima, il valore preciso delle istantanee non si può conoscere.
    public static func reclaimableBytes() -> Int64? {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
        guard let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys),
              let important = values.volumeAvailableCapacityForImportantUsage,
              let free = values.volumeAvailableCapacity else { return nil }
        return max(0, important - Int64(free))
    }

    // MARK: - Registro

    /// La riga del registro per un'operazione di manutenzione.
    static func journalLine(_ what: String, outcome: MaintenanceOutcome) -> String {
        let clean = what.split(whereSeparator: { $0.isNewline || $0 == "\t" }).joined(separator: " ")
        let result = outcome.cancelled ? "annullato" : outcome.ok ? "riuscito" : "non riuscito"
        return "ECCEZIONE\tManutenzione di sistema\t\(clean)\t\(result)"
    }

    /// Scrive nel registro che cosa è stato fatto e com'è andata.
    public static func record(_ what: String, outcome: MaintenanceOutcome) {
        Journal.append(lines: [journalLine(what, outcome: outcome)])
    }
}
#endif
