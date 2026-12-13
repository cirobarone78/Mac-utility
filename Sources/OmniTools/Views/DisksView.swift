import SwiftUI
import AppKit
import UtilityCore

/// Esito del controllo in sola lettura, passato tra la coda dedicata e il chiamante.
struct VerifyOutcome: Sendable {
    let started: Bool
    let ok: Bool
    let output: String
}

/// Esito dell'espulsione di un disco (calcolato fuori dal thread principale).
enum DiskEjectOutcome: Sendable {
    case timeMachineBusy
    case done
    /// Non espulso: i programmi che lo stanno usando (vuoto se non si sa).
    case failed([String])
}

/// Esegue un lavoro bloccante (programmi di sistema, letture lente) su una coda GCD
/// dedicata, così non occupa i thread del pool di Swift concurrency anche per molti minuti.
func offPool<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { (cont: CheckedContinuation<T, Never>) in
        DispatchQueue.global(qos: .utility).async {
            cont.resume(returning: work())
        }
    }
}

/// «Dischi esterni»: elenca i dischi collegati, ne spiega salute e avvisi, li espelle in sicurezza.
/// Non formatta, non ripara e non cancella mai nulla.
@MainActor
final class DisksModel: ObservableObject {
    @Published var volumes: [ExternalVolume] = []
    @Published var loading = false
    /// true dopo la prima lettura (prima non si mostra «Nessun disco»).
    @Published var loaded = false
    /// Esito dell'espulsione o del controllo, mostrato in alto.
    @Published var message: String?
    /// Controllo, misura della velocità o espulsione in corso su questo volume.
    @Published var busyVolumeID: String?
    /// id del volume → MB/s.
    @Published var speed: [String: Double] = [:]
    /// Volumi su cui la misura è stata provata (anche senza risultato).
    @Published var speedTried: Set<String> = []
    @Published var verifyOutput: [String: String] = [:]
    @Published var verifyOK: [String: Bool] = [:]
    private var reloadPending = false

    func load() {
        // Montaggi e smontaggi arrivano a raffiche: una lettura alla volta, più una finale.
        if loading { reloadPending = true; return }
        loading = true
        Task {
            volumes = await Self.read()
            loading = false
            loaded = true
            if reloadPending {
                reloadPending = false
                load()
            }
        }
    }

    nonisolated static func read() async -> [ExternalVolume] {
        await offPool { ExternalDiskCollector.collect() }
    }

    // MARK: Espulsione

    func eject(_ v: ExternalVolume) {
        guard let mountPoint = v.mountPoint, busyVolumeID == nil else { return }
        busyVolumeID = v.id
        message = nil
        let name = v.name, timeMachine = v.isTimeMachine
        Task {
            let outcome = await Self.performEject(mountPoint: mountPoint, timeMachine: timeMachine)
            busyVolumeID = nil
            switch outcome {
            case .timeMachineBusy:
                message = L("Time Machine sta facendo il backup su «\(name)»: aspetta che finisca, poi riprova.")
            case .done:
                message = L("«\(name)» espulso: ora puoi scollegarlo.")
                load()
            case .failed(let who):
                if who.isEmpty {
                    message = L("Non riesco a espellere «\(name)». Chiudi le app che potrebbero usarlo, aspetta qualche secondo e riprova; se non basta, spegni il Mac prima di scollegarlo.")
                } else {
                    let users = who.joined(separator: ", ")
                    message = L("Non riesco a espellere «\(name)»: lo stanno usando \(users). Chiudi queste app (o chiudi i loro documenti aperti dal disco) e riprova.")
                }
            }
        }
    }

