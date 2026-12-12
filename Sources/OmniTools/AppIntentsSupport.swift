import AppIntents
import Foundation
import UniformTypeIdentifiers
import UtilityCore

// Azioni di OmniTools per Comandi Rapidi e Siri (App Intents).
//
// Comandi Rapidi le vede solo se l'app contiene Contents/Resources/Metadata.appintents, che produce
// la build Xcode (./scripts/build-app.sh). Con `swift build`/`swift run` (e --legacy) questo file
// compila lo stesso, ma le azioni non compaiono: è voluto, non è un errore.
//
// Tutte le azioni girano nel processo dell'app: se OmniTools è chiusa, macOS la avvia, quindi valgono
// i permessi già concessi (Accesso completo al disco ecc.). Nessuna azione pulisce o cancella nulla.
// Titoli e descrizioni devono restare letterali (stringhe fisse nel codice): li legge la build, non l'app.

// MARK: - Analizza il Mac

/// La Pulizia intelligente in sola analisi: punteggio di salute e spazio liberabile, e l'analisi
/// va nello storico come quella fatta dalla finestra. Può durare qualche minuto: da Comandi Rapidi
/// va bene, Siri a voce può smettere di aspettare prima della fine (l'analisi finisce comunque).
struct AnalizzaMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Analizza il Mac"
    static let description = IntentDescription(
        "Esegue l'analisi della Pulizia intelligente (senza pulire nulla), la aggiunge allo storico e dice il punteggio di salute del Mac.")

    // Sul thread principale come l'analisi automatica: l'analisi vera (SmartCareModel.run, nonisolated)
    // gira comunque fuori; qui si leggono solo le preferenze e si aggiorna lo storico.
    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let ui = ModelStore.shared.smartCare
        if AutoReportService.shared.running || ui.phase == .scanning || ui.cleaning {
            throw IntentFailure(message: L("È già in corso un'analisi del Mac: riprova tra qualche minuto."))
        }
        let result = await AutoReportService.scanWithSavedConsents(policy: AppState.shared.policy)
        let snapshot = HealthSnapshot(from: result)
        AutoReportService.recordFullAnalysis(result, snapshot: snapshot)
        let text = IntentTexts.health(snapshot)
        return .result(value: text, dialog: "\(text)")
    }
}

// MARK: - Salva report PDF

/// Stessa analisi e stesso report PDF dell'«Analisi automatica con report», nella stessa cartella
/// (quella scelta lì, altrimenti Documenti › OmniTools › Report). Restituisce il file, così il comando
/// rapido può mandarlo via Mail, AirDrop, ecc. Non cambia la pianificazione dell'analisi automatica.
struct SalvaReportIntent: AppIntent {
    static let title: LocalizedStringResource = "Salva report PDF"
    static let description = IntentDescription(
        "Analizza il Mac (senza pulire nulla) e salva il report PDF sullo stato del Mac nella cartella dei report.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> & ProvidesDialog {
        let service = AutoReportService.shared
        // Confronto con l'analisi di circa un mese prima, o dell'intervallo scelto per l'analisi automatica.
        let days = service.enabled ? service.interval.rawValue : MonthlyCheck.Interval.monthly.rawValue
        let saved: AutoReportService.SavedReport
        do {
            saved = try await service.produceReport(targetDays: days)
        } catch {
            throw IntentFailure(message: error.localizedDescription)
        }
        let folder = Finder.short(saved.url.deletingLastPathComponent())
        var text = L("Report salvato in \(folder).")
        if saved.usedFallback {
            text += " " + L("La cartella scelta non era raggiungibile: ho usato quella predefinita.")
        }
        let file = IntentFile(fileURL: saved.url, filename: saved.url.lastPathComponent, type: .pdf)
        return .result(value: file, dialog: "\(text)")
    }
}

// MARK: - Controlla un link o un testo

/// Lo stesso controllo della sezione «Link e messaggi sospetti» e del menu Servizi: solo sul Mac,
/// senza internet. Restituisce il verdetto in una frase.
struct ControllaLinkIntent: AppIntent {
    static let title: LocalizedStringResource = "Controlla un link o un testo"
    static let description = IntentDescription(
        "Cerca sul Mac, senza internet, i segnali tipici delle truffe in un link o in un messaggio.")

    @Parameter(title: "Testo o link")
    var testo: String

