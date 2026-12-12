import Foundation

/// Le regole pure delle «Pulizie programmate»: quando tocca, quali categorie (con quali margini),
/// quali voci sono idonee, il tetto per corsa e il testo della notifica.
/// Niente file, niente orologio di sistema: date, cataloghi ed elenchi arrivano da fuori.
/// La scansione vera è `CleanupCatalog.scan`; il cestinamento passa da `SafeRemover`.
public enum ScheduledCleanup {
    /// Giorni tra una pulizia e l'altra (0 = spenta): è il valore salvato nelle preferenze.
    public enum Frequency: Int, CaseIterable, Sendable {
        case off = 0, weekly = 7, monthly = 30
    }

    /// Margine di tolleranza del giro orario (come `MonthlyCheck.slack`).
    public static let slack: TimeInterval = 600
    /// Non si toccano le voci modificate (o arrivate nella cartella) negli ultimi giorni.
    public static let recentDays = 2
    /// Età predefinita dei «Download vecchi».
    public static let defaultDownloadsDays = 90
    /// Età minima accettata per i «Download vecchi», qualunque valore arrivi dalle preferenze.
    public static let minimumDownloadsDays = 7
    /// Tetto per corsa: sopra questa somma non si cestina nulla e si chiede all'utente.
    /// Il Cestino non libera spazio finché non si svuota: una corsa non presidiata non deve riempirlo.
    public static let maxAutoBytes: Int64 = 5_000_000_000
    /// Le sole categorie ammesse nelle pulizie programmate, nell'ordine in cui si elencano.
    public static let categoryIDs = ["user-caches", "user-logs", "mail-downloads",
                                     "old-downloads", "xcode-derived"]
    /// L'unica categoria «da controllare» ammessa: l'utente l'ha scelta apposta e l'età fa da paracadute.
    static let reviewAllowedID = "old-downloads"

    // MARK: - Scadenza

    /// Quando tocca la prossima pulizia dopo `after`. Settimanale = 7 giorni di calendario;
    /// mensile = un mese di calendario (31/01 → 28/02). nil se spenta.
    public static func nextRun(after: Date, frequency: Frequency,
                               calendar: Calendar = .current) -> Date? {
        switch frequency {
        case .off:
            return nil
        case .weekly:
            return calendar.date(byAdding: .day, value: 7, to: after)
                ?? after.addingTimeInterval(7 * 86_400)
        case .monthly:
            return calendar.date(byAdding: .month, value: 1, to: after)
                ?? after.addingTimeInterval(30 * 86_400)
        }
    }

    /// Spenta → mai; mai eseguita → subito; `lastRun` oltre un giorno nel futuro (orologio spostato
    /// indietro) → scaduta; altrimenti quando `now` raggiunge la prossima scadenza meno `slack`.
    /// Aggiornando `lastRun` a fine corsa, il recupero dopo uno spegnimento esegue una volta sola.
    public static func isDue(lastRun: Date?, now: Date, frequency: Frequency,
                             calendar: Calendar = .current) -> Bool {
        guard frequency != .off else { return false }
        guard let lastRun else { return true }
        if lastRun.timeIntervalSince(now) > 86_400 { return true }
        guard let next = nextRun(after: lastRun, frequency: frequency, calendar: calendar) else { return false }
        return now >= next.addingTimeInterval(-slack)
    }

    // MARK: - Categorie

    /// Dagli id scelti dall'utente alle categorie da passare a `CleanupCatalog.scan`, con il margine
    /// d'età impresso in `olderThanDays`: i «Download vecchi» con l'età scelta (mai sotto 7 giorni),
    /// tutte le altre con `recentDays` (si salta ciò che è stato toccato da poco).
    /// Ordine del catalogo; id ignoti o non ammessi vengono ignorati.
    public static func categories(selection: Set<String>, downloadsDays: Int,
                                  catalog: [CleanupCategory] = CleanupCatalog.standard) -> [CleanupCategory] {
        let allowed = selection.intersection(categoryIDs)
        guard !allowed.isEmpty else { return [] }
        return catalog.filter { allowed.contains($0.id) }.map { cat in
            let days = cat.id == reviewAllowedID ? max(minimumDownloadsDays, downloadsDays) : recentDays
            return CleanupCategory(id: cat.id, name: cat.name, detail: cat.detail, folders: cat.folders,
                                   risk: cat.risk, forDevelopers: cat.forDevelopers, olderThanDays: days)
        }
    }

    // MARK: - Idoneità

    /// Scarta le voci di app aperte (`running` = identificativi delle app aperte) e quelle «da
    /// controllare», tranne i «Download vecchi». Scarta anche categorie non ammesse e voci vuote,
    /// per prudenza, anche se la scansione le ha già escluse.
    public static func eligible(_ findings: [CleanupFinding], running: Set<String>) -> [CleanupFinding] {
        findings.filter { f in
            guard categoryIDs.contains(f.category.id), f.item.bytes > 0, !f.info.neverPropose else { return false }
            if f.info.bundleIDs.contains(where: { running.contains($0) }) { return false }
            if f.risk == .review && f.category.id != reviewAllowedID { return false }
            return true
        }
    }

    // MARK: - Piano della corsa

    public enum Plan: Equatable, Sendable {
        /// Niente di idoneo.
        case nothing
        /// Da spostare nel Cestino.
        case run(items: [CleanupFinding], total: Int64)
        /// Sopra il tetto: non si cestina nulla, si chiede conferma.
        case overCap(total: Int64)
    }

    public static func plan(_ findings: [CleanupFinding], cap: Int64 = maxAutoBytes) -> Plan {
        guard !findings.isEmpty else { return .nothing }
        let total = findings.reduce(Int64(0)) { $0 + max(0, $1.item.bytes) }
        if total > cap { return .overCap(total: total) }
        return .run(items: findings, total: total)
    }

    // MARK: - Testi

    /// Nome breve della categoria per la notifica; id sconosciuto → l'id stesso.
    public static func shortName(for categoryID: String) -> String {
        switch categoryID {
        case "user-caches": return L("cache")
        case "user-logs": return L("log")
        case "mail-downloads": return L("allegati di Mail")
        case "old-downloads": return L("Download vecchi")
        case "xcode-derived": return "Xcode"
        default: return categoryID
        }
    }

    /// «Liberati 2,3 GB: cache 1,1 GB, Download vecchi 1,2 GB — tutto nel Cestino».
    /// Solo le categorie con byte > 0, nell'ordine ricevuto.
    public static func summary(freedByCategory: [(name: String, bytes: Int64)], total: Int64) -> String {
        let parts = freedByCategory.filter { $0.bytes > 0 }.map { $0.name + " " + Bytes.format($0.bytes) }
        let totalText = Bytes.format(total)
        guard !parts.isEmpty else { return L("Liberati \(totalText) \u{2014} tutto nel Cestino") }
        let list = parts.joined(separator: ", ")
        return L("Liberati \(totalText): \(list) \u{2014} tutto nel Cestino")
    }

    // MARK: - Preferenze

    /// Gli id ordinati e separati da virgola (una sola chiave nelle preferenze).
    public static func encodeSelection(_ ids: Set<String>) -> String {
        ids.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .sorted()
            .joined(separator: ",")
    }

    public static func decodeSelection(_ raw: String) -> Set<String> {
        Set(raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty })
    }
}
