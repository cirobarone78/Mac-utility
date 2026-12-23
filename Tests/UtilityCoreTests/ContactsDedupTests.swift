import XCTest
@testable import UtilityCore

/// Contatti doppi: confronto prudente e unione senza perdite. Nomi e numeri sono inventati.
final class ContactsDedupTests: XCTestCase {

    private func ids(_ groups: [ContactDuplicateGroup]) -> [Set<String>] {
        groups.map { Set($0.cards.map(\.id)) }
    }

    // MARK: Normalizzazione

    func testNormalizePhone() {
        XCTAssertEqual(ContactsDedup.normalizePhone("+39 333 123-4567"), "393331234567")
        XCTAssertEqual(ContactsDedup.normalizePhone("0039 (333) 123.4567"), "393331234567")
        // Caratteri invisibili che iOS mette attorno ai numeri incollati.
        XCTAssertEqual(ContactsDedup.normalizePhone("\u{202A}333\u{00A0}1234567\u{202C}"), "3331234567")
        XCTAssertEqual(ContactsDedup.normalizePhone("Anonimo"), "")
    }

    func testSamePhone() {
        XCTAssertTrue(ContactsDedup.samePhone("+39 333 123-4567", "3331234567"))
        XCTAssertTrue(ContactsDedup.samePhone("0039 333 1234567", "+393331234567"))
        XCTAssertFalse(ContactsDedup.samePhone("3331234567", "3331234568"))
        XCTAssertFalse(ContactsDedup.samePhone("1234567", "3331234567"), "sotto le 8 cifre serve l'uguaglianza")
        XCTAssertFalse(ContactsDedup.samePhone("", ""))
        XCTAssertFalse(ContactsDedup.samePhone("Anonimo", "Privato"))
    }

    func testRedundantPhoneIsStricterThanSamePhone() {
        XCTAssertTrue(ContactsDedup.isRedundantPhone("+39 333 1234567", given: "333 1234567"))
        XCTAssertTrue(ContactsDedup.isRedundantPhone("333 1234567", given: "0039 333 1234567"))
        // Manca il prefisso di zona, non solo quello internazionale: si tengono tutti e due.
        XCTAssertTrue(ContactsDedup.samePhone("12345678", "+39 02 12345678"))
        XCTAssertFalse(ContactsDedup.isRedundantPhone("+39 02 12345678", given: "12345678"))
        XCTAssertFalse(ContactsDedup.isRedundantPhone("02 12345678", given: "12345678"))
        // «390» non è un prefisso internazionale.
        XCTAssertFalse(ContactsDedup.isRedundantPhone("+39 0 12345678", given: "12345678"))
        // Interni e numeri con lettere.
        XCTAssertFalse(ContactsDedup.isRedundantPhone("02 1234567,,12", given: "02 1234567"))
        XCTAssertFalse(ContactsDedup.isRedundantPhone("1-800-FIORI", given: "1-800-PIZZA"))
        XCTAssertTrue(ContactsDedup.isRedundantPhone("1-800-FIORI", given: "1-800-FIORI"))
    }

    func testNormalizeEmailNameAddressAndURL() {
        XCTAssertEqual(ContactsDedup.normalizeEmail("  Mario.Rossi@Example.COM \n"), "mario.rossi@example.com")
        XCTAssertEqual(ContactsDedup.normalizeName("  Niccolò   D'Àvila "), "niccolo d'avila")
        XCTAssertEqual(ContactsDedup.normalizeAddress("Via Roma 1,\n80100 Napoli"),
                       ContactsDedup.normalizeAddress("via roma 1 80100 NAPOLI"))
        XCTAssertNotEqual(ContactsDedup.normalizeAddress("Via Roma 1/2"), ContactsDedup.normalizeAddress("Via Roma 12"))
        XCTAssertEqual(ContactsDedup.normalizeURL("HTTPS://Example.com/"), "https://example.com")
        XCTAssertEqual(ContactsDedup.normalizeURL("https://Example.com/AbC"), "https://example.com/AbC")
    }

