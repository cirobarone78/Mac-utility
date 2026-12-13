#if os(macOS)
import Foundation
import PDFKit

/// Un file che contiene (o ha nel nome) dati personali o chiavi d'accesso in chiaro.
/// I valori trovati non vengono mai conservati per intero: solo il tipo e, al massimo, le ultime 4 cifre.
public struct ExposureFinding: Identifiable, Hashable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case privateKey = "Chiave privata"
        case token = "Chiave d'accesso a un servizio"
        case card = "Numero di carta"
        case iban = "IBAN"
        case fiscalCode = "Codice fiscale"
        case envFile = "File .env (password dei programmi)"
        case keystore = "Archivio di certificati e chiavi"

        /// Più basso = più urgente.
        public var severity: Int {
            switch self {
            case .privateKey: 0
            case .token: 1
            case .card: 2
            case .keystore: 3
            case .envFile: 4
            case .iban: 5
            case .fiscalCode: 6
            }
        }

        /// Il nome da mostrare, tradotto (il rawValue resta l'italiano di sempre).
        public var localizedName: String {
            switch self {
            case .privateKey: L("Chiave privata")
            case .token: L("Chiave d'accesso a un servizio")
            case .card: L("Numero di carta")
            case .iban: L("IBAN")
            case .fiscalCode: L("Codice fiscale")
            case .envFile: L("File .env (password dei programmi)")
            case .keystore: L("Archivio di certificati e chiavi")
            }
        }

        public var advice: String {
            switch self {
            case .privateKey: L("Chi la copia può entrare nei tuoi server o firmare al posto tuo. Tienila in Cassaforte o in ~/.ssh, mai in una cartella sincronizzata.")
            case .token: L("È come una password: chi la legge può usare il servizio a tuo nome (e a tue spese). Se il file è stato condiviso, cambia la chiave sul sito del servizio.")
            case .card: L("Un numero di carta in chiaro. Se non ti serve, togli il file; altrimenti mettilo in Cassaforte.")
            case .iban: L("L'IBAN da solo non permette prelievi, ma insieme ad altri dati aiuta le truffe. Valuta se il file deve stare qui.")
            case .fiscalCode: L("Il codice fiscale serve a chi vuole fingersi te. Documenti e ricevute che lo contengono stanno meglio in Cassaforte.")
            case .envFile: L("I file .env contengono di solito password e chiavi dei programmi. Non vanno in cartelle condivise o sincronizzate.")
            case .keystore: L("Contiene certificati e chiavi (per firmare app o identificarsi). Fuori da un progetto è probabilmente una copia dimenticata.")
            }
        }
    }

    public struct Hit: Hashable, Sendable {
        public let kind: Kind
        /// Quante volte compare nel file.
        public let count: Int
        /// Il valore mascherato (es. «•••• 1234»): mai quello intero.
        public let masked: String
        /// true se il dato è nel NOME del file, non nel contenuto.
        public let inName: Bool

        public init(kind: Kind, count: Int, masked: String, inName: Bool) {
            self.kind = kind
            self.count = count
            self.masked = masked
            self.inName = inName
        }
    }

    public let url: URL
    public let bytes: Int64
    public let modified: Date?
    /// La cartella di partenza in cui è stato trovato («Download», «Scrivania»…).
    public let place: String
    public let hits: [Hit]
    public var id: URL { url }

    public init(url: URL, bytes: Int64, modified: Date?, place: String, hits: [Hit]) {
        self.url = url
        self.bytes = bytes
        self.modified = modified
        self.place = place
        self.hits = hits
    }

    /// Il tipo di dato più delicato trovato nel file.
    public var worst: Kind { hits.map(\.kind).min { $0.severity < $1.severity } ?? .fiscalCode }
}

/// «Dati personali esposti»: cerca sul Mac file con codici fiscali, IBAN, numeri di carta e chiavi in chiaro.
/// Lavora solo in locale: nulla di ciò che legge viene inviato in rete o all'AI.
public enum ExposureScan {
    // MARK: - Controlli sui singoli valori

    static let oddDigitValues = [1, 0, 5, 7, 9, 13, 15, 17, 19, 21]
    static let oddLetterValues = [1, 0, 5, 7, 9, 13, 15, 17, 19, 21, 2, 4, 18, 20, 11, 3, 6, 8, 12, 14, 16, 10, 22, 25, 24, 23]

