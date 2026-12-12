import Foundation
import CryptoKit

/// «Seconda opinione» di VirusTotal su un file: si invia solo l'impronta (SHA-256), mai il file.
public struct VirusTotalReport: Sendable, Hashable {
    public let sha256: String
    /// false: VirusTotal non ha mai visto questo file.
    public let known: Bool
    public var malicious = 0
    public var suspicious = 0
    public var harmless = 0
    public var undetected = 0
    public var name: String?
    public var threatLabel: String?
    public var lastAnalysis: Date?

    public var engines: Int { malicious + suspicious + harmless + undetected }
    public var link: URL { URL(string: "https://www.virustotal.com/gui/file/\(sha256)")! }

    public enum Verdict: Sendable { case clean, suspicious, malicious, unknown }
    public var verdict: Verdict {
        guard known else { return .unknown }
        if malicious >= 3 { return .malicious }
        if malicious > 0 || suspicious > 0 { return .suspicious }
        return .clean
    }
}

public enum VirusTotalError: LocalizedError {
    case missingKey, badKey, quota, http(Int), unreadable

    public var errorDescription: String? {
        switch self {
        case .missingKey: L("Manca la chiave di VirusTotal.")
        case .badKey: L("VirusTotal non accetta la chiave: controlla di averla copiata per intero.")
        case .quota: L("Limite di VirusTotal raggiunto (4 controlli al minuto, 500 al giorno con la chiave gratuita). Riprova tra poco.")
        case .http(let c): L("VirusTotal ha risposto con l'errore \(c).")
        case .unreadable: L("Il file non si può leggere.")
        }
    }
}

public struct VirusTotalClient: Sendable {
    public let apiKey: String
    public init(apiKey: String) { self.apiKey = apiKey }

    /// Impronta SHA-256 del file intero, letta a blocchi (anche file di gigabyte).
    public static func sha256(of url: URL) throws -> String {
        guard let h = try? FileHandle(forReadingFrom: url) else { throw VirusTotalError.unreadable }
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try h.read(upToCount: 4 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public func lookup(sha256: String) async throws -> VirusTotalReport {
        guard !apiKey.isEmpty else { throw VirusTotalError.missingKey }
        var request = URLRequest(url: URL(string: "https://www.virustotal.com/api/v3/files/\(sha256)")!,
                                 timeoutInterval: 30)
        request.setValue(apiKey, forHTTPHeaderField: "x-apikey")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 200: break
        case 404: return VirusTotalReport(sha256: sha256, known: false)
        case 401, 403: throw VirusTotalError.badKey
        case 429: throw VirusTotalError.quota
        default: throw VirusTotalError.http(code)
        }
        return Self.parse(data, sha256: sha256)
    }

    static func parse(_ data: Data, sha256: String) -> VirusTotalReport {
        var r = VirusTotalReport(sha256: sha256, known: true)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let attrs = (json["data"] as? [String: Any])?["attributes"] as? [String: Any] else { return r }
        let stats = attrs["last_analysis_stats"] as? [String: Any] ?? [:]
        r.malicious = stats["malicious"] as? Int ?? 0
        r.suspicious = stats["suspicious"] as? Int ?? 0
        r.harmless = stats["harmless"] as? Int ?? 0
        r.undetected = stats["undetected"] as? Int ?? 0
        r.name = attrs["meaningful_name"] as? String
        r.threatLabel = (attrs["popular_threat_classification"] as? [String: Any])?["suggested_threat_label"] as? String
        if let t = attrs["last_analysis_date"] as? Double { r.lastAnalysis = Date(timeIntervalSince1970: t) }
        else if let t = attrs["last_analysis_date"] as? Int { r.lastAnalysis = Date(timeIntervalSince1970: TimeInterval(t)) }
        return r
    }
}

// MARK: - VirusTotal: indirizzi web

/// Che cosa sa VirusTotal di un link. Si invia solo l'indirizzo, mai il testo del messaggio.
public struct URLReputation: Sendable {
    /// false: VirusTotal non ha mai controllato questo indirizzo.
    public let known: Bool
    public var malicious = 0
    public var suspicious = 0
    public var harmless = 0
    public var undetected = 0
    /// La pagina del risultato sul sito di VirusTotal.
    public let link: URL?

    public var engines: Int { malicious + suspicious + harmless + undetected }

