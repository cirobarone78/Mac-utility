import Foundation
import UtilityCore

/// Sorveglianza leggera della rete mentre l'app è aperta: ogni 5 minuti registra un campione nello
/// storico e controlla se il Wi-Fi a cui sei collegato sembra «falso» (evil twin). Avvisa solo per i
/// segnali seri o medi, senza ripetere lo stesso avviso entro 24 ore.
@MainActor
final class NetworkWatch {
    static let shared = NetworkWatch()

    private var timer: Task<Void, Never>?
    /// Ultimo avviso mandato per ogni segnale (chiave = id dell'avviso): per non ripetere entro 24 ore.
    private var lastNotified: [String: Date] = [:]

    private init() {}

    func start() {
        guard timer == nil else { return }
        Notifier.requestPermission()
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(90))   // lascia avviare il Mac in pace
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: .seconds(300))   // ogni 5 minuti
            }
        }
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    private func tick(now: Date = Date()) async {
        let (_, warnings) = await Self.collect(now: now)
        notify(warnings, now: now)
    }

    private func notify(_ warnings: [WiFiWarning], now: Date) {
        for w in warnings where w.severity == .high || w.severity == .medium {
            if let last = lastNotified[w.id], now.timeIntervalSince(last) < 86_400 { continue }
            lastNotified[w.id] = now
            Notifier.post(w.title, w.message, id: "wifi-trust-" + w.id, module: Module.network.rawValue)
        }
        // Tiene piccola la memoria dei promemoria: toglie quelli più vecchi di un giorno.
        lastNotified = lastNotified.filter { now.timeIntervalSince($0.value) < 86_400 }
    }

    /// Fuori dal filo principale: legge il Wi-Fi, cerca le reti vicine, misura la latenza al router,
    /// impara la rete attuale e ne valuta l'autenticità. Aggiunge il campione allo storico.
    nonisolated static func collect(now: Date = Date()) async -> (ConnectionSample, [WiFiWarning]) {
        let wifi = WiFi.current()
        let nearby = WiFi.scan()
        let details = NetworkInspector.details(wifiInterface: wifi?.interfaceName)
        let latency = details.gateway.flatMap { NetworkTests.latency($0) }

        // Prima si valuta rispetto a ciò che si sapeva, poi si impara la connessione attuale.
        let warnings = WiFiTrust.assess(ssid: wifi?.ssid, bssid: wifi?.bssid,
                                        securityLevel: wifi?.securityLevel ?? .unknown,
                                        nearby: nearby, known: WiFiTrust.loadKnown())
        if let w = wifi, w.connected, let ssid = w.ssid, !ssid.isEmpty {
            // Rilegge sotto lucchetto: una rete appena dimenticata non torna dal vecchio elenco.
            WiFiTrust.modifyKnown { known in
                WiFiTrust.learn(&known, ssid: ssid, bssid: w.bssid, securityLevel: w.securityLevel,
                                security: w.security, band: w.band, date: now)
            }
        }

        let sample = ConnectionSample(date: now, ssid: wifi?.ssid, rssi: wifi?.rssi ?? 0,
                                      noise: wifi?.noise ?? 0, txRate: wifi?.linkRate ?? 0,
                                      channel: wifi?.channel, band: wifi?.band ?? "–", latencyMs: latency)
        ConnectionHistory.append(sample, now: now)
        return (sample, warnings)
    }
}