    // MARK: Gruppi

    func testIdenticalGroup() {
        let a = ContactCard(id: "a", givenName: "Maria", familyName: "Verdi", phones: ["+39 333 1234567"], emails: ["M@example.com"])
        let b = ContactCard(id: "b", givenName: "maria", familyName: "VERDI", phones: ["3331234567"], emails: ["m@example.com"])
        let groups = ContactsDedup.groups([a, b])
        XCTAssertEqual(groups.map(\.kind), [.identical])
        XCTAssertEqual(groups.first?.sharesContactPoint, true)
    }

    func testIdenticalWithoutPersonalName() {
        let cards = ["a", "b"].map { ContactCard(id: $0, organization: "Idraulico Blu") }
        XCTAssertEqual(ContactsDedup.groups(cards).map(\.kind), [.identical])
    }

    func testSameNameIsProposedAndMarkedWhenNothingElseMatches() {
        let a = ContactCard(id: "a", givenName: "Nicolò", familyName: "Bianchi", phones: ["3331111111"], emails: ["a@example.com"])
        let b = ContactCard(id: "b", givenName: "Nicolo", familyName: "Bianchi", phones: ["3332222222"], emails: ["b@example.com"])
        let groups = ContactsDedup.groups([a, b])
        XCTAssertEqual(groups.map(\.kind), [.sameName])
        XCTAssertEqual(groups.first?.sharesContactPoint, false)
    }

    func testSharedContactPoint() {
        let full = ContactCard(id: "a", givenName: "Mario", familyName: "Rossi", phones: ["+39 333 1234567"])
        let nameless = ContactCard(id: "b", phones: ["333 123 4567"])
        XCTAssertEqual(ContactsDedup.groups([nameless, full]).map(\.kind), [.sharedContactPoint])
        XCTAssertEqual(ContactsDedup.groups([nameless, full]).first?.cards.first?.id, "a", "si propone di tenere la più ricca")

        let first = ContactCard(id: "c", givenName: "Mario", emails: ["MARIO@example.com"])
        let other = ContactCard(id: "d", givenName: "Mario", familyName: "Rossi", emails: ["mario@example.com"])
        XCTAssertEqual(ContactsDedup.groups([first, other]).map(\.kind), [.sharedContactPoint])
    }

    func testNotGrouped() {
        // Solo il nome di battesimo in comune.
        XCTAssertTrue(ContactsDedup.groups([
            ContactCard(id: "a", givenName: "Anna", phones: ["3331111111"]),
            ContactCard(id: "b", givenName: "Anna", phones: ["3332222222"]),
        ]).isEmpty)
        // Stesso numero, nomi diversi (familiari).
        XCTAssertTrue(ContactsDedup.groups([
            ContactCard(id: "a", givenName: "Mario", familyName: "Rossi", phones: ["0811234567"]),
            ContactCard(id: "b", givenName: "Luca", familyName: "Rossi", phones: ["0811234567"]),
        ]).isEmpty)
        // «Anna» non è contenuta in «Annamaria».
        XCTAssertTrue(ContactsDedup.groups([
            ContactCard(id: "a", givenName: "Anna", phones: ["0811234567"]),
            ContactCard(id: "b", givenName: "Annamaria", phones: ["0811234567"]),
        ]).isEmpty)
        // Soprannomi diversi, stesso numero di casa.
        XCTAssertTrue(ContactsDedup.groups([
            ContactCard(id: "a", nickname: "Mamma", phones: ["0811234567"]),
            ContactCard(id: "b", nickname: "Papà", phones: ["0811234567"]),
        ]).isEmpty)
        // Numero breve di servizio, schede vuote, scheda sola.
        XCTAssertTrue(ContactsDedup.groups([
            ContactCard(id: "a", givenName: "Taxi", phones: ["3570"]),
            ContactCard(id: "b", phones: ["3570"]),
        ]).isEmpty)
        XCTAssertTrue(ContactsDedup.groups([ContactCard(id: "a"), ContactCard(id: "b")]).isEmpty)
        XCTAssertTrue(ContactsDedup.groups([ContactCard(id: "a", givenName: "Mario", familyName: "Rossi")]).isEmpty)
    }

