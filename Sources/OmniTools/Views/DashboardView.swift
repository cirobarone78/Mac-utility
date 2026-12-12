import SwiftUI
import UtilityCore

/// Il punteggio di salute del Mac per la Panoramica: si calcola in sottofondo con dati rapidi
/// (niente internet, niente scansione delle cartelle) e resta in memoria per 10 minuti.
@MainActor
final class HealthCenter: ObservableObject {
    static let shared = HealthCenter()
    /// Per quanto tempo il punteggio calcolato resta valido.
    static let lifetime: TimeInterval = 600

    @Published private(set) var score: HealthScore?
    @Published private(set) var loading = false
    /// L'ultima operazione non ancora ripristinata (pulizia, duplicati, riordino…).
    @Published private(set) var lastOperation: OperationRecord?
    private var computedAt: Date?
    /// Dati lenti (spazio recuperabile, aggiornamenti) arrivati dall'ultima «Pulizia intelligente».
    private var extra: (reclaimable: Int64?, updates: Int?, at: Date)?

    /// Da chiamare quando si apre la Panoramica: ricalcola solo se il dato ha più di 10 minuti.
    func refresh(force: Bool = false) {
        reloadLastOperation()
        if !force, let at = computedAt, Date().timeIntervalSince(at) < Self.lifetime { return }
        guard !loading else { return }
        loading = true
        Task {
            var inputs = await Self.quick()
            fill(&inputs)
            score = HealthScore.compute(inputs)
            computedAt = Date()
            loading = false
        }
    }

    /// Aggiunge ai dati rapidi quelli lenti già noti: prima dall'ultima «Pulizia intelligente»
    /// (entro un giorno), poi dall'ultimo controllo periodico (entro otto giorni).
    private func fill(_ inputs: inout HealthInputs) {
        let now = Date()
        if let extra, now.timeIntervalSince(extra.at) < 86_400 {
            inputs.reclaimableBytes = extra.reclaimable
            inputs.updatesBehind = extra.updates
        }
        if let last = Maintenance.shared.last, now.timeIntervalSince(last.date) < 8 * 86_400 {
            if inputs.reclaimableBytes == nil { inputs.reclaimableBytes = last.cleanableBytes }
            // Elenco vuoto può voler dire «non controllato»: si usa solo se dice qualcosa.
            if inputs.updatesBehind == nil, !last.updates.isEmpty { inputs.updatesBehind = last.updates.count }
        }
    }

    /// La «Pulizia intelligente» ha appena finito: i suoi dati sono più completi di quelli rapidi.
    func merge(_ inputs: HealthInputs) {
        extra = (inputs.reclaimableBytes, inputs.updatesBehind, Date())
        score = HealthScore.compute(inputs)
        computedAt = Date()
    }

    func reloadLastOperation() {
        Task { lastOperation = await Self.latest() }
    }

    /// Ripristina l'ultima operazione; restituisce il messaggio per l'utente.
    func restoreLast() -> String {
        guard let id = lastOperation?.id else { return L("Non c'è nulla da ripristinare.") }
        let message = Restore.run(id) ?? L("Questa operazione è già stata ripristinata.")
        lastOperation = nil
        reloadLastOperation()
        return message
    }

    nonisolated static func quick() async -> HealthInputs { await SmartCare.quickInputs() }
    nonisolated static func latest() async -> OperationRecord? { OperationLog.latest() }
}

extension HealthScore.Severity {
    var color: Color {
        switch self {
        case .ok: return Brand.accent
        case .info: return .yellow
        case .warning: return .orange
        case .critical: return .red
        }
    }

    var symbol: String {
        switch self {
        case .ok: return "checkmark.circle.fill"
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .critical: return "exclamationmark.octagon.fill"
        }
    }
}

