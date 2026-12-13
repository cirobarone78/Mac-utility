import SwiftUI
import AppKit
import UtilityCore

/// Icona della barra dei menu: monocromatica ("template"), macOS la colora secondo il tema.
/// Non osserva il monitor di sistema: lo fa solo `MenuBarStats`, e solo se c'è qualcosa da scrivere
/// accanto all'icona. Così, senza indicatori, la barra non si ridisegna a ogni lettura.
struct MenuBarLabel: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var media = MediaMonitor.shared
    @AppStorage(MenuBarPrefs.free) private var showFree = false
    @AppStorage(MenuBarPrefs.cpu) private var showCPU = false
    @AppStorage(MenuBarPrefs.memory) private var showMemory = false
    @AppStorage(MenuBarPrefs.network) private var showNetwork = false
    @AppStorage(MenuBarPrefs.temperature) private var showTemperature = false

    var body: some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: NotificationRouter.openMainWindow)) { _ in
                NotificationRouter.shared.pendingOpen = false
                NSApp.setActivationPolicy(.regular)
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
    }

    private var content: some View {
        HStack(spacing: 4) {
            Image(nsImage: Self.icon)
            // Fotocamera o microfono accesi: un simbolo in più accanto all'icona.
            if media.state.cameraOn { Image(systemName: "video.fill") }
            if media.state.micOn { Image(systemName: "mic.fill") }
            if showFree || showCPU || showMemory || showNetwork || showTemperature {
                MenuBarStats(showFree: showFree, showCPU: showCPU, showMemory: showMemory,
                             showNetwork: showNetwork, showTemperature: showTemperature)
            }
        }
    }

    static let icon: NSImage = {
        let image = Resources.bundle.image(forResource: "MenuBarIcon")
            ?? NSImage(systemSymbolName: "gauge.with.dots.needle.67percent", accessibilityDescription: nil)!
        image.isTemplate = true
        image.size = NSSize(width: 18, height: 18)
        return image
    }()
}

/// Il testo accanto all'icona: una sola riga compatta, es. «CPU 23% · ↓1,2 MB/s».
struct MenuBarStats: View {
    @ObservedObject private var monitor = SystemMonitor.shared
    let showFree: Bool
    let showCPU: Bool
    let showMemory: Bool
    let showNetwork: Bool
    let showTemperature: Bool

    init(showFree: Bool, showCPU: Bool, showMemory: Bool, showNetwork: Bool, showTemperature: Bool) {
        self.showFree = showFree
        self.showCPU = showCPU
        self.showMemory = showMemory
        self.showNetwork = showNetwork
        self.showTemperature = showTemperature
    }

    var body: some View {
        let text = Self.text(monitor.snapshot, showFree: showFree, showCPU: showCPU, showMemory: showMemory,
                             showNetwork: showNetwork, showTemperature: showTemperature)
        if !text.isEmpty {
            Text(text).monospacedDigit()
        }
    }

    static func text(_ s: SystemSnapshot, showFree: Bool, showCPU: Bool, showMemory: Bool,
                     showNetwork: Bool, showTemperature: Bool) -> String {
        var parts: [String] = []
        if showFree && s.diskTotal > 0 { parts.append(Bytes.format(s.diskFree)) }
        guard s.ready else { return parts.joined(separator: " · ") }
        if showCPU { parts.append("CPU " + StatsMath.percent(s.cpuUsage)) }
        if showMemory && s.memoryUsed > 0 {
            parts.append("RAM " + StatsMath.percent(Double(s.memoryUsed) / Double(max(1, s.memoryTotal))))
        }
        if showNetwork && s.netAvailable {
            // Una sola direzione, quella più intensa: così il testo resta corto.
            parts.append(s.netUp > s.netDown ? "↑" + StatsMath.speed(s.netUp) : "↓" + StatsMath.speed(s.netDown))
        }
        if showTemperature, let celsius = s.sensors.cpu {
            parts.append(StatsMath.temperature(celsius))
        }
        return parts.joined(separator: " · ")
    }
}

/// Mini-grafico senza assi: l'andamento degli ultimi campioni, il più recente a destra.
struct Sparkline: View {
    let values: [Double]
    /// Valore che corrisponde al bordo alto. nil = il massimo dei campioni.
    var top: Double? = nil
    var color: Color = Brand.accent

    var body: some View {
        GeometryReader { g in
            let points = Self.points(values, top: top, in: g.size)
            ZStack {
                Self.area(points, height: g.size.height).fill(color.opacity(0.18))
                Self.line(points).stroke(color, lineWidth: 1.2)
            }
        }
    }

    static func points(_ values: [Double], top: Double?, in size: CGSize) -> [CGPoint] {
        guard values.count > 1, size.width > 0, size.height > 0 else { return [] }
        let capacity = max(values.count, StatsHistory.capacity)
        let highest = max(top ?? (values.max() ?? 0), 0.000_001)
        let step = size.width / CGFloat(capacity - 1)
        let shift = capacity - values.count
        var result: [CGPoint] = []
        result.reserveCapacity(values.count)
        for (index, value) in values.enumerated() {
            let fraction = min(1, max(0, value / highest))
            let x = CGFloat(index + shift) * step
            let y = size.height - CGFloat(fraction) * (size.height - 1) - 0.5
            result.append(CGPoint(x: x, y: y))
        }
        return result
    }