    public var verdict: VirusTotalReport.Verdict {
        guard known else { return .unknown }
        if malicious >= 3 { return .malicious }
        if malicious > 0 || suspicious > 0 { return .suspicious }
        return .clean
    }
}

extension VirusTotalClient {
    /// GET /api/v3/urls/{id}; id = base64url dell'indirizzo senza "=" finali.
    /// Solo lettura: l'indirizzo non viene inviato per una nuova analisi e il link non viene aperto.
    public func lookupURL(_ url: String) async throws -> URLReputation {
        guard !apiKey.isEmpty else { throw VirusTotalError.missingKey }
        let link = URL(string: "https://www.virustotal.com/gui/url/" + Self.sha256Hex(url))
        guard let endpoint = URL(string: "https://www.virustotal.com/api/v3/urls/" + Self.urlIdentifier(url)) else {
            throw VirusTotalError.http(0)
        }
        var request = URLRequest(url: endpoint, timeoutInterval: 30)
        request.setValue(apiKey, forHTTPHeaderField: "x-apikey")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 200: break
        case 404: return URLReputation(known: false, link: link)
        case 401, 403: throw VirusTotalError.badKey
        case 429: throw VirusTotalError.quota
        default: throw VirusTotalError.http(code)
        }
        return Self.parseURLReputation(data, link: link)
    }

