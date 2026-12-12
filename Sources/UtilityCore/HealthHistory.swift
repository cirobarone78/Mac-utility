import Foundation

// MARK: - Fotografia dello stato del Mac

/// Lo stato del Mac al termine di una «Pulizia intelligente», ridotto a numeri e stati.
/// Serve a confrontare un'analisi con una precedente. Niente nomi di app, file o dischi:
/// solo conteggi, come il report PDF.
public struct HealthSnapshot: Codable, Sendable, Equatable, Identifiable {
    public let date: Date
    /// Punteggio di salute (0...100).
    public let score: Int
    public let diskFree: Int64?
    public let diskTotal: Int64?
    /// Quello che la pulizia intelligente può spostare nel Cestino in sicurezza.
    public let reclaimableBytes: Int64
    public let trashBytes: Int64
    /// nil = backup non controllato in quell'analisi.
    public let backupConfigured: Bool?
    /// Giorni dall'ultimo backup; nil se non configurato o se la data non si conosce.
    public let backupDays: Int?
    /// Protezioni di sistema a posto; nil se non controllate.
    public let protectionsOK: Int?
    public let protectionsTotal: Int?
    /// false se gli aggiornamenti delle app non sono stati controllati (serve internet).
    public let updatesChecked: Bool
    /// App da aggiornare: vale solo se `updatesChecked`.
    public let updatesCount: Int
    /// Capacità massima della batteria (0...1); nil se non c'è batteria o non si legge.
    public let batteryCapacity: Double?
    public let batteryCycles: Int?
    /// Programmi non di Apple che partono da soli.
    public let startupCount: Int

    public var id: Date { date }

    public init(date: Date, score: Int, diskFree: Int64? = nil, diskTotal: Int64? = nil,
                reclaimableBytes: Int64 = 0, trashBytes: Int64 = 0,
                backupConfigured: Bool? = nil, backupDays: Int? = nil,
                protectionsOK: Int? = nil, protectionsTotal: Int? = nil,
                updatesChecked: Bool = false, updatesCount: Int = 0,
                batteryCapacity: Double? = nil, batteryCycles: Int? = nil,
                startupCount: Int = 0) {
        self.date = date
        self.score = score
        self.diskFree = diskFree
        self.diskTotal = diskTotal
        self.reclaimableBytes = reclaimableBytes
        self.trashBytes = trashBytes
        self.backupConfigured = backupConfigured
        self.backupDays = backupDays
        self.protectionsOK = protectionsOK
        self.protectionsTotal = protectionsTotal
        self.updatesChecked = updatesChecked
        self.updatesCount = updatesCount
        self.batteryCapacity = batteryCapacity
        self.batteryCycles = batteryCycles
        self.startupCount = startupCount
    }
}

#if os(macOS)
public extension HealthSnapshot {
    /// La fotografia di un'analisi. La data si arrotonda al secondo intero: è la precisione
    /// con cui si salva su disco, così lo snapshot in memoria e quello riletto coincidono.
    init(from report: SmartCareReport) {
        let score = report.health.score          // si calcola una volta sola
        let reclaimable = report.safeBytes()
        let protections = report.protections
        let okCount = protections.filter { $0.level == .ok }.count
        let battery: BatteryHealth? = report.battery?.present == true ? report.battery : nil
        self.init(date: Date(timeIntervalSince1970: report.date.timeIntervalSince1970.rounded(.down)),
                  score: score,
                  diskFree: report.diskFree,
                  diskTotal: report.diskTotal,
                  reclaimableBytes: reclaimable,
                  trashBytes: report.trashBytes,
                  backupConfigured: report.backup.map { !$0.destinations.isEmpty },
                  backupDays: report.backupDays,
                  protectionsOK: protections.isEmpty ? nil : okCount,
                  protectionsTotal: protections.isEmpty ? nil : protections.count,
                  updatesChecked: report.updatesChecked,
                  updatesCount: report.updatesChecked ? report.updates.count : 0,
                  batteryCapacity: battery?.maxCapacity,
                  batteryCycles: battery?.cycles,
                  startupCount: report.startup.count)
    }
}
#endif

// MARK: - Storico

/// Lo storico delle analisi, una per giorno, in un file JSON accanto alle regole.
///
/// Si registrano SOLO le analisi complete: a fine «Pulizia intelligente» (e dopo la sua pulizia, che
/// aggiorna lo snapshot dello stesso giorno) e a fine «Analisi automatica con report», che rifà la
/// stessa analisi completa in sottofondo. Il Controllo periodico no: non fa l'analisi completa (mancano
/// protezioni, programmi all'avvio e Cestino, e il «liberabile» si calcola in un altro modo), e
/// mescolare i due darebbe confronti falsi. Un solo scrittore (il thread principale): niente lucchetto.
public enum HealthHistory {
    public static var storeURL: URL {
        SafetyPolicy.defaultFileURL.deletingLastPathComponent().appendingPathComponent("storico-salute.json")
    }