struct DashboardView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var monitor: SystemMonitor
    @ObservedObject private var health = HealthCenter.shared
    @State private var confirmingRestore = false
    @State private var message: String?

    /// Apre la schermata «Pulizia intelligente». Funziona da sola appena l'elenco `Module` ha il caso
    /// `smartCare`; chi vuole può sostituirla con una propria azione.
    @MainActor static var openSmartCare: @MainActor () -> Void = {
        if let module = Module(rawValue: "smartCare") { AppState.shared.selection = module }
    }

    var body: some View {
        let s = monitor.snapshot
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ModuleHeader(module: .dashboard, subtitle: L("Lo stato del tuo Mac a colpo d'occhio"))
                healthCard
                    .padding(.horizontal, 20).padding(.top, 12)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 16)], spacing: 16) {
                    let usedDisk = s.diskTotal - s.diskFree
                    let diskFree = Bytes.format(s.diskFree)
                    let diskTotal = Bytes.format(s.diskTotal)
                    let memUsed = Bytes.format(Int64(s.memoryUsed))
                    let memTotal = Bytes.format(Int64(s.memoryTotal))
                    let cpuPercent = "\(Int(s.cpuUsage * 100))%"
                    Gauge3(title: L("Disco"), value: s.diskTotal > 0 ? Double(usedDisk) / Double(s.diskTotal) : nil,
                           detail: s.diskTotal > 0
                               ? L("\(diskFree) liberi su \(diskTotal)") : L("lettura in corso…"))
                    Gauge3(title: L("Memoria"), value: s.memoryUsed > 0 ? Double(s.memoryUsed) / Double(max(1, s.memoryTotal)) : nil,
                           detail: s.memoryUsed > 0
                               ? L("\(memUsed) di \(memTotal)") : L("lettura in corso…"))
                    Gauge3(title: L("Processore"), value: s.ready ? s.cpuUsage : nil,
                           detail: L("\(cpuPercent) in uso"))
                    if let b = s.battery {
                        Gauge3(title: L("Batteria"), value: b,
                               detail: s.charging ? L("Collegato all'alimentazione") : L("A batteria"), lowIsBad: true)
                    }
                }
                .padding(20)

                alerts
                lastOperation

                Text("Azioni rapide").font(.headline).padding(.horizontal, 20)
                HStack(spacing: 12) {
                    quick(.cleanup, L("Libera spazio"))
                    quick(.space, L("Cosa occupa il disco?"))
                    quick(.duplicates, L("Cerca duplicati"))
                }
                .padding(20)
            }
        }
        .onAppear { health.refresh() }
        .confirmationDialog("Rimettere tutto com'era?", isPresented: $confirmingRestore) {
            Button("Ripristina") { message = health.restoreLast() }
        } message: {
            Text("I file dell'ultima operazione tornano dove stavano. Funziona finché non hai svuotato il Cestino.")
        }
    }

    // MARK: Salute del Mac

    private var healthCard: some View {
        HStack(alignment: .center, spacing: 24) {
            HealthRing(score: health.score?.score, size: 150, lineWidth: 14, label: health.score?.label)
            VStack(alignment: .leading, spacing: 10) {
                Text("Salute del Mac").font(.title3.bold())
                if let score = health.score {
                    ForEach(score.top(3)) { factor in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: factor.severity.symbol)
                                .foregroundStyle(factor.severity.color).frame(width: 18)
                            Text(factor.text).font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Sto controllando spazio, backup, protezioni e batteria…")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 12) {
                    Button { DashboardView.openSmartCare() } label: {
                        Label("Pulizia intelligente", systemImage: "wand.and.stars").frame(minHeight: 30)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .help("Un solo controllo per spazio, protezione, aggiornamenti, backup e prestazioni.")
                    Button("Ricalcola") { health.refresh(force: true) }
                        .disabled(health.loading)
                        .help("Il punteggio si aggiorna da solo ogni 10 minuti.")
                    if health.loading && health.score != nil { ProgressView().controlSize(.small) }
                }
                .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .background(Brand.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Brand.accent.opacity(0.18)))
    }

    // MARK: Avvisi

    private func module(for area: HealthScore.Area) -> Module? {
        switch area {
        case .space: return .space
        case .backup: return .backup
        case .protection: return .security
        case .updates: return .updates
        case .battery: return .battery
        case .reclaimable: return nil
        }
    }

    @ViewBuilder
    private var alerts: some View {
        if let score = health.score {
            let issues = score.issues
            VStack(alignment: .leading, spacing: 8) {
                Text("Avvisi").font(.headline)
                if issues.isEmpty {
                    Label("Nessun avviso: backup, protezioni e spazio sono a posto.", systemImage: "checkmark.circle")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(issues) { factor in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: factor.severity.symbol)
                            .foregroundStyle(factor.severity.color).frame(width: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(factor.area.title).font(.callout.bold())
                            Text(factor.text).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        if let target = module(for: factor.area) {
                            Button("Apri") { state.selection = target }.buttonStyle(.link)
                        } else {
                            Button("Pulizia intelligente") { DashboardView.openSmartCare() }.buttonStyle(.link)
                        }
                    }
                    .padding(10)
                    .background(Brand.card, in: RoundedRectangle(cornerRadius: 10))
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
    }

    // MARK: Ultima operazione

    @ViewBuilder
    private var lastOperation: some View {
        if let op = health.lastOperation {
            VStack(alignment: .leading, spacing: 8) {
                Text("Ultima operazione").font(.headline)
                HStack(spacing: 12) {
                    Image(systemName: Module.history.icon).foregroundStyle(Brand.accent).frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(op.kind).font(.callout.bold())
                        Text(op.summary).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                        Text(op.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 8)
                    Button("Ripristina…") { confirmingRestore = true }
                    Button("Cronologia") { state.selection = .history }.buttonStyle(.link)
                }
                .padding(10)
                .background(Brand.card, in: RoundedRectangle(cornerRadius: 10))
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        if let message {
            Text(message).font(.callout)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Brand.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
        }
    }

    private func quick(_ m: Module, _ text: String) -> some View {
        Button { state.selection = m } label: {
            Label(text, systemImage: m.icon).frame(maxWidth: .infinity, minHeight: 34)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
    }
}

/// Anello grande con il punteggio di salute (0-100) e, se c'è, l'etichetta («Ottimo», «Buono»…).
struct HealthRing: View {
    /// nil = calcolo in corso.
    let score: Int?
    var size: CGFloat = 150
    var lineWidth: CGFloat = 14
    var label: String? = nil

    private var color: Color {
        guard let score else { return .secondary }
        switch HealthScore.level(for: score) {
        case .excellent, .good: return Brand.accent
        case .fair: return .orange
        case .attention: return .red
        }
    }

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: lineWidth)
            Circle().trim(from: 0, to: CGFloat(min(100, max(0, score ?? 0))) / 100)
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 2) {
                Text(score.map { String($0) } ?? "–")
                    .font(.system(size: size * 0.32, weight: .bold, design: .rounded))
                    .monospacedDigit()
                if let label {
                    Text(label).font(.callout.weight(.semibold)).foregroundStyle(color)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            .padding(.horizontal, lineWidth + 4)
        }
        .frame(width: size, height: size)
        .animation(.easeOut(duration: 0.5), value: score ?? 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(score.map { L("Salute del Mac: \($0) su 100") } ?? L("Salute del Mac: calcolo in corso")))
    }
}

/// Riquadro con anello di riempimento.
struct Gauge3: View {
    let title: String
    /// nil = dato non ancora disponibile.
    let value: Double?
    let detail: String
    /// Per la batteria è il valore basso a essere un problema.
    var lowIsBad = false

    private var color: Color {
        let v = value ?? 0
        let level = lowIsBad ? 1 - v : v
        return level > 0.9 ? .red : level > 0.75 ? .orange : Brand.accent
    }

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().stroke(.quaternary, lineWidth: 8)
                Circle().trim(from: 0, to: min(1, max(0, value ?? 0)))
                    .stroke(color, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(value.map { "\(Int($0 * 100))%" } ?? "–").font(.system(.callout, design: .rounded).bold())
            }
            .frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Brand.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Brand.accent.opacity(0.18)))
        .animation(.easeOut(duration: 0.4), value: value ?? 0)
    }
}
