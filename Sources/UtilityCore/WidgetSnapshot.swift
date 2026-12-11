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

    public init(date: Date, score: Int, label: String, freeBytes: Int64? = nil, totalBytes: Int64? = nil,
                lastBackupDate: Date? = nil, backupConfigured: Bool? = nil) {
        self.date = date
        self.score = score
        self.label = label
        self.freeBytes = freeBytes
        self.totalBytes = totalBytes
        self.lastBackupDate = lastBackupDate
        self.backupConfigured = backupConfigured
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

    /// Giorni interi trascorsi (come il riquadro Backup dell'app: 23 ore = 0 giorni); mai negativi.
    public static func wholeDays(from date: Date, to now: Date) -> Int {
        max(0, Int(now.timeIntervalSince(date) / 86_400))
    }

    /// «oggi», «ieri», «3 giorni fa».
    public static func daysAgoText(_ days: Int) -> String {
        switch days {
        case ..<1: "oggi"
        case 1: "ieri"
        default: "\(days) giorni fa"
        }
    }

    /// La riga sul backup, calcolata al momento (il widget si aggiorna ogni ora).
    public func backupText(now: Date) -> String {
        switch backupConfigured {
        case .none: return "Backup non controllato"
        case .some(false): return "Backup non configurato"
        case .some(true):
            guard let last = lastBackupDate else { return "Ultimo backup: data sconosciuta" }
            return "Ultimo backup: " + Self.daysAgoText(Self.wholeDays(from: last, to: now))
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
        case ..<1: return "Analisi di oggi"
        case 1: return "Analisi di ieri"
        default: return "Analisi di \(days) giorni fa"
        }
    }
}