    static func line(_ points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for point in points.dropFirst() { path.addLine(to: point) }
        return path
    }

    static func area(_ points: [CGPoint], height: CGFloat) -> Path {
        var path = line(points)
        guard let first = points.first, let last = points.last else { return path }
        path.addLine(to: CGPoint(x: last.x, y: height))
        path.addLine(to: CGPoint(x: first.x, y: height))
        path.closeSubpath()
        return path
    }
}

@MainActor
final class QuickCleanModel: ObservableObject {
    @Published var findings: [CleanupFinding] = []
    @Published var scanning = false
    @Published var result: String?
    @Published var lastOperationID: String?

    var bytes: Int64 { findings.reduce(0) { $0 + $1.item.bytes } }

    /// Solo le categorie "sicure" (si ricreano da sole): cache, log, DerivedData, Gradle, npm…
    func scan(policy: SafetyPolicy) {
        scanning = true
        result = nil
        Task {
            // Solo le voci sicure, senza quelle che chiedono un controllo (es. Playwright, Spotify).
            findings = await CleanupModel.scan(CleanupCatalog.standard.filter { $0.risk == .safe }, policy: policy)
                .filter { $0.risk == .safe }
            scanning = false
        }
    }

    /// App aperte che usano le cache trovate: meglio chiuderle prima di pulire.
    var openApps: [String] {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let ids = Set(findings.flatMap(\.info.bundleIDs)).filter { running.contains($0) }
        return ids.compactMap { CleanupModel.appName(for: $0) }.sorted()
    }

    func clean(policy: SafetyPolicy) {
        let items = findings.map(\.item)
        scanning = true
        Task {
            let r = await Trash.move(items, policy: policy, kind: "Pulizia rapida")
            lastOperationID = r.operationID
            result = L("\(Bytes.format(r.bytes)) nel Cestino. Svuotalo per liberare lo spazio.")
            findings = []
            scanning = false
        }
    }

    func restoreLast() {
        guard let id = lastOperationID else { return }
        result = Restore.run(id) ?? L("Già ripristinato.")
        lastOperationID = nil
    }
}