    /// Codice fiscale italiano di una persona: 16 caratteri nella forma giusta e carattere di controllo corretto.
    public static func isValidFiscalCode(_ raw: String) -> Bool {
        let code = raw.uppercased()
        guard code.utf8.count == 16, code.unicodeScalars.count == 16,
              code.range(of: "^[A-Z]{6}[0-9LMNPQRSTUV]{2}[ABCDEHLMPRST][0-9LMNPQRSTUV]{2}[A-Z][0-9LMNPQRSTUV]{3}[A-Z]$",
                         options: .regularExpression) != nil else { return false }
        let bytes = Array(code.utf8)
        var sum = 0
        for i in 0..<15 {
            let b = bytes[i]
            let isDigit = b >= 48 && b <= 57
            let value = isDigit ? Int(b) - 48 : Int(b) - 65
            if i % 2 == 0 {
                // Posizioni dispari (la prima è la numero 1): valori della tabella ministeriale.
                sum += isDigit ? oddDigitValues[value] : oddLetterValues[value]
            } else {
                sum += value
            }
        }
        return Int(bytes[15]) - 65 == sum % 26
    }

    /// Lunghezza dell'IBAN nei Paesi più comuni (solo questi vengono riconosciuti).
    static let ibanLengths: [String: Int] = [
        "IT": 27, "SM": 27, "VA": 22, "DE": 22, "FR": 27, "ES": 24, "GB": 22, "NL": 18, "BE": 16, "CH": 21,
        "AT": 20, "PT": 25, "IE": 22, "LU": 20, "MT": 31, "GR": 27, "PL": 28, "RO": 24, "HR": 21, "SI": 19,
        "DK": 18, "SE": 24, "NO": 15, "FI": 18, "CZ": 24, "SK": 24, "HU": 28, "BG": 22, "MC": 27, "LI": 21,
        "CY": 28, "EE": 20, "LV": 21, "LT": 20,
    ]

    /// Il resto della divisione per 97 dell'IBAN «girato» (le prime 4 lettere in fondo, le lettere come numeri).
    static func ibanRemainder(_ compact: String) -> Int? {
        let bytes = Array(compact.utf8)
        guard bytes.count > 4 else { return nil }
        var rem = 0
        for b in bytes[4...] + bytes[..<4] {
            if b >= 48 && b <= 57 {
                rem = (rem * 10 + Int(b) - 48) % 97
            } else if b >= 65 && b <= 90 {
                rem = (rem * 100 + Int(b) - 55) % 97
            } else {
                return nil
            }
        }
        return rem
    }

    /// IBAN valido: Paese conosciuto, lunghezza giusta e controllo «modulo 97» uguale a 1. Gli spazi non contano.
    public static func isValidIBAN(_ raw: String) -> Bool {
        let compact = raw.uppercased().filter { !$0.isWhitespace }
        guard compact.utf8.count == compact.count, let length = ibanLengths[String(compact.prefix(2))],
              compact.count == length else { return false }
        return ibanRemainder(compact) == 1
    }

    /// Controllo di Luhn (l'ultima cifra dei numeri di carta). `digits` deve contenere solo cifre.
    public static func luhn(_ digits: String) -> Bool {
        let values = digits.utf8.map { Int($0) - 48 }
        guard !values.isEmpty, values.allSatisfy({ $0 >= 0 && $0 <= 9 }) else { return false }
        var sum = 0
        for (index, value) in values.reversed().enumerated() {
            if index % 2 == 1 {
                let doubled = value * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += value
            }
        }
        return sum % 10 == 0
    }