    static var parameterSummary: some ParameterSummary {
        Summary("Controlla \(\.$testo)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        // Stessa preparazione del menu Servizi: spazi tolti, testo lunghissimo accorciato.
        guard let input = ServiceText.prepare([testo]) else {
            throw IntentFailure(message: L("Non c'è niente da controllare: passa un link o il testo del messaggio."))
        }
        let text = IntentTexts.phishing(PhishingCheck.analyze(text: input))
        return .result(value: text, dialog: "\(text)")
    }
}

// MARK: - Spazio libero

/// Lo spazio libero sul disco del Mac (quello della cartella Inizio), come in «Stato del sistema».
struct SpazioLiberoIntent: AppIntent {
    static let title: LocalizedStringResource = "Spazio libero sul Mac"
    static let description = IntentDescription("Dice quanto spazio è libero sul disco del Mac.")

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        guard let disk = SystemMonitor.disk() else {
            throw IntentFailure(message: L("Non riesco a leggere lo spazio del disco."))
        }
        let free = Bytes.format(disk.free), total = Bytes.format(disk.total)
        let text = L("Spazio libero: \(free) su \(total).")
        return .result(value: text, dialog: "\(text)")
    }
}

// MARK: - Apri una sezione

/// Apre OmniTools sulla sezione scelta (come il clic su una notifica).
struct ApriSezioneIntent: AppIntent {
    static let title: LocalizedStringResource = "Apri una sezione di OmniTools"
    static let description = IntentDescription("Apre OmniTools sulla sezione scelta.")
    static let openAppWhenRun: Bool = true

    @Parameter(title: "Sezione")
    var sezione: SezioneOmniTools

    static var parameterSummary: some ParameterSummary {
        Summary("Apri \(\.$sezione)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        NotificationRouter.shared.open(module: sezione.module.rawValue)
        return .result()
    }
}

/// Le sezioni dell'app per Comandi Rapidi. I nomi vanno scritti qui per esteso (la build li legge
/// dal codice) e coincidono con `Module.title`. Se aggiungi un `Module`, aggiungilo anche qui.
enum SezioneOmniTools: String, CaseIterable, AppEnum {
    case dashboard, space, cleanup, duplicates, photos, whatsapp, system, startup, security, organize, assistant, doctor, rename, history, rules
    case uninstall, updates, privacy, backup, virustotal, breaches, phishing
    case network, battery, mediaWatch, vault, maintenance, devtools
    case smartCare, spaceMap, sysMaintenance, extensions, cloudSpace, exposure, guardian, phone, automations
    case disks, mailAttachments, thermal, freeMemory

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Sezione di OmniTools"

    static let caseDisplayRepresentations: [SezioneOmniTools: DisplayRepresentation] = [
        .dashboard: "Panoramica",
        .space: "Analisi spazio",
        .cleanup: "Pulizia disco",
        .duplicates: "Duplicati",
        .photos: "Foto e cloud",
        .whatsapp: "WhatsApp",
        .system: "Stato del sistema",
        .startup: "Avvio e sfondo",
        .security: "Controllo sicurezza",
        .organize: "Riordina cartelle",
        .assistant: "Assistente AI",
        .doctor: "Medico del Mac",
        .rename: "Rinomina intelligente",
        .history: "Cronologia",
        .rules: "Regole di sicurezza",
        .uninstall: "Disinstalla app",
        .updates: "Aggiornamenti",
        .privacy: "Privacy",
        .backup: "Backup",
        .virustotal: "Controlla un file sospetto",
        .breaches: "Password e email rubate",
        .phishing: "Link e messaggi sospetti",
        .network: "Rete e Wi-Fi",
        .battery: "Batteria",
        .mediaWatch: "Fotocamera e microfono",
        .vault: "Cassaforte",
        .maintenance: "Controllo periodico",
        .devtools: "Strumenti di sviluppo",
        .smartCare: "Pulizia intelligente",
        .spaceMap: "Mappa dello spazio",
        .sysMaintenance: "Manutenzione di sistema",
        .extensions: "Estensioni",
        .cloudSpace: "Spazio nel cloud",
        .exposure: "Dati personali esposti",
        .guardian: "Sorveglianza",
        .phone: "iPhone e iPad",
        .automations: "Regole automatiche",
        .disks: "Dischi esterni",
        .mailAttachments: "Allegati di Mail e Messaggi",
        .thermal: "Temperatura e ventole",
        .freeMemory: "Libera memoria",
    ]

