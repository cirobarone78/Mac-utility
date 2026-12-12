#if os(macOS)
import XCTest
@testable import UtilityCore

final class PhishingTests: XCTestCase {

    private func ids(_ signals: [PhishingSignal]) -> Set<String> { Set(signals.map(\.id)) }

    private let brandIDs: Set<String> = ["brand_lookalike", "brand_composite", "brand_in_subdomain", "punycode_lookalike"]

    // 1
    func testExtractsURLsFromSMS() {
        let sms = "Il tuo pacco è in giacenza: http://bit.ly/3xYz. Paga 1,99€"
        XCTAssertEqual(PhishingCheck.extractURLs(from: sms), ["http://bit.ly/3xYz"])
        let r = PhishingCheck.analyze(text: sms)
        XCTAssertEqual(r.urls.count, 1)
        let all = ids(r.allSignals)
        XCTAssertTrue(all.contains("shortener"))
        XCTAssertTrue(all.contains("package"))
        XCTAssertTrue(all.contains("plain_http"))
        XCTAssertTrue(r.urls[0].isShortener)
        XCTAssertEqual(r.verdict, .suspicious)
    }

    // 2
    func testBrandDigitSwap() {
        let alone = PhishingCheck.analyze(text: "https://www.paypa1.com/login")
        XCTAssertTrue(ids(alone.allSignals).contains("brand_lookalike"))
        XCTAssertEqual(alone.urls.first?.registrableDomain, "paypa1.com")

        let withText = PhishingCheck.analyze(text: "Verifica i tuoi dati: https://www.paypa1.com/login")
        XCTAssertTrue(ids(withText.allSignals).contains("credentials"))
        XCTAssertEqual(withText.verdict, .likelyScam)
    }

    // 3
    func testBrandComposite() {
        let r = PhishingCheck.analyze(text: "https://poste-italiane-verifica.com/accedi")
        XCTAssertTrue(ids(r.allSignals).contains("brand_composite"))
        XCTAssertGreaterThanOrEqual(r.verdict, .suspicious)
    }

    // 4
    func testBrandInSubdomain() {
        let u = PhishingCheck.analyzeURL("https://paypal.com.conferma-conto.net/it", linkText: nil)
        XCTAssertTrue(ids(u.signals).contains("brand_in_subdomain"))
        XCTAssertEqual(u.registrableDomain, "conferma-conto.net")
        XCTAssertEqual(u.host, "paypal.com.conferma-conto.net")
    }

    // 5
    func testRealPayPalIsClean() {
        let r = PhishingCheck.analyze(text: "https://www.paypal.com/it/signin")
        XCTAssertTrue(ids(r.allSignals).isDisjoint(with: brandIDs))
        XCTAssertEqual(r.score, 0)
        XCTAssertEqual(r.verdict, .looksSafe)
        XCTAssertTrue(r.verdict.summary.contains("Non è una garanzia"))
    }

    // 6
    func testRealPosteAndAmazonClean() {
        let text = "Ciao, ecco i due indirizzi: https://www.poste.it/ e https://www.amazon.it/dp/B0C1234567 a presto."
        let r = PhishingCheck.analyze(text: text)
        XCTAssertEqual(r.urls.count, 2)
        XCTAssertEqual(r.score, 0)
        XCTAssertEqual(r.verdict, .looksSafe)

        let sub = PhishingCheck.analyzeURL("https://click.email.amazon.it/x", linkText: nil)
        XCTAssertTrue(sub.signals.isEmpty)
        XCTAssertEqual(sub.registrableDomain, "amazon.it")
    }

    // 7
    func testIntesaSanPaoloClean() {
        let real = PhishingCheck.analyze(text: "https://www.intesasanpaolo.com/")
        XCTAssertEqual(real.score, 0)
        XCTAssertEqual(real.verdict, .looksSafe)

        let fake = PhishingCheck.analyzeURL("https://intesasanpaolo-sicurezza.com/", linkText: nil)
        let found = ids(fake.signals)
        XCTAssertTrue(found.contains("brand_composite") || found.contains("brand_lookalike"))

        // Una lettera maiuscola I al posto della l.
        let swapped = PhishingCheck.analyzeURL("https://www.intesasanpaoIo.com/", linkText: nil)
        XCTAssertTrue(ids(swapped.signals).contains("brand_lookalike"))
    }

    // 8
    func testIPHostAndAtTrick() {
        let ip = PhishingCheck.analyzeURL("http://192.168.4.7/login", linkText: nil)
        XCTAssertTrue(ids(ip.signals).contains("ip_host"))

        let at = PhishingCheck.analyzeURL("https://poste.it@evil.top/x", linkText: nil)
        let found = ids(at.signals)
        XCTAssertTrue(found.contains("at_in_authority"))
        XCTAssertTrue(found.contains("suspicious_tld"))
        XCTAssertEqual(at.host, "evil.top")
        XCTAssertEqual(at.registrableDomain, "evil.top")
    }