    /// Espulsione normale, mai forzata: se il disco è in uso il sistema rifiuta e si dice chi lo usa.
    nonisolated static func performEject(mountPoint: String, timeMachine: Bool) async -> DiskEjectOutcome {
        if timeMachine && ExternalDiskCollector.timeMachineRunning() { return .timeMachineBusy }
        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: URL(fileURLWithPath: mountPoint))
            return .done
        } catch {
            return .failed(ExternalDiskCollector.blockingProcesses(mountPoint: mountPoint))
        }
    }

    // MARK: Controllo in sola lettura

    func verify(_ v: ExternalVolume) {
        guard let mountPoint = v.mountPoint, busyVolumeID == nil else { return }
        busyVolumeID = v.id
        verifyOutput[v.id] = nil
        verifyOK[v.id] = nil
        let id = v.id, name = v.name, timeMachine = v.isTimeMachine
        Task {
            let result = await Self.runVerify(mountPoint: mountPoint, timeMachine: timeMachine)
            busyVolumeID = nil
            guard let result else {
                message = L("Time Machine sta facendo il backup su «\(name)»: aspetta che finisca, poi riprova.")
                return
            }
            verifyOK[id] = result.ok
            // Le ultime righe bastano: l'esito di diskutil è in fondo.
            // Il prefisso «controllo non completato» deve restare in testa, anche quando si taglia.
            let note = ExternalDiskCollector.verifyIncompleteNote
            let incomplete = result.output.hasPrefix(note)
            let tail = result.output.count > 4000 ? "…" + String(result.output.suffix(4000)) : result.output
            verifyOutput[id] = incomplete && !tail.hasPrefix(note) ? note + "\n" + tail : tail
        }
    }

    /// nil = non avviato perché Time Machine sta scrivendo su quel disco.
    nonisolated static func runVerify(mountPoint: String, timeMachine: Bool) async -> (ok: Bool, output: String)? {
        // diskutil verifyVolume può durare fino a 30 minuti: gira su una coda dedicata.
        let outcome: VerifyOutcome = await offPool {
            if timeMachine && ExternalDiskCollector.timeMachineRunning() { return VerifyOutcome(started: false, ok: false, output: "") }
            let r = ExternalDiskCollector.verify(mountPoint: mountPoint)
            return VerifyOutcome(started: true, ok: r.ok, output: r.output)
        }
        guard outcome.started else { return nil }
        return (ok: outcome.ok, output: outcome.output)
    }

    // MARK: Velocità di lettura

    func measureSpeed(_ v: ExternalVolume) {
        guard let mountPoint = v.mountPoint, busyVolumeID == nil else { return }
        busyVolumeID = v.id
        speed[v.id] = nil
        let id = v.id
        Task {
            let result = await Self.readSpeed(root: URL(fileURLWithPath: mountPoint))
            busyVolumeID = nil
            speedTried.insert(id)
            speed[id] = result
        }
    }

    nonisolated static func readSpeed(root: URL) async -> Double? {
        await offPool { ExternalDiskCollector.readSpeed(root: root) }
    }

    // MARK: Scorciatoie verso gli altri moduli (nessuna nuova scansione qui)

    func openSpace(_ mountPoint: String) {
        let m = ModelStore.shared.space
        m.path = [URL(fileURLWithPath: mountPoint)]
        m.mode = .folders
        m.load()
        AppState.shared.selection = .space
    }

    func openPhotos(_ mountPoint: String) {
        let m = ModelStore.shared.photos
        m.useLibrary = false
        m.folder = URL(fileURLWithPath: mountPoint)
        AppState.shared.selection = .photos
    }

    func openDuplicates(_ mountPoint: String) {
        ModelStore.shared.duplicates.root = URL(fileURLWithPath: mountPoint)
        AppState.shared.selection = .duplicates
    }
}

struct DisksView: View {
    @ObservedObject private var model = ModelStore.shared.disks
    @AppStorage(DisksWatcher.enabledKey) private var notifyOnMount = false

