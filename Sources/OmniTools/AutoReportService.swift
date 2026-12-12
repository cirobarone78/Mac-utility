import Foundation
import Combine   // ObservableObject e @Published
import SwiftUI   // @AppStorage
import UtilityCore

/// «Analisi automatica con report»: ogni 2 settimane o ogni mese rifà in sottofondo l'analisi
/// della Pulizia intelligente (solo l'analisi: non pulisce mai nulla), salva un report PDF in una
/// cartella e avvisa solo se qualcosa è peggiorato. Dei report tiene gli ultimi 24: i più vecchi
/// vanno nel Cestino (ripristinabili dalla Cronologia), mai cancellati.
/// Spenta finché l'utente non sceglie una frequenza. Per gli aggiornamenti delle app usa internet
/// solo se l'utente l'ha già permesso nella Pulizia intelligente (stesso consenso).
/// Le regole (scadenza, quando rimandare, che cosa notificare, che cosa cestinare) sono in `MonthlyCheck`.
@MainActor
final class AutoReportService: ObservableObject {
    static let shared = AutoReportService()

    /// Giorni tra un'analisi e l'altra (0 = spenta, 14, 30). Vedi `MonthlyCheck.Interval`.
    @AppStorage("report.auto.interval") var intervalDays = MonthlyCheck.Interval.off.rawValue
    /// Cartella scelta dall'utente (percorso). Vuoto = cartella predefinita.
    @AppStorage("report.auto.folder") var folderPath = ""
    /// Ultima analisi riuscita (PDF scritto), in secondi dal 1970; 0 = mai.
    @AppStorage("report.auto.lastRun") var lastRunEpoch: Double = 0
    /// Ultimo tentativo (riuscito o no), in secondi dal 1970; 0 = mai.
    @AppStorage("report.auto.lastAttempt") var lastAttemptEpoch: Double = 0
    /// Nome dell'ultimo report salvato.
    @AppStorage("report.auto.lastFile") var lastFile = ""
    /// Errore dell'ultimo tentativo fallito; vuoto = l'ultimo tentativo è riuscito.
    @AppStorage("report.auto.lastError") var lastError = ""
    /// Avviso sull'ultimo report riuscito (es. salvato nella cartella predefinita); vuoto = nessuno.
    @AppStorage("report.auto.lastNote") var lastNote = ""

    @Published private(set) var running = false
    private var timer: Task<Void, Never>?

    /// Dopo un tentativo fallito non si rifà l'analisi completa a ogni giro orario: si aspetta un po'.
    private static let retryAfterFailure: TimeInterval = 6 * 3600

    private init() {}

    var interval: MonthlyCheck.Interval { MonthlyCheck.Interval(rawValue: intervalDays) ?? .off }
    var enabled: Bool { interval != .off }
    var lastRun: Date? { lastRunEpoch > 0 ? Date(timeIntervalSince1970: lastRunEpoch) : nil }
    var lastAttempt: Date? { lastAttemptEpoch > 0 ? Date(timeIntervalSince1970: lastAttemptEpoch) : nil }

    /// Prossima analisi prevista; nil se è spenta o se non è mai stata fatta (allora parte entro un'ora).
    var nextRun: Date? {
        guard let last = lastRun else { return nil }
        return MonthlyCheck.nextRun(after: last, interval: interval)
    }

    // MARK: - Cartella

