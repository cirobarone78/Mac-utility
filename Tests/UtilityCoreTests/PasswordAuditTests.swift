import XCTest
@testable import UtilityCore

final class PasswordAuditTests: XCTestCase {

    // MARK: - Lettura del CSV

    func testCSVQuotedFields() {
        let csv = """
        name,url,username,password,note
        "Sito, con virgola",https://esempio.it,mario,"pass,word","nota ""citata""
        su due righe"
        """
        let rows = PasswordAudit.parseCSV(csv)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[1][0], "Sito, con virgola")
        XCTAssertEqual(rows[1][3], "pass,word")
        XCTAssertEqual(rows[1][4], "nota \"citata\"\nsu due righe")
    }

    func testCSVWithCRLFAndBOM() {
        let csv = "\u{FEFF}url,username,password\r\nhttps://a.it,anna,segretissima1\r\n"
        let rows = PasswordAudit.parseCSV(csv)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[1], ["https://a.it", "anna", "segretissima1"])
    }

    func testCSVLastLineWithoutNewline() {
        let rows = PasswordAudit.parseCSV("a,b\n1,2")
        XCTAssertEqual(rows, [["a", "b"], ["1", "2"]])
    }

    // MARK: - Riconoscimento delle colonne

    func testChromeColumns() {
        let cols = PasswordAudit.detectColumns(["name", "url", "username", "password", "note"])
        XCTAssertEqual(cols?.site, 1)
        XCTAssertEqual(cols?.username, 2)
        XCTAssertEqual(cols?.password, 3)
    }

    func testSafariColumns() {
        let cols = PasswordAudit.detectColumns(["Title", "URL", "Username", "Password", "Notes", "OTPAuth"])
        XCTAssertEqual(cols?.site, 1)
        XCTAssertEqual(cols?.username, 2)
        XCTAssertEqual(cols?.password, 3)
    }

    func testBitwardenColumns() {
        let header = ["folder", "favorite", "type", "name", "notes", "fields", "reprompt",
                      "login_uri", "login_username", "login_password", "login_totp"]
        let cols = PasswordAudit.detectColumns(header)
        XCTAssertEqual(cols?.site, 7)
        XCTAssertEqual(cols?.username, 8)
        XCTAssertEqual(cols?.password, 9)
    }

    func testMissingPasswordColumn() {
        XCTAssertNil(PasswordAudit.detectColumns(["name", "url", "username"]))
        XCTAssertThrowsError(try PasswordAudit.entries(fromCSV: "a,b\n1,2\n"))
    }

    func testEntriesDedupAndSiteCleanup() throws {
        let csv = """
        url,username,password
        https://www.esempio.it/login,mario,abc
        https://www.esempio.it/login,mario,abc
        """
        let list = try PasswordAudit.entries(fromCSV: csv)
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].site, "esempio.it")
        XCTAssertEqual(list[0].username, "mario")
    }

    // MARK: - Regole di debolezza

    func testWeaknessRules() {
        // Robusta: nessun motivo.
        XCTAssertTrue(PasswordAudit.weaknesses(password: "Vd8#kLm2qTz5Wp", username: "anna").isEmpty)
        // Corta.
        XCTAssertEqual(PasswordAudit.weaknesses(password: "breve!X9z", username: "").count, 1)
        // Solo numeri (anche se lunga).
        XCTAssertEqual(PasswordAudit.weaknesses(password: "098765432112345", username: "").count, 1)
        // Tra le più comuni (lunga 10, non solo numeri).
        XCTAssertEqual(PasswordAudit.weaknesses(password: "Qwertyuiop", username: "").count, 1)
        // Contiene il nome utente (la parte prima della chiocciola).
        XCTAssertEqual(PasswordAudit.weaknesses(password: "Mario.Rossi!2024xy", username: "mario.rossi@mail.it").count, 1)
        // Un nome utente cortissimo non fa scattare il controllo.
        XCTAssertTrue(PasswordAudit.weaknesses(password: "xyzKt#92!LqPw", username: "it@a.b").isEmpty)
    }

    // MARK: - Riutilizzo e rapporto completo (senza rete)

    func testAuditReuseAndSeverity() async {
        let csv = """
        url,username,password
        https://a.it,mario,UgualeDappertutto99!
        https://b.it,mario,UgualeDappertutto99!
        https://c.it,mario,corta12
        https://f.it,anna,Vd8#kLm2qTz5Wp7Je
        """
        let result = await PasswordAudit.audit(csvText: csv, checkOnline: false)
        guard case .success(let report) = result else { return XCTFail("analisi fallita") }
        XCTAssertEqual(report.total, 4)
        XCTAssertEqual(report.fine, 1)
        XCTAssertEqual(report.findings.count, 3)
        XCTAssertFalse(report.checkedOnline)

        let bySite = Dictionary(uniqueKeysWithValues: report.findings.map { ($0.site, $0) })
        XCTAssertEqual(bySite["a.it"]?.issues.contains(.reused(count: 2)), true)
        XCTAssertEqual(bySite["b.it"]?.issues.contains(.reused(count: 2)), true)
        XCTAssertEqual(bySite["c.it"]?.severity, 1)
        // Le riutilizzate (gravità 2) vengono prima della sola debole (gravità 1).
        XCTAssertEqual(report.findings.map(\.severity), [2, 2, 1])
        XCTAssertNil(bySite["f.it"])
    }

    // MARK: - Impronta SHA-1 e risposta del servizio

    func testSHA1PrefixSuffixSplit() {
        // SHA-1("password") = 5BAA61E4C9B93F3F0682250B6CF8331B7EE68FD8 (valore noto).
        let s = PasswordAudit.sha1Split("password")
        XCTAssertEqual(s.prefix, "5BAA6")
        XCTAssertEqual(s.suffix, "1E4C9B93F3F0682250B6CF8331B7EE68FD8")
        XCTAssertEqual(s.prefix.count, 5)
        XCTAssertEqual(s.suffix.count, 35)
    }

    func testRangeResponseParsingWithPadding() {
        let body = """
        0018A45C4D1DEF81644B54AB7F969B88D65:1
        1E4C9B93F3F0682250B6CF8331B7EE68FD8:12345
        011053FD0102E94D6AE2F8B83D76FAF94F6:0
        """
        XCTAssertEqual(PasswordAudit.timesInRange(body, suffix: "1E4C9B93F3F0682250B6CF8331B7EE68FD8"), 12345)
        // Le righe di riempimento («Add-Padding») hanno conteggio 0: non valgono come compromissione.
        XCTAssertEqual(PasswordAudit.timesInRange(body, suffix: "011053FD0102E94D6AE2F8B83D76FAF94F6"), 0)
        // Suffisso assente: 0.
        XCTAssertEqual(PasswordAudit.timesInRange(body, suffix: "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF"), 0)
    }
}
