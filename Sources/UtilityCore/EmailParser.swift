import Foundation

/// Un'email letta da un file .eml: solo quanto serve al controllo truffe.
public struct EmailMessage: Sendable {
    public var fromDisplay: String?
    public var fromAddress: String?
    public var replyTo: String?
    public var subject: String?
    /// Header Authentication-Results grezzo (se ce ne sono più di uno, uniti a capo).
    public var authResults: String?
    /// Parti text/plain decodificate + HTML senza tag.
    public var textBody: String
    /// Da <a href="...">testo</a>.
    public var htmlLinks: [(text: String, href: String)]

    public init(fromDisplay: String? = nil, fromAddress: String? = nil, replyTo: String? = nil,
                subject: String? = nil, authResults: String? = nil, textBody: String = "",
                htmlLinks: [(text: String, href: String)] = []) {
        self.fromDisplay = fromDisplay
        self.fromAddress = fromAddress
        self.replyTo = replyTo
        self.subject = subject
        self.authResults = authResults
        self.textBody = textBody
        self.htmlLinks = htmlLinks
    }
}

/// Lettura minimale di un .eml: intestazioni, corpo testo/HTML, link. Niente allegati.
/// Se qualcosa non si riesce a decodificare si usa il testo grezzo: meglio un'analisi parziale che un errore.
public enum EmailParser {

