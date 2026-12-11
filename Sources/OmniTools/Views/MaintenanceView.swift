import SwiftUI
import UtilityCore

struct MaintenanceView: View {
    @ObservedObject private var m = Maintenance.shared
    @ObservedObject private var auto = AutoReportService.shared
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ModuleHeader(module: .maintenance,
                         subtitle: "OmniTools controlla il Mac da solo e ti avvisa. Non cancella né installa mai nulla senza di te.")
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
                        Text("Prossimo controllo: " + next.formatted(date: .abbreviated, time: .shortened)
                             + ". Funziona finché OmniTools è aperto, anche solo come icona nella barra dei menu.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Button(m.running ? "Controllo in corso…" : "Esegui adesso") {
                        Task { await m.run(notify: false) }
                    }
                    .disabled(m.running)
                }
                autoReportSection
                if let r = m.last {
                    Section("Ultimo controllo: " + r.date.formatted(date: .abbreviated, time: .shortened)) {
                        line("Spazio da liberare (cache e log)", Bytes.format(r.cleanableBytes), .cleanup,
                             warn: r.cleanableBytes > 1_000_000_000)
                        line("App da aggiornare", r.updates.isEmpty ? "nessuna" : "\(r.updates.count): " + r.updates.prefix(5).joined(separator: ", "),
                             .updates, warn: !r.updates.isEmpty)
                        line("Backup", !r.backupConfigured ? "Time Machine non configurato"
                             : r.backupDays.map { $0 == 0 ? "fatto oggi" : "ultimo \($0) giorni fa" } ?? "data sconosciuta",
                             .backup, warn: !r.backupConfigured || (r.backupDays ?? 0) > 7)
                        if let free = r.diskFree {
                            line("Spazio libero sul disco", Bytes.format(free), .space, warn: free < 20_000_000_000)
                        }
                        if let c = r.batteryCapacity {
                            line("Batteria", "capacità al \(Int((c * 100).rounded()))%", .battery, warn: c < 0.8)
                        }
                        if r.suggestChargeLimit == true {
                            line("Limite di carica", "sempre al 100% in carica: imposta l'80%", .battery, warn: true)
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
            Text("OmniTools rifà da solo l'analisi della Pulizia intelligente, salva un report PDF "
                 + "e ti avvisa solo se qualcosa è peggiorato. Non pulisce nulla.")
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
                Text("Ultimo tentativo, " + attempt.formatted(date: .abbreviated, time: .shortened) + ": " + auto.lastError)
                    .font(.caption).foregroundStyle(.orange)
            } else if let last = auto.lastRun, !auto.lastFile.isEmpty {
                Text("Ultimo report: " + last.formatted(date: .abbreviated, time: .shortened) + " · " + auto.lastFile
                     + (auto.lastNote.isEmpty ? "" : " " + auto.lastNote))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var autoCaption: String {
        let when = auto.nextRun.map { "Prossima analisi: " + $0.formatted(date: .abbreviated, time: .shortened) + "." }
            ?? "Prima analisi: entro un'ora."
        return when + " Si tengono gli ultimi \(MonthlyCheck.defaultKeep) report: i più vecchi vanno nel Cestino."
            + " Gli aggiornamenti delle app si controllano solo se l'hai permesso nella Pulizia intelligente."
            + " Funziona finché OmniTools è aperto, anche solo come icona nella barra dei menu."
    }

    private static func label(for interval: MonthlyCheck.Interval) -> String {
        switch interval {
        case .off: "Mai"
        case .biweekly: "Ogni 2 settimane"
        case .monthly: "Ogni mese"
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
