import SwiftUI
import AppKit
import UtilityCore

/// L'operazione in attesa di conferma.
enum MaintenancePending: Identifiable {
    case task(MaintenanceTask)
    case thinSnapshots
    case deleteSnapshot(LocalSnapshot)

    var id: String {
        switch self {
        case .task(let task): return "task:" + task.id
        case .thinSnapshots: return "thin"
        case .deleteSnapshot(let snapshot): return "delete:" + snapshot.stamp
        }
    }
}

/// L'esito mostrato sotto un'operazione.
struct MaintenanceResult {
    let ok: Bool
    let cancelled: Bool
    let message: String
    /// Le ultime righe scritte dal comando, se ce ne sono.
    let output: String
    let date: Date
}

@MainActor
final class SystemMaintenanceModel: ObservableObject {
    @Published var tasks: [MaintenanceTask] = SystemMaintenance.availableTasks()
    /// L'operazione in corso (una alla volta).
    @Published var running: MaintenanceTask.Kind?
    @Published var busy = false
    @Published var results: [MaintenanceTask.Kind: MaintenanceResult] = [:]

    @Published var snapshots: [LocalSnapshot] = []
    @Published var snapshotsLoaded = false
    @Published var snapshotsWorking = false
    @Published var snapshotResult: MaintenanceResult?
    /// Stima dello spazio che macOS può liberare da solo (istantanee comprese).
    @Published var reclaimable: Int64?
    let snapshotsSupported = SystemMaintenance.snapshotsSupported

    init() {}

    /// Esegue l'operazione già confermata dall'utente.
    func perform(_ pending: MaintenancePending) {
        switch pending {
        case .task(let task): run(task)
        case .thinSnapshots: thinSnapshots()
        case .deleteSnapshot(let snapshot): delete(snapshot)
        }
    }

    private func run(_ task: MaintenanceTask) {
        guard !busy else { return }
        busy = true
        running = task.kind
        results[task.kind] = nil
        let kind = task.kind
        Task {
            let outcome: MaintenanceOutcome
            if let command = SystemMaintenance.adminCommand(for: kind) {
                // Un attimo di pausa: così l'indicatore compare prima della finestra della password.
                try? await Task.sleep(nanoseconds: 200_000_000)
                outcome = AdminShell.run(command)
            } else {
                outcome = await Task.detached { SystemMaintenance.runWithoutPassword(kind) }.value
            }
            SystemMaintenance.record(task.title + " (" + SystemMaintenance.commandText(for: kind) + ")",
                                     outcome: outcome)
            results[kind] = Self.result(for: task, outcome: outcome)
            running = nil
            busy = false
        }
    }

    private static func result(for task: MaintenanceTask, outcome: MaintenanceOutcome) -> MaintenanceResult {
        let output = SystemMaintenance.tail(outcome.output)
        if outcome.cancelled {
            return MaintenanceResult(ok: false, cancelled: true, message: L("Annullato: non è cambiato nulla."),
                                     output: "", date: Date())
        }
        if outcome.ok {
            return MaintenanceResult(ok: true, cancelled: false, message: task.doneMessage, output: output, date: Date())
        }
        let message = task.kind == .verifyDisk
            ? L("La verifica non è terminata oppure ha trovato un problema: leggi il risultato qui sotto. Per riparare apri Utility Disco e usa «S.O.S.».")
            : L("Non riuscito.")
        return MaintenanceResult(ok: false, cancelled: false, message: message, output: output, date: Date())
    }

    // MARK: - Istantanee locali

    func loadSnapshots() async {
        guard snapshotsSupported else { return }
        let list = await Task.detached { SystemMaintenance.listSnapshots() }.value
        let bytes = await Task.detached { SystemMaintenance.reclaimableBytes() }.value
        snapshots = list
        reclaimable = bytes
        snapshotsLoaded = true
    }

    private func thinSnapshots() {
        runOnSnapshots(command: SystemMaintenance.thinSnapshotsCommand,
                       what: L("Istantanee locali: assottigliate (tmutil thinlocalsnapshots)"))
    }

    private func delete(_ snapshot: LocalSnapshot) {
        guard let command = SystemMaintenance.deleteSnapshotCommand(stamp: snapshot.stamp) else {
            snapshotResult = MaintenanceResult(ok: false, cancelled: false,
                                               message: L("La data di questa istantanea ha una forma inattesa: per prudenza non la tocco."),
                                               output: "", date: Date())
            return
        }
        runOnSnapshots(command: command,
                       what: L("Istantanee locali: eliminata \(snapshot.stamp) (tmutil deletelocalsnapshots)"))
    }

