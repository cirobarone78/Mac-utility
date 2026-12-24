import Foundation

// Controllo truffe (phishing) su link e messaggi. Tutto qui è puro e sincrono:
// niente rete, il link non viene mai aperto. I controlli online facoltativi stanno in ThreatLookup.swift.

/// Un motivo per cui il messaggio sembra una truffa.
public struct PhishingSignal: Identifiable, Hashable, Sendable {
    /// Es. "brand_lookalike".
    public let id: String
    public let weight: Int
    /// Breve, in italiano.
    public let title: String
    /// Spiegazione con il dominio o la frase incriminata.
    public let detail: String
}

public enum PhishingVerdict: Int, Sendable, Comparable {
    case looksSafe, suspicious, likelyScam

    public static func < (a: PhishingVerdict, b: PhishingVerdict) -> Bool { a.rawValue < b.rawValue }

    /// Da mostrare sempre insieme al verdetto «sicuro».
    public static let notAGuarantee = L("Non è una garanzia: se il messaggio non te l'aspettavi, diffida comunque.")

    public var title: String {
        switch self {
        case .looksSafe: L("Sicuro, per quanto si vede")
        case .suspicious: L("Sospetto")
        case .likelyScam: L("Truffa probabile")
        }
    }

    public var summary: String {
        switch self {
        case .looksSafe:
            L("Non ho trovato i segnali tipici delle truffe. ") + PhishingVerdict.notAGuarantee
        case .suspicious:
            L("Ci sono segnali che si vedono spesso nelle truffe. Non aprire il link e controlla in un altro modo.")
        case .likelyScam:
            L("Ha le caratteristiche tipiche di una truffa. Non aprire il link, non rispondere e non dare nessun dato.")
        }
    }
}

public struct AnalyzedURL: Hashable, Sendable {
    public let raw: String
    /// Minuscolo.
    public let host: String
    /// Es. "poste-italiane-verifica.com".
    public let registrableDomain: String
    /// Il nome con i caratteri internazionali, se il dominio è scritto in punycode (xn--).
    public let decodedHost: String?
    public let isShortener: Bool
    public let signals: [PhishingSignal]

    public var score: Int { signals.reduce(0) { $0 + $1.weight } }

    /// L'indirizzo completo (con http:// davanti se mancava), per i controlli online facoltativi.
    public var fullURL: String {
        let lower = raw.lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://") ? raw : "http://" + raw
    }
}

public struct PhishingReport: Sendable {
    public let urls: [AnalyzedURL]
    /// Frasi di urgenza ecc.
    public let textSignals: [PhishingSignal]
    /// Solo da file .eml.
    public let emailSignals: [PhishingSignal]
    public let allSignals: [PhishingSignal]
    /// Somma dei pesi; per i link conta solo il peggiore.
    public let score: Int
    public let verdict: PhishingVerdict
    /// Consigli pratici in italiano.
    public let advice: [String]

    /// Il link con il punteggio più alto (a parità, il primo).
    public var worstURL: AnalyzedURL? { urls.max { $0.score < $1.score } }
}

public enum PhishingCheck {

    // MARK: - Marche note

    struct Brand: Sendable {
        let token: String
        let legit: Set<String>
        /// Token corti (≤4 lettere): solo confronto esatto, niente distanza di modifica.
        let exactOnly: Bool
        /// Il sito vero da indicare all'utente.
        let site: String
    }

    static let brands: [Brand] = {
        var out: [Brand] = []
        func add(_ tokens: [String], _ legit: [String]) {
            for t in tokens {
                out.append(Brand(token: t, legit: Set(legit), exactOnly: t.count <= 4, site: legit[0]))
            }
        }
        add(["paypal"], ["paypal.com", "paypal.me"])
        add(["amazon"], ["amazon.it", "amazon.com", "amazon.de", "amazon.fr", "amazon.es"])
        add(["apple"], ["apple.com", "icloud.com"])
        add(["microsoft"], ["microsoft.com", "live.com", "outlook.com", "office.com", "microsoftonline.com"])
        add(["netflix"], ["netflix.com"])
        add(["google"], ["google.com", "google.it", "gmail.com"])
        add(["poste", "posteitaliane", "bancoposta", "postepay"], ["poste.it"])
        add(["intesa", "intesasanpaolo"], ["intesasanpaolo.com"])
        add(["unicredit"], ["unicredit.it", "unicredit.eu"])
        add(["inps"], ["inps.it"])
        add(["agenziaentrate", "agenziadelleentrate"], ["agenziaentrate.gov.it"])
        add(["dhl"], ["dhl.com", "dhl.it", "dhl.de"])
        add(["brt"], ["brt.it"])
        add(["gls"], ["gls-italy.com", "gls-group.eu"])
        add(["sda"], ["sda.it"])
        add(["whatsapp"], ["whatsapp.com", "wa.me"])
        add(["facebook"], ["facebook.com", "fb.com", "facebookmail.com"])
        add(["instagram"], ["instagram.com"])
        add(["nexi"], ["nexi.it"])
        return out
    }()

