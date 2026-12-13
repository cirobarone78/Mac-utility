import XCTest
@testable import UtilityCore

final class ServiceTextTests: XCTestCase {
    func testNilAndEmpty() { XCTAssertNil(ServiceText.prepare([nil, "", "  \n "])) }

    func testPicksFirstNonEmpty() {
        XCTAssertEqual(ServiceText.prepare([nil, " https://x.it ", "dopo"]), "https://x.it")
    }

    func testTrims() { XCTAssertEqual(ServiceText.prepare(["\n ciao \t"]), "ciao") }

    func testCapsLength() {
        let long = String(repeating: "a", count: 25_000)
        XCTAssertEqual(ServiceText.prepare([long])?.count, ServiceText.maxLength)
    }

    func testShortURLUntouched() {
        let url = "https://bit.ly/3xYz"
        XCTAssertEqual(ServiceText.prepare([url], limit: 100), url)
    }
}
