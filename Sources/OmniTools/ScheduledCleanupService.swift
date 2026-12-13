import Foundation
import AppKit    // NSWorkspace (app aperte)
import Combine   // ObservableObject e @Published
import SwiftUI   // @AppStorage
import UtilityCore

/// «Pulizie programmate»: ogni settimana o ogni mese sposta nel Cestino, da sola, le voci sicure che
/// l'utente ha scelto (cache, log, allegati aperti da Mail, Download vecchi, DerivedData di Xcode).
/// Tutto passa da `SafeRemover` (ricontrollo delle protezioni, voce in Cronologia con «Ripristina»).
/// Non svuota mai il Cestino. Avvisa solo se ha spostato qualcosa, oppure se trova più del tetto
/// (allora non tocca nulla e chiede all'utente di decidere).
/// Spenta finché l'utente non sceglie una frequenza e almeno una categoria.
/// Le regole (scadenza, categorie, idoneità, tetto, testi) sono in `ScheduledCleanup`.
@MainActor
final class ScheduledCleanupService: ObservableObject {
    static let shared = ScheduledCleanupService()

    /// Giorni tra una pulizia e l'altra (0 = spenta, 7, 30). Vedi `ScheduledCleanup.Frequency`.
    @AppStorage("cleanup.auto.frequency") var frequencyDays = ScheduledCleanup.Frequency.off.rawValue
    /// Categorie scelte, codificate con `ScheduledCleanup.encodeSelection`. Vuota = nessuna.
    @AppStorage("cleanup.auto.categories") var categoriesRaw = ""
    /// Età minima (giorni) dei «Download vecchi».
    @AppStorage("cleanup.auto.downloadsDays") var downloadsDays = ScheduledCleanup.defaultDownloadsDays
    /// Ultima corsa completata, in secondi dal 1970; 0 = mai.
    @AppStorage("cleanup.auto.lastRun") var lastRunEpoch: Double = 0
    /// Ultimo tentativo, in secondi dal 1970; 0 = mai.
    @AppStorage("cleanup.auto.lastAttempt") var lastAttemptEpoch: Double = 0
    /// Esito dell'ultima corsa, in una frase.
    @AppStorage("cleanup.auto.lastResult") var lastResult = ""
    /// Errore dell'ultimo tentativo; vuoto = nessuno.
    @AppStorage("cleanup.auto.lastError") var lastError = ""
    /// Operazione in Cronologia dell'ultima corsa (per «Ripristina»); vuoto = niente da ripristinare.
    @AppStorage("cleanup.auto.lastOperation") var lastOperation = ""

    @Published private(set) var running = false
    private var timer: Task<Void, Never>?

    /// Dopo un tentativo fallito non si riprova a ogni giro orario.
    private static let retryAfterFailure: TimeInterval = 6 * 3600

    private init() {}

    var frequency: ScheduledCleanup.Frequency { ScheduledCleanup.Frequency(rawValue: frequencyDays) ?? .off }

    var selection: Set<String> {
        get { ScheduledCleanup.decodeSelection(categoriesRaw) }
        set { categoriesRaw = ScheduledCleanup.encodeSelection(newValue) }
    }

    var enabled: Bool { frequency != .off && !selection.isEmpty }
    var lastRun: Date? { lastRunEpoch > 0 ? Date(timeIntervalSince1970: lastRunEpoch) : nil }
    var lastAttempt: Date? { lastAttemptEpoch > 0 ? Date(timeIntervalSince1970: lastAttemptEpoch) : nil }

    /// Prossima pulizia prevista; nil se è spenta o non è mai stata fatta (allora parte entro un'ora).
    var nextRun: Date? {
        guard let last = lastRun else { return nil }
        return ScheduledCleanup.nextRun(after: last, frequency: frequency)
    }

    // MARK: - Avvio

    /// Da chiamare una volta all'avvio. Ogni ora controlla se è il momento: copre l'avvio, il
    /// risveglio del Mac e recupera la pulizia saltata a Mac spento.
    func start() {
        guard timer == nil else { return }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(240))
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