    /// Il nome appartiene davvero alla marca (anche con sottodomini: click.mail.paypal.com).
    /// Confronta l'host intero, così non dipende dall'elenco ridotto dei suffissi.
    static func isAllowed(_ host: String, _ brand: Brand) -> Bool {
        brand.legit.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    static func isAllowedForAnyBrand(_ host: String) -> Bool {
        brands.contains { isAllowed(host, $0) }
    }

    // MARK: - Elenchi

    static let suspiciousTLDs: Set<String> = [
        "top", "xyz", "icu", "click", "cam", "buzz", "rest", "tk", "ml", "cf", "ga", "gq", "zip", "mov", "loan", "work",
    ]

    static let shorteners: [String] = [
        "bit.ly", "tinyurl.com", "t.co", "goo.gl", "ow.ly", "is.gd", "cutt.ly", "rb.gy", "t.ly", "tiny.cc",
        "shorturl.at", "rebrand.ly", "lnkd.in", "qrco.de",
    ]

    /// Sottoinsieme ridotto della Public Suffix List: solo i suffissi a due livelli più comuni.
    /// Limite noto: su suffissi rari il «dominio vero» può risultare sbagliato di un livello.
    /// Al massimo ne nasce un falso segnale «troppi livelli», mai un falso «sicuro» di marca,
    /// perché il confronto con le marche usa l'host intero (vedi `isAllowed`).
    static let twoLevelSuffixes: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "com.br", "com.au", "com.ar", "com.mx", "com.tr", "com.cn", "co.jp",
        "co.in", "co.nz", "com.es", "gov.it", "edu.it", "gov.uk", "gob.es", "com.pl",
    ]

    struct PhraseGroup: Sendable {
        let id: String
        let title: String
        let why: String
        let phrases: [String]
    }

    static let phraseGroups: [PhraseGroup] = [
        PhraseGroup(id: "urgency", title: L("Ti mette fretta"),
                    why: L("le truffe mettono fretta perché tu non abbia il tempo di pensarci."),
                    phrases: ["entro 24 ore", "entro 48 ore", "immediatamente", "il tuo conto è stato sospeso",
                              "il tuo account è stato sospeso", "il tuo account è stato bloccato", "verrà bloccato",
                              "ultimo avviso", "azione richiesta"]),
        PhraseGroup(id: "credentials", title: L("Chiede i tuoi dati"),
                    why: L("nessuna banca o ente chiede password o codici con un messaggio."),
                    phrases: ["verifica i tuoi dati", "conferma la tua identità", "aggiorna le tue credenziali",
                              "inserisci il codice", "conferma la password", "accedi per sbloccare"]),
        PhraseGroup(id: "package", title: L("Parla di un pacco"),
                    why: L("i finti avvisi di consegna sono tra le truffe più diffuse."),
                    phrases: ["pacco in giacenza", "in giacenza", "spedizione in attesa", "non può essere consegnato",
                              "spese doganali", "tassa di sdoganamento"]),
        PhraseGroup(id: "money", title: L("Parla di soldi"),
                    why: L("rimborsi, premi e pagamenti falliti sono esche classiche."),
                    phrases: ["rimborso", "hai vinto", "pagamento non riuscito", "fattura in sospeso", "ricevi un bonus"]),
    ]

    static let maxURLs = 200

    // MARK: - Analisi

    /// Link o testo incollato.
    public static func analyze(text: String) -> PhishingReport {
        let texts = textSignals(in: text)
        let asksCredentials = texts.contains { $0.id == "credentials" }
        var raws = extractURLs(from: text)
        if raws.isEmpty, let bare = bareDomain(text) { raws = [bare] }
        let urls = raws.prefix(maxURLs).map { analyzeURL($0, linkText: nil, textAsksCredentials: asksCredentials) }
        return makeReport(urls: Array(urls), textSignals: texts, emailSignals: [])
    }

