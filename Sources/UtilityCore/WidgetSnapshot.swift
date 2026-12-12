import Foundation

// Il riassunto che l'app scrive per il widget sulla scrivania (target OmniToolsWidget).
//
// ATTENZIONE: questo file è compilato ANCHE dentro il widget (macOS/project.yml, target OmniToolsWidget),
// che non usa il resto di UtilityCore. Deve restare autosufficiente: solo Foundation, nessun riferimento
// ad altri tipi del pacchetto. La conversione da HealthSnapshot sta in WidgetSnapshot+Health.swift.

/// Lo stato del Mac all'ultima analisi completa, ridotto a quello che mostra il widget.
public struct WidgetSnapshot: Codable, Sendable, Equatable {
    /// Quando è stata fatta l'analisi.
    public let date: Date
    /// Punteggio di salute (0...100).
    public let score: Int
    /// Il giudizio del punteggio («Ottimo», «Buono», …), scritto dall'app.
    public let label: String
    /// Spazio libero e totale del disco al momento dell'analisi; nil se non si leggeva.
    public let freeBytes: Int64?
    public let totalBytes: Int64?
    /// Ultimo backup di Time Machine; nil se non configurato o se la data non si conosce.
    public let lastBackupDate: Date?
    /// nil = backup non controllato in quell'analisi.
    public let backupConfigured: Bool?

    // Riepilogo (aggiunto dopo): tutti facoltativi, così un file scritto da una versione precedente
    // si legge lo stesso (campi assenti = nil = riga nascosta nel widget).

    /// Byte spostati nel Cestino da OmniTools nel mese di `freedMonthStart`; nil = non calcolato.
    public var freedBytesThisMonth: Int64?
    /// Primo istante del mese a cui si riferisce `freedBytesThisMonth`.
    public var freedMonthStart: Date?
    /// Giorni tra una pulizia programmata e l'altra: nil = non rilevato (file vecchio), 0 = spenta.
    public var cleanupFrequencyDays: Int?
    /// Prossima pulizia programmata; nil con frequenza > 0 = mai eseguita (parte entro un'ora).
    public var nextCleanupDate: Date?
    /// Dischi esterni montati (rete esclusa); nil = non rilevato.
    public var externalDisksCount: Int?
    /// Il disco più pieno, solo se sotto il 10% libero.
    public var diskAlert: DiskAlert?

    /// Un disco esterno quasi pieno.
    public struct DiskAlert: Codable, Sendable, Equatable {
        /// Solo il nome del volume: MAI percorsi o nomi di file.
        public let name: String
        public let freeBytes: Int64
        public let totalBytes: Int64

        public init(name: String, freeBytes: Int64, totalBytes: Int64) {
            self.name = name
            self.freeBytes = freeBytes
            self.totalBytes = totalBytes
        }
    }

    public init(date: Date, score: Int, label: String, freeBytes: Int64? = nil, totalBytes: Int64? = nil,
                lastBackupDate: Date? = nil, backupConfigured: Bool? = nil,
                freedBytesThisMonth: Int64? = nil, freedMonthStart: Date? = nil,
                cleanupFrequencyDays: Int? = nil, nextCleanupDate: Date? = nil,
                externalDisksCount: Int? = nil, diskAlert: DiskAlert? = nil) {
        self.date = date
        self.score = score
        self.label = label
        self.freeBytes = freeBytes
        self.totalBytes = totalBytes
        self.lastBackupDate = lastBackupDate
        self.backupConfigured = backupConfigured
        self.freedBytesThisMonth = freedBytesThisMonth
        self.freedMonthStart = freedMonthStart
        self.cleanupFrequencyDays = cleanupFrequencyDays
        self.nextCleanupDate = nextCleanupDate
        self.externalDisksCount = externalDisksCount
        self.diskAlert = diskAlert
    }

    /// Il punteggio come frazione dell'anello (0...1), anche se nel file ci fosse un valore fuori scala.
    public var ringFraction: Double {
        Double(min(100, max(0, score))) / 100
    }

    // MARK: - JSON

    /// Nome del file nel contenitore condiviso fra app e widget.
    public static let fileName = "widget-snapshot.json"

    public static func encode(_ snapshot: WidgetSnapshot) throws -> Data {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return try e.encode(snapshot)
    }

