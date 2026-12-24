#if os(macOS)
import Foundation

// MARK: - Storico della connessione

/// Un campione dello stato della connessione, preso ogni 5 minuti mentre l'app è aperta.
public struct ConnectionSample: Codable, Identifiable, Equatable, Sendable {
    public let date: Date
    /// Il nome della rete, oppure nil se non collegato o se macOS lo nasconde (serve il permesso Localizzazione).
    public let ssid: String?
    public let rssi: Int
    public let noise: Int
    /// Velocità del collegamento Mac-router in Mbit/s (non è la velocità di internet).
    public let txRate: Double
    public let channel: Int?
    public let band: String
    /// Latenza verso il router in millisecondi (nil se non misurabile).
    public let latencyMs: Double?
    /// Identità stabile per grafici ed elenchi: il momento del campione.
    public var id: Date { date }

    public init(date: Date, ssid: String?, rssi: Int, noise: Int, txRate: Double,
                channel: Int?, band: String, latencyMs: Double?) {
        self.date = date
        self.ssid = ssid
        self.rssi = rssi
        self.noise = noise
        self.txRate = txRate
        self.channel = channel
        self.band = band
        self.latencyMs = latencyMs
    }
}

/// Uso aggregato di una rete in un periodo: quanto tempo e con che qualità media.
public struct NetworkUsage: Identifiable, Equatable, Sendable {
    public let ssid: String?
    public let sampleCount: Int
    public let timeSpent: TimeInterval
    public let averageRSSI: Double?
    public let averageLatency: Double?
    /// Identità stabile per gli elenchi; le reti senza nome condividono una chiave riservata.
    public var id: String { ssid ?? "\u{0000}senza-nome" }
    public var displayName: String { (ssid?.isEmpty == false ? ssid : nil) ?? L("rete senza nome") }

    public init(ssid: String?, sampleCount: Int, timeSpent: TimeInterval,
                averageRSSI: Double?, averageLatency: Double?) {
        self.ssid = ssid
        self.sampleCount = sampleCount
        self.timeSpent = timeSpent
        self.averageRSSI = averageRSSI
        self.averageLatency = averageLatency
    }
}

public enum ConnectionHistory {
    public static var url: URL {
        SafetyPolicy.defaultFileURL.deletingLastPathComponent().appendingPathComponent("storico-rete.json")
    }

    public static func load(from url: URL = ConnectionHistory.url) -> [ConnectionSample] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return (try? d.decode([ConnectionSample].self, from: data)) ?? []
    }

    /// Aggiunge un campione, togliendo prima quelli più vecchi di `maxDays` giorni, e salva con 0600.
    public static func append(_ sample: ConnectionSample, to url: URL = ConnectionHistory.url,
                              now: Date = Date(), maxDays: Int = 30) {
        var list = prune(load(from: url), now: now, maxDays: maxDays)
        list.append(sample)
        save(list, to: url)
    }

    public static func save(_ samples: [ConnectionSample], to url: URL = ConnectionHistory.url) {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        guard let data = try? e.encode(samples) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Toglie i campioni più vecchi di `maxDays` giorni.
    public static func prune(_ samples: [ConnectionSample], now: Date = Date(), maxDays: Int = 30) -> [ConnectionSample] {
        let cutoff = now.addingTimeInterval(-Double(maxDays) * 86_400)
        return samples.filter { $0.date >= cutoff }
    }

    /// Raggruppa per rete: numero di campioni, tempo trascorso e qualità media. Il tempo somma solo gli
    /// intervalli fra campioni consecutivi della stessa rete più vicini di `gapCap` secondi, così le pause
    /// lunghe (app chiusa, Mac in stop) non vengono contate.
    public static func usage(_ samples: [ConnectionSample], gapCap: TimeInterval = 900) -> [NetworkUsage] {
        let sorted = samples.sorted { $0.date < $1.date }
        struct Acc { var count = 0; var rssi = 0.0; var rssiN = 0; var lat = 0.0; var latN = 0; var time = 0.0 }
        func key(_ ssid: String?) -> String { ssid ?? "\u{0000}senza-nome" }
        var order: [String] = []
        var map: [String: (ssid: String?, acc: Acc)] = [:]
        for (i, s) in sorted.enumerated() {
            let k = key(s.ssid)
            if map[k] == nil { map[k] = (s.ssid, Acc()); order.append(k) }
            map[k]!.acc.count += 1
            map[k]!.acc.rssi += Double(s.rssi)
            map[k]!.acc.rssiN += 1
            if let l = s.latencyMs {
                map[k]!.acc.lat += l
                map[k]!.acc.latN += 1
            }
            if i + 1 < sorted.count {
                let next = sorted[i + 1]
                let dt = next.date.timeIntervalSince(s.date)
                if dt > 0, dt <= gapCap, key(next.ssid) == k { map[k]!.acc.time += dt }
            }
        }
        return order.map { k -> NetworkUsage in
            let v = map[k]!
            return NetworkUsage(ssid: v.ssid, sampleCount: v.acc.count, timeSpent: v.acc.time,
                                averageRSSI: v.acc.rssiN > 0 ? v.acc.rssi / Double(v.acc.rssiN) : nil,
                                averageLatency: v.acc.latN > 0 ? v.acc.lat / Double(v.acc.latN) : nil)
        }
        .sorted { $0.timeSpent != $1.timeSpent ? $0.timeSpent > $1.timeSpent : $0.sampleCount > $1.sampleCount }
    }
}
#endif