    /// Email aperta da un file .eml.
    public static func analyze(email: EmailMessage) -> PhishingReport {
        let body = [email.subject ?? "", email.textBody].joined(separator: "\n")
        let texts = textSignals(in: body)
        let asksCredentials = texts.contains { $0.id == "credentials" }

        var urls: [AnalyzedURL] = []
        var indexByRaw: [String: Int] = [:]
        for link in email.htmlLinks {
            let href = link.href.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = href.lowercased()
            guard lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("www.") else { continue }
            let analyzed = analyzeURL(href, linkText: link.text, textAsksCredentials: asksCredentials)
            if let i = indexByRaw[href] {
                // Stesso indirizzo con un testo diverso: si tiene la versione più sospetta.
                if analyzed.score > urls[i].score { urls[i] = analyzed }
            } else if urls.count < maxURLs {
                indexByRaw[href] = urls.count
                urls.append(analyzed)
            }
        }
        for raw in extractURLs(from: email.textBody) where indexByRaw[raw] == nil && urls.count < maxURLs {
            indexByRaw[raw] = urls.count
            urls.append(analyzeURL(raw, linkText: nil, textAsksCredentials: asksCredentials))
        }
        return makeReport(urls: urls, textSignals: texts, emailSignals: emailSignals(email))
    }

    static func makeReport(urls: [AnalyzedURL], textSignals: [PhishingSignal],
                           emailSignals: [PhishingSignal]) -> PhishingReport {
        let worst = urls.max { $0.score < $1.score }
        let urlSignals = worst?.signals ?? []
        let all = urlSignals + textSignals + emailSignals
        let score = all.reduce(0) { $0 + $1.weight }

        var verdict: PhishingVerdict
        switch score {
        case ..<4: verdict = .looksSafe
        case 4...7: verdict = .suspicious
        default: verdict = .likelyScam
        }
        // Un sito che imita una marca, insieme a una frase tipica, basta per dire «truffa probabile».
        let strongIDs: Set<String> = ["brand_lookalike", "brand_composite", "punycode_lookalike", "mismatch_link_text"]
        let hasStrong = urls.contains { u in u.signals.contains { strongIDs.contains($0.id) } }
        if hasStrong && !textSignals.isEmpty { verdict = .likelyScam }

        var advice: [String] = []
        if urls.isEmpty {
            advice.append(L("Non ho trovato link; ho guardato solo le frasi."))
        } else {
            advice.append(L("Non aprire il link: se il messaggio parla della tua banca o delle Poste, apri la loro app ufficiale o scrivi tu l'indirizzo nel browser."))
        }
        advice.append(L("Nessuna banca, corriere o ente chiede dati o codici con un link."))
        if urls.contains(where: { $0.isShortener }) {
            advice.append(L("Il link è accorciato: puoi chiedermi di scoprire dove porta, senza aprirlo."))
        }
        if verdict != .looksSafe {
            advice.append(L("Se hai già inserito dati o codici, cambia subito la password e chiama la banca dal numero sul sito ufficiale o sul retro della carta."))
        }

        return PhishingReport(urls: urls, textSignals: textSignals, emailSignals: emailSignals,
                              allSignals: all, score: score, verdict: verdict, advice: advice)
    }

    // MARK: - Frasi

