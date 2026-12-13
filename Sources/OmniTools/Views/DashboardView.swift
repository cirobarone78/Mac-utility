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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmingRestore = false
    @State private var message: String?

    /// Apre la schermata «Pulizia intelligente». Funziona da sola appena l'elenco `Module` ha il caso
    /// `smartCare`; chi vuole può sostituirla con una propria azione.
    @MainActor static var openSmartCare: @MainActor () -> Void = {
        if let module = Module(rawValue: "smartCare") { AppState.shared.selection = module }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.s5) {
                // Saluto a sinistra e salute del Mac a destra; se non c'è posto, uno sotto l'altro.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: DS.s5) {
                        // idealWidth: ViewThatFits misura la misura ideale, che per i testi lunghi è enorme.
                        greetingHeader.frame(minWidth: 200, idealWidth: 260, maxWidth: 340, alignment: .leading)
                        healthCard.frame(minWidth: 460, idealWidth: 540, maxWidth: .infinity)
                    }
                    VStack(alignment: .leading, spacing: DS.s4) {
                        greetingHeader
                        healthCard
                    }
                }

                groupsGrid
                gauges
                alerts
                lastOperation
            }
            .padding(DS.s5)
            .pageColumn()
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: message)
        }
        .onAppear { health.refresh() }
        .confirmationDialog("Rimettere tutto com'era?", isPresented: $confirmingRestore) {
            Button("Ripristina") { message = health.restoreLast() }
        } message: {
            Text("I file dell'ultima operazione tornano dove stavano. Funziona finché non hai svuotato il Cestino.")
        }
    }

    // MARK: Saluto

    /// Saluto per fascia oraria (ora del Mac).
    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<13: return L("Buongiorno")
        case 13..<18: return L("Buon pomeriggio")
        default: return L("Buonasera")
        }
    }

    private var greetingHeader: some View {
        VStack(alignment: .leading, spacing: DS.s1) {
            Text(greeting)
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text("Lo stato del tuo Mac a colpo d'occhio")
                .font(.title3)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Salute del Mac

    private var healthCard: some View {
        HStack(alignment: .center, spacing: DS.s5) {
            HealthRing(score: health.score?.score, size: 140, lineWidth: 13, label: health.score?.label)
            VStack(alignment: .leading, spacing: 10) {
                Text("Salute del Mac").font(.title3.bold())
                if let score = health.score {
                    ForEach(score.top(3)) { factor in
                        HStack(alignment: .firstTextBaseline, spacing: DS.s2) {
                            Image(systemName: factor.severity.symbol)
                                .foregroundStyle(factor.severity.color).frame(width: 18)
                            Text(factor.text).font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } else {
                    HStack(spacing: DS.s2) {
                        ProgressView().controlSize(.small)
                        Text("Sto controllando spazio, backup, protezioni e batteria…")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: DS.s3) {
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
                .padding(.top, DS.s1)
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .omniCard()
    }

    // MARK: Gruppi

    private var groupsGrid: some View {
        VStack(alignment: .leading, spacing: DS.s3) {
            Text("Strumenti").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: DS.tileMin, maximum: 420), spacing: DS.s4)], spacing: DS.s4) {
                ForEach(SidebarGroup.all) { group in
                    let line = status(for: group)
                    FeatureTile(icon: group.icon, color: group.color, title: group.title,
                                status: line.text, statusColor: line.color,
                                open: { state.navigate(to: .group(group.id)) })
                }
            }
        }
    }

    /// Il gruppo che si occupa di un'area del punteggio di salute.
    private func groupID(for area: HealthScore.Area) -> SidebarGroup.ID {
        switch area {
        case .space: return .storage
        case .reclaimable: return .care
        case .backup, .protection: return .protection
        case .updates: return .apps
        case .battery: return .performance
        }
    }

    /// Riga di stato del riquadro di un gruppo, SOLO dai dati già calcolati da HealthCenter:
    /// il problema peggiore del gruppo, «Tutto a posto» se le sue aree sono in ordine,
    /// la descrizione fissa se il gruppo non ha aree nel punteggio o il punteggio non c'è ancora.
    private func status(for group: SidebarGroup) -> (text: String, color: Color?) {
        guard let score = health.score else { return (group.blurb, nil) }
        let factors = score.factors.filter { groupID(for: $0.area) == group.id }
        guard !factors.isEmpty else { return (group.blurb, nil) }
        let worst = factors.filter { $0.penalty > 0 }
            .max { ($0.severity, $0.penalty) < ($1.severity, $1.penalty) }
        guard let worst else { return (L("Tutto a posto"), Color.dsGreen) }
        return (worst.text, textColor(for: worst.severity))
    }

    /// Colore del TESTO di stato: coppie scuro/chiaro leggibili su Brand.card (il giallo e il rosso
    /// di sistema non reggono il contrasto su bianco). L'informazione resta in grigio.
    private func textColor(for severity: HealthScore.Severity) -> Color? {
        switch severity {
        case .ok: return Color.dsGreen
        case .info: return nil
        case .warning: return Color.dsOrange
        case .critical: return Color(dark: 0xF87171, light: 0xB91C1C)
        }
    }

    // MARK: Indicatori in tempo reale

    private var gauges: some View {
        let s = monitor.snapshot
        let usedDisk = s.diskTotal - s.diskFree
        let diskFree = Bytes.format(s.diskFree)
        let diskTotal = Bytes.format(s.diskTotal)
        let memUsed = Bytes.format(Int64(s.memoryUsed))
        let memTotal = Bytes.format(Int64(s.memoryTotal))
        let cpuPercent = "\(Int(s.cpuUsage * 100))%"
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 360), spacing: DS.s3)], spacing: DS.s3) {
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
            VStack(alignment: .leading, spacing: DS.s2) {
                Text("Avvisi").font(.headline).accessibilityAddTraits(.isHeader)
                if issues.isEmpty {
                    Label("Nessun avviso: backup, protezioni e spazio sono a posto.", systemImage: "checkmark.circle")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(issues) { factor in
                    HStack(alignment: .center, spacing: DS.s3) {
                        IconBadge(symbol: factor.severity.symbol, color: factor.severity.color, size: 36, style: .soft)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(factor.area.title).font(.callout.bold())
                            Text(factor.text).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: DS.s2)
                        if let target = module(for: factor.area) {
                            Button("Apri") { state.selection = target }.buttonStyle(.link)
                        } else {
                            Button("Pulizia intelligente") { DashboardView.openSmartCare() }.buttonStyle(.link)
                        }
                    }
                    .padding(DS.s3)
                    .omniCard(accent: factor.severity.color)
                }
            }
        }
    }

    // MARK: Ultima operazione

    @ViewBuilder
    private var lastOperation: some View {
        if let op = health.lastOperation {
            VStack(alignment: .leading, spacing: DS.s2) {
                Text("Ultima operazione").font(.headline).accessibilityAddTraits(.isHeader)
                HStack(spacing: DS.s3) {
                    IconBadge(symbol: Module.history.icon, color: .dsSlate, size: 36, style: .soft)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(op.kind).font(.callout.bold())
                        Text(op.summary).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                        Text(op.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: DS.s2)
                    Button("Ripristina…") { confirmingRestore = true }
                    Button("Cronologia") { state.selection = .history }.buttonStyle(.link)
                }
                .padding(DS.s3)
                .omniCard(accent: .dsSlate)
            }
        }
        if let message {
            Text(message).font(.callout)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Brand.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: DS.radiusSmall))
                .transition(.opacity)
        }
    }
}

