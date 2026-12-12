import SwiftUI
import Charts
import AppKit
import UniformTypeIdentifiers
import UtilityCore

/// Come ordinare l'elenco dei processi.
enum ProcessSort: String, CaseIterable, Identifiable {
    case cpu, memory, name
    var id: String { rawValue }

    var title: String {
        switch self {
        case .cpu: L("Processore")
        case .memory: L("Memoria")
        case .name: L("Nome")
        }
    }

    func sorted(_ rows: [ProcessRow]) -> [ProcessRow] {
        switch self {
        case .cpu:
            return rows.sorted { $0.cpu > $1.cpu }
        case .memory:
            return rows.sorted { $0.memoryBytes > $1.memoryBytes }
        case .name:
            return rows.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }
}

struct SystemView: View {
    @EnvironmentObject var monitor: SystemMonitor
    @AppStorage("system.processSort") private var sortRaw = ProcessSort.cpu.rawValue
    @State private var closing: ProcessRow?
    @State private var message: String?

    private var sort: ProcessSort { ProcessSort(rawValue: sortRaw) ?? .cpu }

    var body: some View {
        let s = monitor.snapshot
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ModuleHeader(module: .system,
                             subtitle: L("Dal vivo: una lettura ogni 2 secondi mentre guardi, più di rado in sottofondo"))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 16, alignment: .top)],
                          alignment: .leading, spacing: 16) {
                    SystemCPUCard(s: s)
                    SystemMemoryCard(s: s)
                    SystemNetworkCard(s: s)
                    SystemDiskCard(s: s)
                    if s.gpu != nil || !s.history.gpu.isEmpty {
                        SystemGPUCard(s: s)
                    }
                    if !s.sensors.isEmpty {
                        SystemSensorsCard(sensors: s.sensors)
                    }
                    if s.battery != nil {
                        SystemBatteryCard(s: s)
                    }
                    SystemGeneralCard(s: s)
                }
                .padding(20)
                processCard(s)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
            }
        }
        .onAppear { monitor.wantsProcesses = true }
        .onDisappear { monitor.wantsProcesses = false }
        .confirmationDialog("Chiudere il programma?", isPresented: Binding(
            get: { closing != nil }, set: { if !$0 { closing = nil } }), presenting: closing) { row in
            Button("Chiudi «\(row.name)»", role: .destructive) {
                message = ProcessControl.close(row)
            }
        } message: { row in
            Text("Chiedo a «\(row.name)» di chiudersi. Il lavoro non salvato in quel programma può andare perso.")
        }
    }

    private func processCard(_ s: SystemSnapshot) -> some View {
        let rows = Array(sort.sorted(s.topProcesses).prefix(30))
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "list.bullet.rectangle").foregroundStyle(Brand.accent)
                Text("Processi che consumano di più").font(.headline)
                Spacer()
                Picker("Ordina per", selection: $sortRaw) {
                    ForEach(ProcessSort.allCases) { item in
                        Text(item.title).tag(item.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            if let message {
                Text(message).font(.callout).foregroundStyle(.secondary)
            }
            if rows.isEmpty {
                Text("Misuro…").foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    Text("Programma")
                    Spacer(minLength: 8)
                    Text("Processore").frame(width: 80, alignment: .trailing)
                    Text("Memoria").frame(width: 90, alignment: .trailing)
                    Color.clear.frame(width: 24, height: 1)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                ForEach(rows) { row in
                    Divider()
                    SystemProcessLine(row: row) { closing = row }
                }
            }
            Text("La percentuale è riferita a un solo core: un programma che lavora su più core può superare il 100%. Tasto destro su una riga per chiuderla o per chiedere all'AI cos'è. Si vedono solo i tuoi processi, non quelli del sistema.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(Brand.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Brand.accent.opacity(0.18)))
    }

    static func duration(_ t: TimeInterval) -> String {
        let f = DateComponentsFormatter()
        f.allowedUnits = [.day, .hour, .minute]
        f.unitsStyle = .full
        return f.string(from: t) ?? "–"
    }

    static func thermal(_ t: ProcessInfo.ThermalState) -> String {
        switch t {
        case .nominal: L("Normale")
        case .fair: L("Leggermente alta")
        case .serious: L("Alta: il Mac rallenta per raffreddarsi")
        case .critical: L("Critica")
        @unknown default: "–"
        }
    }

    static func pressureColor(_ p: MemoryPressure) -> Color {
        switch p {
        case .normal: .green
        case .warning: .orange
        case .critical: .red
        }
    }
}

// MARK: - Riquadri

/// Riquadro con titolo, valore in evidenza e contenuto.
private struct StatCard<Content: View>: View {
    let title: String
    let icon: String
    let value: String
    let badge: String?
    let content: Content

    init(_ title: String, icon: String, value: String = "", badge: String? = nil,
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.value = value
        self.badge = badge
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(Brand.accent)
                Text(title).font(.headline)
                if let badge {
                    Text(badge)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.18), in: Capsule())
                        .foregroundStyle(.orange)
                }
                Spacer(minLength: 8)
                Text(value)
                    .font(.system(.title3, design: .rounded).weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Brand.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Brand.accent.opacity(0.18)))
    }
}

