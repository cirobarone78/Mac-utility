import Foundation
import CryptoKit

/// Controllo delle password esportate in CSV da Chrome, Safari, Firefox, 1Password o Bitwarden.
/// Le password restano in memoria solo per la durata del controllo: non si salvano, non si
/// registrano e in rete viaggiano solo i primi 5 caratteri dell'impronta SHA-1 (il sistema
/// «k-anonymity» di Have I Been Pwned, lo stesso del controllo della singola password).
/// La password non esce mai da questo file: il resultato espone solo sito e nome utente.
public enum PasswordAudit {

    // MARK: - Risultato (senza password)

    public enum Issue: Hashable, Sendable {
        /// Comparsa nei furti di dati noti (quante volte).
        case compromised(times: Int)
        /// La stessa password è usata su più accessi (quanti).
        case reused(count: Int)
        /// Debole, con il motivo già in parole semplici.
        case weak(reason: String)

        /// Testo pronto da mostrare.
        public var text: String {
            switch self {
            case .compromised(let n):
                let times = n.formatted()
                return n == 1 ? L("comparsa 1 volta nei furti di dati")
                             : L("comparsa \(times) volte nei furti di dati")
            case .reused(let n):
                return L("stessa password usata su \(n) accessi")
            case .weak(let reason):
                return L("debole: \(reason)")
            }
        }
    }

    public struct Finding: Identifiable, Hashable, Sendable {
        public let id: Int
        public let site: String
        public let username: String
        public let issues: [Issue]

        /// 3 = compromessa, 2 = riutilizzata, 1 = solo debole.
        public var severity: Int {
            var s = 0
            for issue in issues {
                switch issue {
                case .compromised: s = max(s, 3)
                case .reused: s = max(s, 2)
                case .weak: s = max(s, 1)
                }
            }
            return s
        }

        /// Il consiglio principale, in parole semplici.
        public var advice: String {
            switch severity {
            case 3: return L("Cambia questa password: è comparsa in furti di dati, chiunque può provarla.")
            case 2: return L("Usa una password diversa per ogni sito: se un sito viene violato, cadono anche gli altri.")
            default: return L("Scegli una password più lunga e varia: almeno 12 caratteri, con lettere, numeri e simboli.")
            }
        }
    }

    public struct Report: Sendable {
        /// Voci lette dal file (con una password non vuota, senza i doppioni esatti).
        public var total = 0
        /// Quante non hanno problemi.
        public var fine = 0
        /// Solo le voci con problemi, dalle più gravi.
        public var findings: [Finding] = []
        /// true se il confronto con i furti di dati è stato completato.
        public var checkedOnline = false
        /// Avviso se il controllo online non è andato fino in fondo.
        public var networkNote: String?
    }

    public enum AuditError: LocalizedError, Sendable {
        case unreadable, noPasswordColumn, empty
        public var errorDescription: String? {
            switch self {
            case .unreadable: return L("Non riesco a leggere il file.")
            case .noPasswordColumn: return L("Questo CSV non sembra un'esportazione di password: manca la colonna «password».")
            case .empty: return L("Nel file non ho trovato password da controllare.")
            }
        }
    }

    // MARK: - Lettura del CSV

