import Foundation
import UtilityCore
import WidgetKit

/// Passa al widget sulla scrivania (OmniToolsWidget) il riassunto dell'ultima analisi completa,
/// più un riepilogo che cambia anche senza analisi: spazio liberato nel mese, prossima pulizia
/// programmata, dischi esterni collegati.
///
/// Il riassunto si scrive dopo ogni analisi registrata nello storico: Pulizia intelligente (anche dopo
/// la pulizia), analisi automatica con report e azioni di Comandi Rapidi (che passano da `AutoReportService`).
/// Il riepilogo si aggiorna dopo ogni operazione in Cronologia, ogni pulizia programmata, ogni cambio
/// di impostazioni delle pulizie e ogni disco collegato o scollegato (nessun controllo periodico).
/// Non deve MAI disturbare l'app: senza gruppo di app (build --legacy, `swift run`, firma ad-hoc)
/// o se il contenitore condiviso non si apre, non fa niente e non dice niente.
enum WidgetBridge {
    /// Il gruppo di app dall'Info.plist (chiave OmniAppGroup); nil = niente widget da aggiornare.
    /// Si legge una volta: l'Info.plist non cambia mentre l'app gira.
    private static let groupID: String? = WidgetSnapshot.groupID(in: .main)

    /// Intervallo minimo fra due richieste di aggiornamento al sistema (WidgetKit ne concede poche).
    static let minReloadInterval: TimeInterval = 120

    @MainActor private static var lastReload = Date.distantPast
    @MainActor private static var reloadPending = false
    @MainActor private static var updatePending = false
    @MainActor private static var observer: NSObjectProtocol?

    @MainActor
    static func publish(_ report: SmartCareReport, snapshot: HealthSnapshot) {
        guard let groupID = Self.groupID else { return }
        var summary = WidgetSnapshot(health: snapshot, lastBackup: report.backup?.lastBackup)
        // Un'analisi nuova non deve far sparire il riepilogo: si tiene quello già scritto,
        // poi lo si ricalcola subito dopo.
        if let previous = WidgetSnapshot.read(groupID: groupID) {
            summary.freedBytesThisMonth = previous.freedBytesThisMonth
            summary.freedMonthStart = previous.freedMonthStart
            summary.cleanupFrequencyDays = previous.cleanupFrequencyDays
            summary.nextCleanupDate = previous.nextCleanupDate
            summary.externalDisksCount = previous.externalDisksCount
            summary.diskAlert = previous.diskAlert
        }
        // Scrittura piccola (pochi centinaia di byte): va bene sul thread principale.
        guard WidgetSnapshot.write(summary, groupID: groupID) else { return }
        requestReload()
        scheduleSummaryUpdate()
    }

    // MARK: - Aggiornamento del widget