/// Riga «etichetta … valore», con un pallino colorato facoltativo.
private struct StatLine: View {
    let label: String
    let value: String
    var color: Color? = nil

    var body: some View {
        HStack(spacing: 6) {
            if let color {
                Circle().fill(color).frame(width: 8, height: 8)
            }
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value).monospacedDigit()
        }
        .font(.callout)
    }
}

private struct StatSeries {
    let name: String
    let values: [Double]
    let color: Color
}

private struct StatSample: Identifiable {
    let id: Int
    let x: Int
    let y: Double
    let series: String
    let color: Color
}

/// Grafico degli ultimi campioni: una linea (con area sfumata) per ogni serie. Il più recente è a destra.
private struct StatHistoryChart: View {
    let series: [StatSeries]
    /// Massimo dell'asse verticale. nil = si adatta ai valori (mai sotto `floor`).
    var top: Double? = nil
    var floor: Double = 1
    let label: (Double) -> String

    private var samples: [StatSample] {
        var out: [StatSample] = []
        for (number, item) in series.enumerated() {
            let shift = max(0, StatsHistory.capacity - item.values.count)
            for (index, value) in item.values.enumerated() {
                out.append(StatSample(id: number * 1000 + index, x: index + shift, y: value,
                                      series: item.name, color: item.color))
            }
        }
        return out
    }

    private var upperBound: Double {
        if let top { return top }
        var highest = 0.0
        for item in series {
            if let m = item.values.max(), m > highest { highest = m }
        }
        return max(floor, highest * 1.15)
    }

    var body: some View {
        Chart(samples) { point in
            AreaMark(x: .value("Tempo", point.x), y: .value("Valore", point.y),
                     series: .value("Serie", point.series), stacking: .unstacked)
                .foregroundStyle(point.color.opacity(0.16))
            LineMark(x: .value("Tempo", point.x), y: .value("Valore", point.y),
                     series: .value("Serie", point.series))
                .foregroundStyle(point.color)
        }
        .chartXScale(domain: 0...(StatsHistory.capacity - 1))
        .chartYScale(domain: 0...upperBound)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 3)) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(label(number))
                    }
                }
            }
        }
        .chartLegend(.hidden)
        .frame(height: 92)
    }
}

private struct BarPart {
    let value: Double
    let color: Color
}

/// Barra divisa in parti colorate (es. memoria delle app, compressa, cache).
private struct SegmentBar: View {
    let parts: [BarPart]
    let total: Double