    /// Identificatore di VirusTotal per un indirizzo: base64 «da URL» (- e _ al posto di + e /), senza "=".
    static func urlIdentifier(_ url: String) -> String {
        Data(url.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func sha256Hex(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func parseURLReputation(_ data: Data, link: URL?) -> URLReputation {
        // Stesso formato del controllo dei file: si riusa la lettura di last_analysis_stats.
        let r = parse(data, sha256: "")
        var out = URLReputation(known: true, link: link)
        out.malicious = r.malicious
        out.suspicious = r.suspicious
        out.harmless = r.harmless
        out.undetected = r.undetected
        return out
    }
}

// MARK: - Dove porta un link accorciato

public enum RedirectError: LocalizedError {
    case badURL, refused(Int), noAnswer

    public var errorDescription: String? {
        switch self {
        case .badURL: L("Il link non è un indirizzo web valido.")
        case .refused: L("Il sito non risponde al controllo: non si può sapere dove porta senza aprirlo.")
        case .noAnswer: L("Il sito non ha risposto.")
        }
    }
}

public enum RedirectResolver {
    /// Catena dei rimandi (richieste HEAD, mai GET del contenuto). Non apre la pagina:
    /// si chiede solo «dove mi mandi?» e si segue a mano, un passo alla volta.
    /// Il primo elemento è l'indirizzo di partenza, l'ultimo la destinazione trovata.
    public static func chain(from url: URL, maxHops: Int = 5) async throws -> [URL] {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw RedirectError.badURL
        }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 20
        let delegate = NoRedirectDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var chain: [URL] = [url]
        var current = url
        for _ in 0..<max(1, maxHops) {
            var request = URLRequest(url: current)
            request.httpMethod = "HEAD"
            let response: URLResponse
            do {
                let result = try await session.data(for: request, delegate: delegate)
                response = result.1
            } catch {
                throw RedirectError.noAnswer
            }
            guard let http = response as? HTTPURLResponse else { throw RedirectError.noAnswer }
            let code = http.statusCode
            if [301, 302, 303, 307, 308].contains(code) {
                guard let location = http.value(forHTTPHeaderField: "Location"),
                      let next = URL(string: location, relativeTo: current)?.absoluteURL,
                      let nextScheme = next.scheme?.lowercased(), nextScheme == "http" || nextScheme == "https" else {
                    break
                }
                chain.append(next)
                current = next
                continue
            }
            // Alcuni siti rifiutano le richieste HEAD: ci si ferma, senza ritentare con GET.
            if code == 405 || code == 501 || (code >= 400 && chain.count == 1) {
                throw RedirectError.refused(code)
            }
            break
        }
        return chain
    }
}

/// Impedisce a URLSession di seguire da sé i rimandi: li legge e li segue RedirectResolver.
final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

// MARK: - Have I Been Pwned

/// Un furto di dati in cui compare l'indirizzo email.
public struct Breach: Identifiable, Hashable, Sendable {
    public let name: String
    public let title: String
    public let domain: String
    public let date: String
    public let accounts: Int
    /// Che cosa è stato rubato ("Email addresses", "Passwords"…), tradotto quando possibile.
    public let data: [String]
    public let description: String
    public var id: String { name }
    /// true solo se sono state rubate le password vere e proprie («Passwords», o «Password» tradotto).
    /// «Password hints» (i suggerimenti) e simili non contano.
    public var includesPasswords: Bool {
        data.contains { item in
            let s = item.trimmingCharacters(in: .whitespaces).lowercased()
            return s == "passwords" || s == "password"
        }
    }

    public init(name: String, title: String, domain: String, date: String, accounts: Int,
                data: [String], description: String) {
        self.name = name
        self.title = title
        self.domain = domain
        self.date = date
        self.accounts = accounts
        self.data = data
        self.description = description
    }
}

public enum BreachError: LocalizedError {
    case missingKey, badKey, quota, http(Int), badAddress
    public var errorDescription: String? {
        switch self {
        case .badAddress: L("L'indirizzo email non è valido.")
        case .missingKey: L("Per cercare un indirizzo email serve una chiave di Have I Been Pwned (circa 4 $ al mese).")
        case .badKey: L("Have I Been Pwned non accetta la chiave.")
        case .quota: L("Troppe richieste ravvicinate: riprova tra qualche secondo.")
        case .http(let c): L("Have I Been Pwned ha risposto con l'errore \(c).")
        }
    }
}

public enum BreachCheck {
    static let userAgent = "OmniTools-Mac"

    /// Quante volte la password compare nei furti di dati noti. Gratuito e anonimo: si inviano
    /// solo i primi 5 caratteri dell'impronta SHA-1, la password non lascia mai il Mac.
    public static func passwordCount(_ password: String) async throws -> Int {
        let hash = Insecure.SHA1.hash(data: Data(password.utf8)).map { String(format: "%02X", $0) }.joined()
        let prefix = String(hash.prefix(5)), suffix = String(hash.dropFirst(5))
        var request = URLRequest(url: URL(string: "https://api.pwnedpasswords.com/range/\(prefix)")!)
        request.setValue("true", forHTTPHeaderField: "Add-Padding")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw BreachError.http(code) }
        return count(in: String(decoding: data, as: UTF8.self), suffix: suffix)
    }

    static func count(in body: String, suffix: String) -> Int {
        for line in body.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":")
            if parts.count == 2, parts[0].uppercased() == suffix { return Int(parts[1].trimmingCharacters(in: .whitespaces)) ?? 0 }
        }
        return 0
    }

    /// I furti di dati in cui compare l'indirizzo (serve la chiave a pagamento di haveibeenpwned.com).
    public static func breaches(email: String, apiKey: String) async throws -> [Breach] {
        guard !apiKey.isEmpty else { throw BreachError.missingKey }
        guard let account = encodeAccount(email),
              let url = URL(string: "https://haveibeenpwned.com/api/v3/breachedaccount/\(account)?truncateResponse=false") else {
            throw BreachError.badAddress
        }
        var request = URLRequest(url: url)
        request.setValue(apiKey, forHTTPHeaderField: "hibp-api-key")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 200: break
        case 404: return []
        case 401: throw BreachError.badKey
        case 429: throw BreachError.quota
        default: throw BreachError.http(code)
        }
        let list = (try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
        return list.map { b in
            Breach(name: b["Name"] as? String ?? "?",
                   title: b["Title"] as? String ?? b["Name"] as? String ?? "?",
                   domain: b["Domain"] as? String ?? "",
                   date: b["BreachDate"] as? String ?? "",
                   accounts: b["PwnCount"] as? Int ?? 0,
                   data: ((b["DataClasses"] as? [String]) ?? []).map(translate),
                   description: stripHTML(b["Description"] as? String ?? ""))
        }.sorted { $0.date > $1.date }
    }

    /// L'indirizzo pronto per stare in un pezzo di URL: si codificano anche «/», «+», «?» e «#»,
    /// che altrimenti cambierebbero il significato dell'indirizzo web (es. nome+etichetta@esempio.it).
    static func encodeAccount(_ email: String) -> String? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/+?#")
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed.addingPercentEncoding(withAllowedCharacters: allowed)
    }

    static let translations: [String: String] = [
        "Email addresses": L("Indirizzi email"), "Passwords": L("Password"), "Usernames": L("Nomi utente"),
        "Names": L("Nomi"), "Phone numbers": L("Numeri di telefono"), "Physical addresses": L("Indirizzi di casa"),
        "Dates of birth": L("Date di nascita"), "IP addresses": L("Indirizzi IP"), "Genders": L("Sesso"),
        "Geographic locations": L("Posizioni"), "Credit cards": L("Carte di credito"),
        "Security questions and answers": L("Domande e risposte di sicurezza"), "Partial credit card data": L("Dati parziali di carte"),
        "Job titles": L("Professioni"), "Employers": L("Datori di lavoro"), "Social media profiles": L("Profili social"),
        "Password hints": L("Suggerimenti password"), "Bank account numbers": L("Conti bancari"),
    ]

    static func translate(_ s: String) -> String { translations[s] ?? s }

    static func stripHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#39;", with: "'")
    }
}