    /// Chiede al sistema di ridisegnare il widget, al massimo una volta ogni `minReloadInterval`:
    /// le richieste più ravvicinate si raccolgono in una sola, alla fine dell'attesa.
    /// Il file si scrive sempre (costa poco): si limita solo la richiesta al sistema.
    @MainActor
    static func requestReload() {
        let elapsed = Date().timeIntervalSince(Self.lastReload)
        // elapsed < 0: orologio spostato indietro, meglio aggiornare subito che restare fermi.
        if elapsed >= Self.minReloadInterval || elapsed < 0 {
            WidgetCenter.shared.reloadAllTimelines()
            Self.lastReload = Date()
            return
        }
        guard !Self.reloadPending else { return }
        Self.reloadPending = true
        let wait = Self.minReloadInterval - elapsed
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(wait))
            WidgetCenter.shared.reloadAllTimelines()
            Self.lastReload = Date()
            Self.reloadPending = false
        }
    }

    /// Ricalcola il riepilogo fra 2 secondi; le chiamate nel frattempo si raccolgono in una sola
    /// (una pulizia salva lo stesso record più volte di seguito).
    @MainActor
    static func scheduleSummaryUpdate() {
        guard Self.groupID != nil, !Self.updatePending else { return }
        Self.updatePending = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            // Prima di ricalcolare: un cambiamento durante il calcolo ne chiede un altro.
            Self.updatePending = false
            await Self.publishSummaryUpdate()
        }
    }

    /// Quello che si calcola fuori dal thread principale.
    private struct SummaryData: Sendable {
        let freedBytes: Int64
        let monthStart: Date
        let disksCount: Int
        let alert: WidgetSnapshot.DiskAlert?
    }

    /// Aggiunge il riepilogo al riassunto salvato. Senza un'analisi non c'è niente da arricchire:
    /// il widget continua a dire di farne una.
    @MainActor
    static func publishSummaryUpdate() async {
        guard let groupID = Self.groupID, WidgetSnapshot.read(groupID: groupID) != nil else { return }
        let data = await Task.detached(priority: .utility) { () -> SummaryData in
            let records = OperationLog.list()
            let now = Date()
            let calendar = Calendar.current
            let disks = WidgetSummary.disksSummary(WidgetBridge.mountedExternalVolumes())
            return SummaryData(
                freedBytes: WidgetSummary.trashedBytesThisMonth(records: records, now: now, calendar: calendar),
                monthStart: WidgetSummary.monthStart(of: now, calendar: calendar),
                disksCount: disks.count,
                alert: disks.alert)
        }.value
        // Si rilegge DOPO il calcolo: se nel frattempo è arrivata un'analisi nuova, non la si sovrascrive.
        guard var snap = WidgetSnapshot.read(groupID: groupID) else { return }
        let sched = ScheduledCleanupService.shared
        snap.cleanupFrequencyDays = sched.enabled ? sched.frequencyDays : 0
        snap.nextCleanupDate = sched.enabled ? sched.nextRun : nil
        snap.freedBytesThisMonth = data.freedBytes
        snap.freedMonthStart = data.monthStart
        snap.externalDisksCount = data.disksCount
        snap.diskAlert = data.alert
        guard WidgetSnapshot.write(snap, groupID: groupID) else { return }
        requestReload()
    }

    /// Da chiamare una volta all'avvio: segue la Cronologia (pulizie e ripristini cambiano lo spazio
    /// liberato nel mese) e ricalcola subito il riepilogo (impostazioni o dischi cambiati ad app chiusa).
    @MainActor
    static func startObserving() {
        guard Self.observer == nil else { return }
        Self.observer = NotificationCenter.default.addObserver(
            forName: OperationLog.savedNotification, object: nil, queue: nil) { _ in
                Task { @MainActor in WidgetBridge.scheduleSummaryUpdate() }
            }
        scheduleSummaryUpdate()
    }

    /// I dischi esterni montati, solo con FileManager (nessun comando esterno: il widget resta economico).
    /// Esclusi il disco di avvio, i volumi interni e le condivisioni di rete (che possono bloccare):
    /// a differenza della schermata Dischi, il conteggio del widget non comprende la rete.
    static func mountedExternalVolumes() -> [WidgetSummary.VolumeInfo] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsInternalKey, .volumeIsLocalKey,
                                      .volumeTotalCapacityKey, .volumeAvailableCapacityKey]
        guard let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                               options: [.skipHiddenVolumes]) else { return [] }
        let keySet = Set(keys)
        return urls.compactMap { url -> WidgetSummary.VolumeInfo? in
            let path = url.path
            guard path != "/", let values = try? url.resourceValues(forKeys: keySet) else { return nil }
            if values.volumeIsInternal == true { return nil }
            if values.volumeIsInternal == nil && !path.hasPrefix("/Volumes/") { return nil }
            if values.volumeIsLocal == false { return nil }
            return WidgetSummary.VolumeInfo(name: values.volumeName ?? url.lastPathComponent,
                                            freeBytes: values.volumeAvailableCapacity.map { Int64($0) },
                                            totalBytes: values.volumeTotalCapacity.map { Int64($0) })
        }
    }
}