    var body: some View {
        GeometryReader { g in
            HStack(spacing: 0) {
                ForEach(parts.indices, id: \.self) { index in
                    Rectangle()
                        .fill(parts[index].color)
                        .frame(width: Self.width(parts[index].value, total: total, available: g.size.width))
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: 8)
        .background(Color.secondary.opacity(0.2))
        .clipShape(Capsule())
    }

    static func width(_ value: Double, total: Double, available: CGFloat) -> CGFloat {
        guard total > 0, value > 0 else { return 0 }
        return available * CGFloat(min(1, value / total))
    }
}

/// Una barra verticale per ogni core.
private struct CoreBars: View {
    let values: [Double]
    let kinds: [CoreKind]

    var body: some View {
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(values.indices, id: \.self) { index in
                let kind = index < kinds.count ? kinds[index] : CoreKind.unknown
                ZStack(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 2).fill(Color.secondary.opacity(0.2))
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Self.color(kind))
                        .frame(height: max(2, 40 * CGFloat(min(1, max(0, values[index])))))
                }
                .frame(height: 40)
                .frame(maxWidth: 22)
                .help(Self.help(index: index, kind: kind, value: values[index]))
            }
        }
        .animation(.easeOut(duration: 0.3), value: values)
    }

    static func color(_ kind: CoreKind) -> Color {
        switch kind {
        case .efficiency: Color.blue
        case .performance, .unknown: Brand.accent
        }
    }

    static func help(index: Int, kind: CoreKind, value: Double) -> String {
        let number = index + 1
        let percent = StatsMath.percent(value)
        switch kind {
        case .efficiency: return L("Core \(number) (efficienza): \(percent)")
        case .performance: return L("Core \(number) (prestazioni): \(percent)")
        case .unknown: return L("Core \(number): \(percent)")
        }
    }

    static func legend(_ kinds: [CoreKind]) -> String {
        let efficiency = kinds.filter { $0 == .efficiency }.count
        let performance = kinds.filter { $0 == .performance }.count
        if efficiency > 0 && performance > 0 {
            return L("\(kinds.count) core: \(efficiency) di efficienza (blu), \(performance) di prestazioni")
        }
        return L("\(kinds.count) core")
    }
}

private struct SystemCPUCard: View {
    let s: SystemSnapshot