    // 9
    func testPunycodeCyrillic() {
        XCTAssertEqual(PhishingCheck.punycodeDecode("xn--pple-43d"), "\u{0430}pple")
        XCTAssertEqual(PhishingCheck.punycodeDecode("pple-43d"), "\u{0430}pple")
        XCTAssertNil(PhishingCheck.punycodeDecode("xn--!!"))

        let u = PhishingCheck.analyzeURL("https://xn--pple-43d.com/", linkText: nil)
        XCTAssertEqual(u.decodedHost, "\u{0430}pple.com")
        let found = ids(u.signals)
        XCTAssertTrue(found.contains("punycode_lookalike"))
        XCTAssertTrue(found.contains("mixed_script"))

        let r = PhishingCheck.analyze(text: "Conferma la tua identità: https://xn--pple-43d.com/")
        XCTAssertEqual(r.verdict, .likelyScam)
    }

    // 10
    func testRegistrableDomainSuffixes() {
        XCTAssertEqual(PhishingCheck.registrableDomain(of: "a.b.esempio.co.uk"), "esempio.co.uk")
        XCTAssertEqual(PhishingCheck.registrableDomain(of: "www.agenziaentrate.gov.it"), "agenziaentrate.gov.it")
        XCTAssertEqual(PhishingCheck.registrableDomain(of: "sito.com"), "sito.com")
        XCTAssertEqual(PhishingCheck.registrableDomain(of: "www.sito.com"), "sito.com")

        let real = PhishingCheck.analyze(text: "https://www.agenziaentrate.gov.it/portale/")
        XCTAssertEqual(real.score, 0)
        XCTAssertEqual(real.verdict, .looksSafe)
    }

    // 11
    func testEditDistance() {
        XCTAssertEqual(PhishingCheck.editDistance("amazon", "amazom"), 1)
        XCTAssertEqual(PhishingCheck.editDistance("paypal", "papyal"), 1)   // lettere scambiate
        XCTAssertEqual(PhishingCheck.editDistance("", "abc"), 3)
        XCTAssertEqual(PhishingCheck.editDistance(PhishingCheck.skeleton("micros0ft"), "microsoft"), 0)
        XCTAssertTrue(ids(PhishingCheck.analyzeURL("https://micros0ft.com/", linkText: nil).signals).contains("brand_lookalike"))
        XCTAssertTrue(ids(PhishingCheck.analyzeURL("https://amazom.it/", linkText: nil).signals).contains("brand_lookalike"))

        // "sda" è un nome corto: niente confronto approssimato.
        XCTAssertEqual(PhishingCheck.editDistance("sda", "spa"), 1)
        let spa = PhishingCheck.analyzeURL("https://www.spa.it/", linkText: nil)
        XCTAssertTrue(ids(spa.signals).isDisjoint(with: brandIDs))
    }

    // 12
    func testEmlDisplayMismatch() {
        let eml = """
        From: "Poste Italiane" <info@secure-mail.top>
        Reply-To: x@altro.ru
        Subject: Avviso importante
        Authentication-Results: mx.esempio.it; spf=fail smtp.mailfrom=secure-mail.top; dkim=none
        Content-Type: text/plain; charset=utf-8

        Gentile cliente, controlla il tuo conto.
        """
        let msg = EmailParser.parse(Data(eml.utf8))
        XCTAssertEqual(msg.fromDisplay, "Poste Italiane")
        XCTAssertEqual(msg.fromAddress, "info@secure-mail.top")
        XCTAssertEqual(msg.replyTo, "x@altro.ru")
        XCTAssertEqual(msg.subject, "Avviso importante")
        XCTAssertTrue(msg.textBody.contains("Gentile cliente"))

        let r = PhishingCheck.analyze(email: msg)
        let found = ids(r.emailSignals)
        XCTAssertTrue(found.contains("from_brand_mismatch"))
        XCTAssertTrue(found.contains("replyto_mismatch"))
        XCTAssertTrue(found.contains("auth_fail"))
        XCTAssertEqual(r.verdict, .likelyScam)
    }

