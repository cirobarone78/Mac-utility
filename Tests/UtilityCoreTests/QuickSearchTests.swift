import XCTest
@testable import UtilityCore

final class QuickSearchTests: XCTestCase {
    /// Solo le parole del catalogo (i titoli stanno nell'app): se bastano queste, con i titoli va meglio.
    private let entries = QuickSearchCatalog.phrases.sorted { $0.key < $1.key }.map {
        QuickSearch.Entry(id: $0.key, title: "", blurb: "", phrases: $0.value)
    }

    private func first(_ query: String) -> String? { QuickSearch.search(query, in: entries).first }

    func testProblemsLeadToTheRightScreen() {
        let cases = [
            "il Mac è lento": "freeMemory", "Il disco è pieno": "smartCare", "il computer scalda": "thermal",
            "la batteria dura poco": "battery", "internet è lento": "network", "email falsa": "phishing",
            "foto doppie": "photos", "eliminare un'app": "uninstall", "chiavetta usb": "disks",
            "recuperare un file": "history", "time machine": "backup", "speed test": "network",
            "allegati doppi": "mailAttachments", "webcam": "mediaWatch",
        ]
        for (query, id) in cases { XCTAssertEqual(first(query), id, query) }
    }

    func testWhileTypingAccentsAndTypos() {
        XCTAssertEqual(first("doppi"), "duplicates")
        XCTAssertEqual(first("VELOCITA"), "network")
        XCTAssertEqual(first("chiaveta"), "disks")
        XCTAssertEqual(first("lentissimo"), "freeMemory")
    }

    func testTitleWinsOverSynonyms() {
        let list = [QuickSearch.Entry(id: "a", title: "Stato del sistema", blurb: "", phrases: ["batteria"]),
                    QuickSearch.Entry(id: "b", title: "Batteria", blurb: "", phrases: [])]
        XCTAssertEqual(QuickSearch.search("batteria", in: list), ["b", "a"])
    }

    func testNothingToFind() {
        XCTAssertTrue(QuickSearch.search("", in: entries).isEmpty)
        XCTAssertTrue(QuickSearch.search("  … ", in: entries).isEmpty)
        XCTAssertTrue(QuickSearch.search("xyzwq", in: entries).isEmpty)
    }

    func testOneEditAway() {
        XCTAssertTrue(QuickSearch.isOneEditAway("bateria", "batteria"))
        XCTAssertTrue(QuickSearch.isOneEditAway("bakcup", "backup"))
        XCTAssertTrue(QuickSearch.isOneEditAway("backip", "backup"))
        XCTAssertFalse(QuickSearch.isOneEditAway("backup", "badkip"))
        XCTAssertFalse(QuickSearch.isOneEditAway("rete", "retina"))
    }
}
