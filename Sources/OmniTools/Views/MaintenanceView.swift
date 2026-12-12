import SwiftUI
import UtilityCore

struct MaintenanceView: View {
    @ObservedObject private var m = Maintenance.shared
    @ObservedObject private var auto = AutoReportService.shared
    @ObservedObject private var sched = ScheduledCleanupService.shared
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ModuleHeader(module: .maintenance,
                         subtitle: L("OmniTools controlla il Mac da solo e ti avvisa. Non cancella né installa mai nulla senza di te."))
            Form {
                Section("Impostazioni") {
                    Toggle("Controllo automatico", isOn: $m.enabled)
                        .onChange(of: m.enabled) { if m.enabled { Notifier.requestPermission() } }
                    Picker("Frequenza", selection: $m.frequencyDays) {
                        ForEach(Maintenance.Frequency.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    .disabled(!m.enabled)
                    Toggle("Controlla anche gli aggiornamenti delle app (usa internet)", isOn: $m.checkUpdates)
                    Toggle("Apri OmniTools all'accesso (solo nella barra dei menu)",
                           isOn: Binding(get: { m.launchAtLogin }, set: { m.launchAtLogin = $0 }))
                    if let next = m.nextRun {
                        Text("Prossimo controllo: \(next.formatted(date: .abbreviated, time: .shortened)). Funziona finché OmniTools è aperto, anche solo come icona nella barra dei menu.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Button(m.running ? L("Controllo in corso…") : L("Esegui adesso")) {
                        Task { await m.run(notify: false) }
                    }
                    .disabled(m.running)
                }
                autoReportSection
                scheduledCleanupSection
                if let r = m.last {
                    Section("Ultimo controllo: \(r.date.formatted(date: .abbreviated, time: .shortened))") {
                        line(L("Spazio da liberare (cache e log)"), Bytes.format(r.cleanableBytes), .cleanup,
                             warn: r.cleanableBytes > 1_000_000_000)
                        line(L("App da aggiornare"), r.updates.isEmpty ? L("nessuna") : "\(r.updates.count): " + r.updates.prefix(5).joined(separator: ", "),
                             .updates, warn: !r.updates.isEmpty)
                        line(L("Backup"), !r.backupConfigured ? L("Time Machine non configurato")
                             : r.backupDays.map { $0 == 0 ? L("fatto oggi") : L("ultimo \($0) giorni fa") } ?? L("data sconosciuta"),
                             .backup, warn: !r.backupConfigured || (r.backupDays ?? 0) > 7)
                        if let free = r.diskFree {
                            line(L("Spazio libero sul disco"), Bytes.format(free), .space, warn: free < 20_000_000_000)
                        }
                        if let c = r.batteryCapacity {
                            let percent = "\(Int((c * 100).rounded()))%"
                            line(L("Batteria"), L("capacità al \(percent)"), .battery, warn: c < 0.8)
                        }
                        if r.suggestChargeLimit == true {
                            line(L("Limite di carica"), L("sempre al 100% in carica: imposta l'80%"), .battery, warn: true)
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
    }

    // MARK: Analisi automatica con report

    private var autoReportSection: some View {
        Section("Analisi automatica con report") {
            Text("OmniTools rifà da solo l'analisi della Pulizia intelligente, salva un report PDF e ti avvisa solo se qualcosa è peggiorato. Non pulisce nulla.")
                .font(.callout).foregroundStyle(.secondary)
            Picker("Quando", selection: $auto.intervalDays) {
                ForEach(MonthlyCheck.Interval.allCases, id: \.rawValue) { interval in
                    Text(Self.label(for: interval)).tag(interval.rawValue)
                }
            }
            .onChange(of: auto.intervalDays) { if auto.enabled { Notifier.requestPermission() } }
            HStack {
                Text("Cartella")
                Spacer()
                Text(Finder.short(auto.folderURL))
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Button("Cambia…") {
                    if let url = Finder.chooseFolder(start: auto.folderURL) { auto.folderPath = url.path }
                }
                Button("Mostra nel Finder") { auto.revealFolder() }
            }
            if auto.chosenFolderMissing, let chosen = auto.chosenFolder {
                Text("La cartella scelta (\(Finder.short(chosen))) non c'è: i report vanno nella cartella predefinita.")
                    .font(.caption).foregroundStyle(.orange)
            }
            if auto.enabled {
                Text(autoCaption).font(.caption).foregroundStyle(.secondary)
            }
            if auto.running {
                Text("Analisi in corso…").font(.caption).foregroundStyle(.secondary)
            } else if !auto.lastError.isEmpty, let attempt = auto.lastAttempt {
                Text("Ultimo tentativo, \(attempt.formatted(date: .abbreviated, time: .shortened)): \(auto.lastError)")
                    .font(.caption).foregroundStyle(.orange)
            } else if let last = auto.lastRun, !auto.lastFile.isEmpty {
                Text(L("Ultimo report: \(last.formatted(date: .abbreviated, time: .shortened)) · \(auto.lastFile)")
                     + (auto.lastNote.isEmpty ? "" : " " + auto.lastNote))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var autoCaption: String {
        let when = auto.nextRun.map { L("Prossima analisi: \($0.formatted(date: .abbreviated, time: .shortened)).") }
            ?? L("Prima analisi: entro un'ora.")
        return when + L(" Si tengono gli ultimi \(MonthlyCheck.defaultKeep) report: i più vecchi vanno nel Cestino.")
            + L(" Gli aggiornamenti delle app si controllano solo se l'hai permesso nella Pulizia intelligente.")
            + L(" Funziona finché OmniTools è aperto, anche solo come icona nella barra dei menu.")
    }

    private static func label(for interval: MonthlyCheck.Interval) -> String {
        switch interval {
        case .off: L("Mai")
        case .biweekly: L("Ogni 2 settimane")
        case .monthly: L("Ogni mese")
        }
    }

    // MARK: Pulizie programmate

    private var scheduledCleanupSection: some View {
        Section("Pulizie programmate") {
            Text("OmniTools sposta nel Cestino, da solo, le voci sicure che scegli qui sotto. Non cancella mai nulla per sempre: tutto resta nel Cestino e in Cronologia, col tasto «Ripristina».")
                .font(.callout).foregroundStyle(.secondary)
            Picker("Quando", selection: $sched.frequencyDays) {
                ForEach(ScheduledCleanup.Frequency.allCases, id: \.rawValue) { frequency in
                    Text(Self.label(for: frequency)).tag(frequency.rawValue)
                }
            }
            .onChange(of: sched.frequencyDays) {
                if sched.enabled { Notifier.requestPermission() }
                WidgetBridge.scheduleSummaryUpdate()
            }
            Group {
                cleanupToggle(L("Cache delle app (si ricreano da sole)"), id: "user-caches")
                cleanupToggle(L("Log (registri di funzionamento)"), id: "user-logs")
                cleanupToggle(L("Allegati aperti da Mail (gli originali restano nei messaggi)"), id: "mail-downloads")
                HStack {
                    cleanupToggle(L("Download vecchi"), id: "old-downloads")
                    Spacer()
                    Picker("non toccati da", selection: $sched.downloadsDays) {
                        ForEach(Self.downloadsDayChoices, id: \.self) { days in
                            Text("\(days) giorni").tag(days)
                        }
                    }
                    .fixedSize()
                    .disabled(!sched.selection.contains("old-downloads"))
                }
                if Self.hasDerivedData {
                    cleanupToggle(L("Xcode – DerivedData (compilazioni intermedie)"), id: "xcode-derived")
                }
            }
            .disabled(sched.frequency == .off)
            if sched.enabled {
                Text(scheduledCaption).font(.caption).foregroundStyle(.secondary)
            }
            Button(sched.running ? L("Pulizia in corso…") : L("Esegui ora")) {
                Task { await sched.run(auto: false) }
            }
            .disabled(sched.running || sched.selection.isEmpty)
            if let last = sched.lastRun, !sched.lastResult.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    Text("Ultima esecuzione: \(last.formatted(date: .abbreviated, time: .shortened)) · \(sched.lastResult)")
                        .font(.caption).foregroundStyle(.secondary)
                    if !sched.lastOperation.isEmpty {
                        Spacer()
                        Button("Ripristina") {
                            let id = sched.lastOperation
                            sched.lastOperation = ""
                            sched.lastResult = Restore.run(id) ?? L("Già ripristinata.")
                        }
                        .buttonStyle(.link)
                        .disabled(sched.running)
                    }
                }
            }
        }
    }

    private static let downloadsDayChoices = [30, 60, 90, 180]

    /// La voce di Xcode si mostra solo a chi ha la cartella DerivedData.
    private static var hasDerivedData: Bool {
        var isDir: ObjCBool = false
        let path = NSHomeDirectory() + "/Library/Developer/Xcode/DerivedData"
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    private func cleanupToggle(_ title: String, id: String) -> some View {
        Toggle(title, isOn: Binding(
            get: { sched.selection.contains(id) },
            set: { on in
                var current = sched.selection
                if on { current.insert(id) } else { current.remove(id) }
                sched.selection = current
                if sched.enabled { Notifier.requestPermission() }
                WidgetBridge.scheduleSummaryUpdate()
            }))
    }

    private var scheduledCaption: String {
        let when = sched.nextRun.map { L("Prossima pulizia: \($0.formatted(date: .abbreviated, time: .shortened)).") }
            ?? L("Prima pulizia: entro un'ora.")
        let cap = Bytes.format(ScheduledCleanup.maxAutoBytes)
        return when + L(" Salta i file usati negli ultimi \(ScheduledCleanup.recentDays) giorni e le app aperte; sopra i \(cap) non tocca nulla e ti chiede prima.")
            + L(" Si rimanda se il Mac è a batteria sotto il 30%.")
            + L(" Funziona finché OmniTools è aperto, anche solo come icona nella barra dei menu.")
    }

    private static func label(for frequency: ScheduledCleanup.Frequency) -> String {
        switch frequency {
        case .off: L("Mai")
        case .weekly: L("Ogni settimana")
        case .monthly: L("Ogni mese")
        }
    }

    private func line(_ title: String, _ value: String, _ module: Module, warn: Bool) -> some View {
        HStack {
            Image(systemName: warn ? "exclamationmark.triangle.fill" : "checkmark.circle")
                .foregroundStyle(warn ? Color.orange : Brand.accent)
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary).lineLimit(1)
            Button("Apri") { state.selection = module }.buttonStyle(.link)
        }
    }
}
