import SwiftUI
import UtilityCore

struct MediaWatchView: View {
    @ObservedObject private var monitor = MediaMonitor.shared
    @AppStorage("media.notify") private var notify = true
    @State private var log: [MediaEvent] = MediaLog.load()

    var body: some View {
        ModulePage(.mediaWatch,
                   subtitle: L("Ti avvisa quando un'app accende la fotocamera o il microfono e ne tiene la cronologia.")) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 30) {
                    status(L("Fotocamera"), on: monitor.state.cameraOn, apps: monitor.cameraApps, icon: "video.fill")
                    status(L("Microfono"), on: monitor.state.micOn, apps: monitor.micApps, icon: "mic.fill")
                    Spacer()
                }
                .padding(.horizontal, 20).padding(.bottom, 10)
                HStack {
                    Toggle("Notifica quando si accendono", isOn: $notify)
                        .onChange(of: notify) { if notify { Notifier.requestPermission() } }
                    Spacer()
                    Button("Aggiorna la cronologia") { log = MediaLog.load() }
                    Button("Svuota la cronologia") { MediaLog.clear(); log = [] }.disabled(log.isEmpty)
                }
                .padding(.horizontal, 20).padding(.bottom, 6)
                Text("Per il microfono macOS indica l'app esatta. Per la fotocamera no: OmniTools indica le app aperte che hanno il permesso di usarla. Il pallino verde (fotocamera) o arancione (microfono) di macOS in alto resta il segnale più affidabile.")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 20).padding(.bottom, 8)
                if log.isEmpty {
                    EmptyStateCard(symbol: "video.slash", color: .dsGreen,
                                   title: Text("Nessun evento registrato"),
                                   detail: Text("Il controllo è attivo finché OmniTools è aperto (anche solo nella barra dei menu)."),
                                   highlights: [
                                       EmptyStateHighlight("video", title: Text("Cosa controlla"),
                                                           text: Text("Registra quando la camera o il microfono si accendono e quale app li stava usando.")),
                                       EmptyStateHighlight("menubar.rectangle", title: Text("Da sapere"),
                                                           text: Text("È attivo finché OmniTools è aperta, anche solo come icona nella barra dei menu.")),
                                       EmptyStateHighlight("lock", title: Text("Sul tuo Mac"),
                                                           text: Text("L'elenco degli eventi resta sul Mac."))
                                   ])
                } else {
                    Table(log) {
                        TableColumn("Quando") { e in Text(e.date.formatted(date: .abbreviated, time: .standard)) }.width(170)
                        TableColumn("Dispositivo") { e in Text(Self.deviceName(e.device)) }.width(100)
                        TableColumn("") { e in Text(e.on ? L("acceso") : L("spento")).foregroundStyle(e.on ? Color.orange : Color.secondary) }.width(70)
                        TableColumn("App") { e in Text(e.apps.isEmpty ? "–" : e.apps.joined(separator: ", ")) }
                    }
                }
            }
        }
        .onChange(of: monitor.state) { log = MediaLog.load() }
    }

    /// Nome del dispositivo nella lingua del Mac (il rawValue è salvato nella cronologia: non si traduce).
    private static func deviceName(_ device: MediaEvent.Device) -> String {
        switch device {
        case .camera: L("Fotocamera")
        case .microphone: L("Microfono")
        }
    }

    private func status(_ title: String, on: Bool, apps: [String], icon: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.title2).foregroundStyle(on ? Color.orange : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(on ? (apps.isEmpty ? L("in uso") : L("in uso: \(apps.joined(separator: ", "))")) : L("spento"))
                    .font(.callout).foregroundStyle(on ? Color.orange : Color.secondary)
            }
        }
        .padding(12)
        .omniCard(accent: on ? Color.dsOrange : Color.dsGreen)
    }
}
