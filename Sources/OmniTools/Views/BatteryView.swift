import SwiftUI
import AppKit
import UtilityCore

@MainActor
final class BatteryModel: ObservableObject {
    @Published var health: BatteryHealth?
    @Published var users: [EnergyUser] = []
    @Published var habits = ChargeHabits.summary()
    @Published var loading = false

    func load() {
        loading = true
        Task {
            let r = await Self.read()
            health = r.0
            users = r.1
            ChargeHabits.record(r.0)
            habits = ChargeHabits.summary()
            loading = false
        }
    }

    nonisolated static func read() async -> (BatteryHealth, [EnergyUser]) {
        (Battery.read(), Battery.energyUsers())
    }
}

struct BatteryView: View {
    @ObservedObject private var model = ModelStore.shared.battery

    var body: some View {
        ModulePage(.battery, subtitle: L("Salute della batteria e app che consumano di più.")) {
          VStack(alignment: .leading, spacing: 0) {
            if let b = model.health, !b.present {
                EmptyStateCard(symbol: "powerplug", color: .dsOrange,
                               title: Text("Questo Mac non ha una batteria"),
                               detail: Text("Le app che consumano più energia sono comunque qui sotto."))
                    .frame(maxHeight: 230)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: DS.s4) {
                    if let b = model.health, b.present {
                        StatStrip(stats: stats(b), accent: .dsOrange)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: DS.s4, alignment: .top)],
                              alignment: .leading, spacing: DS.s4) {
                        if let b = model.health, b.present {
                            healthCard(b)
                            card(L("Limite di carica"), icon: "battery.75percent") { chargeLimit(b) }
                            card(L("Adesso"), icon: "bolt") { nowRows(b) }
                        }
                        card(L("App che consumano di più adesso"), icon: "flame") { energyUsers }
                    }
                    HStack(spacing: DS.s3) {
                        Button("Aggiorna") { model.load() }.disabled(model.loading)
                        Button("Impostazioni Batteria") { Finder.open("x-apple.systempreferences:com.apple.Battery-Settings.extension") }
                        if model.loading { ProgressView().controlSize(.small) }
                    }
                }
                .padding(.horizontal, DS.s5).padding(.bottom, DS.s5)
            }
          }
        }
        .onAppear { if model.health == nil { model.load() } }
    }

    // MARK: Riquadri

    private func card<Content: View>(_ title: String, icon: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: DS.s3) {
            HStack(spacing: DS.s3) {
                IconBadge(symbol: icon, color: .dsOrange, size: 36, style: .soft)
                Text(title).font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
            Divider()
            content()
        }
        .padding(DS.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .omniCard(accent: .dsOrange)
    }

    private func stats(_ b: BatteryHealth) -> [StatBox] {
        let charge = b.charge.map { Self.percent(Int(($0 * 100).rounded())) } ?? "–"
        let capacity = b.maxCapacity.map { Self.percent(Int(($0 * 100).rounded())) } ?? "–"
        let cycles = b.cycles.map { "\($0)" + (b.designCycles.map { " / \($0)" } ?? "") } ?? "–"
        let worn = (b.maxCapacity ?? 1) < 0.8
        return [
            StatBox(L("Carica"), charge, icon: "battery.75percent"),
            StatBox(L("Capacità massima"), capacity, icon: "heart.text.square", color: worn ? .dsOrange : nil),
            StatBox(L("Cicli"), cycles, icon: "arrow.triangle.2.circlepath"),
            StatBox(L("Condizione"), b.condition ?? "–", icon: "stethoscope")
        ]
    }

    /// I consigli sulla salute; se macOS non dà dati su cui basarli il riquadro non compare.
    @ViewBuilder private func healthCard(_ b: BatteryHealth) -> some View {
        let advice = Battery.advice(b)
        if !advice.isEmpty {
            card(L("Salute"), icon: "heart.text.square") {
                ForEach(advice) { a in
                    Label(a.text, systemImage: a.warning ? "exclamationmark.triangle.fill" : "checkmark.circle")
                        .font(.callout)
                        .foregroundStyle(a.warning ? Color.orange : Color.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder private func nowRows(_ b: BatteryHealth) -> some View {
        row(L("Stato"), b.charging ? L("in carica") : b.pluggedIn ? L("collegato, non in carica") : L("a batteria"))
        if let m = b.minutesRemaining, !b.pluggedIn { row(L("Autonomia stimata"), "\(m / 60) h \(m % 60) min") }
        if let w = b.watts { row(w >= 0 ? L("Potenza in entrata") : L("Consumo"), String(format: "%.1f W", abs(w)).replacingOccurrences(of: ".", with: AppLocalization.decimalSeparator)) }
        if let a = b.adapterWatts { row(L("Alimentatore"), "\(a) W") }
        if let t = b.temperature { row(L("Temperatura"), String(format: "%.1f °C", t).replacingOccurrences(of: ".", with: AppLocalization.decimalSeparator)) }
        if let v = b.voltage { row(L("Tensione"), String(format: "%.2f V", v).replacingOccurrences(of: ".", with: AppLocalization.decimalSeparator)) }
        row(L("Risparmio energetico"), b.lowPowerMode ? L("attivo") : L("spento"))
        if let d = b.manufactureDate { row(L("Fabbricata il"), d) }
    }

    @ViewBuilder private var energyUsers: some View {
        if model.users.isEmpty && !model.loading {
            Text("Nessuna app sta consumando molto.").font(.callout).foregroundStyle(.secondary)
        }
        let top = max(1, model.users.map(\.impact).max() ?? 1)
        ForEach(model.users) { u in
            energyRow(u, top: top)
        }
        Text("È l'«impatto energetico» di Monitoraggio Attività: più è alto, più l'app scarica la batteria e scalda il Mac.")
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func energyRow(_ u: EnergyUser, top: Double) -> some View {
        HStack(spacing: DS.s3) {
            appIcon(u)
            VStack(alignment: .leading, spacing: DS.s1) {
                HStack {
                    Text(u.name).font(.callout.weight(.medium))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: DS.s2)
                    Text(String(format: "%.1f", u.impact).replacingOccurrences(of: ".", with: AppLocalization.decimalSeparator))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(u.impact > 20 ? Color.orange : Color.secondary)
                }
                SizeBar(fraction: u.impact / top, tint: u.impact > 20 ? .dsOrange : .dsSlate)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// L'icona vera se il processo è un'app aperta; i processi di sistema non ne hanno una.
    @ViewBuilder private func appIcon(_ u: EnergyUser) -> some View {
        if let icon = NSRunningApplication(processIdentifier: pid_t(u.pid))?.icon {
            Image(nsImage: icon)
                .resizable().interpolation(.high)
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
        } else {
            IconBadge(symbol: "app", color: .dsOrange, size: 24, style: .soft)
        }
    }

    @ViewBuilder private func chargeLimit(_ b: BatteryHealth) -> some View {
        switch b.limitStatus {
        case .set(let l):
            Label(L("Limite impostato al \(Self.percent(l))."), systemImage: "checkmark.circle").foregroundStyle(Brand.accent)
        case .holding(let p):
            Label(L("Il Mac è collegato ma si ferma al \(Self.percent(p)): il limite di carica (o la carica ottimizzata) è attivo."),
                  systemImage: "checkmark.circle")
                .foregroundStyle(Brand.accent)
        case .full:
            Label("Il Mac è collegato e la batteria è al 100%: il limite di carica probabilmente non è impostato.",
                  systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.orange)
        case .unknown:
            Text(b.pluggedIn ? L("In carica: lo stato del limite si vedrà quando la carica si ferma.")
                 : L("A batteria: lo stato del limite si vede quando il Mac è collegato."))
                .foregroundStyle(.secondary)
        }
        if model.habits.samples >= 24 {
            Text(model.habits.pluggedShare > 0
                 ? L("Nell'ultima settimana il Mac è stato collegato il \(Self.percent(Int(model.habits.pluggedShare * 100))) del tempo, e al \(Self.percent(100)) per il \(Self.percent(Int(model.habits.fullWhenPlugged * 100))) di quel tempo.")
                 : L("Nell'ultima settimana il Mac è stato collegato il \(Self.percent(Int(model.habits.pluggedShare * 100))) del tempo."))
                .font(.callout)
        }
        if model.habits.suggestsLimit, b.limitStatus == .full || b.chargeLimit == nil {
            Text("Usi il Mac quasi sempre alla corrente: imposta il limite all'80%. È la cosa che allunga di più la vita della batteria.")
                .font(.callout.bold()).foregroundStyle(Color.orange)
        }
        Text("Una batteria tenuta a lungo al 100% (soprattutto al caldo) perde capacità più in fretta. Con il limite all'80% il Mac usa la corrente e lascia riposare la batteria. Quando ti serve la carica piena (un viaggio), alza il limite la sera prima.")
            .font(.caption).foregroundStyle(.secondary)
        HStack {
            Button("Imposta il limite…") { Finder.open("x-apple.systempreferences:com.apple.Battery-Settings.extension") }
                .buttonStyle(.borderedProminent)
            Text("Impostazioni › Batteria › «i» accanto a «Carica». Puoi anche crearti due Comandi Rapidi («carica piena» e «torna all'80%»).")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// «80%» come String: nelle frasi tradotte il «%» non può stare accanto a un argomento (brief §0.4).
    private static func percent(_ n: Int) -> String { "\(n)%" }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.callout).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.callout.monospacedDigit())
        }
        .accessibilityElement(children: .combine)
    }
}
