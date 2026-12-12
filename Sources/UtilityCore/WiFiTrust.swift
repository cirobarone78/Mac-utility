#if os(macOS)
import Foundation

// MARK: - Reti note e avvisi "Wi-Fi falso" (evil twin)

/// Una rete Wi-Fi che il Mac conosce perché vi si è collegato: nome, punti di accesso (BSSID) visti,
/// protezione più forte osservata e banda. Serve a riconoscere una rete «falsa» con lo stesso nome.
public struct KnownNetwork: Codable, Equatable, Sendable {
    public var ssid: String
    /// I BSSID (indirizzi dei punti di accesso) visti per questa rete, in minuscolo. Un router con più
    /// punti di accesso ne ha diversi: è del tutto normale.
    public var bssids: [String]
    /// Il livello di protezione più alto mai visto (rawValue di WiFiInfo.SecurityLevel): così una rete
    /// falsa aperta, vista una volta, non cancella la protezione vera.
    public var securityLevel: Int
    /// Il nome leggibile della protezione più alta vista.
    public var security: String
    public var band: String
    public var firstSeen: Date
    public var lastSeen: Date

    public init(ssid: String, bssids: [String], securityLevel: Int, security: String, band: String,
                firstSeen: Date, lastSeen: Date) {
        self.ssid = ssid
        self.bssids = bssids
        self.securityLevel = securityLevel
        self.security = security
        self.band = band
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
    }
}

/// Un avviso sull'autenticità della rete Wi-Fi: testo e consiglio in italiano, con una gravità.
public struct WiFiWarning: Identifiable, Equatable, Sendable {
    public enum Severity: Int, Comparable, Sendable {
        case low = 0, medium = 1, high = 2
        public static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
    }
    /// Identità stabile (es. "downgrade:CasaMia"): per non ripetere la stessa notifica e per gli elenchi.
    public let id: String
    public let severity: Severity
    public let ssid: String
    public let title: String
    public let message: String

    public init(id: String, severity: Severity, ssid: String, title: String, message: String) {
        self.id = id
        self.severity = severity
        self.ssid = ssid
        self.title = title
        self.message = message
    }
}

public enum WiFiTrust {
    public static var storeURL: URL {
        SafetyPolicy.defaultFileURL.deletingLastPathComponent().appendingPathComponent("reti-note.json")
    }

    // MARK: - Memoria delle reti