    /// La schermata corrispondente (lo switch completo fa notare al compilatore ogni errore di nome).
    var module: Module {
        switch self {
        case .dashboard: .dashboard
        case .space: .space
        case .cleanup: .cleanup
        case .duplicates: .duplicates
        case .photos: .photos
        case .whatsapp: .whatsapp
        case .system: .system
        case .startup: .startup
        case .security: .security
        case .organize: .organize
        case .assistant: .assistant
        case .doctor: .doctor
        case .rename: .rename
        case .history: .history
        case .rules: .rules
        case .uninstall: .uninstall
        case .updates: .updates
        case .privacy: .privacy
        case .backup: .backup
        case .virustotal: .virustotal
        case .breaches: .breaches
        case .phishing: .phishing
        case .network: .network
        case .battery: .battery
        case .mediaWatch: .mediaWatch
        case .vault: .vault
        case .maintenance: .maintenance
        case .devtools: .devtools
        case .smartCare: .smartCare
        case .spaceMap: .spaceMap
        case .sysMaintenance: .sysMaintenance
        case .extensions: .extensions
        case .cloudSpace: .cloudSpace
        case .exposure: .exposure
        case .guardian: .guardian
        case .phone: .phone
        case .automations: .automations
        case .disks: .disks
        case .mailAttachments: .mailAttachments
        case .thermal: .thermal
        case .freeMemory: .freeMemory
        }
    }
}

// MARK: - Frasi per Siri e azioni suggerite

/// Le azioni pronte in Comandi Rapidi (senza doverle comporre) e le frasi per Siri.
/// Ogni frase DEVE contenere il nome dell'app (\(.applicationName)); al massimo 10 voci.
struct OmniToolsShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AnalizzaMacIntent(),
                    phrases: ["Analizza il Mac con \(.applicationName)",
                              "Com'è messo il Mac secondo \(.applicationName)"],
                    shortTitle: "Analizza il Mac",
                    systemImageName: "wand.and.stars")
        AppShortcut(intent: SalvaReportIntent(),
                    phrases: ["Salva il report del Mac con \(.applicationName)",
                              "Crea un report PDF con \(.applicationName)"],
                    shortTitle: "Salva report PDF",
                    systemImageName: "doc.richtext")
        AppShortcut(intent: ControllaLinkIntent(),
                    phrases: ["Controlla un link con \(.applicationName)",
                              "Controlla un messaggio con \(.applicationName)"],
                    shortTitle: "Controlla un link",
                    systemImageName: "link.badge.plus")
        AppShortcut(intent: SpazioLiberoIntent(),
                    phrases: ["Quanto spazio libero ho secondo \(.applicationName)",
                              "Spazio libero con \(.applicationName)"],
                    shortTitle: "Spazio libero",
                    systemImageName: "internaldrive")
        AppShortcut(intent: ApriSezioneIntent(),
                    phrases: ["Apri \(\.$sezione) in \(.applicationName)",
                              "Apri una sezione di \(.applicationName)"],
                    shortTitle: "Apri una sezione",
                    systemImageName: "macwindow")
    }
}

// MARK: - Testi ed errori

/// Errore con un messaggio già pronto: Comandi Rapidi e Siri lo mostrano così com'è.
struct IntentFailure: Error, LocalizedError, CustomLocalizedStringResourceConvertible {
    let message: String
    var errorDescription: String? { message }
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

/// Le frasi delle risposte (italiano semplice, come nell'app).
enum IntentTexts {
    static func health(_ s: HealthSnapshot) -> String {
        let score = s.score
        var parts = [L("Salute del Mac: \(score) su 100.")]
        if let free = s.diskFree {
            let size = Bytes.format(free)
            parts.append(L("Spazio libero: \(size)."))
        }
        let reclaimable = Bytes.format(s.reclaimableBytes)
        parts.append(s.reclaimableBytes > 0
            ? L("Con la Pulizia intelligente puoi liberare in sicurezza \(reclaimable).")
            : L("Non c'è niente da liberare in sicurezza."))
        return parts.joined(separator: " ")
    }

    static func phishing(_ r: PhishingReport) -> String {
        var text = "\(r.verdict.title). \(r.verdict.summary)"
        // Il segnale più pesante, per dire il perché in una riga.
        if r.verdict != .looksSafe, let top = r.allSignals.max(by: { $0.weight < $1.weight }) {
            let reason = top.title
            text += " " + L("Motivo principale: \(reason).")
        }
        return text
    }
}