    /// nil se i dati non sono un riassunto valido (file vuoto, troncato, di un'altra versione).
    public static func decode(_ data: Data) -> WidgetSnapshot? {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try? d.decode(WidgetSnapshot.self, from: data)
    }

    // MARK: - Gruppo di app condiviso

    /// Il nome della chiave in Info.plist (app e widget) che contiene il gruppo di app,
    /// es. «ABCDE12345.group.app.omnitools». Il Team ID lo mette la build: mai scritto nel codice.
    public static let groupInfoKey = "OmniAppGroup"

    /// Il gruppo di app, se valido. Senza Team ID davanti (build --legacy, firma ad-hoc, variabile
    /// non sostituita) è nil: su macOS un gruppo così farebbe comparire una richiesta di permesso
    /// a ogni accesso, quindi in quel caso il widget semplicemente non riceve i dati.
    public static func validGroupID(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.contains("$("), !id.contains(" ") else { return nil }
        let parts = id.split(separator: ".", omittingEmptySubsequences: false)
        // Team ID: 10 caratteri, lettere maiuscole e cifre; poi «group» e almeno un'altra parte.
        guard parts.count >= 3, parts[1] == "group", parts.dropFirst(2).allSatisfy({ !$0.isEmpty }) else {
            return nil
        }
        let team = parts[0]
        let upper: ClosedRange<Unicode.Scalar> = "A"..."Z"
        let digits: ClosedRange<Unicode.Scalar> = "0"..."9"
        guard team.count == 10,
              team.unicodeScalars.allSatisfy({ upper.contains($0) || digits.contains($0) }) else {
            return nil
        }
        return id
    }

    /// Il gruppo di app letto dall'Info.plist del bundle (nil se manca o non è valido).
    public static func groupID(in bundle: Bundle = .main) -> String? {
        validGroupID(bundle.object(forInfoDictionaryKey: groupInfoKey) as? String)
    }