/// Anello grande con il punteggio di salute (0-100) e, se c'è, l'etichetta («Ottimo», «Buono»…).
struct HealthRing: View {
    /// nil = calcolo in corso.
    let score: Int?
    var size: CGFloat = 150
    var lineWidth: CGFloat = 14
    var label: String? = nil
    /// Interno (non private) per lasciare pubblico l'init sintetizzato.
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.accessibilityReduceTransparency) var reduceTransparency

    private var color: Color {
        guard let score else { return .secondary }
        switch HealthScore.level(for: score) {
        case .excellent, .good: return Brand.accent
        case .fair: return .orange
        case .attention: return .red
        }
    }

    /// Quota dell'anello riempita (0-1).
    private var fraction: CGFloat { CGFloat(min(100, max(0, score ?? 0))) / 100 }

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: lineWidth)
            Circle().trim(from: 0, to: fraction)
                // Sfumatura lungo l'arco: il tratto si accende fino alla punta (gradiente e arco ruotano insieme,
                // quindi l'angolo parte da 0 = inizio dell'arco e finisce dove finisce l'arco).
                .stroke(AngularGradient(colors: [color.opacity(0.55), color], center: .center,
                                        startAngle: .degrees(0), endAngle: .degrees(360 * Double(max(0.01, fraction)))),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .shadow(color: color.opacity(reduceTransparency ? 0 : 0.5), radius: 6)   // alone solo sull'arco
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
        .animation(reduceMotion ? nil : .easeOut(duration: 0.5), value: score ?? 0)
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
    /// Interno (non private) per lasciare pubblico l'init sintetizzato.
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    private var color: Color {
        let v = value ?? 0
        let level = lowIsBad ? 1 - v : v
        return level > 0.9 ? .red : level > 0.75 ? .orange : Brand.accent
    }

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().stroke(.quaternary, lineWidth: 6)
                Circle().trim(from: 0, to: min(1, max(0, value ?? 0)))
                    .stroke(color, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(value.map { "\(Int($0 * 100))%" } ?? "–").font(.system(.callout, design: .rounded).bold())
            }
            .frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(DS.s3)
        .omniCard()
        .animation(reduceMotion ? nil : .easeOut(duration: 0.4), value: value ?? 0)
    }
}