    /// Numero di carta plausibile: lunghezza e inizio di un circuito conosciuto, più il controllo di Luhn.
    /// Spazi e trattini non contano.
    public static func isValidCard(_ raw: String) -> Bool {
        let digits = raw.filter { $0 != " " && $0 != "-" }
        let count = digits.count
        guard count >= 13, count <= 19, digits.utf8.count == count,
              digits.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }), Set(digits).count > 1 else { return false }
        let two = Int(digits.prefix(2)) ?? 0
        let four = Int(digits.prefix(4)) ?? 0
        let plausible: Bool
        if digits.hasPrefix("4") {
            plausible = count == 13 || count == 16 || count == 19                  // Visa
        } else if two == 34 || two == 37 {
            plausible = count == 15                                                // American Express
        } else if (two >= 51 && two <= 55) || (four >= 2221 && four <= 2720) {
            plausible = count == 16                                                // Mastercard
        } else if two == 30 || two == 36 || two == 38 || two == 39 {
            plausible = count >= 14 && count <= 19                                 // Diners
        } else if two == 35 || two == 50 || (two >= 56 && two <= 69) {
            plausible = count >= 13                                                // JCB, Maestro, Discover, UnionPay
        } else {
            plausible = false
        }
        return plausible && luhn(digits)
    }

    // MARK: - Ricerca nel testo

    static func regex(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: options)
    }

    static let fiscalCodeRegex = regex(
        "(?<![A-Z0-9])[A-Z]{6}[0-9LMNPQRSTUV]{2}[ABCDEHLMPRST][0-9LMNPQRSTUV]{2}[A-Z][0-9LMNPQRSTUV]{3}[A-Z](?![A-Z0-9])",
        options: [.caseInsensitive])
    static let ibanRegex = regex("(?<![A-Z0-9])[A-Z]{2}[0-9]{2}(?: ?[A-Z0-9]{4}){2,7}(?: ?[A-Z0-9]{1,3})?(?![A-Z0-9])")
    static let cardRegex = regex("(?<![0-9A-Za-z])[0-9](?:[ -]?[0-9]){12,18}(?![0-9A-Za-z])")
    static let privateKeyRegex = regex("-----BEGIN [A-Z0-9 ]{0,40}PRIVATE KEY-----")

    /// Chiavi d'accesso riconoscibili dall'inizio: servizio → modello.
    static let tokenPatterns: [(service: String, regex: NSRegularExpression?)] = [
        ("Anthropic", regex("(?<![A-Za-z0-9_-])sk-ant-[A-Za-z0-9_-]{20,}")),
        (L("OpenAI o simile"), regex("(?<![A-Za-z0-9_-])sk-(?!ant-)[A-Za-z0-9_-]{20,}")),
        ("GitHub", regex("(?<![A-Za-z0-9_])ghp_[A-Za-z0-9]{36,}")),
        ("GitHub", regex("(?<![A-Za-z0-9_])github_pat_[A-Za-z0-9_]{22,}")),
        ("Amazon AWS", regex("(?<![A-Z0-9])AKIA[0-9A-Z]{16}(?![0-9A-Z])")),
        ("Slack", regex("(?<![A-Za-z0-9_-])xoxb-[A-Za-z0-9-]{20,}")),
        ("Google", regex("(?<![A-Za-z0-9_-])AIza[0-9A-Za-z_-]{35}")),
    ]

    /// Le corrispondenze di un modello nel testo (al massimo `limit`), con la loro posizione.
    static func matches(_ regex: NSRegularExpression?, in text: String, limit: Int = 50) -> [(text: String, range: NSRange)] {
        guard let regex else { return [] }
        let ns = text as NSString
        var out: [(text: String, range: NSRange)] = []
        regex.enumerateMatches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) { match, _, stop in
            guard let match else { return }
            out.append((ns.substring(with: match.range), match.range))
            if out.count >= limit { stop.pointee = true }
        }
        return out
    }

    /// I servizi di cui il testo contiene una chiave d'accesso (uno per ogni chiave trovata).
    static func tokenServices(in text: String) -> [String] {
        var out: [String] = []
        for pattern in tokenPatterns {
            out += matches(pattern.regex, in: text).map { _ in pattern.service }
        }
        return out
    }

    /// Da una corrispondenza «larga» ricava l'IBAN vero, se c'è: senza spazi e tagliato alla lunghezza del Paese.
    static func ibanCandidate(_ match: String) -> String? {
        let compact = match.filter { $0 != " " }
        guard let length = ibanLengths[String(compact.prefix(2))], compact.count >= length else { return nil }
        let candidate = String(compact.prefix(length))
        return isValidIBAN(candidate) ? candidate : nil
    }

    static func lastFour(_ s: String) -> String { String(s.suffix(4)) }

    /// Cerca nel testo tutti i tipi di dato. I valori restano dentro questa funzione: fuori escono solo
    /// tipo, numero di occorrenze e una forma mascherata.
    public static func analyze(text: String, inName: Bool = false) -> [ExposureFinding.Hit] {
        var hits: [ExposureFinding.Hit] = []
        guard !text.isEmpty else { return hits }

        let keys = matches(privateKeyRegex, in: text)
        if !keys.isEmpty {
            hits.append(.init(kind: .privateKey, count: keys.count, masked: "••••", inName: inName))
        }

        let services = tokenServices(in: text)
        if !services.isEmpty {
            var unique: [String] = []
            for s in services where !unique.contains(s) { unique.append(s) }
            hits.append(.init(kind: .token, count: services.count, masked: unique.joined(separator: ", ") + " ••••", inName: inName))
        }

        // IBAN: quelli validi vengono poi coperti, così le loro cifre non sembrano numeri di carta.
        var rest = text as NSString
        var ibans: [String] = []
        for match in matches(ibanRegex, in: text).reversed() {
            guard let iban = ibanCandidate(match.text) else { continue }
            ibans.append(iban)
            rest = rest.replacingCharacters(in: match.range, with: String(repeating: " ", count: match.range.length)) as NSString
        }
        if let sample = ibans.last {
            hits.append(.init(kind: .iban, count: ibans.count, masked: String(sample.prefix(2)) + " •••• " + lastFour(sample), inName: inName))
        }

        let cards = matches(cardRegex, in: rest as String).map { $0.text }.filter { isValidCard($0) }
        if let sample = cards.first {
            let digits = sample.filter { $0 != " " && $0 != "-" }
            hits.append(.init(kind: .card, count: cards.count, masked: "•••• " + lastFour(digits), inName: inName))
        }

        let codes = matches(fiscalCodeRegex, in: text).map { $0.text }.filter { isValidFiscalCode($0) }
        if !codes.isEmpty {
            hits.append(.init(kind: .fiscalCode, count: codes.count, masked: "••••", inName: inName))
        }
        return hits
    }

    // MARK: - File

    static let textExtensions: Set<String> = [
        "txt", "text", "csv", "tsv", "json", "rtf", "md", "log", "xml", "yaml", "yml", "ini", "conf", "cfg",
        "toml", "properties", "sql", "env", "pem", "key", "ppk", "html", "htm",
    ]
    static let keystoreExtensions: Set<String> = ["p12", "pfx", "jks", "keystore"]
    /// File senza estensione che di solito contengono chiavi.
    static let keyFileNames: Set<String> = ["id_rsa", "id_dsa", "id_ecdsa", "id_ed25519", "credentials"]
    /// La presenza di uno di questi file dice che la cartella è un progetto di programmazione.
    static let projectMarkers: Set<String> = [
        ".git", "package.json", "Package.swift", "build.gradle", "build.gradle.kts", "settings.gradle",
        "pubspec.yaml", "Cargo.toml", "pom.xml", "composer.json", "Podfile", "requirements.txt",
        "pyproject.toml", "go.mod", "Gemfile",
    ]
    /// Cartelle in cui non si entra: dipendenze e file generati, non documenti dell'utente.
    static let skippedFolders: Set<String> = [
        "node_modules", "Pods", "vendor", "venv", "build", "dist", "target", "DerivedData", "Library",
    ]
    static let maxFileBytes: Int64 = 20_000_000
    static let maxTextBytes = 2_000_000
    static let maxPDFPages = 5

    /// true per «.env» e «.env.qualcosa», tranne i modelli di esempio (che non contengono password vere).
    static func isEnvFile(_ name: String) -> Bool {
        let lower = name.lowercased()
        guard lower == ".env" || lower.hasPrefix(".env.") else { return false }
        return !["example", "sample", "template", "dist", "defaults"].contains { lower.hasSuffix("." + $0) }
    }

    /// true se la cartella sembra un progetto di programmazione (dai nomi di ciò che contiene).
    static func isProjectFolder(_ names: Set<String>) -> Bool {
        if names.contains(where: { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") }) { return true }
        return !names.isDisjoint(with: projectMarkers)
    }

    /// I primi byte di un file di testo (UTF-8, oppure UTF-16 se comincia con il suo segno).
    static func readText(_ url: URL, limit: Int = ExposureScan.maxTextBytes) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: limit), !data.isEmpty else { return nil }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Il testo delle prime pagine di un PDF. I PDF protetti da password non si leggono.
    static func pdfText(_ url: URL, pages: Int = ExposureScan.maxPDFPages) -> String? {
        guard let document = PDFDocument(url: url), !document.isLocked else { return nil }
        var out = ""
        for index in 0..<min(pages, document.pageCount) {
            if let text = document.page(at: index)?.string { out += text + "\n" }
            if out.utf8.count > maxTextBytes { break }
        }
        return out.isEmpty ? nil : out
    }

    /// Controlla un file: nome e, se è un testo o un PDF piccolo già scaricato sul Mac, il contenuto.
    static func inspect(_ url: URL, bytes: Int64, inProject: Bool) -> [ExposureFinding.Hit] {
        let name = url.lastPathComponent
        let ext = url.pathExtension.lowercased()
        var hits = analyze(text: name, inName: true)
        let env = isEnvFile(name)
        if env && bytes > 0 {
            hits.append(.init(kind: .envFile, count: 1, masked: "", inName: true))
        }
        if keystoreExtensions.contains(ext) && !inProject {
            hits.append(.init(kind: .keystore, count: 1, masked: "", inName: true))
        }
        // Il contenuto si legge solo se il file è davvero sul Mac: un file «solo online» verrebbe scaricato.
        guard bytes > 0, bytes < maxFileBytes, !CloudEvict.isDataless(url.path) else { return hits }
        var text: String?
        if ext == "pdf" {
            text = pdfText(url)
        } else if textExtensions.contains(ext) || env || keyFileNames.contains(name.lowercased()) {
            text = readText(url)
        }
        if let text { hits += analyze(text: text) }
        return hits
    }

    // MARK: - Analisi

    /// Le cartelle controllate: Download, Scrivania, Documenti e iCloud Drive.
    public static func places(home: String = NSHomeDirectory()) -> [(name: String, url: URL)] {
        let all = [(L("Download"), "/Downloads"), (L("Scrivania"), "/Desktop"), (L("Documenti"), "/Documents"),
                   ("iCloud Drive", "/Library/Mobile Documents/com~apple~CloudDocs")]
        var out: [(name: String, url: URL)] = []
        for (name, relative) in all where FileManager.default.fileExists(atPath: home + relative) {
            out.append((name: name, url: URL(fileURLWithPath: home + relative)))
        }
        return out
    }

    /// Cerca i file con dati esposti. Tutto avviene sul Mac.
    /// - Parameter progress: (cartella in corso, file controllati finora).
    public static func scan(home: String = NSHomeDirectory(), progress: (String, Int) -> Void = { _, _ in },
                            isCancelled: () -> Bool = { false }) -> [ExposureFinding] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .fileSizeKey,
                                      .contentModificationDateKey]
        var out: [ExposureFinding] = []
        var seen = Set<String>()
        var checked = 0

        func visit(_ dir: URL, depth: Int, inProject: Bool, place: String) {
            if depth > 12 || isCancelled() || CloudEvict.isDataless(dir.path) { return }
            guard let kids = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: []) else { return }
            let project = inProject || isProjectFolder(Set(kids.map(\.lastPathComponent)))
            for kid in kids {
                if isCancelled() { return }
                guard let v = try? kid.resourceValues(forKeys: Set(keys)), v.isSymbolicLink != true else { continue }
                let name = kid.lastPathComponent
                if v.isDirectory == true {
                    // Non si entra in app e pacchetti, cartelle nascoste e cartelle di dipendenze.
                    if v.isPackage == true || name.hasPrefix(".") || skippedFolders.contains(name) { continue }
                    visit(kid, depth: depth + 1, inProject: project, place: place)
                    continue
                }
                checked += 1
                if checked % 100 == 0 { progress(place, checked) }
                let bytes = Int64(v.fileSize ?? 0)
                let hits: [ExposureFinding.Hit] = autoreleasepool { inspect(kid, bytes: bytes, inProject: project) }
                guard !hits.isEmpty else { continue }
                // Lo stesso file può comparire due volte (Documenti e iCloud Drive): conta una volta sola.
                var st = stat()
                let key = lstat(kid.path, &st) == 0 ? "\(st.st_dev):\(st.st_ino)" : kid.path
                guard seen.insert(key).inserted else { continue }
                out.append(ExposureFinding(url: kid, bytes: bytes, modified: v.contentModificationDate,
                                           place: place, hits: hits))
            }
        }

        for place in places(home: home) {
            if isCancelled() { break }
            progress(place.name, checked)
            visit(place.url, depth: 0, inProject: false, place: place.name)
        }
        return out.sorted {
            $0.worst.severity != $1.worst.severity ? $0.worst.severity < $1.worst.severity : $0.url.path < $1.url.path
        }
    }
}
#endif