    /// I familiari condividono il numero: la scheda senza nome non deve fare da ponte tra Mario e Luca.
    func testNamelessCardDoesNotChainTwoPeople() {
        let mario = ContactCard(id: "mario", givenName: "Mario", familyName: "Rossi", phones: ["0811234567"])
        let luca = ContactCard(id: "luca", givenName: "Luca", familyName: "Rossi", phones: ["0811234567"])
        let nameless = ContactCard(id: "x", phones: ["+39 081 1234567"])
        for order in [[mario, luca, nameless], [nameless, luca, mario], [luca, nameless, mario]] {
            // Non si sa di chi sia: non si propone con nessuno dei due.
            XCTAssertTrue(ContactsDedup.groups(order).isEmpty)
        }
        // Un doppione vero di Mario si trova lo stesso, senza Luca e senza la scheda ambigua.
        let marioBis = ContactCard(id: "mario2", givenName: "Mario", familyName: "Rossi", emails: ["mario@example.com"])
        XCTAssertEqual(ids(ContactsDedup.groups([mario, luca, nameless, marioBis])), [["mario", "mario2"]])
    }

    /// A–B stesso nome, B–C stesso telefono, ma A e C non hanno nulla in comune: C resta fuori.
    func testEveryPairNeedsItsOwnReason() {
        let a = ContactCard(id: "a", givenName: "Mario", familyName: "Rossi", phones: ["3331111111"], emails: ["a@example.com"])
        let b = ContactCard(id: "b", givenName: "Mario", familyName: "Rossi", phones: ["3332222222"])
        let c = ContactCard(id: "c", phones: ["3332222222"])
        XCTAssertEqual(ids(ContactsDedup.groups([a, b, c])), [["a", "b"]])
    }

    func testSwitchboardDoesNotGroup() {
        // Un centralino in tante schede senza nome proprio non è un indizio.
        let cards = (0..<60).map { ContactCard(id: "\($0)", jobTitle: "Ufficio \($0)", phones: ["0212345678"]) }
        XCTAssertTrue(ContactsDedup.groups(cards).isEmpty)
    }

    func testThousandsOfContactsAreFast() {
        var cards = (0..<5000).map {
            ContactCard(id: "\($0)", givenName: "Nome\($0)", familyName: "Cognome\($0)",
                        phones: ["333\(1_000_000 + $0)"], emails: ["persona\($0)@example.com"])
        }
        cards.append(ContactCard(id: "doppia", givenName: "Nome7", familyName: "Cognome7"))
        let start = Date()
        XCTAssertEqual(ids(ContactsDedup.groups(cards)), [["7", "doppia"]])
        XCTAssertLessThan(Date().timeIntervalSince(start), 10, "largo di proposito: il runner è lento e in Debug")
    }

    // MARK: Unione