    /// ~/Documents/OmniTools/Report
    static var defaultFolder: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents", isDirectory: true)
        return documents.appendingPathComponent("OmniTools", isDirectory: true)
            .appendingPathComponent("Report", isDirectory: true)
    }

    /// La cartella scelta dall'utente, se c'è (anche se al momento non esiste).
    var chosenFolder: URL? {
        folderPath.isEmpty ? nil : URL(fileURLWithPath: folderPath, isDirectory: true)
    }

    /// true se l'utente ha scelto una cartella che adesso non c'è (es. disco esterno scollegato).
    var chosenFolderMissing: Bool {
        guard let chosen = chosenFolder else { return false }
        return !Self.isDirectory(chosen)
    }

    /// Dove andrà il prossimo report: la cartella scelta se esiste, altrimenti quella predefinita.
    var folderURL: URL {
        if let chosen = chosenFolder, Self.isDirectory(chosen) { return chosen }
        return Self.defaultFolder
    }

    static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    /// Mostra la cartella dei report nel Finder (quella predefinita si crea se non c'è ancora).
    func revealFolder() {
        let folder = folderURL
        if !Self.isDirectory(folder) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        Finder.reveal(folder)
    }

    // MARK: - Avvio

    /// Da chiamare una volta all'avvio dell'app. Ogni ora controlla se è il momento: così copre
    /// l'avvio, la riapertura e il risveglio del Mac, e recupera l'analisi saltata a Mac spento.
    func start() {
        guard timer == nil else { return }
        timer = Task { [weak self] in
            // Lascia avviare il Mac in pace (sfalsato dagli altri servizi in sottofondo).
            try? await Task.sleep(for: .seconds(240))
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

    nonisolated static func readBattery() async -> BatteryHealth { Battery.read() }

    /// Un giro del controllo orario: esegue l'analisi solo se è accesa, scaduta e non va rimandata.
    /// Se si rimanda, la data dell'ultima analisi non cambia: si riprova al giro dopo.
    func tick() async {
        let current = self.interval
        guard current != .off else { return }
        guard !running else { return }
        let now = Date()
        guard MonthlyCheck.isDue(lastRun: lastRun, now: now, interval: current) else { return }
        // L'ultimo tentativo è fallito da poco: non si rifà subito l'analisi completa a ogni giro.
        if !lastError.isEmpty, let attempt = lastAttempt {
            let elapsed = now.timeIntervalSince(attempt)
            if elapsed >= 0 && elapsed < Self.retryAfterFailure { return }
        }
        let battery = await Self.readBattery()
        let smartCare = ModelStore.shared.smartCare
        let scanBusy = smartCare.phase == .scanning || smartCare.cleaning
        guard !MonthlyCheck.shouldPostpone(pluggedIn: battery.pluggedIn, charge: battery.charge,
                                           scanBusy: scanBusy) else { return }
        await run(interval: current)
    }

    // MARK: - Esecuzione

    /// Analisi automatica: report completo (`produceReport`) → stato della pianificazione → notifica.
    /// Non pulisce nulla. La data dell'ultima analisi si aggiorna solo se il PDF è stato scritto.
    private func run(interval: MonthlyCheck.Interval) async {
        guard !running else { return }
        lastAttemptEpoch = Date().timeIntervalSince1970

        let saved: SavedReport
        do {
            saved = try await produceReport(targetDays: interval.rawValue)
        } catch {
            let detail = error.localizedDescription
            lastError = L("\(detail) Riproverò più tardi.")
            return
        }

        lastRunEpoch = saved.result.date.timeIntervalSince1970
        lastFile = saved.url.lastPathComponent
        lastError = ""
        lastNote = saved.usedFallback
            ? L("La cartella scelta non era raggiungibile: il report è nella cartella predefinita.")
            : ""

        let changes = saved.baseline.map { HealthComparison.compare(old: $0, new: saved.snapshot) } ?? []
        let lines = MonthlyCheck.worsened(changes: changes, old: saved.baseline, new: saved.snapshot)
        if !lines.isEmpty {
            Notifier.post(L("OmniTools – il Mac è peggiorato"), lines.prefix(3).joined(separator: " · "),
                          id: "auto-report", module: Module.smartCare.rawValue)
        }
    }

    // MARK: - Analisi senza interfaccia (condivisa con Comandi Rapidi)

    /// Un report salvato da `produceReport`.
    struct SavedReport {
        /// Il PDF scritto.
        let url: URL
        /// true se la cartella scelta non era raggiungibile e si è usata quella predefinita.
        let usedFallback: Bool
        let result: SmartCareReport
        let snapshot: HealthSnapshot
        /// L'analisi precedente usata per il confronto nel report (nil = nessuna).
        let baseline: HealthSnapshot?
    }

    /// Errore con un messaggio già pronto per l'utente.
    struct ReportError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// L'analisi della Pulizia intelligente con gli stessi consensi scelti lì (internet solo se già
    /// permesso, strumenti di sviluppo). Solo lettura: non pulisce nulla. Gira fuori dal thread principale.
    static func scanWithSavedConsents(policy: SafetyPolicy) async -> SmartCareReport {
        let defaults = UserDefaults.standard
        let network = defaults.bool(forKey: smartCareNetworkKey)
        let developer = (defaults.object(forKey: smartCareDeveloperKey) as? Bool) ?? true
        return await SmartCareModel.run(policy: policy, network: network, developer: developer) { _ in }
    }

    /// Un'analisi completa vale come una Pulizia intelligente: va nello storico (una per giorno),
    /// nella schermata della Pulizia intelligente e nella Panoramica.
    static func recordFullAnalysis(_ result: SmartCareReport, snapshot: HealthSnapshot) {
        HealthHistory.record(snapshot)
        ModelStore.shared.smartCare.reloadHistory()
        HealthCenter.shared.merge(result.healthInputs)   // aggiorna anche la Panoramica
        WidgetBridge.publish(result, snapshot: snapshot)   // e il widget sulla scrivania (se c'è)
    }

    /// Analisi completa (solo lettura) → report PDF → storico → potatura dei report vecchi.
    /// Usata dall'analisi automatica e dall'azione «Salva report PDF» di Comandi Rapidi, così i due
    /// percorsi restano identici. Non tocca la pianificazione dell'analisi automatica (data dell'ultima
    /// analisi, errori, avvisi): se serve, la aggiorna chi chiama.
    /// - Parameter targetDays: con quale analisi passata confrontare (quella più vicina a N giorni prima).
    func produceReport(targetDays: Int) async throws -> SavedReport {
        guard !running else {
            throw ReportError(message: L("È già in corso un'analisi con report: riprova tra qualche minuto."))
        }
        running = true
        defer { running = false }

        let policy = AppState.shared.policy
        // L'analisi gira fuori dal thread principale (come nella Pulizia intelligente).
        let result = await Self.scanWithSavedConsents(policy: policy)

        // Da qui sul thread principale: ReportPDF lo richiede.
        let snapshot = HealthSnapshot(from: result)
        let baseline = HealthHistory.baseline(in: HealthHistory.load(), before: snapshot.date,
                                              targetDays: targetDays)
        let report = HealthReport.build(from: result, previous: baseline, now: result.date)
        let text = ReportPDF.attributedText(for: report)
        let name = HealthReport.fileName(now: result.date)

        // Cartella scelta (solo se esiste: non si ricrea, potrebbe essere un disco scollegato),
        // altrimenti quella predefinita (creata se manca).
        var written: URL?
        var errors: [String] = []
        if let chosen = chosenFolder, Self.isDirectory(chosen) {
            do {
                try ReportPDF.write(text, to: chosen.appendingPathComponent(name))
                written = chosen
            } catch {
                errors.append(error.localizedDescription)
            }
        }
        let usedFallback = written == nil && chosenFolder != nil
        if written == nil {
            let fallback = Self.defaultFolder
            do {
                try FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
                try ReportPDF.write(text, to: fallback.appendingPathComponent(name))
                written = fallback
            } catch {
                errors.append(error.localizedDescription)
            }
        }

        guard let folder = written else {
            let reasons = errors.joined(separator: "; ")
            throw ReportError(message: L("Il report non è stato salvato (\(reasons))."))
        }

        // Analisi completa e report salvato: ora vale come una Pulizia intelligente nello storico.
        Self.recordFullAnalysis(result, snapshot: snapshot)

        await pruneOldReports(in: folder, policy: policy)

        return SavedReport(url: folder.appendingPathComponent(name), usedFallback: usedFallback,
                           result: result, snapshot: snapshot, baseline: baseline)
    }

    /// Tiene gli ultimi 24 report: i più vecchi vanno nel Cestino (mai cancellati), con la voce
    /// in Cronologia per ripristinarli. Si toccano solo i file con il nome esatto dei report.
    private func pruneOldReports(in folder: URL, policy: SafetyPolicy) async {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                                       options: [.skipsHiddenFiles]) else { return }
        var byName: [String: DiskItem] = [:]
        for url in urls {
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true else { continue }
            byName[url.lastPathComponent] = DiskItem(url: url, bytes: Int64(values?.fileSize ?? 0),
                                                     isDirectory: false)
        }
        let old = MonthlyCheck.filesToPrune(names: Array(byName.keys), keep: MonthlyCheck.defaultKeep)
        let items = old.compactMap { byName[$0] }
        guard !items.isEmpty else { return }
        _ = await Trash.move(items, policy: policy, kind: L("Report automatici"))
    }
}