    // 13
    func testEmlHtmlLinkTextMismatch() {
        let eml = """
        From: Avvisi <avvisi@esempio.com>
        Subject: =?utf-8?Q?Verifica_necessaria?=
        Content-Type: text/html; charset=iso-8859-1
        Content-Transfer-Encoding: quoted-printable

        <p>Il tuo conto =E8 stato controllato.</p><p><a href=3D"http://evil.top/x">https://www.p=
        oste.it</a></p>
        """
        let msg = EmailParser.parse(Data(eml.utf8))
        XCTAssertEqual(msg.subject, "Verifica necessaria")
        XCTAssertTrue(msg.textBody.contains("è stato controllato"))
        XCTAssertEqual(msg.htmlLinks.count, 1)
        XCTAssertEqual(msg.htmlLinks.first?.href, "http://evil.top/x")
        XCTAssertEqual(msg.htmlLinks.first?.text, "https://www.poste.it")

        let r = PhishingCheck.analyze(email: msg)
        XCTAssertTrue(r.urls.contains { ids($0.signals).contains("mismatch_link_text") })
        XCTAssertEqual(r.worstURL?.host, "evil.top")
        XCTAssertTrue(ids(r.allSignals).contains("mismatch_link_text"))

        XCTAssertEqual(EmailParser.decodeQuotedPrintable("caff=C3=A8 =\nlungo"), "caffè lungo")
    }

    // 14
    func testEmlMultipartBase64() {
        let eml = """
        From: Negozio <info@esempio.com>
        Subject: Il tuo ordine
        MIME-Version: 1.0
        Content-Type: multipart/alternative; boundary="XYZ"

        Questo è un messaggio in più parti.
        --XYZ
        Content-Type: text/plain; charset=utf-8
        Content-Transfer-Encoding: base64

        Q2lhbywgdmlzaXRhIGh0dHBzOi8vZXNlbXBpby5jb20veCBwZXIgaSBkZXR0YWdsaS4=
        --XYZ
        Content-Type: text/html; charset=utf-8

        <p>Ciao, <a href="https://esempio.com/x">i dettagli</a></p>
        --XYZ--
        """
        let msg = EmailParser.parse(Data(eml.utf8))
        XCTAssertTrue(msg.textBody.contains("Ciao, visita https://esempio.com/x per i dettagli."))
        XCTAssertFalse(msg.textBody.contains("Q2lhbyw"))
        XCTAssertEqual(msg.htmlLinks.count, 1)

        let r = PhishingCheck.analyze(email: msg)
        XCTAssertTrue(r.urls.contains { $0.raw == "https://esempio.com/x" })
        XCTAssertEqual(r.urls.count, 1)
        XCTAssertEqual(r.verdict, .looksSafe)

        XCTAssertEqual(EmailParser.splitMultipart("a\n--B\nuno\n--B\ndue\n--B--\nfine", boundary: "B"), ["uno", "due"])
    }

    // 15
    func testUrgencyAloneIsNotScam() {
        let r = PhishingCheck.analyze(text: "Rispondimi entro 24 ore per la riunione")
        XCTAssertTrue(r.urls.isEmpty)
        XCTAssertTrue(ids(r.textSignals).contains("urgency"))
        XCTAssertEqual(r.score, 2)
        XCTAssertEqual(r.verdict, .looksSafe)
        XCTAssertTrue(r.advice.contains("Non ho trovato link; ho guardato solo le frasi."))
    }

    // 16
    func testTrailingPunctuation() {
        XCTAssertEqual(PhishingCheck.extractURLs(from: "Guarda (https://esempio.com/pagina)."),
                       ["https://esempio.com/pagina"])
        XCTAssertEqual(PhishingCheck.extractURLs(from: "Vedi https://it.wikipedia.org/wiki/Roma_(città)!"),
                       ["https://it.wikipedia.org/wiki/Roma_(città)"])
        XCTAssertEqual(PhishingCheck.extractURLs(from: "Sito: www.esempio.it, grazie"), ["www.esempio.it"])
    }

    // Altre guardie

    func testHeaderUnfoldingAndEncodedWords() {
        let headers = EmailParser.unfoldHeaders("Subject: prima parte\n seconda parte\nFrom: a@b.it")
        XCTAssertEqual(headers.count, 2)
        XCTAssertEqual(headers[0].value, "prima parte seconda parte")
        XCTAssertEqual(EmailParser.decodeEncodedWord("=?utf-8?B?UG9zdGUgSXRhbGlhbmU=?="), "Poste Italiane")
        XCTAssertEqual(EmailParser.decodeEncodedWord("=?iso-8859-1?Q?caff=E8?= =?utf-8?Q?_lungo?="), "caffè lungo")
    }

    func testVirusTotalURLIdentifier() {
        // base64("http://a.it/?x") = "aHR0cDovL2EuaXQvP3g=" → senza "=".
        XCTAssertEqual(VirusTotalClient.urlIdentifier("http://a.it/?x"), "aHR0cDovL2EuaXQvP3g")
        // "+" e "/" diventano "-" e "_".
        XCTAssertEqual(VirusTotalClient.urlIdentifier("??>"), "Pz8-")
        XCTAssertEqual(VirusTotalClient.urlIdentifier("???"), "Pz8_")
        XCTAssertEqual(VirusTotalClient.urlIdentifier("https://esempio.com/??>>"), "aHR0cHM6Ly9lc2VtcGlvLmNvbS8_Pz4-")
    }
}
#endif