    func testMergeLosesNothing() {
        let keep = ContactCard(id: "k", givenName: "Mario", familyName: "Rossi", phones: ["333 1234567"],
                               emails: ["mario@example.com"], urls: ["https://example.com"])
        let one = ContactCard(id: "1", givenName: "Mario", familyName: "Rossi", nickname: "Marietto", organization: "Studio Blu",
                              phones: ["+39 333 1234567", "02 12345678", "Anonimo"], emails: ["MARIO@example.com", "m.rossi@example.org"],
                              postalAddresses: ["Via Roma 1, 80100 Napoli"], urls: ["https://example.com/"],
                              birthday: DateComponents(year: 1980, month: 5, day: 12), hasImage: true)
        let two = ContactCard(id: "2", givenName: "Mario", familyName: "Rossi", middleName: "Luigi", jobTitle: "Architetto",
                              phones: ["12345678", "02 12345678,,9"], postalAddresses: ["via roma 1 80100 napoli", "Via Milano 2"],
                              urls: ["https://example.com/Profilo"])
        let merged = ContactsDedup.mergePreview(keep: keep, absorbing: [one, two])

        XCTAssertEqual(merged.id, "k")
        XCTAssertEqual(merged.phones, ["333 1234567", "02 12345678", "Anonimo", "12345678", "02 12345678,,9"])
        XCTAssertEqual(merged.emails, ["mario@example.com", "m.rossi@example.org"])
        XCTAssertEqual(merged.postalAddresses, ["Via Roma 1, 80100 Napoli", "Via Milano 2"])
        XCTAssertEqual(merged.urls, ["https://example.com", "https://example.com/Profilo"])
        XCTAssertEqual(merged.nickname, "Marietto")
        XCTAssertEqual(merged.organization, "Studio Blu")
        XCTAssertEqual(merged.jobTitle, "Architetto")
        XCTAssertEqual(merged.middleName, "Luigi")
        XCTAssertEqual(merged.birthday?.year, 1980)
        XCTAssertTrue(merged.hasImage)

        for card in [one, two] {
            for phone in card.phones {
                XCTAssertTrue(merged.phones.contains { ContactsDedup.isRedundantPhone(phone, given: $0) }, phone)
            }
        }
        // Rifarla non aggiunge altro: è così che l'app controlla che la scheda sia completa.
        XCTAssertEqual(ContactsDedup.mergePreview(keep: merged, absorbing: [one, two]), merged)
        XCTAssertTrue(ContactsDedup.conflicts(keep: keep, absorbing: [one, two]).isEmpty)
    }

    func testMergeNeverChangesKeptValues() {
        let keep = ContactCard(id: "k", givenName: "Mario", familyName: "Rossi", organization: "Studio Blu", phones: ["333 1234567"])
        let other = ContactCard(id: "o", givenName: "MARIO", familyName: "Rossi", organization: "Studio Rosso", phones: ["+393331234567"])
        XCTAssertEqual(ContactsDedup.mergePreview(keep: keep, absorbing: [other]), keep)
    }

    func testMergeCompletesNameWithoutMixingPeople() {
        let nameless = ContactCard(id: "k", phones: ["3331234567"])
        let mario = ContactCard(id: "m", givenName: "Mario", familyName: "Rossi", phones: ["3331234567"])
        XCTAssertEqual(ContactsDedup.mergePreview(keep: nameless, absorbing: [mario]).displayName, "Mario Rossi")

        // Nome e cognome scritti insieme nel campo nome: il cognome non si ripete.
        let single = ContactCard(id: "k", givenName: "Mario Rossi", phones: ["3331234567"])
        XCTAssertEqual(ContactsDedup.mergePreview(keep: single, absorbing: [mario]).familyName, "")
        XCTAssertTrue(ContactsDedup.conflicts(keep: single, absorbing: [mario]).isEmpty)

        let luca = ContactCard(id: "l", givenName: "Luca")
        let merged = ContactsDedup.mergePreview(keep: luca, absorbing: [mario])
        XCTAssertEqual(merged.displayName, "Luca")
        XCTAssertEqual(ContactsDedup.conflicts(keep: luca, absorbing: [mario]),
                       [ContactConflict(field: .name, kept: "Luca", discarded: "Mario Rossi")])
    }

    // MARK: Conflitti

    func testConflicts() {
        let keep = ContactCard(id: "k", givenName: "Mario", familyName: "Rossi", nickname: "Mariolino", organization: "Studio Blu",
                               birthday: DateComponents(year: 1980, month: 5, day: 12), hasImage: true)
        let other = ContactCard(id: "o", givenName: "Mario", familyName: "Rossi", middleName: "", nickname: "Mariolino ",
                                organization: "Studio Rosso", jobTitle: "Architetto",
                                birthday: DateComponents(year: 1981, month: 5, day: 12), hasImage: true)
        let conflicts = ContactsDedup.conflicts(keep: keep, absorbing: [other])
        XCTAssertEqual(conflicts.map(\.field), [.organization, .birthday, .image])
        XCTAssertEqual(conflicts.first?.kept, "Studio Blu")
        XCTAssertEqual(conflicts.first?.discarded, "Studio Rosso")
    }