    var body: some View {
        ModulePage(.disks, subtitle: L("I dischi USB, le chiavette e le schede SD collegate al Mac.")) {
          VStack(alignment: .leading, spacing: 0) {
            if let m = model.message {
                HStack {
                    Text(m).font(.callout)
                    Spacer()
                    Button { model.message = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                }
                .padding(10).omniCard(accent: .dsBlue)
                .padding(.horizontal, 20).padding(.bottom, 8)
            }
            if model.loaded && model.volumes.isEmpty && !model.loading {
                EmptyStateCard(symbol: "externaldrive.badge.questionmark", color: .dsBlue,
                               title: Text("Nessun disco esterno collegato"),
                               detail: Text("Collega un disco USB, una chiavetta o una scheda SD e comparirà qui."))
                    .frame(maxHeight: 260)
            }
            List {
                ForEach(model.volumes) { v in
                    Section(v.name) {
                        volumeRows(v)
                    }
                }
                Section {
                    Toggle("Avvisami quando collego un disco", isOn: $notifyOnMount)
                        .onChange(of: notifyOnMount) { if notifyOnMount { Notifier.requestPermission() } }
                    HStack {
                        Button("Aggiorna") { model.load() }.disabled(model.loading)
                        if model.loading { ProgressView().controlSize(.small) }
                    }
                }
                Section {
                    Text("OmniTools non formatta, non ripara e non cancella mai nulla dai dischi esterni.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
          }
        }
        .onAppear { if model.volumes.isEmpty { model.load() } }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            model.load()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            model.load()
        }
    }

    // MARK: Un disco

    @ViewBuilder private func volumeRows(_ v: ExternalVolume) -> some View {
        if let mountPoint = v.mountPoint {
            HStack(alignment: .top, spacing: 30) {
                tile(L("Capienza"), v.totalBytes.map { Bytes.format($0) } ?? "–")
                tile(L("Liberi"), freeText(v))
                tile(L("Formato"), v.fileSystem.label)
                tile(L("Collegamento"), v.bus.label)
            }
            .padding(.vertical, 4)
            if !v.isNetwork {
                row(L("Cifratura"), v.isEncrypted ? L("sì") : L("no"))
            }
            row(L("Espellibile"), v.isEjectable ? L("sì") : L("no"))
            if v.isTimeMachine {
                Label("Disco dei backup di Time Machine", systemImage: "externaldrive.badge.timemachine")
                    .foregroundStyle(Brand.accent)
            }
            if !v.isNetwork {
                health(v)
            }
            ForEach(DiskAdvice.warnings(for: v)) { w in
                warning(w)
            }
            actions(v, mountPoint: mountPoint)
        } else {
            Text("Collegato ma non in uso (non montato). Se non te lo aspetti, scollegalo e ricollegalo.")
                .foregroundStyle(.secondary)
        }
    }

    private func health(_ v: ExternalVolume) -> some View {
        let text = DiskAdvice.smartText(v.smart)
        let icon: String
        let color: Color
        switch v.smart {
        case .verified: icon = "checkmark.circle"; color = Brand.accent
        case .failing: icon = "exclamationmark.triangle.fill"; color = .red
        case .notSupported, .unknown: icon = "questionmark.circle"; color = .secondary
        }
        return VStack(alignment: .leading, spacing: 2) {
            Label(text.title, systemImage: icon).foregroundStyle(color)
            Text(text.detail).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func warning(_ w: DiskWarning) -> some View {
        let icon: String
        let color: Color
        switch w.level {
        case .critical: icon = "xmark.octagon.fill"; color = .red
        case .warning: icon = "exclamationmark.triangle.fill"; color = .orange
        case .info: icon = "info.circle"; color = .secondary
        }
        return VStack(alignment: .leading, spacing: 2) {
            Label(w.title, systemImage: icon).foregroundStyle(color)
            Text(w.detail).font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func actions(_ v: ExternalVolume, mountPoint: String) -> some View {
        let busy = model.busyVolumeID != nil
        HStack {
            Button(v.isNetwork ? L("Scollega") : L("Espelli in sicurezza")) { model.eject(v) }
                .buttonStyle(.borderedProminent)
                .disabled(busy)
            Button("Mostra nel Finder") { Finder.reveal(URL(fileURLWithPath: mountPoint)) }
            if model.busyVolumeID == v.id { ProgressView().controlSize(.small) }
        }
        if !v.isNetwork {
            // Sul disco di Time Machine niente scorciatoie verso moduli che possono spostare file nel Cestino.
            if !v.isTimeMachine {
                HStack {
                    Button("Cosa occupa più spazio") { model.openSpace(mountPoint) }
                    Button("Foto e doppioni") { model.openPhotos(mountPoint) }
                    Button("Cerca duplicati") { model.openDuplicates(mountPoint) }
                }
            }
            HStack {
                if v.fileSystem != .ntfs {
                    Button("Controlla il disco (sola lettura)") { model.verify(v) }.disabled(busy)
                }
                if !v.isTimeMachine {
                    Button("Misura la velocità di lettura") { model.measureSpeed(v) }.disabled(busy)
                }
            }
            verifyResult(v)
            if let s = model.speed[v.id] {
                Text("≈ \(speedText(s)) MB/s (misura indicativa)")
            } else if model.speedTried.contains(v.id) {
                Text("Non ci sono abbastanza file sul disco per misurare la velocità.").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func verifyResult(_ v: ExternalVolume) -> some View {
        if let out = model.verifyOutput[v.id] {
            if out.hasPrefix(ExternalDiskCollector.verifyIncompleteNote) {
                Label(ExternalDiskCollector.verifyIncompleteNote, systemImage: "questionmark.circle")
                    .foregroundStyle(.secondary)
            } else if model.verifyOK[v.id] == true {
                Label("Nessun problema trovato nella struttura del disco.", systemImage: "checkmark.circle")
                    .foregroundStyle(Brand.accent)
            } else {
                Label("Il controllo ha trovato problemi. OmniTools non ripara i dischi: copia i file importanti, poi usa Utility Disco di Apple.",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.orange)
                Text(out).font(.caption).monospaced().textSelection(.enabled)
            }
        }
    }

    // MARK: Aiuti

    private func freeText(_ v: ExternalVolume) -> String {
        guard let free = v.freeBytes else { return "–" }
        guard let total = v.totalBytes, total > 0 else { return Bytes.format(free) }
        let percent = Int((Double(free) / Double(total) * 100).rounded())
        return "\(Bytes.format(free)) (\(percent)%)"
    }

    private func speedText(_ s: Double) -> String {
        s >= 10 ? "\(Int(s.rounded()))" : String(format: "%.1f", s).replacingOccurrences(of: ".", with: AppLocalization.decimalSeparator)
    }

    private func tile(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline.monospacedDigit())
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value)
        }
    }
}