    public static func parse(_ data: Data) -> EmailMessage {
        let raw = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        let section = splitHeadersBody(text)
        let headers = unfoldHeaders(section.headers)

        var msg = EmailMessage()
        if let from = header("From", in: headers) {
            let a = parseAddress(decodeEncodedWord(from))
            msg.fromDisplay = a.display
            msg.fromAddress = a.address
        }
        if let replyTo = header("Reply-To", in: headers) {
            msg.replyTo = parseAddress(decodeEncodedWord(replyTo)).address
        }
        if let subject = header("Subject", in: headers) {
            msg.subject = decodeEncodedWord(subject)
        }
        let auth = headers.filter { $0.name.lowercased() == "authentication-results" }.map { $0.value }
        if !auth.isEmpty { msg.authResults = auth.joined(separator: "\n") }

        var plain: [String] = []
        var html: [String] = []
        collect(headers: headers, body: section.body, depth: 0, plain: &plain, html: &html)

        let htmlText = html.joined(separator: "\n")
        msg.htmlLinks = extractLinks(htmlText)
        var pieces = plain
        let stripped = stripHTML(htmlText)
        if !stripped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { pieces.append(stripped) }
        msg.textBody = pieces.joined(separator: "\n")
        if msg.textBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            msg.textBody = section.body
        }
        return msg
    }

    // MARK: - Intestazioni

    /// Separa intestazioni e corpo alla prima riga vuota (testo con a capo "\n").
    static func splitHeadersBody(_ s: String) -> (headers: String, body: String) {
        if s.hasPrefix("\n") { return ("", String(s.dropFirst())) }
        if let r = s.range(of: "\n\n") {
            return (String(s[..<r.lowerBound]), String(s[r.upperBound...]))
        }
        return (s, "")
    }

    /// Una riga che inizia con spazio o tab continua l'intestazione precedente.
    static func unfoldHeaders(_ raw: String) -> [(name: String, value: String)] {
        var out: [(name: String, value: String)] = []
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        for sub in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(sub)
            if line.isEmpty { continue }
            if let first = line.first, first == " " || first == "\t" {
                if !out.isEmpty {
                    out[out.count - 1].value += " " + line.trimmingCharacters(in: .whitespaces)
                }
                continue
            }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty, !name.contains(" ") { out.append((name: name, value: value)) }
        }
        return out
    }

    static func header(_ name: String, in headers: [(name: String, value: String)]) -> String? {
        let key = name.lowercased()
        return headers.first { $0.name.lowercased() == key }?.value
    }

    /// Un parametro di un'intestazione, es. boundary o charset in Content-Type.
    static func parameter(_ name: String, in value: String) -> String? {
        let pattern = "(?i)\\b" + name + "\\s*=\\s*(?:\"([^\"]*)\"|([^;\\s]+))"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = value as NSString
        guard let m = re.firstMatch(in: value, range: NSRange(location: 0, length: ns.length)) else { return nil }
        for g in 1...2 {
            let r = m.range(at: g)
            if r.location != NSNotFound { return ns.substring(with: r) }
        }
        return nil
    }

    /// "Nome" <indirizzo>, oppure l'indirizzo nudo.
    static func parseAddress(_ value: String) -> (display: String?, address: String?) {
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let ns = v as NSString
        let all = NSRange(location: 0, length: ns.length)
        if let re = try? NSRegularExpression(pattern: "\"?([^\"<]*)\"?\\s*<([^>]+)>"),
           let m = re.firstMatch(in: v, range: all) {
            let name = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
            let address = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
            return (name.isEmpty ? nil : name, address.isEmpty ? nil : address.lowercased())
        }
        if let re = try? NSRegularExpression(pattern: "[^\\s<>\"]+@[^\\s<>\"]+"),
           let m = re.firstMatch(in: v, range: all) {
            return (nil, ns.substring(with: m.range).lowercased())
        }
        return (nil, nil)
    }

    /// Parole codificate =?charset?B|Q?...?= (nomi e oggetto con accenti).
    static func decodeEncodedWord(_ s: String) -> String {
        guard s.contains("=?") else { return s }
        // Tra due parole codificate vicine lo spazio non conta.
        let joined = s.replacingOccurrences(of: "\\?=\\s+=\\?", with: "?==?", options: .regularExpression)
        guard let re = try? NSRegularExpression(pattern: "=\\?([^?]+)\\?([bBqQ])\\?([^?]*)\\?=") else { return s }
        let ns = joined as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: joined, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let charset = ns.substring(with: m.range(at: 1))
            let kind = ns.substring(with: m.range(at: 2)).lowercased()
            let payload = ns.substring(with: m.range(at: 3))
            let bytes: Data?
            if kind == "b" {
                bytes = base64Data(payload)
            } else {
                bytes = quotedPrintableData(payload.replacingOccurrences(of: "_", with: " "))
            }
            if let bytes {
                out += string(from: bytes, charset: charset)
            } else {
                out += ns.substring(with: m.range)
            }
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    // MARK: - Corpo

    /// Separa le parti di un multipart sulla riga "--boundary"; "--boundary--" chiude.
    static func splitMultipart(_ body: String, boundary: String) -> [String] {
        let open = "--" + boundary
        let close = "--" + boundary + "--"
        var parts: [String] = []
        var current: [String]? = nil
        for sub in body.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(sub)
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == close {
                if let c = current { parts.append(c.joined(separator: "\n")) }
                current = nil
                break
            }
            if trimmed == open {
                if let c = current { parts.append(c.joined(separator: "\n")) }
                current = []
                continue
            }
            current?.append(line.hasSuffix("\r") ? String(line.dropLast()) : line)
        }
        if let c = current { parts.append(c.joined(separator: "\n")) }
        return parts
    }

    /// Raccoglie le parti di testo. Al massimo due livelli di multipart (alternative dentro mixed).
    static func collect(headers: [(name: String, value: String)], body: String, depth: Int,
                        plain: inout [String], html: inout [String]) {
        let contentType = header("Content-Type", in: headers) ?? "text/plain"
        let mime = contentType.split(separator: ";").first
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? "text/plain"

        if mime.hasPrefix("multipart/") {
            guard depth < 2, let boundary = parameter("boundary", in: contentType) else { return }
            for part in splitMultipart(body, boundary: boundary) {
                let section = splitHeadersBody(part)
                collect(headers: unfoldHeaders(section.headers), body: section.body, depth: depth + 1,
                        plain: &plain, html: &html)
            }
            return
        }

        let disposition = header("Content-Disposition", in: headers)?.lowercased() ?? ""
        if disposition.hasPrefix("attachment") { return }
        guard mime == "text/plain" || mime == "text/html" else { return }
        let encoding = header("Content-Transfer-Encoding", in: headers)?.lowercased() ?? ""
        let decoded = decodeBody(body, encoding: encoding, charset: parameter("charset", in: contentType))
        if mime == "text/html" { html.append(decoded) } else { plain.append(decoded) }
    }

    static func decodeBody(_ body: String, encoding: String, charset: String?) -> String {
        if encoding.contains("base64") {
            guard let bytes = base64Data(body) else { return body }
            return string(from: bytes, charset: charset)
        }
        if encoding.contains("quoted-printable") {
            return string(from: quotedPrintableData(body), charset: charset)
        }
        return body
    }

    static func decodeQuotedPrintable(_ s: String) -> String {
        string(from: quotedPrintableData(s), charset: nil)
    }

    /// "=XX" diventa il byte XX; "=" a fine riga è un a capo finto e sparisce.
    static func quotedPrintableData(_ s: String) -> Data {
        let b = Array(s.utf8)
        var out = Data()
        out.reserveCapacity(b.count)
        let equals = UInt8(ascii: "=")
        let lf = UInt8(ascii: "\n")
        let cr = UInt8(ascii: "\r")
        var i = 0
        while i < b.count {
            let c = b[i]
            if c == equals {
                if i + 1 < b.count, b[i + 1] == lf {
                    i += 2
                    continue
                }
                if i + 2 < b.count, b[i + 1] == cr, b[i + 2] == lf {
                    i += 3
                    continue
                }
                if i + 2 < b.count, let high = hexValue(b[i + 1]), let low = hexValue(b[i + 2]) {
                    out.append((high << 4) | low)
                    i += 3
                    continue
                }
            }
            out.append(c)
            i += 1
        }
        return out
    }

    static func hexValue(_ c: UInt8) -> UInt8? {
        switch c {
        case 48...57: return c - 48     // 0-9
        case 65...70: return c - 55     // A-F
        case 97...102: return c - 87    // a-f
        default: return nil
        }
    }

    static func base64Data(_ s: String) -> Data? {
        var clean = s.filter { !$0.isWhitespace }
        let remainder = clean.count % 4
        if remainder > 0 { clean += String(repeating: "=", count: 4 - remainder) }
        return Data(base64Encoded: clean, options: .ignoreUnknownCharacters)
    }

    static func string(from data: Data, charset: String?) -> String {
        let cs = (charset ?? "utf-8").lowercased()
        var encoding: String.Encoding = .utf8
        if cs.contains("8859-1") || cs.contains("latin1") || cs.contains("latin-1") {
            encoding = .isoLatin1
        } else if cs.contains("1252") {
            encoding = .windowsCP1252
        }
        if let s = String(data: data, encoding: encoding) { return s }
        if let s = String(data: data, encoding: .utf8) { return s }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    // MARK: - HTML

    static func extractLinks(_ html: String) -> [(text: String, href: String)] {
        guard !html.isEmpty,
              let re = try? NSRegularExpression(
                pattern: "<a\\b[^>]*?\\bhref\\s*=\\s*[\"']([^\"']+)[\"'][^>]*>(.*?)</a>",
                options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        let ns = html as NSString
        var out: [(text: String, href: String)] = []
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let href = decodeEntities(ns.substring(with: m.range(at: 1))).trimmingCharacters(in: .whitespacesAndNewlines)
            let text = stripHTML(ns.substring(with: m.range(at: 2)))
                .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
            out.append((text: text, href: href))
        }
        return out
    }

    static func stripHTML(_ s: String) -> String {
        guard !s.isEmpty else { return "" }
        var t = s
        if let re = try? NSRegularExpression(pattern: "<(script|style)\\b[^>]*>.*?</\\1\\s*>",
                                             options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            t = re.stringByReplacingMatches(in: t, range: NSRange(location: 0, length: (t as NSString).length),
                                            withTemplate: " ")
        }
        t = t.replacingOccurrences(of: "<br\\s*/?>|</p\\s*>|</div\\s*>|</tr\\s*>", with: "\n",
                                   options: [.regularExpression, .caseInsensitive])
        // I tag diventano spazi, così le parole (e i link) non si incollano tra loro.
        t = t.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        t = decodeEntities(t)
        t = t.replacingOccurrences(of: "[ \t]+", with: " ", options: .regularExpression)
        return t
    }

    static let namedEntities: [(String, String)] = [
        ("&nbsp;", " "), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"),
        ("&agrave;", "à"), ("&egrave;", "è"), ("&eacute;", "é"), ("&igrave;", "ì"), ("&ograve;", "ò"),
        ("&ugrave;", "ù"), ("&euro;", "€"),
        ("&amp;", "&"),   // per ultima, per non decodificare due volte
    ]

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var t = s
        // Entità numeriche (&#232; &#xE8;), usate a volte per nascondere le parole alle protezioni antispam.
        if let re = try? NSRegularExpression(pattern: "&#([xX]?)([0-9a-fA-F]{1,6});") {
            let ns = t as NSString
            var out = ""
            var last = 0
            for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                let isHex = m.range(at: 1).length > 0
                let digits = ns.substring(with: m.range(at: 2))
                if let value = UInt32(digits, radix: isHex ? 16 : 10), let scalar = Unicode.Scalar(value) {
                    out.unicodeScalars.append(scalar)
                } else {
                    out += ns.substring(with: m.range)
                }
                last = m.range.location + m.range.length
            }
            out += ns.substring(from: last)
            t = out
        }
        for (entity, value) in namedEntities {
            t = t.replacingOccurrences(of: entity, with: value, options: .caseInsensitive)
        }
        return t
    }
}