    /// Esegue un comando sulle istantanee con la password di amministratore. È un'eccezione
    /// dichiarata: non passa dal Cestino, non è ripristinabile, viene scritta nel registro.
    private func runOnSnapshots(command: String, what: String) {
        guard !busy else { return }
        busy = true
        snapshotsWorking = true
        snapshotResult = nil
        let before = snapshots.count
        Task {
            try? await Task.sleep(nanoseconds: 200_000_000)
            let outcome = AdminShell.run(command)
            SystemMaintenance.record(what, outcome: outcome)
            await loadSnapshots()
            let message: String
            if outcome.cancelled {
                message = L("Annullato: non è cambiato nulla.")
            } else if outcome.ok {
                let removed = max(0, before - snapshots.count)
                message = removed == 0
                    ? L("Fatto. macOS non ha tolto nessuna istantanea: può tenerle ancora un po' se gli servono.")
                    : L("Fatto: tolte \(removed) istantanee. Ne restano \(snapshots.count).")
            } else {
                message = L("Non riuscito.")
            }
            snapshotResult = MaintenanceResult(ok: outcome.ok, cancelled: outcome.cancelled, message: message,
                                               output: outcome.ok ? "" : SystemMaintenance.tail(outcome.output),
                                               date: Date())
            snapshotsWorking = false
            busy = false
        }
    }
}

