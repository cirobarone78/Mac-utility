import XCTest
@testable import UtilityCore

final class PhoneMediaTests: XCTestCase {
    func testKinds() {
        XCTAssertEqual(PhoneMedia.kind(of: "IMG_1.HEIC"), .photo)
        XCTAssertEqual(PhoneMedia.kind(of: "IMG_1.MOV"), .video)
        XCTAssertEqual(PhoneMedia.kind(of: "IMG_2.PNG"), .screenshot)
        XCTAssertEqual(PhoneMedia.kind(of: "nota.AAE"), .other)
    }

    func testLivePhotoKeepsBothHalves() {
        let items = [PhoneItem(id: "100APPLE/IMG_1.HEIC", name: "IMG_1.HEIC", bytes: 3, date: nil),
                     PhoneItem(id: "100APPLE/IMG_1.MOV", name: "IMG_1.MOV", bytes: 2, date: nil),
                     PhoneItem(id: "100APPLE/IMG_2.HEIC", name: "IMG_2.HEIC", bytes: 1, date: nil)]
        let out = PhoneMedia.withLivePhotoPartners(["100APPLE/IMG_1.MOV"], in: items)
        XCTAssertEqual(out, ["100APPLE/IMG_1.MOV", "100APPLE/IMG_1.HEIC"])
    }

    func testFolderName() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let date = cal.date(from: DateComponents(year: 2024, month: 7, day: 3))!
        XCTAssertEqual(PhoneMedia.folderName(for: date, calendar: cal), "2024-07")
        XCTAssertEqual(PhoneMedia.folderName(for: nil), "Senza data")
    }

    func testCompleteCopyChecksSize() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data(repeating: 1, count: 10).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(PhoneMedia.isCompleteCopy(at: url, expectedBytes: 10))
        XCTAssertFalse(PhoneMedia.isCompleteCopy(at: url, expectedBytes: 11))
        XCTAssertFalse(PhoneMedia.isCompleteCopy(at: url.appendingPathExtension("x"), expectedBytes: 10))
    }

    func testSummary() {
        let items = [PhoneItem(id: "a/1.MOV", name: "1.MOV", bytes: 5, date: nil),
                     PhoneItem(id: "a/2.MOV", name: "2.MOV", bytes: 7, date: nil)]
        XCTAssertEqual(PhoneMedia.summary(items), [PhoneMedia.Summary(kind: .video, count: 2, bytes: 12)])
    }
}
