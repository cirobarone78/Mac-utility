import SwiftUI
import UtilityCore

// Promemoria: se un giorno l'app finisse in sandbox, per l'SMC servirebbe l'eccezione «AppleSMCClient» e i sensori HID privati probabilmente smetterebbero di funzionare.

/// «Temperatura e ventole»: il carico termico di macOS (sempre disponibile e affidabile),
/// i gradi e le ventole quando il Mac li espone (sperimentali) e l'avviso facoltativo di caldo prolungato.
/// I dati arrivano dal monitor condiviso, che legge i sensori fuori dal filo principale e solo
/// mentre qualcuno guarda: qui non servono timer propri.
struct ThermalView: View {
    @EnvironmentObject var monitor: SystemMonitor
    @ObservedObject private var heat = HeatAlertService.shared
    @AppStorage(HeatAlertService.enabledKey) private var notify = false
    /// Quando si è aperta la schermata: per qualche secondo «nessun dato» vuol dire «sto ancora misurando».
    @State private var openedAt = Date()

    /// Secondi di attesa prima di dire che i sensori non si leggono.
    private static let patience: TimeInterval = 6

    var body: some View {
        let s = monitor.snapshot
        let measured = s.ready && (!s.sensors.isEmpty || s.sensors.fanCount != nil
                                   || Date().timeIntervalSince(openedAt) > Self.patience)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ModuleHeader(module: .thermal,
                             subtitle: L("Quanto è caldo il Mac, cosa fanno le ventole e un avviso se resta caldo troppo a lungo."))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 16, alignment: .top)],
                          alignment: .leading, spacing: 16) {
                    thermalCard(s.thermal)
                    temperaturesCard(s.sensors, measured: measured)
                    fansCard(s.sensors, measured: measured)
                    alertCard
                }
                .padding(20)
                tipsCard
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
            }
        }
        .onAppear {
            openedAt = Date()
            monitor.wake()
        }
    }

    // MARK: Carico termico

    private func thermalCard(_ state: ProcessInfo.ThermalState) -> some View {
        ThermalCard(L("Carico termico"), icon: "gauge.with.dots.needle.50percent") {
            HStack(spacing: 8) {
                Circle().fill(Self.color(state)).frame(width: 12, height: 12)
                Text(SystemView.thermal(state))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Self.color(state))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let since = heat.hotSince {
                Text(Self.hotText(since: since))
                    .font(.callout.weight(.medium))
            }
            Text("È il giudizio di macOS sul calore complessivo. «Normale» e «leggermente alta» sono la vita di tutti i giorni. Quando diventa «alta», il Mac riduce da solo la velocità per raffreddarsi: non è un guasto, ma se succede spesso conviene capire perché.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    static func color(_ state: ProcessInfo.ThermalState) -> Color {
        switch state {
        case .nominal: .green
        case .fair: .yellow
        case .serious: .orange
        case .critical: .red
        @unknown default: .secondary
        }
    }

    static func hotText(since: Date, now: Date = Date()) -> String {
        let minutes = Int(max(0, now.timeIntervalSince(since)) / 60)
        switch minutes {
        case 0: return L("Caldo da meno di un minuto.")
        case 1: return L("Caldo da 1 minuto.")
        default: return L("Caldo da \(minutes) minuti.")
        }
    }

    // MARK: Temperature

    private func temperaturesCard(_ sensors: SensorReadings, measured: Bool) -> some View {
        ThermalCard(L("Temperature"), icon: "thermometer.medium", badge: L("sperimentale")) {
            if !sensors.temperatures.isEmpty {
                ForEach(sensors.temperatures) { item in
                    ThermalLine(label: item.name, value: StatsMath.temperature(item.celsius),
                                color: Self.temperatureColor(item.celsius))
                }
            } else if !measured {
                Text("Misuro…").foregroundStyle(.secondary)
            } else {
                Text("Su questo Mac i gradi non si leggono (il sistema non li espone a tutte le app). Il «Carico termico» qui sopra resta comunque affidabile.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("I gradi del processore salgono e scendono in fretta: anche 90–100 °C per qualche istante sotto sforzo sono previsti dal progetto. Conta il quadro, non il picco.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Stessa scala del riquadro in «Stato del sistema».
    static func temperatureColor(_ celsius: Double) -> Color {
        celsius >= 90 ? .red : celsius >= 75 ? .orange : .green
    }

    // MARK: Ventole

    private func fansCard(_ sensors: SensorReadings, measured: Bool) -> some View {
        ThermalCard(L("Ventole"), icon: "fan", badge: L("sperimentale")) {
            if !sensors.fans.isEmpty {
                ForEach(sensors.fans) { fan in
                    VStack(alignment: .leading, spacing: 4) {
                        ThermalLine(label: L("Ventola \(fan.id + 1)"), value: Self.fanText(fan))
                        if let fraction = Self.fanFraction(fan) {
                            SizeBar(fraction: fraction)
                        }
                    }
                }
            } else if !measured {
                Text("Misuro…").foregroundStyle(.secondary)
            } else if let count = sensors.fanCount, count > 0 {
                // Il Mac dichiara le ventole ma in questo momento la velocità non arriva.
                Text(Self.declaredFansText(count))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            } else if sensors.fanCount == 0 {
                Text("**Questo Mac non ha ventole**: si raffredda in modo passivo, attraverso la scocca. È normale che sotto carico diventi tiepido e che, se il caldo dura, rallenti un po' per proteggersi.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Le ventole non si leggono su questo Mac. Alcuni Mac non ne hanno affatto (si raffreddano in modo passivo); su altri il sistema non le dichiara.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Le ventole che girano forte non sono un problema: stanno facendo il loro lavoro. Il problema è quando girano al massimo a lungo con il Mac quasi fermo.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    static func declaredFansText(_ count: Int) -> String {
        count == 1
            ? L("Il Mac dichiara una ventola, ma in questo momento la sua velocità non si legge.")
            : L("Il Mac dichiara \(count) ventole, ma in questo momento la loro velocità non si legge.")
    }

    static func fanText(_ fan: SensorReadings.Fan) -> String {
        var text = L("\(Int(fan.rpm.rounded())) giri/min")
        if let top = fan.maximum, top.isFinite, top > 0, top < 20_000 {
            text += L(" (massimo \(Int(top.rounded())))")
        }
        return text
    }

    /// Quanto gira la ventola tra il suo minimo e il suo massimo (0...1). nil se i limiti non sono credibili.
    static func fanFraction(_ fan: SensorReadings.Fan) -> Double? {
        guard let low = fan.minimum, let high = fan.maximum,
              low.isFinite, high.isFinite, low >= 0, high > low, high < 20_000 else { return nil }
        return min(1, max(0, (fan.rpm - low) / (high - low)))
    }

    // MARK: Avviso

    private var alertCard: some View {
        ThermalCard(L("Avvisami se resta caldo a lungo"), icon: "bell.badge") {
            Toggle("Avvisami con una notifica", isOn: $notify)
                .onChange(of: notify) {
                    if notify {
                        Notifier.requestPermission()
                        HeatAlertService.shared.sampleNow()
                    }
                }
            Text("Spento di norma. Se lo accendi, OmniTools ti manda una notifica quando il carico termico resta «alto» per più di 10 minuti di fila (o «critico» per più di 3). Al massimo un paio di avvisi, poi tace finché il Mac non si raffredda.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Consigli

    private var tipsCard: some View {
        ThermalCard(L("Consigli pratici"), icon: "lightbulb") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    tip(L("Guarda quali app stanno lavorando di più."), icon: "list.bullet.rectangle")
                    Spacer(minLength: 8)
                    Button("Apri «Stato del sistema»") { AppState.shared.selection = .system }
                        .controlSize(.small)
                }
                tip(L("Usa il Mac su una superficie rigida: su coperte, divani e gambe le prese d'aria si tappano."),
                    icon: "laptopcomputer")
                tip(L("Tienilo lontano dal sole diretto e dai termosifoni."), icon: "sun.max")
                tip(L("Ogni tanto spolvera le prese d'aria (basta un pennellino, a Mac spento)."), icon: "wind")
                tip(L("Molte schede aperte nel browser e le videochiamate scaldano più di quanto sembri: chiudi quello che non usi."),
                    icon: "video")
                tip(L("Se è sempre caldo anche da fermo, qualche programma sta lavorando di nascosto: controlla «Stato del sistema» e «Avvio e sfondo»."),
                    icon: "magnifyingglass")
            }
        }
    }

    private func tip(_ text: String, icon: String) -> some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: icon).foregroundStyle(Brand.accent)
        }
        .font(.callout)
    }
}

// MARK: - Riquadri (copie locali: quelli di «Stato del sistema» sono privati del loro file)

/// Riquadro con titolo, etichetta facoltativa e contenuto.
private struct ThermalCard<Content: View>: View {
    let title: String
    let icon: String
    let badge: String?
    let content: Content

    init(_ title: String, icon: String, badge: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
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
private struct ThermalLine: View {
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
