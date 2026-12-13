import XCTest
@testable import UtilityCore

final class WidgetSummaryTests: XCTestCase {
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    /// 2026-12-15 12:00:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_797_336_000)
    /// 2026-12-01 00:00:00 UTC.
    private let monthStart = Date(timeIntervalSince1970: 1_796_083_200)
    private let day: TimeInterval = 86_400

    private func trashed(_ bytes: Int64, at date: Date) -> OperationRecord {
        OperationRecord(kind: "Pulizia disco", summary: "",
                        moves: [.init(from: "/a", to: "/Users/x/.Trash/a")], bytes: bytes, date: date)
    }

    // MARK: - Spazio liberato nel mese

    func testTrashedBytesCountsInMonthRecord() {
        let records = [trashed(1_000, at: now.addingTimeInterval(-day))]
        XCTAssertEqual(WidgetSummary.trashedBytesThisMonth(records: records, now: now, calendar: utc), 1_000)
    }

    func testTrashedBytesExcludesPreviousMonth() {
        // 2026-11-30 23:00 UTC: un'ora prima dell'inizio del mese.
        let records = [trashed(1_000, at: monthStart.addingTimeInterval(-3600))]
        XCTAssertEqual(WidgetSummary.trashedBytesThisMonth(records: records, now: now, calendar: utc), 0)
    }

    func testTrashedBytesExcludesRestored() {
        var record = trashed(1_000, at: now)
        record.restored = true
        XCTAssertEqual(WidgetSummary.trashedBytesThisMonth(records: [record], now: now, calendar: utc), 0)
    }

    func testTrashedBytesExcludesMovesOutsideTrash() {
        let rename = OperationRecord(kind: "Riordino", summary: "",
                                     moves: [.init(from: "/a", to: "/Users/x/Documenti/y")], bytes: 1_000, date: now)
        XCTAssertEqual(WidgetSummary.trashedBytesThisMonth(records: [rename], now: now, calendar: utc), 0)
    }

    func testTrashedBytesClampsNegativeAndSums() {
        let records = [trashed(-500, at: now), trashed(1_000, at: now), trashed(2_500, at: monthStart)]
        XCTAssertEqual(WidgetSummary.trashedBytesThisMonth(records: records, now: now, calendar: utc), 3_500)
    }

    func testTrashedBytesNeverOverflows() {
        let records = [trashed(Int64.max, at: now), trashed(10, at: now)]
        XCTAssertEqual(WidgetSummary.trashedBytesThisMonth(records: records, now: now, calendar: utc), Int64.max)
    }

    // MARK: - Dischi esterni

    private func volume(_ name: String, free: Int64?, total: Int64?) -> WidgetSummary.VolumeInfo {
        WidgetSummary.VolumeInfo(name: name, freeBytes: free, totalBytes: total)
    }

    func testDisksSummaryEmpty() {
        let s = WidgetSummary.disksSummary([])
        XCTAssertEqual(s.count, 0)
        XCTAssertNil(s.alert)
    }

    func testDisksSummaryHalfFreeHasNoAlert() {
        let s = WidgetSummary.disksSummary([volume("Foto", free: 500, total: 1_000)])
        XCTAssertEqual(s.count, 1)
        XCTAssertNil(s.alert)
    }

    func testDisksSummaryAlertsOnAlmostFullVolume() {
        let s = WidgetSummary.disksSummary([volume("Foto", free: 500, total: 1_000),
                                            volume("Archivio", free: 70, total: 1_000)])
        XCTAssertEqual(s.count, 2)
        XCTAssertEqual(s.alert, WidgetSnapshot.DiskAlert(name: "Archivio", freeBytes: 70, totalBytes: 1_000))
    }

    func testDisksSummaryFullestWins() {
        let s = WidgetSummary.disksSummary([volume("Nove", free: 90, total: 1_000),
                                            volume("Quattro", free: 40, total: 1_000)])
        XCTAssertEqual(s.count, 2)
        XCTAssertEqual(s.alert?.name, "Quattro")
    }

    func testDisksSummaryMissingTotalOrFreeCountsWithoutAlert() {
        let s = WidgetSummary.disksSummary([volume("A", free: 0, total: nil),
                                            volume("B", free: 0, total: 0),
                                            volume("C", free: nil, total: 1_000)])
        XCTAssertEqual(s.count, 3)
        XCTAssertNil(s.alert)
    }

    func testDisksSummaryThresholdIsStrict() {
        XCTAssertNil(WidgetSummary.disksSummary([volume("Dieci", free: 100, total: 1_000)]).alert)
        XCTAssertNotNil(WidgetSummary.disksSummary([volume("Quasi", free: 99, total: 1_000)]).alert)
    }

    func testDisksSummaryNegativeFreeIsClamped() {
        let s = WidgetSummary.disksSummary([volume("Strano", free: -5, total: 1_000)])
        XCTAssertEqual(s.alert?.freeBytes, 0)
    }

    // MARK: - Inizio del mese

    func testMonthStart() {
        XCTAssertEqual(WidgetSummary.monthStart(of: now, calendar: utc), monthStart)
    }
}