    #if os(macOS) || os(iOS)
    /// La cartella condivisa del gruppo; nil se il sistema non la concede (entitlement mancante).
    public static func containerURL(groupID: String) -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)
    }

    /// Il file del riassunto nella cartella condivisa.
    public static func fileURL(groupID: String) -> URL? {
        containerURL(groupID: groupID)?.appendingPathComponent(fileName, isDirectory: false)
    }

    /// Scrive il riassunto (in un file temporaneo, poi sostituisce). false se non è stato possibile:
    /// chi chiama non deve fare altro, il widget mostrerà il riassunto precedente.
    @discardableResult
    public static func write(_ snapshot: WidgetSnapshot, groupID: String) -> Bool {
        guard let url = fileURL(groupID: groupID), let data = try? encode(snapshot) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// Il riassunto salvato; nil se non c'è ancora o non si legge.
    public static func read(groupID: String) -> WidgetSnapshot? {
        guard let url = fileURL(groupID: groupID), let data = try? Data(contentsOf: url) else { return nil }
        return decode(data)
    }
    #endif

    // MARK: - Testi del widget
    //
    // Traduzioni: qui NON si usa L() né Bundle.module (il file è compilato anche nel widget, dove il
    // bundle del pacchetto non esiste). NSLocalizedString cerca in Bundle.main: la tabella dell'app,
    // del widget o dell'app iOS, che contengono tutte le stesse chiavi (brief §0.2).

    /// Giorni interi trascorsi (come il riquadro Backup dell'app: 23 ore = 0 giorni); mai negativi.
    public static func wholeDays(from date: Date, to now: Date) -> Int {
        max(0, Int(now.timeIntervalSince(date) / 86_400))
    }

    /// «oggi», «ieri», «3 giorni fa».
    public static func daysAgoText(_ days: Int) -> String {
        switch days {
        case ..<1: NSLocalizedString("oggi", comment: "")
        case 1: NSLocalizedString("ieri", comment: "")
        default: String(format: NSLocalizedString("%lld giorni fa", comment: ""), days)
        }
    }

    /// La riga sul backup, calcolata al momento (il widget si aggiorna ogni ora).
    public func backupText(now: Date) -> String {
        switch backupConfigured {
        case .none: return NSLocalizedString("Backup non controllato", comment: "")
        case .some(false): return NSLocalizedString("Backup non configurato", comment: "")
        case .some(true):
            guard let last = lastBackupDate else { return NSLocalizedString("Ultimo backup: data sconosciuta", comment: "") }
            return String(format: NSLocalizedString("Ultimo backup: %@", comment: ""),
                          Self.daysAgoText(Self.wholeDays(from: last, to: now)))
        }
    }

    /// true se il backup merita attenzione (non configurato o più vecchio di una settimana).
    public func backupNeedsAttention(now: Date) -> Bool {
        switch backupConfigured {
        case .none: return false
        case .some(false): return true
        case .some(true):
            guard let last = lastBackupDate else { return false }
            return Self.wholeDays(from: last, to: now) > 7
        }
    }

    /// «Analisi di oggi», «Analisi di ieri», «Analisi di 5 giorni fa».
    public func analysisText(now: Date) -> String {
        let days = Self.wholeDays(from: date, to: now)
        switch days {
        case ..<1: return NSLocalizedString("Analisi di oggi", comment: "")
        case 1: return NSLocalizedString("Analisi di ieri", comment: "")
        default: return String(format: NSLocalizedString("Analisi di %lld giorni fa", comment: ""), days)
        }
    }

    // MARK: - Testi del riepilogo

    /// true se le due date cadono nello stesso mese dello stesso anno.
    public static func sameMonth(_ a: Date, _ b: Date, calendar: Calendar) -> Bool {
        calendar.isDate(a, equalTo: b, toGranularity: .month)
    }

    /// Giorni di calendario da `now` a `target` (mezzanotte contro mezzanotte); negativo se è passato.
    public static func calendarDays(from now: Date, to target: Date, calendar: Calendar) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                to: calendar.startOfDay(for: target)).day ?? 0
    }

    /// «Liberati questo mese: 3,2 GB» o «Niente liberato questo mese»; nil se il dato manca.
    public func freedText(now: Date, calendar: Calendar) -> String? {
        guard let bytes = freedBytesThisMonth else { return nil }
        // Il dato di un mese passato non vale più: il mese nuovo parte da zero.
        guard bytes > 0, let start = freedMonthStart, Self.sameMonth(start, now, calendar: calendar) else {
            return NSLocalizedString("Niente liberato questo mese", comment: "")
        }
        return String(format: NSLocalizedString("Liberati questo mese: %@", comment: ""),
                      ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
    }

    /// La riga sulle pulizie programmate; nil se il dato manca.
    public func cleanupText(now: Date, calendar: Calendar) -> String? {
        guard let frequency = cleanupFrequencyDays else { return nil }
        guard frequency > 0 else { return NSLocalizedString("Pulizie programmate spente", comment: "") }
        guard let next = nextCleanupDate else { return NSLocalizedString("Prossima pulizia: a breve", comment: "") }
        let suffix: String
        switch frequency {
        case 7: suffix = NSLocalizedString(" (ogni settimana)", comment: "")
        case 30: suffix = NSLocalizedString(" (ogni mese)", comment: "")
        default: suffix = ""
        }
        let days = Self.calendarDays(from: now, to: next, calendar: calendar)
        switch days {
        case ..<0: return NSLocalizedString("Prossima pulizia: appena possibile", comment: "")
        case 0: return NSLocalizedString("Prossima pulizia: oggi", comment: "") + suffix
        case 1: return NSLocalizedString("Prossima pulizia: domani", comment: "") + suffix
        default: return String(format: NSLocalizedString("Prossima pulizia: tra %lld giorni", comment: ""), days) + suffix
        }
    }

    /// Quanti dischi esterni sono collegati; nil se il dato manca.
    public func disksText() -> String? {
        guard let count = externalDisksCount else { return nil }
        switch count {
        case ..<1: return NSLocalizedString("Nessun disco esterno collegato", comment: "")
        case 1: return NSLocalizedString("1 disco esterno collegato", comment: "")
        default: return String(format: NSLocalizedString("%lld dischi esterni collegati", comment: ""), count)
        }
    }

    /// L'avviso sul disco esterno più pieno; nil se non c'è.
    public func diskAlertText() -> String? {
        guard let alert = diskAlert else { return nil }
        return String(format: NSLocalizedString("«%@» quasi pieno: restano %@", comment: ""), alert.name,
                      ByteCountFormatter.string(fromByteCount: max(0, alert.freeBytes), countStyle: .file))
    }
}