    var body: some View {
        StatCard(L("Processore"), icon: "cpu", value: s.ready ? StatsMath.percent(s.cpuUsage) : "–") {
            StatHistoryChart(series: [StatSeries(name: "Uso", values: s.history.cpu.map { $0 * 100 },
                                                 color: Brand.accent)],
                             top: 100, label: { "\(Int($0))%" })
            if !s.cores.isEmpty {
                CoreBars(values: s.cores, kinds: s.coreKinds)
                Text(CoreBars.legend(s.coreKinds)).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct SystemMemoryCard: View {
    let s: SystemSnapshot

    var body: some View {
        let color = SystemView.pressureColor(s.pressure)
        StatCard(L("Memoria"), icon: "memorychip",
                 value: s.memoryUsed > 0 ? Bytes.format(Int64(s.memoryUsed)) : "–") {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text("Pressione della memoria: \(s.pressure.title) — \(s.pressure.explanation)")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            StatHistoryChart(series: [StatSeries(name: "Memoria usata", values: s.history.memory.map { $0 * 100 },
                                                 color: color)],
                             top: 100, label: { "\(Int($0))%" })
            SegmentBar(parts: [BarPart(value: Double(s.memory.app), color: Brand.accent),
                               BarPart(value: Double(s.memory.wired), color: .blue),
                               BarPart(value: Double(s.memory.compressed), color: .orange),
                               BarPart(value: Double(s.memory.cached), color: Color.secondary.opacity(0.5))],
                       total: Double(s.memoryTotal))
            StatLine(label: L("Installata"), value: Bytes.format(Int64(s.memoryTotal)))
            StatLine(label: L("Dei programmi"), value: Bytes.format(Int64(s.memory.app)), color: Brand.accent)
            StatLine(label: L("Del sistema (non spostabile)"), value: Bytes.format(Int64(s.memory.wired)), color: .blue)
            StatLine(label: L("Compressa"), value: Bytes.format(Int64(s.memory.compressed)), color: .orange)
            StatLine(label: L("File in cache (si libera da sola)"), value: Bytes.format(Int64(s.memory.cached)),
                     color: Color.secondary.opacity(0.5))
            StatLine(label: L("Swap usato (memoria su disco)"), value: Self.swap(s))
        }
    }

    static func swap(_ s: SystemSnapshot) -> String {
        if s.swapUsed == 0 { return L("nessuno") }
        if s.swapTotal == 0 { return Bytes.format(Int64(s.swapUsed)) }
        return L("\(Bytes.format(Int64(s.swapUsed))) di \(Bytes.format(Int64(s.swapTotal)))")
    }
}

/// Un numero grande con freccia e didascalia (velocità di rete o disco).
private struct SpeedFigure: View {
    let symbol: String
    let title: String
    let value: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 0) {
                Text(value).font(.system(.body, design: .rounded).weight(.semibold)).monospacedDigit()
                Text(title).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SystemNetworkCard: View {
    let s: SystemSnapshot

    var body: some View {
        StatCard(L("Rete"), icon: "network") {
            if s.netAvailable {
                HStack(spacing: 12) {
                    SpeedFigure(symbol: "arrow.down", title: L("Ricevuti"), value: StatsMath.speed(s.netDown),
                                color: Brand.accent)
                    SpeedFigure(symbol: "arrow.up", title: L("Inviati"), value: StatsMath.speed(s.netUp),
                                color: .orange)
                }
                StatHistoryChart(series: [StatSeries(name: "Ricevuti", values: s.history.netDown, color: Brand.accent),
                                          StatSeries(name: "Inviati", values: s.history.netUp, color: .orange)],
                                 floor: 20_000, label: { StatsMath.speed($0) })
                Text("Tutto il traffico di Wi-Fi e cavo, di tutti i programmi.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Nessuna interfaccia di rete attiva.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

private struct SystemDiskCard: View {
    let s: SystemSnapshot

    var body: some View {
        StatCard(L("Disco"), icon: "internaldrive",
                 value: s.diskTotal > 0 ? L("\(Bytes.format(s.diskFree)) liberi") : "–") {
            if s.diskIOAvailable {
                HStack(spacing: 12) {
                    SpeedFigure(symbol: "arrow.up.doc", title: L("Lettura"), value: StatsMath.speed(s.diskRead),
                                color: Brand.accent)
                    SpeedFigure(symbol: "arrow.down.doc", title: L("Scrittura"), value: StatsMath.speed(s.diskWrite),
                                color: .purple)
                }
                StatHistoryChart(series: [StatSeries(name: "Lettura", values: s.history.diskRead, color: Brand.accent),
                                          StatSeries(name: "Scrittura", values: s.history.diskWrite, color: .purple)],
                                 floor: 100_000, label: { StatsMath.speed($0) })
            }
            if s.diskTotal > 0 {
                let used = Double(s.diskTotal - s.diskFree)
                let fraction = used / Double(s.diskTotal)
                // Colore calcolato a parte, con il tipo dichiarato: i «?:» annidati dentro la chiamata rallentano il compilatore.
                let barColor: Color = fraction > 0.9 ? .red : (fraction > 0.75 ? .orange : Brand.accent)
                SegmentBar(parts: [BarPart(value: used, color: barColor)], total: Double(s.diskTotal))
                StatLine(label: L("Spazio occupato"),
                         value: L("\(Bytes.format(s.diskTotal - s.diskFree)) di \(Bytes.format(s.diskTotal))"))
            }
        }
    }
}

private struct SystemGPUCard: View {
    let s: SystemSnapshot

    var body: some View {
        StatCard(L("Scheda grafica"), icon: "display", value: s.gpu.map { StatsMath.percent($0) } ?? "–") {
            StatHistoryChart(series: [StatSeries(name: "Uso", values: s.history.gpu.map { $0 * 100 },
                                                 color: .purple)],
                             top: 100, label: { "\(Int($0))%" })
            Text("Quanto lavora la grafica: sale con video, giochi e programmi di montaggio.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct SystemSensorsCard: View {
    let sensors: SensorReadings

    var body: some View {
        StatCard(L("Temperature e ventole"), icon: "thermometer.medium",
                 value: sensors.cpu.map { StatsMath.temperature($0) } ?? "", badge: L("sperimentale")) {
            ForEach(sensors.temperatures) { item in
                StatLine(label: item.name, value: StatsMath.temperature(item.celsius),
                         color: Self.color(item.celsius))
            }
            ForEach(sensors.fans) { fan in
                StatLine(label: L("Ventola \(fan.id + 1)"), value: Self.fan(fan))
            }
            Text("Funzione sperimentale: i Mac non dichiarano questi valori in modo ufficiale, quindi possono mancare o essere imprecisi. Per sapere se il Mac sta rallentando per il caldo guarda «Carico termico». Dettagli e avviso caldo nella sezione «Temperatura e ventole».")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    static func color(_ celsius: Double) -> Color {
        celsius >= 90 ? .red : celsius >= 75 ? .orange : .green
    }

    static func fan(_ fan: SensorReadings.Fan) -> String {
        var text = L("\(Int(fan.rpm.rounded())) giri/min")
        if let top = fan.maximum, top > 0, top.isFinite {
            text += " " + L("(massimo \(Int(top.rounded())))")
        }
        return text
    }
}

private struct SystemBatteryCard: View {
    let s: SystemSnapshot

    var body: some View {
        let level = s.battery ?? 0
        let barColor: Color = level < 0.1 ? .red : (level < 0.25 ? .orange : .green)
        StatCard(L("Batteria"), icon: s.charging ? "battery.100.bolt" : "battery.75",
                 value: StatsMath.percent(level)) {
            SegmentBar(parts: [BarPart(value: level, color: barColor)], total: 1)
            StatLine(label: L("Stato"), value: s.charging ? L("Collegato all'alimentazione") : L("A batteria"))
            if !s.charging, let minutes = s.batteryMinutes {
                StatLine(label: L("Autonomia stimata"), value: Self.time(minutes))
            }
        }
    }

    static func time(_ minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
    }
}

private struct SystemGeneralCard: View {
    let s: SystemSnapshot

    var body: some View {
        StatCard(L("Generale"), icon: "info.circle") {
            StatLine(label: L("Acceso da"), value: SystemView.duration(s.uptime))
            StatLine(label: L("Carico termico"), value: SystemView.thermal(s.thermal))
            StatLine(label: L("Lettura"), value: L("ogni \(Int(s.interval.rounded())) secondi"))
        }
    }
}

// MARK: - Processi

/// Icone dei programmi, tenute da parte per non richiederle a ogni aggiornamento.
@MainActor
private enum ProcessIcons {
    private static var cache: [Int: NSImage] = [:]
    private static let generic: NSImage = NSWorkspace.shared.icon(for: UTType.unixExecutable)

    static func icon(for pid: Int) -> NSImage {
        if let hit = cache[pid] { return hit }
        if cache.count > 400 { cache.removeAll() }
        let image = NSRunningApplication(processIdentifier: Int32(truncatingIfNeeded: pid))?.icon ?? generic
        cache[pid] = image
        return image
    }
}

private struct SystemProcessLine: View {
    let row: ProcessRow
    let onClose: () -> Void

    var body: some View {
        let icon = ProcessIcons.icon(for: row.pid)
        let context = "Processo in esecuzione su un Mac, \(StatsMath.decimal(row.cpu, places: 1))% di CPU, \(Bytes.format(Int64(row.memoryBytes))) di memoria."
        HStack(spacing: 8) {
            Image(nsImage: icon).resizable().frame(width: 18, height: 18)
            Text(row.name).lineLimit(1)
            Spacer(minLength: 8)
            Text(StatsMath.decimal(row.cpu, places: 1) + "%")
                .monospacedDigit()
                .frame(width: 80, alignment: .trailing)
            Text(Bytes.format(Int64(row.memoryBytes)))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 90, alignment: .trailing)
            Menu {
                Button("Chiudi…", role: .destructive) { onClose() }
                Button("Chiedi all'AI cos'è", systemImage: "sparkles") {
                    ExplainCenter.shared.ask(row.name, context: context)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 24)
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Chiudi…", role: .destructive) { onClose() }
            Button("Chiedi all'AI cos'è", systemImage: "sparkles") {
                ExplainCenter.shared.ask(row.name, context: context)
            }
        }
    }
}