@MainActor
struct SystemMaintenanceView: View {
    @ObservedObject private var model = ModelStore.shared.sysMaintenance
    @State private var pending: MaintenancePending?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(model.tasks) { task in
                        taskCard(task)
                    }
                    if model.snapshotsSupported {
                        snapshotsCard
                    }
                    Text("Queste operazioni non passano dal Cestino: per questo OmniTools chiede conferma ogni volta e le annota nel registro delle operazioni (Regole di sicurezza › Apri il registro delle operazioni). Qui non trovi «Svuota il Cestino» (resta una tua scelta, dal Finder) né «Ripara i permessi» (su macOS di oggi non esiste più un modo sicuro per farlo).")
                        .font(.callout).foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
                .padding(.horizontal, 20).padding(.bottom, 20)
            }
        }
        .task { await model.loadSnapshots() }
        .confirmationDialog(Text(pending.map { confirmTitle($0) } ?? ""),
                            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible, presenting: pending) { p in
            Button(confirmButton(p)) { model.perform(p) }
            Button("Annulla", role: .cancel) {}
        } message: { p in
            Text(confirmText(p))
        }
    }

    /// Stessa forma dell'intestazione degli altri moduli.
    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "wrench.and.screwdriver")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Brand.accent)
                .frame(width: 44, height: 44)
                .background(Brand.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text("Manutenzione di sistema").font(.title2.bold())
                Text("Piccoli interventi per quando qualcosa non va. Ognuno spiega cosa fa e parte solo dopo la tua conferma.")
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding([.horizontal, .top], 20)
        .padding(.bottom, 8)
    }

    // MARK: - Operazioni

    private func taskCard(_ task: MaintenanceTask) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: task.icon).font(.title3).foregroundStyle(Brand.accent).frame(width: 28)
                Text(task.title).font(.headline)
                if task.needsAdmin { Badge(text: L("chiede la password"), color: .blue) }
                Spacer()
                if model.running == task.kind { ProgressView().controlSize(.small) }
                Button(model.running == task.kind ? L("In corso…") : L("Esegui")) { pending = .task(task) }
                    .disabled(model.busy)
            }
            Text(task.explanation)
            infoLine(L("Quando serve"), task.whenUseful)
            infoLine(L("Quanto dura"), task.duration)
            if let warning = task.warning {
                Label(warning, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
            }
            if let result = model.results[task.kind] {
                resultView(result)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.card, in: RoundedRectangle(cornerRadius: 12))
    }

    private func infoLine(_ label: String, _ value: String) -> some View {
        Text(label + ": " + value).font(.callout).foregroundStyle(.secondary)
    }

    private func resultView(_ result: MaintenanceResult) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(result.message + " (" + result.date.formatted(date: .omitted, time: .shortened) + ")",
                  systemImage: resultIcon(result))
                .font(.callout)
                .foregroundStyle(resultColor(result))
            if !result.output.isEmpty {
                Text(result.output)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(.top, 4)
    }

    private func resultIcon(_ result: MaintenanceResult) -> String {
        if result.cancelled { return "xmark.circle" }
        return result.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
    }

    private func resultColor(_ result: MaintenanceResult) -> Color {
        if result.cancelled { return .secondary }
        return result.ok ? Brand.accent : .red
    }

    // MARK: - Istantanee locali

    private var snapshotsCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "externaldrive.badge.timemachine").font(.title3)
                    .foregroundStyle(Brand.accent).frame(width: 28)
                Text("Istantanee locali di Time Machine").font(.headline)
                Badge(text: L("chiede la password"), color: .blue)
                Badge(text: L("non ripristinabile"), color: .orange)
                Spacer()
                if model.snapshotsWorking { ProgressView().controlSize(.small) }
                Button("Aggiorna") { Task { await model.loadSnapshots() } }
                    .disabled(model.busy)
            }
            Text("Sono «fotografie» del disco che Time Machine tiene sul Mac per poter recuperare un file anche senza il disco di backup. Occupano spazio che il Finder di solito conta come libero.")
            infoLine(L("Quando serve"), L("Ti serve subito molto spazio (per esempio per un aggiornamento) e il disco risulta pieno."))
            infoLine(L("Quanto dura"), L("Da pochi secondi a qualche minuto."))
            Label("Di solito non serve fare nulla: macOS le cancella da solo dopo circa un giorno o appena manca spazio. Toglierle non passa dal Cestino e non si può annullare; macOS ne creerà di nuove.",
                  systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(.orange)
            if let bytes = model.reclaimable, bytes > 0 {
                let size = Bytes.format(bytes)
                infoLine(L("Spazio liberabile"),
                         L("circa \(size) che macOS può liberare da solo (istantanee comprese). Quanto occupa ogni istantanea non si può sapere con precisione."))
            } else {
                infoLine(L("Spazio liberabile"), L("non si può sapere con precisione quanto occupa ogni istantanea."))
            }

            if !model.snapshotsLoaded {
                Text("Leggo l'elenco…").font(.callout).foregroundStyle(.secondary)
            } else if model.snapshots.isEmpty {
                Text("Nessuna istantanea locale in questo momento.").font(.callout)
            } else {
                Text("Istantanee presenti: \(model.snapshots.count)").font(.callout.bold()).padding(.top, 4)
                ForEach(model.snapshots) { snapshot in
                    HStack {
                        Image(systemName: "clock")
                        Text(snapshotLabel(snapshot))
                        Text(snapshot.stamp).font(.caption.monospaced()).foregroundStyle(.secondary)
                        Spacer()
                        Button("Elimina quella del \(snapshotLabel(snapshot))") { pending = .deleteSnapshot(snapshot) }
                            .disabled(model.busy)
                    }
                }
                HStack {
                    Button("Assottiglia") { pending = .thinSnapshots }
                        .disabled(model.busy)
                    Text("Chiede a macOS di togliere le più vecchie e liberare più spazio possibile.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .padding(.top, 4)
            }
            if let result = model.snapshotResult {
                resultView(result)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.card, in: RoundedRectangle(cornerRadius: 12))
    }

    private func snapshotLabel(_ snapshot: LocalSnapshot) -> String {
        snapshot.date.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? snapshot.stamp
    }

    // MARK: - Conferme

    private func confirmTitle(_ pending: MaintenancePending) -> String {
        switch pending {
        case .task(let task): return task.title + "?"
        case .thinSnapshots: return L("Assottigliare le istantanee locali?")
        case .deleteSnapshot(let snapshot):
            let label = snapshotLabel(snapshot)
            return L("Eliminare l'istantanea del \(label)?")
        }
    }

    private func confirmButton(_ pending: MaintenancePending) -> String {
        switch pending {
        case .task: return L("Esegui")
        case .thinSnapshots: return L("Assottiglia")
        case .deleteSnapshot: return L("Elimina l'istantanea")
        }
    }

    private func confirmText(_ pending: MaintenancePending) -> String {
        switch pending {
        case .task(let task):
            var text = task.explanation
            if let warning = task.warning { text += "\n\n" + warning }
            text += L("\n\nNon passa dal Cestino e non si annulla; i tuoi file non vengono toccati. Viene annotato nel registro delle operazioni (in Regole di sicurezza).")
            if task.needsAdmin { text += L("\n\nmacOS chiederà la password di amministratore.") }
            return text + L("\n\nComando: ") + SystemMaintenance.commandText(for: task.kind)
        case .thinSnapshots:
            return L("macOS toglie le istantanee locali più vecchie per liberare spazio. Non passa dal Cestino e non è ripristinabile; macOS ne creerà di nuove. I tuoi file e i backup sul disco esterno non vengono toccati.")
                + L("\n\nmacOS chiederà la password di amministratore.") + L("\n\nComando: ") + SystemMaintenance.thinSnapshotsCommand
        case .deleteSnapshot(let snapshot):
            return L("Sparisce solo questa «fotografia» locale. Non passa dal Cestino e non è ripristinabile; macOS ne creerà di nuove. I tuoi file e i backup sul disco esterno non vengono toccati.")
                + L("\n\nmacOS chiederà la password di amministratore.") + L("\n\nComando: ")
                + (SystemMaintenance.deleteSnapshotCommand(stamp: snapshot.stamp) ?? L("non valido"))
        }
    }
}
