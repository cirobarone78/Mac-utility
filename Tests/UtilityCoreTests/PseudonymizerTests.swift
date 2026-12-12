import XCTest
@testable import UtilityCore

final class PseudonymizerTests: XCTestCase {
    func testSurnameAndNameInFileNameBecomeOnePerson() {
        var p = Pseudonymizer()
        let out = p.mask("Referto_Rossi_Mario_2024-03-02.pdf")
        XCTAssertTrue(out.contains("[persona 1]"), out)
        XCTAssertFalse(out.contains("Rossi"), out)
        XCTAssertFalse(out.contains("Mario"), out)
        XCTAssertTrue(out.contains("2024-03-02"), out)
        XCTAssertEqual(out, "Referto_[persona 1]_2024-03-02.pdf")
    }

    func testUppercasePerson() {
        var p = Pseudonymizer()
        XCTAssertEqual(p.mask("ROSSI MARIO ecografia.pdf"), "[persona 1] ecografia.pdf")
    }

    func testFiscalCode() {
        var p = Pseudonymizer()
        XCTAssertEqual(p.mask("RSSMRA80A01F839X lettera.pdf"), "[codice fiscale 1] lettera.pdf")
    }

    func testEmailAndPhoneBeforePersons() {
        var p = Pseudonymizer()
        let out = p.mask("contatto mario.rossi@example.com 333 123 4567")
        XCTAssertTrue(out.contains("[email 1]"), out)
        XCTAssertTrue(out.contains("[telefono 1]"), out)
        XCTAssertFalse(out.contains("[persona"), out)
        XCTAssertEqual(out, "contatto [email 1] [telefono 1]")
    }

    func testOnlyTheBirthDateIsMasked() {
        var p = Pseudonymizer()
        let out = p.mask("nato il 01/01/1980, visita del 02/03/2024")
        XCTAssertEqual(out, "nato il [data di nascita 1], visita del 02/03/2024")
    }

    func testSamePersonSamePlaceholderAcrossCalls() {
        var p = Pseudonymizer()
        XCTAssertEqual(p.mask("Referto_Rossi_Mario.pdf"), "Referto_[persona 1].pdf")
        XCTAssertEqual(p.mask("ROSSI MARIO eco.pdf"), "[persona 1] eco.pdf")
        XCTAssertEqual(p.mask("Bianchi_Laura.pdf"), "[persona 2].pdf")
    }

    func testUnmaskRestoresFirstSeenFormWithSpaces() {
        var p = Pseudonymizer()
        _ = p.mask("Referto_Rossi_Mario_2024-03-02.pdf")
        XCTAssertEqual(p.unmask("2024-03-02 Referto [persona 1]"), "2024-03-02 Referto Rossi Mario")
        // Segnaposto sconosciuti restano come sono.
        XCTAssertEqual(p.unmask("Referto [persona 9]"), "Referto [persona 9]")
    }

    func testNoFalsePositives() {
        var p = Pseudonymizer()
        for name in ["Fattura Enel marzo 2024.pdf", "IMG_20240714_1530.jpg",
                     "Screenshot 2024-07-14 alle 10.22.33.png"] {
            XCTAssertEqual(p.mask(name), name)
        }
        XCTAssertTrue(p.isEmpty)
    }

    func testTitleMasksTheFollowingName() {
        var p = Pseudonymizer()
        XCTAssertEqual(p.mask("Lettera dott. Bianchi.pdf"), "Lettera dott. [persona 1].pdf")
    }

    func testIBAN() {
        var p = Pseudonymizer()
        XCTAssertEqual(p.mask("IT60X0542811101000000123456"), "[IBAN 1]")
        XCTAssertEqual(p.unmask("[IBAN 1]"), "IT60X0542811101000000123456")
    }
}
