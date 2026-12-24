import SwiftUI
import Charts
import UtilityCore

@MainActor
final class NetworkModel: ObservableObject {
    enum Tab: String, CaseIterable {
        case overview = "Panoramica", speed = "Velocità", nearby = "Reti vicine", activity = "App e dispositivi", history = "Storico"
        /// Nome mostrato (tradotto); il rawValue resta l'identificativo.
        var title: String {
            switch self {
            case .overview: L("Panoramica")
            case .speed: L("Velocità")
            case .nearby: L("Reti vicine")
            case .activity: L("App e dispositivi")
            case .history: L("Storico")
            }
        }
    }
    enum HistoryRange: String, CaseIterable {
        case day = "24 ore", week = "7 giorni"
        /// Nome mostrato (tradotto); il rawValue resta l'identificativo.
        var title: String {
            switch self {
            case .day: L("24 ore")
            case .week: L("7 giorni")
            }
        }
    }

    @Published var tab: Tab = .overview
    @Published var wifi: WiFiInfo?
    @Published var details = NetworkDetails()
    @Published var publicIP: PublicIPInfo?
    @Published var publicIPError: String?
    @Published var nearby: [NearbyNetwork] = []
    @Published var scanning = false
    @Published var speed: SpeedTestResult?
    @Published var history: [SpeedTestResult] = SpeedHistory.load()
    @Published var pings: [PingResult] = []
    @Published var dns: [DNSTiming] = []
    @Published var testing = false
    @Published var testStatus = ""
    @Published var connections: [AppConnections] = []
    @Published var devices: [LANDevice] = []
    @Published var loadingActivity = false
    @Published var rxRate: Double = 0
    @Published var txRate: Double = 0
    @Published var rssiHistory: [Int] = []
    @Published var samples: [ConnectionSample] = []
    @Published var known: [String: KnownNetwork] = [:]
    @Published var historyRange: HistoryRange = .day

    private var live: Task<Void, Never>?
    private var lastCounters: (rx: Int64, tx: Int64, at: Date)?

    var advice: [NetworkAdvice] {
        NetworkAdvisor.advice(wifi: wifi, details: details, nearby: nearby, speed: speed, pings: pings)
    }

    var primary: String? { details.primaryInterface ?? wifi?.interfaceName }