    /// Un giro del controllo orario: esegue solo se accesa, scaduta e da non rimandare.
    /// Se si rimanda, la data dell'ultima pulizia non cambia: si riprova al giro dopo.
    func tick() async {
        guard enabled, !running else { return }
        let now = Date()
        guard ScheduledCleanup.isDue(lastRun: lastRun, now: now, frequency: frequency) else { return }
        if !lastError.isEmpty, let attempt = lastAttempt {
            let elapsed = now.timeIntervalSince(attempt)
            if elapsed >= 0 && elapsed < Self.retryAfterFailure { return }
        }
        let battery = await AutoReportService.readBattery()
        let smartCare = ModelStore.shared.smartCare
        let scanBusy = smartCare.phase == .scanning || smartCare.cleaning
            || AutoReportService.shared.running || ModelStore.shared.cleanup.scanning
        guard !MonthlyCheck.shouldPostpone(pluggedIn: battery.pluggedIn, charge: battery.charge,
                                           scanBusy: scanBusy) else { return }
        // Nel frattempo l'utente potrebbe aver spento tutto o avviato «Esegui ora».
        guard enabled, !running else { return }
        await run(auto: true)
    }

    // MARK: - Esecuzione

    /// Una pulizia: scansione (fuori dal thread principale) → idoneità → tetto → Cestino.
    /// - Parameter auto: true dal giro orario; false da «Esegui ora» (nessuna notifica sul tetto).
    func run(auto: Bool) async {
        guard !running else { return }
        let cats = ScheduledCleanup.categories(selection: selection, downloadsDays: downloadsDays)
        guard !cats.isEmpty else { return }
        running = true
        defer { running = false }
        lastAttemptEpoch = Date().timeIntervalSince1970

        let policy = AppState.shared.policy
        let runningApps = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let found = await CleanupModel.scan(cats, policy: policy)
        let items = ScheduledCleanup.eligible(found, running: runningApps)

        switch ScheduledCleanup.plan(items) {
        case .nothing:
            lastResult = L("Niente da pulire.")
            lastOperation = ""

        case .overCap(let total):
            let foundSize = Bytes.format(total), cap = Bytes.format(ScheduledCleanup.maxAutoBytes)
            lastResult = L("Trovati \(foundSize): sopra il limite di \(cap). Nulla è stato toccato. Apri la Pulizia disco per controllare e confermare.")
            lastOperation = ""
            if auto {
                Notifier.post(L("OmniTools – Pulizia programmata"),
                              L("Trovati \(foundSize) da pulire: più del solito. Apri la Pulizia disco per controllare e confermare."),
                              id: "auto-clean", module: Module.cleanup.rawValue)
            }

        case .run(let toMove, _):
            let report = await Trash.move(toMove.map(\.item), policy: policy, kind: L("Pulizia programmata"))
            lastOperation = report.moved.isEmpty ? "" : (report.operationID ?? "")
            if report.bytes > 0 {
                let movedURLs = Set(report.moved)
                var sums: [String: Int64] = [:]
                for finding in toMove where movedURLs.contains(finding.item.url) {
                    sums[finding.category.id, default: 0] += finding.item.bytes
                }
                let byCategory: [(name: String, bytes: Int64)] = ScheduledCleanup.categoryIDs.compactMap { id in
                    guard let bytes = sums[id] else { return nil }
                    return (name: ScheduledCleanup.shortName(for: id), bytes: bytes)
                }
                let text = ScheduledCleanup.summary(freedByCategory: byCategory, total: report.bytes)
                lastResult = text
                Notifier.post(L("OmniTools – Pulizia programmata"), text,
                              id: "auto-clean", module: Module.history.rawValue)
            } else if report.skipped.isEmpty {
                lastResult = L("Nulla è stato spostato.")
            } else {
                let reasons = report.skipped.prefix(2).map { $0.url.lastPathComponent + ": " + $0.reason }
                let joined = reasons.joined(separator: "; ")
                lastResult = L("Nulla è stato spostato (\(joined)).")
            }
        }

        // Corsa completata: il periodo è consumato (niente ripetizioni a ogni giro orario).
        lastRunEpoch = Date().timeIntervalSince1970
        lastError = ""
        // Prossima data e spazio liberato sono cambiati: il widget sulla scrivania si aggiorna.
        WidgetBridge.scheduleSummaryUpdate()
    }
}