    /// Legge il CSV dal disco senza conservarne copia (UTF-8, o Latin-1 come ripiego).
    public static func readCSV(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    /// CSV con le regole vere (RFC 4180): virgolette, virgole e a-capo dentro i campi,
    /// virgolette raddoppiate («""»), righe che finiscono con \n o \r\n, eventuale BOM.
    static func parseCSV(_ text: String) -> [[String]] {
        let chars = Array(text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text)
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var i = 0
        func endField() { row.append(field); field = "" }
        func endRow() { endField(); rows.append(row); row = [] }
        while i < chars.count {
            let c = chars[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < chars.count, chars[i + 1] == "\"" {
                        field.append("\"")
                        i += 2
                        continue
                    }
                    inQuotes = false
                } else {
                    field.append(c)
                }
            } else {
                switch c {
                case "\"":
                    inQuotes = true
                case ",":
                    endField()
                case "\r":
                    endRow()
                // Per Swift «\r\n» (righe in formato Windows) è UN solo carattere, diverso da «\r» e «\n».
                case "\n", "\r\n":
                    endRow()
                default:
                    field.append(c)
                }
            }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty { endRow() }
        rows.removeAll { r in r.allSatisfy(\.isEmpty) }
        return rows
    }

    // MARK: - Riconoscimento delle colonne (per nome, come nei CSV dei browser e dei gestori)

    struct Columns {
        var site: Int?
        var username: Int?
        var password: Int
    }

    static let siteNames = ["url", "website", "web site", "origin", "login_uri", "address", "sito"]
    static let siteFallback = ["name", "title", "nome", "titolo"]
    static let userNames = ["username", "login_username", "user name", "user", "login", "login name",
                            "email", "e-mail", "nome utente", "utente"]
    static let passwordNames = ["password", "login_password", "pass"]

    static func detectColumns(_ header: [String]) -> Columns? {
        let names = header.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        func find(_ wanted: [String]) -> Int? {
            for w in wanted {
                if let i = names.firstIndex(of: w) { return i }
            }
            return nil
        }
        guard let password = find(passwordNames) else { return nil }
        return Columns(site: find(siteNames) ?? find(siteFallback),
                       username: find(userNames),
                       password: password)
    }

    /// La voce letta dal file. `password` resta interna a UtilityCore: l'interfaccia non la vede mai.
    struct Entry: Hashable {
        var site: String
        var username: String
        var password: String
    }

    static func entries(fromCSV text: String) throws -> [Entry] {
        let rows = parseCSV(text)
        guard let header = rows.first else { throw AuditError.empty }
        guard let cols = detectColumns(header) else { throw AuditError.noPasswordColumn }
        var seen = Set<Entry>()
        var out: [Entry] = []
        for row in rows.dropFirst() {
            guard row.count > cols.password else { continue }
            let password = row[cols.password]
            guard !password.isEmpty else { continue }
            func cell(_ i: Int?) -> String {
                guard let i, i < row.count else { return "" }
                return row[i].trimmingCharacters(in: .whitespaces)
            }
            let e = Entry(site: displaySite(cell(cols.site)), username: cell(cols.username), password: password)
            if seen.insert(e).inserted { out.append(e) }   // i doppioni esatti si contano una volta sola
        }
        guard !out.isEmpty else { throw AuditError.empty }
        return out
    }

    /// «https://www.esempio.it/accedi» → «esempio.it» (per mostrare il sito in breve).
    static func displaySite(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, !t.contains(" ") else { return t }
        var host = t
        if let h = URL(string: t.contains("://") ? t : "https://" + t)?.host, !h.isEmpty { host = h }
        if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
        return host
    }

    // MARK: - Password deboli

    /// Un piccolo elenco delle password più usate al mondo (confronto esatto, minuscole).
    static let commonPasswords: Set<String> = [
        "password", "password1", "password123", "passw0rd", "123456", "1234567", "12345678",
        "123456789", "1234567890", "qwerty", "qwerty123", "qwertyuiop", "abc123", "111111",
        "121212", "123123", "letmein", "iloveyou", "admin", "welcome", "monkey", "dragon",
        "sunshine", "princess", "football", "baseball", "starwars", "superman", "batman",
        "master", "freedom", "whatever", "trustno1", "654321", "000000", "1q2w3e4r",
        "zaq12wsx", "michael", "jennifer", "ciaociao", "juventus", "napoli", "francesco",
        "martina", "pokemon",
    ]

    /// I motivi per cui una password è debole (vuoto = nessuno). Già in parole semplici.
    static func weaknesses(password: String, username: String) -> [String] {
        var out: [String] = []
        if password.count < 10 { out.append(L("corta (meno di 10 caratteri)")) }
        if password.unicodeScalars.allSatisfy({ CharacterSet.decimalDigits.contains($0) }) {
            out.append(L("solo numeri"))
        }
        if commonPasswords.contains(password.lowercased()) {
            out.append(L("tra le password più usate al mondo"))
        }
        let user = username.trimmingCharacters(in: .whitespaces).lowercased()
        let local = user.split(separator: "@").first.map(String.init) ?? user
        if local.count >= 4, password.lowercased().contains(local) {
            out.append(L("contiene il nome utente"))
        }
        return out
    }

    // MARK: - Confronto con i furti di dati (Have I Been Pwned, k-anonymity)

    /// Impronta SHA-1 in esadecimale maiuscolo: i primi 5 caratteri vanno al servizio,
    /// il resto non lascia mai il Mac.
    static func sha1Split(_ password: String) -> (prefix: String, suffix: String) {
        let hash = Insecure.SHA1.hash(data: Data(password.utf8))
            .map { String(format: "%02X", $0) }.joined()
        return (String(hash.prefix(5)), String(hash.dropFirst(5)))
    }

    /// Quante volte il suffisso compare nella risposta del servizio.
    /// Le righe di riempimento aggiunte da «Add-Padding» hanno conteggio 0 e non contano.
    static func timesInRange(_ body: String, suffix: String) -> Int {
        BreachCheck.count(in: body, suffix: suffix)
    }

    static func fetchRange(_ prefix: String) async throws -> String {
        var request = URLRequest(url: URL(string: "https://api.pwnedpasswords.com/range/\(prefix)")!)
        request.setValue("true", forHTTPHeaderField: "Add-Padding")
        request.setValue(BreachCheck.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw BreachError.http(code) }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Il controllo completo

    /// Analizza il testo del CSV: riutilizzo, debolezza e (se `checkOnline`) presenza nei furti
    /// di dati. `progress` riceve (fatte, totali) per le richieste online, una per prefisso.
    public static func audit(csvText: String, checkOnline: Bool = true,
                             progress: (@Sendable (Int, Int) -> Void)? = nil) async -> Result<Report, AuditError> {
        let list: [Entry]
        do {
            list = try entries(fromCSV: csvText)
        } catch let e as AuditError {
            return .failure(e)
        } catch {
            return .failure(.empty)
        }

        var report = Report()
        report.total = list.count

        // Riutilizzo: stessa password identica su più accessi.
        var usage: [String: Int] = [:]
        for e in list { usage[e.password, default: 0] += 1 }

        // Compromesse: una richiesta per ogni prefisso di 5 caratteri, mai la password.
        var pwnedTimes: [String: Int] = [:]
        if checkOnline {
            var byPrefix: [String: [(suffix: String, password: String)]] = [:]
            for password in Set(list.map(\.password)) {
                let s = sha1Split(password)
                byPrefix[s.prefix, default: []].append((s.suffix, password))
            }
            report.checkedOnline = true
            var done = 0
            for (prefix, items) in byPrefix.sorted(by: { $0.key < $1.key }) {
                do {
                    let body = try await fetchRange(prefix)
                    for item in items {
                        let n = timesInRange(body, suffix: item.suffix)
                        if n > 0 { pwnedTimes[item.password] = n }
                    }
                } catch {
                    report.checkedOnline = false
                    report.networkNote = L("Confronto con i furti di dati interrotto (\(error.localizedDescription)): i risultati qui sotto valgono comunque per riutilizzo e debolezza.")
                    break
                }
                done += 1
                progress?(done, byPrefix.count)
            }
        }

        var findings: [Finding] = []
        var id = 0
        for e in list {
            id += 1
            var issues: [Issue] = []
            if let n = pwnedTimes[e.password] { issues.append(.compromised(times: n)) }
            if let n = usage[e.password], n >= 2 { issues.append(.reused(count: n)) }
            for reason in weaknesses(password: e.password, username: e.username) {
                issues.append(.weak(reason: reason))
            }
            if issues.isEmpty {
                report.fine += 1
            } else {
                findings.append(Finding(id: id, site: e.site, username: e.username, issues: issues))
            }
        }
        report.findings = findings.sorted {
            if $0.severity != $1.severity { return $0.severity > $1.severity }
            return $0.site.localizedCaseInsensitiveCompare($1.site) == .orderedAscending
        }
        return .success(report)
    }
}