    func start() {
        refresh()
        guard live == nil else { return }
        live = Task {
            while !Task.isCancelled {
                let iface = primary
                let (w, counters) = await Self.sample()
                wifi = w
                if let r = w?.rssi, w?.connected == true {
                    rssiHistory.append(r)
                    if rssiHistory.count > 60 { rssiHistory.removeFirst() }
                }
                if let iface, let c = counters[iface] {
                    let now = Date()
                    if let last = lastCounters {
                        let dt = now.timeIntervalSince(last.at)
                        if dt > 0, c.rx >= last.rx, c.tx >= last.tx {
                            rxRate = Double(c.rx - last.rx) * 8 / dt
                            txRate = Double(c.tx - last.tx) * 8 / dt
                        }
                    }
                    lastCounters = (c.rx, c.tx, now)
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func stop() {
        live?.cancel()
        live = nil
        lastCounters = nil
    }

    nonisolated static func sample() async -> (WiFiInfo?, [String: (rx: Int64, tx: Int64)]) {
        (WiFi.current(), NetworkActivity.counters())
    }

    func refresh() {
        Task {
            details = await Self.readDetails()
            wifi = await Self.readWiFi()
        }
    }

    nonisolated static func readDetails() async -> NetworkDetails { NetworkInspector.details() }
    nonisolated static func readWiFi() async -> WiFiInfo? { WiFi.current() }

    func loadPublicIP() {
        publicIPError = nil
        Task {
            do { publicIP = try await NetworkInspector.publicIP() }
            catch { publicIPError = error.localizedDescription }
        }
    }

    func scanNearby() {
        scanning = true
        Task {
            nearby = await Self.scan()
            scanning = false
        }
    }

    nonisolated static func scan() async -> [NearbyNetwork] { WiFi.scan() }

    func runTests() {
        testing = true
        let gateway = details.gateway
        Task {
            testStatus = L("Misuro la latenza…")
            pings = await Self.pings(gateway: gateway)
            testStatus = L("Misuro il DNS…")
            dns = await Self.dnsTimings()
            testStatus = L("Test di velocità con i server di Apple (circa 20 secondi)…")
            if var r = await Self.speedTest() {
                r.network = wifi?.ssid ?? (wifi?.connected == true ? "Wi-Fi" : primary)
                speed = r
                SpeedHistory.append(r)
                history = SpeedHistory.load()
            } else {
                testStatus = L("Test di velocità non riuscito: controlla la connessione.")
                testing = false
                return
            }
            testStatus = ""
            testing = false
        }
    }

    nonisolated static func pings(gateway: String?) async -> [PingResult] {
        var out: [PingResult] = []
        if let g = gateway { out.append(NetworkTests.ping(g, label: "router")) }
        out.append(NetworkTests.ping("1.1.1.1", label: "internet (Cloudflare)"))
        out.append(NetworkTests.ping("8.8.8.8", label: "internet (Google)"))
        return out
    }

    nonisolated static func dnsTimings() async -> [DNSTiming] {
        ["apple.com", "google.com", "wikipedia.org"].map(NetworkTests.dnsTiming)
    }

    nonisolated static func speedTest() async -> SpeedTestResult? { NetworkTests.speedTest() }

    func loadActivity() {
        loadingActivity = true
        let gateway = details.gateway
        Task {
            (connections, devices) = await Self.activity(gateway: gateway)
            loadingActivity = false
        }
    }

    nonisolated static func activity(gateway: String?) async -> ([AppConnections], [LANDevice]) {
        (NetworkActivity.connections(), NetworkActivity.lanDevices(gateway: gateway))
    }

    static func rate(_ bps: Double) -> String {
        if bps >= 1_000_000 { return SpeedTestResult.mbps(bps) }
        return String(format: "%.0f kbit/s", bps / 1000)
    }

    // MARK: - Storico e Wi-Fi falso

    func loadHistory() {
        samples = ConnectionHistory.load()
        known = WiFiTrust.loadKnown()
    }

    private var historyCutoff: Date {
        Date().addingTimeInterval(historyRange == .day ? -86_400 : -7 * 86_400)
    }

    var rangedSamples: [ConnectionSample] {
        samples.filter { $0.date >= historyCutoff }.sorted { $0.date < $1.date }
    }

    /// Per il grafico del segnale si tengono solo i campioni con il Mac collegato (RSSI diverso da 0).
    var signalSamples: [ConnectionSample] { rangedSamples.filter { $0.rssi != 0 } }
    var latencySamples: [ConnectionSample] { rangedSamples.filter { $0.latencyMs != nil } }
    var usage: [NetworkUsage] { ConnectionHistory.usage(rangedSamples) }
    var knownList: [KnownNetwork] { known.values.sorted { $0.lastSeen > $1.lastSeen } }

    var trustWarnings: [WiFiWarning] {
        WiFiTrust.assess(ssid: wifi?.ssid, bssid: wifi?.bssid,
                         securityLevel: wifi?.securityLevel ?? .unknown,
                         nearby: nearby, known: known)
    }

    func forget(_ ssid: String) {
        // Parte dal file, non dalla copia in memoria: non cancella ciò che il controllo ha appena imparato.
        known = WiFiTrust.modifyKnown { $0[ssid] = nil }
    }
}

struct NetworkView: View {
    @ObservedObject private var model = ModelStore.shared.network
    @ObservedObject private var location = LocationPermission.shared

    var body: some View {
        ModulePage(.network, subtitle: L("Wi-Fi, velocità, chi usa la rete e cosa migliorare.")) {
            Picker("", selection: $model.tab) {
                ForEach(NetworkModel.Tab.allCases, id: \.self) { Text($0.title) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 520)
        } content: {
            switch model.tab {
            case .overview: overview
            case .speed: speedTab
            case .nearby: nearbyTab
            case .activity: activityTab
            case .history: historyTab
            }
        }
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }

    // MARK: - Panoramica

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.s4) {
                StatStrip(stats: liveStats, accent: .dsOrange)
                if let w = model.wifi { wifiCard(w) }
                connectionCard
                adviceCard
            }
            .padding(.horizontal, DS.s5).padding(.bottom, DS.s5)
        }
    }

    /// Riquadro con testata (icona e titolo già tradotto), comune a Panoramica e Velocità.
    private func sectionCard<Content: View>(_ title: String, icon: String,
                                            @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: DS.s3) {
            HStack(spacing: DS.s2) {
                IconBadge(symbol: icon, color: .dsOrange, size: 30, style: .soft)
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            }
            content()
        }
        .padding(DS.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .omniCard(accent: .dsOrange)
    }

    /// I numeri vivi in testa: segnale e collegamento solo con il Wi-Fi collegato.
    private var liveStats: [StatBox] {
        var stats = [
            StatBox(L("Download ora"), NetworkModel.rate(model.rxRate), icon: "arrow.down.circle"),
            StatBox(L("Upload ora"), NetworkModel.rate(model.txRate), icon: "arrow.up.circle")
        ]
        if let w = model.wifi, w.connected {
            stats.append(StatBox(L("Segnale"), "\(w.rssi) dBm · \(w.signalLabel)", icon: "wifi"))
            stats.append(StatBox(L("Collegamento al router"), "\(Int(w.linkRate)) Mbit/s",
                                 icon: "point.3.connected.trianglepath.dotted"))
        }
        return stats
    }

    private func wifiCard(_ w: WiFiInfo) -> some View {
        sectionCard(L("Wi-Fi"), icon: "wifi") {
            if !w.powerOn {
                Text("Il Wi-Fi è spento.").foregroundStyle(.secondary)
            } else if !w.connected {
                Text("Non collegato a nessuna rete Wi-Fi.").foregroundStyle(.secondary)
            } else {
                if w.ssid == nil {
                    HStack {
                        Text("macOS mostra il nome della rete solo alle app con il permesso Localizzazione.")
                            .font(.callout)
                        Button(location.status.rawValue == 0 ? L("Concedi") : L("Apri Impostazioni")) { location.request() }
                    }
                }
                info(L("Rete"), w.ssid ?? L("nome non disponibile"))
                info(L("Segnale"), L("\(w.rssi) dBm (\(w.signalLabel)) · rumore \(w.noise) dBm · segnale/rumore \(w.snr) dB"))
                if model.rssiHistory.count > 3 {
                    Chart(model.rssiHistory.enumerated().map { ChartPoint(id: $0.offset, value: $0.element) }) { item in
                        LineMark(x: .value("t", item.id), y: .value("dBm", item.value))
                            .foregroundStyle(Brand.accent)
                    }
                    .chartYScale(domain: -95 ... -30)
                    .chartXAxis(.hidden)
                    .frame(height: 70)
                }
                info(L("Protezione"), w.security)
                info(L("Standard"), w.standard)
                let channel = w.channel.map(String.init) ?? "–"
                info(L("Banda e canale"), L("\(w.band) · canale \(channel) · larghezza \(w.width)"))
                info(L("Velocità del collegamento"), L("\(Int(w.linkRate)) Mbit/s (tra Mac e router, non è la velocità di internet)"))
                if let b = w.bssid { info(L("Punto di accesso (BSSID)"), b) }
                if let c = w.country { info(L("Paese"), c) }
                if let m = w.macAddress { info(L("Indirizzo MAC del Mac"), m) }
            }
        }
    }

    private var connectionCard: some View {
        sectionCard(L("Connessione"), icon: "network") {
            if let p = model.primary { info(L("In uso"), p == model.wifi?.interfaceName ? "Wi-Fi (\(p))" : p) }
            ForEach(model.details.interfaces) { i in
                info("\(i.kind) (\(i.name))", (i.ipv4 + i.ipv6.prefix(1)).joined(separator: "  ·  "))
            }
            info(L("Router"), model.details.gateway ?? "–")
            info(L("DNS"), model.details.dns.isEmpty ? "–" : model.details.dns.joined(separator: ", "))
            info(L("VPN"), model.details.vpnActive ? L("attiva") + (model.details.vpnNames.isEmpty ? "" : " (\(model.details.vpnNames.joined(separator: ", ")))") : L("no"))
            if let p = model.details.proxy { info(L("Proxy"), p) }
            if let ip = model.publicIP {
                info(L("IP pubblico"), ip.ip)
                info(L("Fornitore"), ip.org ?? "–")
                info(L("Posizione stimata"), [ip.city, ip.region, ip.country].compactMap { $0 }.joined(separator: ", "))
            } else {
                HStack {
                    Button("Mostra IP pubblico e fornitore") { model.loadPublicIP() }
                    Text("Chiede a ipinfo.io: è l'unico dato che esce dal Mac.").font(.caption).foregroundStyle(.secondary)
                }
                if let e = model.publicIPError { Text(e).font(.caption).foregroundStyle(.orange) }
            }
            Button("Aggiorna") { model.refresh() }
        }
    }

    private var adviceCard: some View {
        sectionCard(L("Consigli"), icon: "lightbulb") {
            let list = model.advice
            if list.isEmpty {
                Text("Fai il test di velocità e cerca le reti vicine per consigli più precisi.").foregroundStyle(.secondary)
            }
            ForEach(list) { a in adviceRow(a) }
        }
    }

    private func info(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(label).foregroundStyle(.secondary).frame(width: 200, alignment: .leading)
            Text(value).textSelection(.enabled)
            Spacer()
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }

    private func adviceRow(_ a: NetworkAdvice) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: a.level == .ok ? "checkmark.circle.fill" : a.level == .info ? "info.circle"
                  : a.level == .warning ? "exclamationmark.triangle.fill" : "xmark.octagon.fill")
                .foregroundStyle(a.level == .ok ? Brand.accent : a.level == .info ? Color.blue : a.level == .warning ? Color.orange : Color.red)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(a.title).font(.headline)
                Text(a.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Velocità

    private var speedTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.s4) {
                testCard
                if let s = model.speed { resultCard(s) }
                if !model.pings.isEmpty { pingCard }
                if !model.dns.isEmpty { dnsCard }
                if model.history.count > 1 { speedHistoryCard }
            }
            .padding(.horizontal, DS.s5).padding(.bottom, DS.s5)
        }
    }

    private var testCard: some View {
        VStack(alignment: .leading, spacing: DS.s3) {
            HStack {
                Button(model.testing ? L("Test in corso…") : L("Avvia il test")) { model.runTests() }
                    .buttonStyle(.borderedProminent).disabled(model.testing)
                if model.testing { ProgressView().controlSize(.small); Text(model.testStatus).font(.callout) }
                else if !model.testStatus.isEmpty { Text(model.testStatus).foregroundStyle(.orange) }
                Spacer()
            }
            Text("Usa lo strumento di Apple incluso in macOS (networkQuality) e i server di Apple. Consuma qualche centinaio di MB: evitalo con il telefono in condivisione.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(DS.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .omniCard(accent: .dsOrange)
    }

    private func resultCard(_ s: SpeedTestResult) -> some View {
        sectionCard(L("Risultato"), icon: "speedometer") {
            StatStrip(stats: resultStats(s), accent: .dsOrange)
            Text(usage(s)).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func resultStats(_ s: SpeedTestResult) -> [StatBox] {
        var stats = [
            StatBox(L("Download"), SpeedTestResult.mbps(s.download), icon: "arrow.down"),
            StatBox(L("Upload"), SpeedTestResult.mbps(s.upload), icon: "arrow.up")
        ]
        if let l = s.idleLatency { stats.append(StatBox(L("Latenza"), "\(Int(l)) ms", icon: "timer")) }
        if let r = s.responsiveness {
            stats.append(StatBox(L("Reattività"), "\(s.responsivenessLabel) (\(Int(r)) RPM)", icon: "waveform.path.ecg"))
        }
        return stats
    }

    private var pingCard: some View {
        sectionCard(L("Latenza e stabilità"), icon: "timer") {
            ForEach(model.pings) { p in
                info(L("Verso \(p.label)"),
                     [p.average.map { L("media \(String(format: "%.1f", $0)) ms") },
                      p.jitter.map { L("variazione \(String(format: "%.1f", $0)) ms") },
                      p.loss.map { L("persi \(String(format: "%.0f", $0) + "%")") }]
                        .compactMap { $0 }.joined(separator: " · ").replacingOccurrences(of: ".", with: AppLocalization.decimalSeparator))
            }
        }
    }

    private var dnsCard: some View {
        sectionCard(L("Tempo di risposta del DNS"), icon: "globe") {
            ForEach(model.dns) { d in info(d.domain, d.milliseconds.map { "\($0) ms" } ?? L("nessuna risposta")) }
            Text("Sotto i 50 ms è buono. Se è spesso lento, un DNS come 1.1.1.1 o 8.8.8.8 (Impostazioni › Rete › Dettagli › DNS) può rendere più veloce l'apertura dei siti.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var speedHistoryCard: some View {
        sectionCard(L("Cronologia"), icon: "clock.arrow.circlepath") {
            Chart(Array(model.history.reversed())) { r in
                LineMark(x: .value("Data", r.date), y: .value("Mbit/s", r.download / 1_000_000))
                    .foregroundStyle(by: .value("Tipo", "Download"))
                LineMark(x: .value("Data", r.date), y: .value("Mbit/s", r.upload / 1_000_000))
                    .foregroundStyle(by: .value("Tipo", "Upload"))
            }
            .frame(height: 160)
            ForEach(model.history.prefix(10)) { r in
                info(r.date.formatted(date: .abbreviated, time: .shortened),
                     "↓ \(SpeedTestResult.mbps(r.download))  ↑ \(SpeedTestResult.mbps(r.upload))" + (r.network.map { "  · \($0)" } ?? ""))
            }
        }
    }

    /// Cosa ci si può fare con questa velocità.
    private func usage(_ s: SpeedTestResult) -> String {
        let down = s.download / 1_000_000, up = s.upload / 1_000_000
        var parts: [String] = []
        parts.append(down >= 25 ? L("Film in 4K: sì.") : down >= 5 ? L("Film in HD: sì; 4K: al limite.") : L("Video: solo a bassa qualità."))
        parts.append(up >= 3 ? L("Videochiamate in HD: sì.") : up >= 1 ? L("Videochiamate: sì, a qualità ridotta.") : L("Videochiamate: difficili (upload basso)."))
        let seconds = max(1, Int(8_000 / max(down, 0.1)))
        parts.append(L("Scaricare 1 GB: circa \(seconds) secondi."))
        return parts.joined(separator: " ")
    }

    // MARK: - Reti vicine

    private var nearbyTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(model.nearby.isEmpty ? L("Cerca le reti vicine") : L("Cerca di nuovo")) { model.scanNearby() }
                    .buttonStyle(.borderedProminent).disabled(model.scanning)
                if model.scanning { ProgressView().controlSize(.small) }
                Spacer()
            }
            .padding(.horizontal, 20)
            if !model.nearby.isEmpty {
                let crowd = WiFi.crowding(model.nearby).map { ChartPoint(id: $0.key, value: $0.value) }.sorted { $0.id < $1.id }
                VStack(alignment: .leading, spacing: DS.s2) {
                    Chart(crowd) { item in
                        BarMark(x: .value("Canale", String(item.id)), y: .value("Reti", item.value))
                            .foregroundStyle(item.id == model.wifi?.channel ? Brand.accent : Color.gray.opacity(0.6))
                    }
                    .frame(height: 140)
                    Text("Reti per canale. In evidenza il tuo: se è tra i più alti, nel router scegli un canale meno affollato.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(DS.s3)
                .omniCard(accent: .dsOrange)
                .padding(.horizontal, 20)
                Table(model.nearby) {
                    TableColumn("Rete") { n in Text(n.ssid).bold(n.ssid == model.wifi?.ssid) }
                    TableColumn("Segnale") { n in Text("\(n.rssi) dBm").monospacedDigit() }.width(80)
                    TableColumn("Canale") { n in Text(n.channel.map(String.init) ?? "–") }.width(60)
                    TableColumn("Banda") { n in Text(n.band) }.width(70)
                    TableColumn("Protetta") { n in Text(n.secure ? L("sì") : L("aperta")).foregroundStyle(n.secure ? Color.primary : Color.orange) }.width(70)
                }
            } else if !model.scanning {
                EmptyStateCard(symbol: "wifi", color: .dsOrange,
                               title: Text("Premi «Cerca le reti vicine»"),
                               detail: Text(location.granted ? L("Richiede qualche secondo.")
                                                             : L("Senza il permesso Localizzazione macOS nasconde i nomi delle reti.")),
                               highlights: [
                                   EmptyStateHighlight("wifi", title: Text("Cosa controlla"),
                                                       text: Text("Le reti intorno a te, con canale, banda e protezione.")),
                                   EmptyStateHighlight("location", title: Text("Cosa serve"),
                                                       text: Text("Serve il permesso Localizzazione: senza, macOS nasconde i nomi delle reti.")),
                                   EmptyStateHighlight("clock", title: Text("Quanto dura"),
                                                       text: Text("Qualche secondo. Utile per scegliere il canale meno affollato."))
                               ]) {
                    Button("Cerca le reti vicine") { model.scanNearby() }
                        .buttonStyle(.borderedProminent).disabled(model.scanning)
                }
            }
        }
    }

    // MARK: - App e dispositivi

    private var activityTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(model.connections.isEmpty ? L("Mostra chi usa la rete") : L("Aggiorna")) { model.loadActivity() }
                    .buttonStyle(.borderedProminent).disabled(model.loadingActivity)
                if model.loadingActivity { ProgressView().controlSize(.small) }
                Spacer()
            }
            .padding(.horizontal, 20)
            List {
                if !model.connections.isEmpty {
                    Section("App collegate a internet (\(model.connections.count))") {
                        ForEach(model.connections) { a in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(a.name).font(.headline)
                                    Button { askAI(a) } label: { Image(systemName: "sparkles") }
                                        .buttonStyle(.borderless).foregroundStyle(.secondary)
                                        .help(L("Chiedi all'AI cos'è"))
                                        .accessibilityLabel(Text("Chiedi all'AI cos'è"))
                                    Spacer()
                                    if let i = a.bytesIn, let o = a.bytesOut {
                                        Text("↓ \(Bytes.format(i))  ↑ \(Bytes.format(o))").font(.callout.monospacedDigit())
                                    }
                                }
                                if !a.established.isEmpty {
                                    Text(L("\(a.established.count) connessioni: \(a.established.prefix(4).joined(separator: ", "))")
                                         + (a.established.count > 4 ? "…" : ""))
                                        .font(.callout).foregroundStyle(.secondary).lineLimit(2)
                                }
                                if !a.listening.isEmpty {
                                    Text(L("Accetta connessioni in ingresso sulle porte \(a.listening.joined(separator: ", "))"))
                                        .font(.callout).foregroundStyle(.orange)
                                }
                            }
                            .contextMenu {
                                Button("Chiedi all'AI cos'è", systemImage: "sparkles") {
                                    askAI(a)
                                }
                            }
                        }
                        Text("I dati ↓↑ sono quelli scambiati da quando il programma è partito. Le porte in ascolto non sono un problema se sai a cosa servono (es. condivisione schermo, AirPlay, programmi per sviluppatori).")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !model.devices.isEmpty {
                    Section("Dispositivi visti sulla rete (\(model.devices.count))") {
                        ForEach(model.devices) { d in
                            HStack {
                                IconBadge(symbol: d.isRouter ? "wifi.router" : "desktopcomputer",
                                          color: .dsOrange, size: 28, style: .soft)
                                Text(d.ip).monospacedDigit().frame(width: 130, alignment: .leading)
                                Text(d.mac).font(.caption.monospaced()).foregroundStyle(.secondary)
                                if d.isRouter { Badge(text: L("router"), color: Brand.accent) }
                                Spacer()
                            }
                        }
                        Text("Sono i dispositivi con cui il Mac ha parlato di recente. Se ne vedi di sconosciuti sulla rete di casa, cambia la password del Wi-Fi.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func askAI(_ a: AppConnections) {
        ExplainCenter.shared.ask(a.name, context: "Programma su macOS collegato a internet. Connessioni: \(a.established.prefix(6).joined(separator: ", ")). Porte in ascolto: \(a.listening.joined(separator: ", ")). È normale?")
    }

    // MARK: - Storico

    private var historyTab: some View {
        List {
            Section("Controllo Wi-Fi") { trustWarningsView }

            Section("Andamento") {
                Picker("Periodo", selection: $model.historyRange) {
                    ForEach(NetworkModel.HistoryRange.allCases, id: \.self) { Text($0.title) }
                }
                .pickerStyle(.segmented).frame(maxWidth: 240)
                if model.signalSamples.count > 1 {
                    signalChart
                } else {
                    Text("Ancora pochi dati. I campioni si raccolgono ogni 5 minuti mentre l'app è aperta.")
                        .foregroundStyle(.secondary)
                }
                if model.latencySamples.count > 1 { latencyChart }
            }

            if !model.usage.isEmpty {
                Section("Reti usate in questo periodo") {
                    ForEach(model.usage) { u in usageRow(u) }
                }
            }

            Section("Reti memorizzate") {
                if model.knownList.isEmpty {
                    Text("Nessuna rete memorizzata. Appena ti colleghi a una rete, OmniTools ne ricorda nome, protezione e punto di accesso per riconoscere eventuali reti false.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.knownList, id: \.ssid) { n in knownRow(n) }
            }
        }
        .onAppear {
            model.loadHistory()
            if model.nearby.isEmpty { model.scanNearby() }
        }
    }

    private var trustWarningsView: some View {
        Group {
            if model.wifi?.connected == true, model.wifi?.ssid == nil {
                Label("Senza il permesso Localizzazione macOS nasconde il nome della rete e il punto di accesso: il controllo del Wi-Fi falso non è disponibile.",
                      systemImage: "location.slash")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                let list = model.trustWarnings
                if list.isEmpty {
                    Label("Nessun segnale sospetto sul Wi-Fi.", systemImage: "checkmark.shield")
                        .foregroundStyle(Brand.accent)
                } else {
                    ForEach(list) { w in warningRow(w) }
                }
            }
        }
    }

    private func warningRow(_ w: WiFiWarning) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: w.severity == .high ? "exclamationmark.triangle.fill"
                  : w.severity == .medium ? "exclamationmark.circle.fill" : "info.circle")
                .foregroundStyle(w.severity == .high ? Color.red : w.severity == .medium ? Color.orange : Color.blue)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(w.title).bold()
                Text(w.message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var signalChart: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Segnale (dBm)").font(.caption).foregroundStyle(.secondary)
            Chart(model.signalSamples) { s in
                LineMark(x: .value("Quando", s.date), y: .value("dBm", s.rssi))
                    .foregroundStyle(Brand.accent)
            }
            .chartYScale(domain: -95 ... -30)
            .frame(height: 140)
        }
    }

    private var latencyChart: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Latenza al router (ms)").font(.caption).foregroundStyle(.secondary)
            Chart(model.latencySamples) { s in
                LineMark(x: .value("Quando", s.date), y: .value("ms", s.latencyMs ?? 0))
                    .foregroundStyle(Color.orange)
            }
            .frame(height: 140)
        }
    }

    private func usageRow(_ u: NetworkUsage) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(u.displayName).bold()
            Text(usageDetail(u)).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func usageDetail(_ u: NetworkUsage) -> String {
        var parts = [formatDuration(u.timeSpent)]
        if let r = u.averageRSSI { parts.append(L("segnale medio \(Int(r)) dBm")) }
        if let l = u.averageLatency { parts.append(L("latenza media \(Int(l)) ms")) }
        return parts.joined(separator: " · ")
    }

    private func formatDuration(_ t: TimeInterval) -> String {
        let minutes = Int(t / 60)
        if minutes < 60 { return "\(minutes) min" }
        let h = minutes / 60, m = minutes % 60
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }

    private func knownRow(_ n: KnownNetwork) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(n.ssid).font(.headline)
                Text("\(n.security) · \(n.band) · \(n.bssids.count) punto/i di accesso")
                    .font(.caption).foregroundStyle(.secondary)
                Text("ultimo collegamento \(n.lastSeen.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Dimentica") { model.forget(n.ssid) }
                .buttonStyle(.bordered)
        }
    }
}

/// Un punto per i grafici (chiave numerica e valore).
struct ChartPoint: Identifiable {
    let id: Int
    let value: Int
}