    /// Minuscolo, senza accenti, spazi uniformi: gli SMS truffa spesso perdono gli accenti.
    static func fold(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "it_IT"))
            .lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
        return folded.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func textSignals(in text: String) -> [PhishingSignal] {
        let folded = fold(text)
        var out: [PhishingSignal] = []
        for group in phraseGroups {
            if let hit = group.phrases.first(where: { folded.contains(fold($0)) }) {
                out.append(PhishingSignal(id: group.id, weight: 2, title: group.title,
                                          detail: L("Contiene \u{201C}\(hit)\u{201D}: \(group.why)")))
            }
        }
        return out
    }

    // MARK: - Email

    static func emailSignals(_ email: EmailMessage) -> [PhishingSignal] {
        var out: [PhishingSignal] = []

        if let auth = email.authResults?.lowercased() {
            let names: [(token: String, label: String)] = [("spf=fail", "SPF"), ("dkim=fail", "DKIM"), ("dmarc=fail", "DMARC")]
            let failed = names.filter { auth.contains($0.token) }.map { $0.label }
            if !failed.isEmpty {
                let which = failed.joined(separator: ", ")
                out.append(PhishingSignal(id: "auth_fail", weight: 4, title: L("Il mittente non supera i controlli"),
                                          detail: L("Il server di posta ha controllato il mittente e il controllo è fallito (\(which)): spesso vuol dire che l'indirizzo è falso.")))
            } else if auth.contains("softfail") {
                out.append(PhishingSignal(id: "auth_fail", weight: 2, title: L("Il mittente non supera del tutto i controlli"),
                                          detail: L("Il controllo del mittente fatto dal server di posta non è andato del tutto a buon fine (SPF).")))
            }
        }

        let fromDomain = domain(ofAddress: email.fromAddress)
        if let display = email.fromDisplay, let fromDomain {
            let words = fold(display).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            if let brand = brands.first(where: { containsToken(words, $0.token) }), !isAllowed(fromDomain, brand) {
                out.append(PhishingSignal(id: "from_brand_mismatch", weight: 4, title: L("Finge di essere un'azienda"),
                                          detail: L("Il mittente si presenta come \u{201C}\(display)\u{201D}, ma scrive da \u{201C}\(fromDomain)\u{201D}, che non è \(brand.site).")))
            }
        }

        if let fromDomain, let replyDomain = domain(ofAddress: email.replyTo) {
            let fromReg = registrableDomain(of: fromDomain), replyReg = registrableDomain(of: replyDomain)
            if fromReg != replyReg {
                out.append(PhishingSignal(id: "replyto_mismatch", weight: 3, title: L("Le risposte vanno a un altro indirizzo"),
                                          detail: L("Se rispondi, il messaggio va a \u{201C}\(replyReg)\u{201D}, non a chi dice di scriverti (\u{201C}\(fromReg)\u{201D}).")))
            }
        }
        return out
    }

    static func domain(ofAddress address: String?) -> String? {
        guard let address, let at = address.lastIndex(of: "@") else { return nil }
        var d = String(address[address.index(after: at)...]).lowercased()
        d = d.trimmingCharacters(in: CharacterSet(charactersIn: " <>\"'\t"))
        while d.hasSuffix(".") { d.removeLast() }
        return d.isEmpty ? nil : d
    }

    /// Il token compare come pezzo intero, o come più pezzi vicini uniti ("poste" + "italiane").
    static func containsToken(_ pieces: [String], _ token: String) -> Bool {
        guard !pieces.isEmpty else { return false }
        for start in pieces.indices {
            var joined = ""
            for end in start..<min(pieces.count, start + 4) {
                joined += pieces[end]
                if joined == token { return true }
                if joined.count >= token.count { break }
            }
        }
        return false
    }

    // MARK: - Estrazione dei link

    static let urlRegex = try? NSRegularExpression(
        pattern: "(?i)\\b(?:https?://|www\\.)[^\\s<>\"'\u{201C}\u{201D}]+")

    static func extractURLs(from text: String) -> [String] {
        guard let re = urlRegex else { return [] }
        let ns = text as NSString
        var out: [String] = []
        var seen = Set<String>()
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let cleaned = trimTrailing(ns.substring(with: m.range))
            // "http://" da solo non è un link.
            guard cleaned.count > 4, !seen.contains(cleaned) else { continue }
            let lower = cleaned.lowercased()
            if lower == "http://" || lower == "https://" || lower == "www." { continue }
            seen.insert(cleaned)
            out.append(cleaned)
        }
        return out
    }

    /// Toglie la punteggiatura finale e le parentesi di chiusura non aperte nel link.
    static func trimTrailing(_ s: String) -> String {
        var url = s
        let punctuation: Set<Character> = [".", ",", ";", ":", "!", "?", "\u{00BB}", "\u{201D}", "\u{2019}", "'", "\""]
        while let last = url.last {
            if punctuation.contains(last) {
                url.removeLast()
            } else if last == ")" {
                let opens = url.filter { $0 == "(" }.count
                let closes = url.filter { $0 == ")" }.count
                if closes > opens { url.removeLast() } else { break }
            } else if last == "]" {
                let opens = url.filter { $0 == "[" }.count
                let closes = url.filter { $0 == "]" }.count
                if closes > opens { url.removeLast() } else { break }
            } else {
                break
            }
        }
        return url
    }

    /// Un nome di sito incollato da solo, senza http:// (es. "paypa1.com/login").
    static func bareDomain(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count < 2000, !t.contains(where: { $0.isWhitespace }), !t.contains("@"), t.contains(".") else {
            return nil
        }
        let candidate = trimTrailing(t)
        let host = splitURL(candidate).host
        let labels = host.split(separator: ".")
        guard labels.count >= 2, let tld = labels.last, tld.count >= 2,
              tld.allSatisfy({ $0.isLetter }) || tld.hasPrefix("xn--") else { return nil }
        return candidate
    }

    // MARK: - Parti di un link

    struct URLParts {
        /// "http", "https", oppure "" se il link non lo dice (es. "www.sito.it").
        var scheme: String
        /// Tutto tra "://" e il primo "/", "?" o "#", compresa l'eventuale parte con la "@".
        var authority: String
        var host: String
        var path: String
    }

    /// Si legge la stringa grezza: URLComponents nasconderebbe la parte prima della "@".
    static func splitURL(_ raw: String) -> URLParts {
        var rest = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var scheme = ""
        // Solo se davanti a "://" c'è davvero uno schema (es. non "www.sito.it/?u=http://…").
        if let r = rest.range(of: "://") {
            let candidate = rest[..<r.lowerBound]
            if !candidate.isEmpty, candidate.count <= 10, candidate.allSatisfy({ $0.isASCII && $0.isLetter }) {
                scheme = candidate.lowercased()
                rest = String(rest[r.upperBound...])
            }
        }
        let authEnd = rest.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" || $0 == "\\" }) ?? rest.endIndex
        let authority = String(rest[..<authEnd])
        let tail = String(rest[authEnd...])

        var hostPort = authority
        if let at = authority.lastIndex(of: "@") {
            hostPort = String(authority[authority.index(after: at)...])
        }
        var host: String
        if hostPort.hasPrefix("[") {
            if let close = hostPort.firstIndex(of: "]") {
                host = String(hostPort[...close])
            } else {
                host = hostPort
            }
        } else if let colon = hostPort.firstIndex(of: ":") {
            host = String(hostPort[..<colon])
        } else {
            host = hostPort
        }
        host = (host.removingPercentEncoding ?? host).lowercased()
        while host.hasSuffix(".") { host.removeLast() }

        var path = tail
        if let cut = path.firstIndex(where: { $0 == "?" || $0 == "#" }) { path = String(path[..<cut]) }
        return URLParts(scheme: scheme, authority: authority, host: host, path: path)
    }

    static func isIPAddress(_ host: String) -> Bool {
        if host.hasPrefix("[") || host.contains(":") { return true }
        guard !host.isEmpty, host.contains(where: { $0.isASCII && $0.isNumber }) else { return false }
        return host.allSatisfy { ($0.isASCII && $0.isNumber) || $0 == "." }
    }

    static func registrableDomain(of host: String) -> String {
        var h = host.lowercased()
        while h.hasSuffix(".") { h.removeLast() }
        if isIPAddress(h) { return h }
        let labels = h.split(separator: ".").map(String.init)
        guard labels.count > 2 else { return labels.joined(separator: ".") }
        let lastTwo = labels.suffix(2).joined(separator: ".")
        let keep = twoLevelSuffixes.contains(lastTwo) ? 3 : 2
        return labels.suffix(keep).joined(separator: ".")
    }

    // MARK: - Confondibili

    static let confusables: [Character: Character] = [
        "0": "o", "1": "l", "3": "e", "4": "a", "5": "s", "7": "t", "8": "b",
        // Lettere cirilliche identiche alle nostre.
        "\u{0430}": "a", "\u{0435}": "e", "\u{043E}": "o", "\u{0440}": "p", "\u{0441}": "c",
        "\u{0445}": "x", "\u{0443}": "y", "\u{0456}": "i", "\u{0455}": "s",
    ]

    /// Riduce il nome alla «forma che si vede»: cifre e lettere straniere simili diventano le nostre,
    /// "rn" diventa "m", "vv" diventa "w", e spariscono i trattini.
    static func skeleton(_ s: String) -> String {
        var out = ""
        for ch in s.lowercased() {
            out.append(confusables[ch] ?? ch)
        }
        out = out.replacingOccurrences(of: "rn", with: "m").replacingOccurrences(of: "vv", with: "w")
        return out.replacingOccurrences(of: "-", with: "")
    }

    /// Distanza di Damerau-Levenshtein (versione con trasposizione di lettere vicine).
    static func editDistance(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var d = [[Int]](repeating: [Int](repeating: 0, count: y.count + 1), count: x.count + 1)
        for i in 0...x.count { d[i][0] = i }
        for j in 0...y.count { d[0][j] = j }
        for i in 1...x.count {
            for j in 1...y.count {
                let cost = x[i - 1] == y[j - 1] ? 0 : 1
                var v = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
                if i > 1, j > 1, x[i - 1] == y[j - 2], x[i - 2] == y[j - 1] {
                    v = min(v, d[i - 2][j - 2] + 1)
                }
                d[i][j] = v
            }
        }
        return d[x.count][y.count]
    }

    /// Lettere latine insieme a lettere di altri alfabeti nella stessa parte del nome.
    static func mixesScripts(_ label: String) -> Bool {
        var latin = false, other = false
        for s in label.unicodeScalars {
            let v = s.value
            if (v >= 0x61 && v <= 0x7A) || (v >= 0x41 && v <= 0x5A) {
                latin = true
            } else if v > 0x24F && s.properties.isAlphabetic {
                other = true
            }
        }
        return latin && other
    }

    // MARK: - Punycode (RFC 3492, solo decodifica)

    /// Decodifica un'etichetta punycode ("xn--pple-43d" o "pple-43d"). nil se non è valida.
    static func punycodeDecode(_ label: String) -> String? {
        var input = label.lowercased()
        if input.hasPrefix("xn--") { input = String(input.dropFirst(4)) }
        let scalars = Array(input.unicodeScalars)
        guard !scalars.isEmpty, scalars.allSatisfy({ $0.isASCII }) else { return nil }

        var output: [UInt32] = []
        var pos = 0
        if let delimiter = scalars.lastIndex(of: "-") {
            for s in scalars[..<delimiter] { output.append(s.value) }
            pos = delimiter + 1
        }

        var n: UInt32 = 128
        var i: UInt32 = 0
        var bias: UInt32 = 72
        while pos < scalars.count {
            let oldi = i
            var w: UInt32 = 1
            var k: UInt32 = 36
            while true {
                guard pos < scalars.count else { return nil }
                let c = scalars[pos].value
                pos += 1
                let digit: UInt32
                switch c {
                case 0x30...0x39: digit = c - 22   // '0'…'9' valgono 26…35
                case 0x61...0x7A: digit = c - 0x61 // 'a'…'z' valgono 0…25
                default: return nil
                }
                let (step, o1) = digit.multipliedReportingOverflow(by: w)
                if o1 { return nil }
                let (sum, o2) = i.addingReportingOverflow(step)
                if o2 { return nil }
                i = sum
                let t: UInt32 = k <= bias ? 1 : (k >= bias + 26 ? 26 : k - bias)
                if digit < t { break }
                let (nw, o3) = w.multipliedReportingOverflow(by: 36 - t)
                if o3 { return nil }
                w = nw
                k += 36
            }
            let count = UInt32(output.count + 1)
            bias = adapt(i - oldi, count, oldi == 0)
            let (nn, o4) = n.addingReportingOverflow(i / count)
            if o4 { return nil }
            n = nn
            i %= count
            output.insert(n, at: Int(i))
            i += 1
        }

        var result = ""
        for v in output {
            guard let s = Unicode.Scalar(v) else { return nil }
            result.unicodeScalars.append(s)
        }
        return result
    }

    private static func adapt(_ delta: UInt32, _ numPoints: UInt32, _ firstTime: Bool) -> UInt32 {
        var d = firstTime ? delta / 700 : delta / 2
        d += d / numPoints
        var k: UInt32 = 0
        while d > 455 {   // ((36 - 1) * 26) / 2
            d /= 35
            k += 36
        }
        return k + (36 * d) / (d + 38)
    }

    // MARK: - Un link

    static func signal(_ id: String, _ weight: Int, _ title: String, _ detail: String) -> PhishingSignal {
        PhishingSignal(id: id, weight: weight, title: title, detail: detail)
    }

    static func q(_ s: String) -> String { "\u{201C}" + s + "\u{201D}" }

    static func analyzeURL(_ raw: String, linkText: String?) -> AnalyzedURL {
        analyzeURL(raw, linkText: linkText, textAsksCredentials: false)
    }

    /// Analizza un link senza aprirlo. `textAsksCredentials`: il testo attorno chiede dati di accesso.
    static func analyzeURL(_ raw: String, linkText: String?, textAsksCredentials: Bool) -> AnalyzedURL {
        let parts = splitURL(raw)
        let host = parts.host
        guard !host.isEmpty else {
            return AnalyzedURL(raw: raw, host: "", registrableDomain: "", decodedHost: nil, isShortener: false, signals: [])
        }
        let isIP = isIPAddress(host)
        let registrable = registrableDomain(of: host)
        let hostLabels = host.split(separator: ".").map(String.init)

        // Punycode: ogni etichetta xn-- si decodifica; se una non riesce si resta sul nome grezzo.
        var hasPunycode = false, punycodeFailed = false
        var decodedLabels: [String] = []
        for label in hostLabels {
            if label.hasPrefix("xn--") {
                hasPunycode = true
                if let d = punycodeDecode(label) {
                    decodedLabels.append(d)
                } else {
                    punycodeFailed = true
                    decodedLabels.append(label)
                }
            } else {
                decodedLabels.append(label)
            }
        }
        let decodedHost: String? = (hasPunycode && !punycodeFailed) ? decodedLabels.joined(separator: ".") : nil
        let isIDN = hasPunycode || host.unicodeScalars.contains { !$0.isASCII }
        let checkHost = decodedHost ?? host
        let checkRegistrable = registrableDomain(of: checkHost)
        let checkLabels = checkHost.split(separator: ".").map(String.init)
        let registrableLabelCount = checkRegistrable.split(separator: ".").count
        let subLabels = Array(checkLabels.prefix(max(0, checkLabels.count - registrableLabelCount)))
        let base = checkRegistrable.split(separator: ".").first.map(String.init) ?? ""
        let pathSegments = parts.path.split(separator: "/").map { seg -> String in
            let s = String(seg)
            return (s.removingPercentEncoding ?? s).lowercased()
        }

        var signals: [PhishingSignal] = []
        let shown = decodedHost.map { registrableDomain(of: $0) } ?? registrable

        // Marche: prima l'elenco dei siti veri, così i link legittimi non vengono segnalati.
        if !isAllowedForAnyBrand(host) {
            if let found = brandSignal(base: base, subLabels: subLabels, pathSegments: pathSegments,
                                       registrable: shown, domainChecks: !isIP) {
                if isIDN {
                    signals.append(signal("punycode_lookalike", 5, L("Lettere straniere che imitano un sito noto"),
                                          L("Dominio con caratteri internazionali che imitano \(q(found.brand.site)): si legge \(q(shown)), ma non è il sito vero.")))
                } else {
                    signals.append(found.signal)
                }
            }
        }

        if let linkText, let mismatch = linkTextMismatch(linkText, href: host) {
            signals.append(mismatch)
        }

        let mixed = isIDN && checkLabels.contains { mixesScripts($0) }
        if mixed {
            signals.append(signal("mixed_script", 4, L("Alfabeti mescolati"),
                                  L("Il dominio \(q(shown)) mescola alfabeti diversi (es. lettere cirilliche uguali alle nostre).")))
        }
        if isIP {
            signals.append(signal("ip_host", 4, L("Porta a un numero, non a un sito"),
                                  L("Il link porta a un numero (indirizzo IP), non a un sito con un nome: i siti seri non lo fanno.")))
        }
        if parts.authority.contains("@") {
            let fake = parts.authority.split(separator: "@").first.map(String.init) ?? ""
            signals.append(signal("at_in_authority", 4, L("Trucco della chiocciola"),
                                  L("C'è una \u{201C}@\u{201D} nel link: \(q(fake)) prima della @ è un trucco, il sito vero è \(q(host)).")))
        }
        if parts.scheme == "http" {
            if textAsksCredentials {
                signals.append(signal("http_credentials", 3, L("Chiede dati su una pagina non protetta"),
                                      L("Pagina senza lucchetto (http) che chiede dati di accesso.")))
            } else {
                signals.append(signal("plain_http", 1, L("Collegamento non protetto"), L("Collegamento non cifrato (http).")))
            }
        }
        if !isIP, let tld = hostLabels.last, suspiciousTLDs.contains(tld) {
            let ending = q("." + tld)
            signals.append(signal("suspicious_tld", 2, L("Desinenza sospetta"),
                                  L("Finisce in \(ending): desinenza molto usata nelle truffe.")))
        }
        let isShortener = !isIP && shorteners.contains { host == $0 || host.hasSuffix("." + $0) }
        if isShortener {
            signals.append(signal("shortener", 2, L("Link accorciato"),
                                  L("Link accorciato (\(registrable)): nasconde la destinazione vera.")))
        }
        if !isIP, hostLabels.count - registrable.split(separator: ".").count >= 4 {
            signals.append(signal("many_subdomains", 2, L("Nome del sito troppo lungo"),
                                  L("Troppi livelli nel nome del sito: il sito vero è \(q(registrable)).")))
        }
        let hasPunycodeLookalike = signals.contains { $0.id == "punycode_lookalike" }
        if isIDN && !hasPunycodeLookalike && !mixed {
            signals.append(signal("idn_host", 1, L("Caratteri internazionali"),
                                  L("Dominio con caratteri internazionali: controlla bene.")))
        }

        return AnalyzedURL(raw: raw, host: host, registrableDomain: registrable, decodedHost: decodedHost,
                           isShortener: isShortener, signals: signals)
    }

    /// Parole vere o siti legittimi a una lettera da un marchio: non sono imitazioni.
    static let lookalikeExceptions: Set<String> = [
        "porte", "ponte", "posta", "posto", "poster", "postel", "costa", "apply", "applet", "ample",
    ]

    /// I controlli 2-5 sulle marche, dal più forte al più debole. Si restituisce un solo segnale.
    static func brandSignal(base: String, subLabels: [String], pathSegments: [String], registrable: String,
                            domainChecks: Bool) -> (brand: Brand, signal: PhishingSignal)? {
        if domainChecks && !base.isEmpty {
            let folded = skeleton(base)
            // 2. Cifre o lettere simili al posto di quelle vere (paypa1, amaz0n).
            for b in brands where folded == b.token && base != b.token {
                return (b, signal("brand_lookalike", 5, L("Imita il nome di un sito noto"),
                                  L("Il dominio \(q(registrable)) imita \(q(b.token)): il sito vero è \(b.site).")))
            }
            // 3. Una o due lettere diverse (amazom, intesasanpaoIo). Non per i nomi corti.
            for b in brands where !b.exactOnly && !lookalikeExceptions.contains(folded) {
                let limit = b.token.count <= 6 ? 1 : 2
                guard abs(folded.count - b.token.count) <= limit else { continue }
                let distance = editDistance(folded, b.token)
                if distance >= 1 && distance <= limit {
                    return (b, signal("brand_lookalike", 5, L("Imita il nome di un sito noto"),
                                      L("Il dominio \(q(registrable)) imita \(q(b.token)): il sito vero è \(b.site).")))
                }
            }
            // 4. Il nome della marca dentro un nome composto (poste-italiane-verifica).
            let pieces = base.split(separator: "-").map { skeleton(String($0)) }
            for b in brands where containsToken(pieces, b.token) {
                return (b, signal("brand_composite", 5, L("Usa il nome di un marchio noto"),
                                  L("\(q(registrable)) contiene \(q(b.token)) ma NON è \(b.site).")))
            }
        }
        // 5. Il nome della marca prima del dominio vero, o nel percorso (paypal.com.verifica-conto.net).
        for b in brands {
            let inSub = subLabels.contains { label in
                containsToken(label.split(separator: "-").map { skeleton(String($0)) }, b.token)
            }
            let inPath = pathSegments.contains(b.token)
            if inSub || inPath {
                return (b, signal("brand_in_subdomain", 4, L("Il nome del marchio è nel posto sbagliato"),
                                  L("\(q(b.token)) compare nel link, ma il sito vero è \(q(registrable)), non \(b.site).")))
            }
        }
        return nil
    }

    /// Il testo del link mostra un indirizzo (o il sito di una marca) diverso da quello dove porta.
    static func linkTextMismatch(_ text: String, href hrefHost: String) -> PhishingSignal? {
        guard !hrefHost.isEmpty else { return nil }
        var shownHost: String?
        if let first = extractURLs(from: text).first {
            shownHost = splitURL(first).host
        } else if let re = try? NSRegularExpression(pattern: "(?i)\\b(?:[a-z0-9-]+\\.)+[a-z]{2,}\\b") {
            let ns = text as NSString
            if let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
                let candidate = ns.substring(with: m.range).lowercased()
                // Un nome qualsiasi con un punto non basta: deve essere il sito di una marca.
                if isAllowedForAnyBrand(candidate) { shownHost = candidate }
            }
        }
        guard let shown = shownHost, !shown.isEmpty else { return nil }
        let shownReg = registrableDomain(of: shown), hrefReg = registrableDomain(of: hrefHost)
        if shownReg == hrefReg { return nil }
        // amazon.it nel testo e amazon.com nel link: stessa azienda.
        if brands.contains(where: { isAllowed(shown, $0) && isAllowed(hrefHost, $0) }) { return nil }
        return signal("mismatch_link_text", 5, L("Il testo del link inganna"),
                      L("Il testo del link mostra \(q(shownReg)), ma il link porta a \(q(hrefReg))."))
    }
}
