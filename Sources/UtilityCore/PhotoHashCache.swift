import Foundation

/// Cache delle impronte visive: solo numeri e identificatori, nessuna immagine.
/// Serve a non riaprire le foto già analizzate: un file cambiato ha una chiave diversa
/// (dimensione o data di modifica), quindi viene rianalizzato; le chiavi vecchie spariscono con la potatura.
public struct PhotoHashCache: Sendable {
    public struct Entry: Codable, Hashable, Sendable {
        /// nil = immagine illeggibile (si evita di riaprirla).
        public var hash: UInt64?
        public var width: Int
        public var height: Int
        /// Data di scatto (EXIF per le cartelle, data di creazione per la libreria di Foto), se c'è.
        public var date: Date?
        public var hasCaptureDate: Bool
        /// Ultima analisi che l'ha usata (per la potatura).
        public var used: Date

        public init(hash: UInt64?, width: Int, height: Int, date: Date?, hasCaptureDate: Bool, used: Date) {
            self.hash = hash
            self.width = width
            self.height = height
            self.date = date
            self.hasCaptureDate = hasCaptureDate
            self.used = used
        }
    }

    /// Contenuto del file: la versione permette di cambiare formato senza leggere dati sbagliati.
    private struct Stored: Codable {
        var version: Int
        var entries: [String: Entry]
    }

    public static let maxEntries = 200_000
    /// Voci non usate da più di 180 giorni: si tolgono.
    public static let maxAge: TimeInterval = 180 * 86_400
    static let version = 1

    public private(set) var entries: [String: Entry]

    public init(entries: [String: Entry] = [:]) {
        self.entries = entries
    }

    // MARK: - Chiavi

    /// File su disco: percorso, dimensione e data di modifica (al secondo).
    public static func key(path: String, size: Int64, modified: Date?) -> String {
        "f|\(path)|\(size)|\(seconds(modified))"
    }

    /// Foto della libreria: identificatore di Foto e data di modifica (al secondo).
    public static func key(assetID: String, modified: Date?) -> String {
        "l|\(assetID)|\(seconds(modified))"
    }

    private static func seconds(_ date: Date?) -> Int64 {
        guard let t = date?.timeIntervalSince1970, t.isFinite else { return 0 }
        // Fuori scala (date assurde): si usa 0, la chiave resta comunque legata a percorso e dimensione.
        guard abs(t) < 1e15 else { return 0 }
        return Int64(t)
    }

    // MARK: - File

    /// ~/Library/Application Support/OmniTools/impronte-foto.json
    public static var defaultURL: URL {
        SafetyPolicy.defaultFileURL.deletingLastPathComponent().appendingPathComponent("impronte-foto.json")
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// File assente, illeggibile o di un'altra versione: cache vuota (si ricalcola tutto, nulla si perde).
    public static func load(from url: URL = defaultURL) -> PhotoHashCache {
        guard let data = try? Data(contentsOf: url),
              let stored = try? decoder.decode(Stored.self, from: data),
              stored.version == version else { return PhotoHashCache() }
        return PhotoHashCache(entries: stored.entries)
    }

    /// Aggiunge o sostituisce le voci.
    public mutating func merge(_ new: [String: Entry]) {
        entries.merge(new) { _, fresh in fresh }
    }

    /// Salva la cache potata. Cartella leggibile solo dall'utente: le chiavi contengono percorsi.
    public func save(to url: URL = defaultURL) {
        let folder = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let kept = Self.pruned(entries, max: Self.maxEntries, now: Date())
        guard let data = try? Self.encoder.encode(Stored(version: Self.version, entries: kept)) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Toglie le voci non usate da più di 180 giorni e, oltre `max`, le meno recenti per `used`.
    public static func pruned(_ entries: [String: Entry], max: Int, now: Date) -> [String: Entry] {
        let fresh = entries.filter { now.timeIntervalSince($0.value.used) <= maxAge }
        let limit = Swift.max(0, max)
        guard fresh.count > limit else { return fresh }
        // A parità di data si decide per chiave, così il risultato non dipende dall'ordine del dizionario.
        let newest = fresh.sorted {
            $0.value.used != $1.value.used ? $0.value.used > $1.value.used : $0.key < $1.key
        }.prefix(limit)
        return Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
    }
}