/// Il pannello che si apre cliccando l'icona.
struct MenuBarPanel: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var monitor: SystemMonitor
    @StateObject private var quick = QuickCleanModel()
    @Environment(\.openWindow) private var openWindow
    @AppStorage(MenuBarPrefs.free) private var showFree = false
    @AppStorage(MenuBarPrefs.cpu) private var showCPU = false
    @AppStorage(MenuBarPrefs.memory) private var showMemory = false
    @AppStorage(MenuBarPrefs.network) private var showNetwork = false
    @AppStorage(MenuBarPrefs.temperature) private var showTemperature = false
    @State private var confirming = false

    var body: some View {
        let s = monitor.snapshot
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 22, height: 22)
                Text(Brand.name).font(.headline)
                Spacer()
                Text(Self.uptime(s.uptime)).font(.caption).foregroundStyle(.secondary)
            }

            meter(L("Disco"), value: s.diskTotal > 0 ? Double(s.diskTotal - s.diskFree) / Double(s.diskTotal) : 0,
                  detail: s.diskTotal > 0 ? L("\(Bytes.format(s.diskFree)) liberi") : "–")
            meter(L("Memoria"), value: Double(s.memoryUsed) / Double(max(1, s.memoryTotal)),
                  detail: s.memoryUsed > 0 ? Bytes.format(Int64(s.memoryUsed)) : "–")
            meter(L("Processore"), value: s.cpuUsage, detail: "\(Int(s.cpuUsage * 100))%")
            if let b = s.battery {
                meter(L("Batteria"), value: b, detail: s.charging ? L("in carica") : "\(Int(b * 100))%", invert: true)
            }

            sparklines(s)
            topProcesses(s)

            MediaLine()

            Divider()
            quickClean
            Divider()

            HStack {
                Button("Apri OmniTools") {
                    NSApp.setActivationPolicy(.regular)
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Spacer()
                Menu {
                    Section("Mostra nella barra") {
                        Toggle("Processore (CPU)", isOn: $showCPU)
                        Toggle("Memoria", isOn: $showMemory)
                        Toggle("Rete", isOn: $showNetwork)
                        Toggle("Temperatura (sperimentale)", isOn: $showTemperature)
                        Toggle("Spazio libero su disco", isOn: $showFree)
                    }
                    Divider()
                    Button("Esci da OmniTools") { NSApp.terminate(nil) }
                } label: {
                    Image(systemName: "gearshape")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
        .padding(16)
        .frame(width: 300)
        // I processi si leggono solo mentre il pannello è aperto.
        .onAppear { monitor.wantsProcesses = true }
        .onDisappear { monitor.wantsProcesses = false }
    }

    /// Andamento dell'ultimo paio di minuti: processore, memoria, rete.
    private func sparklines(_ s: SystemSnapshot) -> some View {
        let netTop = max(20_000, (s.history.netDown + s.history.netUp).max() ?? 0)
        return HStack(alignment: .top, spacing: 10) {
            sparkTile(L("Processore"), detail: StatsMath.percent(s.cpuUsage)) {
                Sparkline(values: s.history.cpu, top: 1)
            }
            sparkTile(L("Memoria"), detail: Self.pressureWord(s.pressure)) {
                Sparkline(values: s.history.memory, top: 1, color: Self.pressureColor(s.pressure))
            }
            sparkTile(L("Rete"), detail: "↓" + StatsMath.speed(s.netDown)) {
                ZStack {
                    Sparkline(values: s.history.netDown, top: netTop)
                    Sparkline(values: s.history.netUp, top: netTop, color: .orange)
                }
            }
        }
    }

    private func sparkTile<Content: View>(_ title: String, detail: String,
                                          @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            content().frame(height: 26)
            Text(detail).font(.caption).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// I tre processi che usano più processore in questo momento.
    @ViewBuilder
    private func topProcesses(_ s: SystemSnapshot) -> some View {
        let rows = Array(s.topProcesses.prefix(3))
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text("Consumano di più").font(.caption).foregroundStyle(.secondary)
                ForEach(rows) { row in
                    HStack(spacing: 6) {
                        Text(row.name).lineLimit(1)
                        Spacer(minLength: 6)
                        Text(StatsMath.decimal(row.cpu, places: 0) + "%").monospacedDigit()
                        Text(Bytes.format(Int64(row.memoryBytes))).monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 72, alignment: .trailing)
                    }
                    .font(.callout)
                }
            }
        }
    }

    static func pressureColor(_ p: MemoryPressure) -> Color {
        switch p {
        case .normal: Brand.accent
        case .warning: .orange
        case .critical: .red
        }
    }

    static func pressureWord(_ p: MemoryPressure) -> String {
        switch p {
        case .normal: L("pressione normale")
        case .warning: L("pressione alta")
        case .critical: L("pressione critica")
        }
    }

    @ViewBuilder
    private var quickClean: some View {
        if quick.scanning {
            HStack { ProgressView().controlSize(.small); Text("Cerco cache e log…").font(.callout) }
        } else if !quick.findings.isEmpty && confirming {
            // Conferma dentro il pannello: un dialogo separato lo farebbe chiudere.
            VStack(alignment: .leading, spacing: 8) {
                Text("Spostare nel Cestino \(Bytes.format(quick.bytes)) di cache e log? Le app li ricreano da sole.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                if !quick.openApps.isEmpty {
                    Text(L("Meglio chiudere prima: \(quick.openApps.joined(separator: ", "))."))
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button("Annulla") { confirming = false }
                    Spacer()
                    Button("Sposta nel Cestino", role: .destructive) {
                        quick.clean(policy: state.policy)
                        confirming = false
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        } else if !quick.findings.isEmpty {
            HStack {
                VStack(alignment: .leading) {
                    Text("\(Bytes.format(quick.bytes)) da liberare").font(.callout.bold())
                    Text("cache, log, residui di sviluppo").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Pulisci…") { confirming = true }.buttonStyle(.borderedProminent)
            }
        } else {
            HStack {
                Text(quick.result ?? L("Pulizia rapida")).font(.callout)
                    .foregroundStyle(quick.result == nil ? .primary : .secondary)
                Spacer()
                if quick.lastOperationID != nil {
                    Button("Ripristina") { quick.restoreLast() }
                }
                Button("Analizza") { quick.scan(policy: state.policy) }
            }
        }
    }

    private func meter(_ title: String, value: Double, detail: String, invert: Bool = false) -> some View {
        let level = invert ? 1 - value : value
        let color: Color = level > 0.9 ? .red : level > 0.75 ? .orange : Brand.accent
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.callout)
                Spacer()
                Text(detail).font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(color).frame(width: max(3, g.size.width * min(1, max(0, value))))
                }
            }
            .frame(height: 6)
        }
    }

    static func uptime(_ t: TimeInterval) -> String {
        let f = DateComponentsFormatter()
        f.allowedUnits = [.day, .hour, .minute]
        f.unitsStyle = .abbreviated
        f.maximumUnitCount = 2
        let duration = f.string(from: t) ?? "–"
        return L("acceso da \(duration)")
    }
}

/// Riga del pannello: chi sta usando fotocamera o microfono.
struct MediaLine: View {
    @ObservedObject private var media = MediaMonitor.shared

    var body: some View {
        if media.state.cameraOn || media.state.micOn {
            VStack(alignment: .leading, spacing: 4) {
                if media.state.cameraOn {
                    Label(L("Fotocamera accesa") + (media.cameraApps.isEmpty ? "" : " – " + media.cameraApps.joined(separator: ", ")),
                          systemImage: "video.fill")
                }
                if media.state.micOn {
                    Label(L("Microfono acceso") + (media.micApps.isEmpty ? "" : " – " + media.micApps.joined(separator: ", ")),
                          systemImage: "mic.fill")
                }
            }
            .font(.callout)
            .foregroundStyle(.orange)
        }
    }
}