    /// Le analisi salvate, dalla più vecchia alla più recente. Vuoto se il file manca o non si legge.
    public static func load(from url: URL = storeURL) -> [HealthSnapshot] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        let list = (try? d.decode([HealthSnapshot].self, from: data)) ?? []
        return list.sorted { $0.date < $1.date }
    }

    /// Salva con permessi stretti (0600), scrivendo prima in un file temporaneo.
    public static func save(_ list: [HealthSnapshot], to url: URL = storeURL) {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? e.encode(list) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Aggiunge un'analisi: una sola per giorno di calendario (lo stesso giorno sostituisce,
    /// l'ultima vince), poi tiene solo le `maxCount` più recenti.
    /// Da chiamare solo a fine di un'analisi completa: vedi la nota sul tipo.
    public static func record(_ snapshot: HealthSnapshot, to url: URL = storeURL,
                              calendar: Calendar = .current, maxCount: Int = 120) {
        var list = load(from: url)
        list.removeAll { calendar.isDate($0.date, inSameDayAs: snapshot.date) }
        list.append(snapshot)
        save(prune(list, maxCount: maxCount), to: url)
    }

    /// Tiene le `maxCount` analisi più recenti, in ordine di data crescente.
    public static func prune(_ list: [HealthSnapshot], maxCount: Int = 120) -> [HealthSnapshot] {
        let sorted = list.sorted { $0.date < $1.date }
        return Array(sorted.suffix(max(0, maxCount)))
    }

    /// Il termine di paragone automatico: tra le analisi precedenti a `current` (strettamente),
    /// quella più vicina a `targetDays` giorni prima; a parità di distanza vince la più recente.
    /// nil se non ce n'è nessuna.
    public static func baseline(in list: [HealthSnapshot], before current: Date,
                                targetDays: Int = 30) -> HealthSnapshot? {
        let target = current.addingTimeInterval(-Double(targetDays) * 86_400)
        var best: HealthSnapshot?
        var bestDistance = Double.infinity
        for candidate in list where candidate.date < current {
            let distance = abs(candidate.date.timeIntervalSince(target))
            if let chosen = best {
                if distance < bestDistance || (distance == bestDistance && candidate.date > chosen.date) {
                    best = candidate
                    bestDistance = distance
                }
            } else {
                best = candidate
                bestDistance = distance
            }
        }
        return best
    }
}

// MARK: - Confronto

/// Che cosa è cambiato tra due analisi, in frasi italiane pronte da mostrare.
public enum HealthComparison {
    public enum Direction: Sendable, Equatable { case better, worse, same }

    /// L'ordine dei casi è quello di importanza (e di presentazione).
    public enum Metric: String, CaseIterable, Sendable {
        case score, diskFree, backup, protections, updates, startup, reclaimable, trash,
             batteryCapacity, batteryCycles
    }

    public struct Change: Identifiable, Sendable, Equatable {
        public let metric: Metric
        public let direction: Direction
        /// Frase completa, es. «Punteggio di salute: da 72 a 85».
        public let text: String
        /// true se il numero è salito (per la freccia: su certe voci «meno è meglio»).
        public let increased: Bool
        public var id: String { metric.rawValue }

        public init(metric: Metric, direction: Direction, text: String, increased: Bool) {
            self.metric = metric
            self.direction = direction
            self.text = text
            self.increased = increased
        }
    }

    static let diskThreshold: Int64 = 1_000_000_000
    static let spaceThreshold: Int64 = 500_000_000
    static let backupDaysThreshold = 2
    static let batteryThreshold = 0.01
    static let cyclesThreshold = 10