    func testConflictBetweenTwoAbsorbedCards() {
        // Il campo vuoto si riempie dal primo; il valore del secondo va segnalato.
        let keep = ContactCard(id: "k", givenName: "Mario", familyName: "Rossi")
        let one = ContactCard(id: "1", organization: "Studio Blu", hasImage: true)
        let two = ContactCard(id: "2", organization: "Studio Rosso", hasImage: true)
        XCTAssertEqual(ContactsDedup.conflicts(keep: keep, absorbing: [one, two]), [
            ContactConflict(field: .organization, kept: "Studio Blu", discarded: "Studio Rosso"),
            ContactConflict(field: .image, kept: "", discarded: ""),
        ])
    }

    func testBirthdayWithoutYear() {
        let full = ContactCard(id: "a", givenName: "Mario", familyName: "Rossi", birthday: DateComponents(year: 1980, month: 2, day: 29))
        let short = ContactCard(id: "b", givenName: "Mario", familyName: "Rossi", birthday: DateComponents(month: 2, day: 29))
        XCTAssertTrue(ContactsDedup.conflicts(keep: full, absorbing: [short]).isEmpty)
        // Al contrario l'anno andrebbe perso: si segnala.
        XCTAssertEqual(ContactsDedup.conflicts(keep: short, absorbing: [full]).map(\.field), [.birthday])
        XCTAssertTrue(ContactsDedup.birthdayText(DateComponents(year: 1980, month: 2, day: 29)).contains("1980"))
        XCTAssertTrue(ContactsDedup.birthdayText(DateComponents(month: 2, day: 29)).contains("29"))
    }

    // MARK: Foto nella copia di sicurezza

    func testVCardPhotoIsInsertedAndFolded() throws {
        let card = "BEGIN:VCARD\r\nVERSION:3.0\r\nN:Rossi;Mario;;;\r\nEND:VCARD\r\n"
        let photo = Data([0xFF, 0xD8, 0xFF]) + Data((0..<1000).map { UInt8($0 % 251) })
        let text = try XCTUnwrap(ContactVCard.adding(photo: photo, to: card))
        XCTAssertTrue(ContactVCard.hasPhoto(text))
        XCTAssertFalse(ContactVCard.hasPhoto(card))

        let lines = text.components(separatedBy: "\r\n")
        XCTAssertEqual(Array(lines.suffix(2)), ["END:VCARD", ""])
        XCTAssertTrue(lines.allSatisfy { $0.utf8.count <= 75 })
        let start = try XCTUnwrap(lines.firstIndex { $0.hasPrefix("PHOTO") })
        let folded = lines[start..<(lines.count - 2)]
        XCTAssertTrue(folded.dropFirst().allSatisfy { $0.hasPrefix(" ") })
        let unfolded = folded.first.map { $0 + folded.dropFirst().map { String($0.dropFirst()) }.joined() } ?? ""
        let prefix = "PHOTO;ENCODING=b;TYPE=JPEG:"
        XCTAssertTrue(unfolded.hasPrefix(prefix))
        XCTAssertEqual(Data(base64Encoded: String(unfolded.dropFirst(prefix.count))), photo)
    }

    func testVCardPhotoEdgeCases() {
        let withPhoto = "BEGIN:VCARD\r\nPHOTO;ENCODING=b;TYPE=JPEG:AAAA\r\nEND:VCARD\r\n"
        XCTAssertEqual(ContactVCard.adding(photo: Data([1]), to: withPhoto), withPhoto)
        let card = "BEGIN:VCARD\r\nEND:VCARD\r\n"
        XCTAssertEqual(ContactVCard.adding(photo: Data(), to: card), card)
        XCTAssertNil(ContactVCard.adding(photo: Data([1]), to: "BEGIN:VCARD\r\n"))
    }
}