    public static func loadKnown(from url: URL = storeURL) -> [String: KnownNetwork] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return (try? d.decode([String: KnownNetwork].self, from: data)) ?? [:]
    }

    /// Salva con permessi stretti (0600): i BSSID sono legati alla posizione, restano privati.
    public static func saveKnown(_ known: [String: KnownNetwork], to url: URL = storeURL) {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? e.encode(known) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static let storeLock = NSLock()

    /// Legge, modifica e salva in un colpo solo, sotto lucchetto: così il controllo in sottofondo
    /// e «Dimentica» non si sovrascrivono a vicenda. Restituisce l'elenco aggiornato.
    @discardableResult
    public static func modifyKnown(at url: URL = storeURL,
                                   _ body: (inout [String: KnownNetwork]) -> Void) -> [String: KnownNetwork] {
        storeLock.lock()
        defer { storeLock.unlock() }
        var known = loadKnown(from: url)
        body(&known)
        saveKnown(known, to: url)
        return known
    }

    // MARK: - Apprendimento

    /// Registra la rete a cui il Mac è collegato ora: aggiunge il BSSID, tiene la protezione più forte vista.
    public static func learn(_ known: inout [String: KnownNetwork], ssid: String?, bssid: String?,
                             securityLevel: WiFiInfo.SecurityLevel, security: String, band: String,
                             date: Date = Date()) {
        guard let ssid, !ssid.isEmpty else { return }
        let cleanBSSID = normalizeBSSID(bssid)
        if var net = known[ssid] {
            if let b = cleanBSSID, !net.bssids.contains(b) { net.bssids.append(b) }
            if rank(securityLevel) > rank(fromRaw: net.securityLevel) {
                net.securityLevel = securityLevel.rawValue
                net.security = security
            }
            if !band.isEmpty, band != "–" { net.band = band }
            net.lastSeen = date
            known[ssid] = net
        } else {
            known[ssid] = KnownNetwork(ssid: ssid, bssids: cleanBSSID.map { [$0] } ?? [],
                                       securityLevel: securityLevel.rawValue, security: security,
                                       band: band, firstSeen: date, lastSeen: date)
        }
    }

    // MARK: - Valutazione

    /// Confronta la connessione attuale (più le reti vicine) con la memoria e restituisce gli avvisi.
    /// Va chiamata PRIMA di `learn`, così confronta con ciò che si sapeva finora.
    public static func assess(ssid: String?, bssid: String?, securityLevel: WiFiInfo.SecurityLevel,
                              nearby: [NearbyNetwork], known: [String: KnownNetwork]) -> [WiFiWarning] {
        var out: [WiFiWarning] = []

        // (1) La rete a cui sei collegato ora è protetta più debolmente del solito. — gravità alta
        if let ssid, !ssid.isEmpty, let net = known[ssid] {
            let currentRank = rank(securityLevel)
            let knownRank = rank(fromRaw: net.securityLevel)
            if currentRank >= 0, knownRank > currentRank {
                out.append(WiFiWarning(
                    id: "downgrade:" + ssid, severity: .high, ssid: ssid,
                    title: L("Protezione Wi-Fi più debole del solito"),
                    message: downgradeMessage(ssid: ssid, usual: net.security, now: securityName(securityLevel))))
            }
        }

        // (2) Nei dintorni c'è una rete APERTA con lo stesso nome di una tua rete protetta. — gravità media
        var twins = Set<String>()
        for n in nearby where !n.secure {
            guard !n.ssid.isEmpty, n.ssid != "(nome nascosto)", n.ssid != L("(nome nascosto)"), let net = known[n.ssid] else { continue }
            guard rank(fromRaw: net.securityLevel) >= rank(.weak), !twins.contains(n.ssid) else { continue }
            twins.insert(n.ssid)
            out.append(WiFiWarning(
                id: "twin:" + n.ssid, severity: .medium, ssid: n.ssid,
                title: L("Rete aperta con il nome di una tua rete"),
                message: twinMessage(ssid: n.ssid)))
        }

        // (3) Collegato a un punto di accesso mai visto per questa rete, di un produttore diverso dai soliti.
        //     — gravità bassa (informativa): niente avviso se il BSSID non è leggibile.
        if let ssid, !ssid.isEmpty, let b = normalizeBSSID(bssid), let net = known[ssid],
           !net.bssids.isEmpty, !net.bssids.contains(b), let prefix = vendorPrefix(b) {
            let knownPrefixes = Set(net.bssids.compactMap(vendorPrefix))
            if !knownPrefixes.isEmpty, !knownPrefixes.contains(prefix) {
                out.append(WiFiWarning(
                    id: "vendor:" + b, severity: .low, ssid: ssid,
                    title: L("Nuovo punto di accesso per «\(ssid)»"),
                    message: L("Sei collegato a un punto di accesso mai visto per questa rete, di un produttore diverso dai soliti. ")
                        + L("Spesso è normale: un router con più punti di accesso (mesh) o un router nuovo lo spiegano. ")
                        + L("Se non hai cambiato nulla di tuo, tienilo d'occhio.")))
            }
        }

        return out.sorted { $0.severity > $1.severity }
    }

    // MARK: - Aiutanti

    /// Testo dell'avviso «protezione più debole» (una sola frase traducibile).
    static func downgradeMessage(ssid: String, usual: String, now: String) -> String {
        L("La rete «\(ssid)» di solito usa \(usual), ma ora ha \(now). ")
            + L("Potrebbe essere una rete falsa con lo stesso nome. Non inserire password, scollegati e, se la rete è tua, controlla le impostazioni del router.")
    }

    /// Testo dell'avviso «rete aperta con lo stesso nome».
    static func twinMessage(ssid: String) -> String {
        L("Nei dintorni c'è una rete aperta chiamata «\(ssid)», come una tua rete di solito protetta. ")
            + L("Qualcuno potrebbe imitare la tua rete per farti collegare. Collegati solo alla rete protetta e controlla bene il nome.")
    }

    /// Ordine di robustezza delle protezioni (più alto = più sicuro). "sconosciuta" vale -1: non è un grado.
    static func rank(_ level: WiFiInfo.SecurityLevel) -> Int {
        switch level {
        case .open: return 0
        case .weak: return 1
        case .good: return 2
        case .strong: return 3
        case .unknown: return -1
        }
    }

    static func rank(fromRaw raw: Int) -> Int {
        rank(WiFiInfo.SecurityLevel(rawValue: raw) ?? .unknown)
    }

    static func securityName(_ level: WiFiInfo.SecurityLevel) -> String {
        switch level {
        case .open: return L("nessuna protezione (rete aperta)")
        case .weak: return L("una protezione debole (WEP o WPA)")
        case .good: return "WPA2"
        case .strong: return "WPA3"
        case .unknown: return L("una protezione sconosciuta")
        }
    }

    /// BSSID ripulito: minuscolo, senza spazi; nil se vuoto o assente.
    public static func normalizeBSSID(_ bssid: String?) -> String? {
        guard let bssid else { return nil }
        let t = bssid.trimmingCharacters(in: .whitespaces).lowercased()
        return t.isEmpty ? nil : t
    }

    /// I primi 3 byte del BSSID (il «produttore» del punto di accesso), es. "a4:91:b1". nil se non riconoscibile.
    public static func vendorPrefix(_ bssid: String) -> String? {
        let parts = bssid.lowercased().split(separator: ":")
        guard parts.count >= 3 else { return nil }
        return parts[0...2].joined(separator: ":")
    }
}
#endif