    /// Solo le voci cambiate davvero (sopra soglia e con il dato da entrambe le parti),
    /// nell'ordine di `Metric`. Vuoto = tutto com'era.
    public static func compare(old: HealthSnapshot, new: HealthSnapshot) -> [Change] {
        var out: [Change] = []

        // Punteggio
        if new.score != old.score {
            out.append(Change(metric: .score, direction: new.score > old.score ? .better : .worse,
                              text: L("Punteggio di salute: da \(old.score) a \(new.score)"),
                              increased: new.score > old.score))
        }

        // Spazio libero
        if let before = old.diskFree, let after = new.diskFree {
            let delta = after - before
            if abs(delta) >= diskThreshold {
                let more = delta > 0
                let amount = Bytes.format(abs(delta)), from = Bytes.format(before), to = Bytes.format(after)
                out.append(Change(metric: .diskFree, direction: more ? .better : .worse,
                                  text: more ? L("Spazio libero: \(amount) in più (da \(from) a \(to))")
                                      : L("Spazio libero: \(amount) in meno (da \(from) a \(to))"),
                                  increased: more))
            }
        }

        // Backup
        if let wasConfigured = old.backupConfigured, let isConfigured = new.backupConfigured {
            if !wasConfigured && isConfigured {
                out.append(Change(metric: .backup, direction: .better,
                                  text: L("Backup: ora è configurato (prima non lo era)"), increased: true))
            } else if wasConfigured && !isConfigured {
                out.append(Change(metric: .backup, direction: .worse,
                                  text: L("Backup: non è più configurato (prima lo era)"), increased: false))
            } else if let before = old.backupDays, let after = new.backupDays,
                      abs(after - before) >= backupDaysThreshold {
                out.append(Change(metric: .backup, direction: after < before ? .better : .worse,
                                  text: L("Ultimo backup: \(daysAgo(after)) (prima: \(daysAgo(before)))"),
                                  increased: after > before))
            }
        }

        // Protezioni di sistema
        if let before = old.protectionsOK, let after = new.protectionsOK, after != before {
            let totalBefore = old.protectionsTotal ?? before
            let totalAfter = new.protectionsTotal ?? after
            out.append(Change(metric: .protections, direction: after > before ? .better : .worse,
                              text: L("Protezioni di sistema a posto: \(after) su \(totalAfter) (prima: \(before) su \(totalBefore))"),
                              increased: after > before))
        }

        // Aggiornamenti delle app
        if old.updatesChecked, new.updatesChecked, new.updatesCount != old.updatesCount {
            out.append(Change(metric: .updates, direction: new.updatesCount < old.updatesCount ? .better : .worse,
                              text: L("App da aggiornare: \(new.updatesCount) (prima: \(old.updatesCount))"),
                              increased: new.updatesCount > old.updatesCount))
        }

        // Programmi all'avvio
        if new.startupCount != old.startupCount {
            out.append(Change(metric: .startup, direction: new.startupCount < old.startupCount ? .better : .worse,
                              text: L("Programmi che partono da soli (non di Apple): \(new.startupCount) (prima: \(old.startupCount))"),
                              increased: new.startupCount > old.startupCount))
        }

        // Spazio liberabile e Cestino: meno è meglio
        if abs(new.reclaimableBytes - old.reclaimableBytes) >= spaceThreshold {
            let less = new.reclaimableBytes < old.reclaimableBytes
            let now = Bytes.format(new.reclaimableBytes), was = Bytes.format(old.reclaimableBytes)
            out.append(Change(metric: .reclaimable, direction: less ? .better : .worse,
                              text: L("Spazio liberabile in sicurezza: \(now) (prima: \(was))"),
                              increased: !less))
        }
        if abs(new.trashBytes - old.trashBytes) >= spaceThreshold {
            let less = new.trashBytes < old.trashBytes
            let now = Bytes.format(new.trashBytes), was = Bytes.format(old.trashBytes)
            out.append(Change(metric: .trash, direction: less ? .better : .worse,
                              text: L("Nel Cestino: \(now) (prima: \(was))"),
                              increased: !less))
        }

        // Batteria
        if let before = old.batteryCapacity, let after = new.batteryCapacity,
           abs(after - before) >= batteryThreshold - 1e-9 {
            out.append(Change(metric: .batteryCapacity, direction: after > before ? .better : .worse,
                              text: L("Capacità della batteria: \(percent(after)) (prima: \(percent(before)))"),
                              increased: after > before))
        }
        // I cicli salgono con l'uso: è usura normale, né buona né cattiva.
        if let before = old.batteryCycles, let after = new.batteryCycles,
           abs(after - before) >= cyclesThreshold {
            out.append(Change(metric: .batteryCycles, direction: .same,
                              text: L("Cicli di carica: \(after) (prima: \(before))"),
                              increased: after > before))
        }

        return out
    }

    // MARK: Aiuti

    static func daysAgo(_ days: Int) -> String {
        switch days {
        case ...0: L("oggi")
        case 1: L("ieri")
        default: L("\(days) giorni fa")
        }
    }

    static func percent(_ fraction: Double) -> String {
        "\(Int((fraction * 100).rounded()))%"
    }
}
