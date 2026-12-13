import XCTest
@testable import UtilityCore

final class ScheduledCleanupTests: XCTestCase {
    /// Calendario fisso: mesi e mezzanotte non dipendono dal fuso del Mac che fa girare i test.
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 10, _ minute: Int = 0) -> Date {
        utc.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private let hour: TimeInterval = 3600
    private let day: TimeInterval = 86_400

    private func category(_ id: String) -> CleanupCategory {
        CleanupCatalog.standard.first { $0.id == id }!
    }

    private func finding(_ categoryID: String, bytes: Int64, risk: CleanupCategory.Risk = .safe,
                         apps: [String] = [], name: String = UUID().uuidString) -> CleanupFinding {
        let item = DiskItem(url: URL(fileURLWithPath: "/tmp/omnitools-test/" + name), bytes: bytes, isDirectory: true)
        let info = CacheInfo("Voce di prova", what: "prova", effect: "nessuno", risk: risk, apps: apps)
        return CleanupFinding(category: category(categoryID), item: item, info: info)
    }

    // MARK: - Scadenza

    func testOffNeverDue() {
        let now = date(2026, 12, 11)
        XCTAssertFalse(ScheduledCleanup.isDue(lastRun: nil, now: now, frequency: .off, calendar: utc))
        XCTAssertFalse(ScheduledCleanup.isDue(lastRun: date(2025, 1, 1), now: now, frequency: .off, calendar: utc))
        XCTAssertNil(ScheduledCleanup.nextRun(after: now, frequency: .off, calendar: utc))
    }

    func testNeverRunIsDue() {
        let now = date(2026, 12, 11)
        XCTAssertTrue(ScheduledCleanup.isDue(lastRun: nil, now: now, frequency: .weekly, calendar: utc))
        XCTAssertTrue(ScheduledCleanup.isDue(lastRun: nil, now: now, frequency: .monthly, calendar: utc))
    }

    func testWeekly() {
        let last = date(2026, 11, 1)
        XCTAssertEqual(ScheduledCleanup.nextRun(after: last, frequency: .weekly, calendar: utc), date(2026, 11, 8))
        XCTAssertFalse(ScheduledCleanup.isDue(lastRun: last, now: last + 6 * day + 23 * hour,
                                              frequency: .weekly, calendar: utc))
        XCTAssertTrue(ScheduledCleanup.isDue(lastRun: last, now: last + 7 * day, frequency: .weekly, calendar: utc))
        // Margine: cinque minuti prima della scadenza vale già.
        XCTAssertTrue(ScheduledCleanup.isDue(lastRun: last, now: last + 7 * day - 300,
                                             frequency: .weekly, calendar: utc))
    }

    func testMonthlyCalendar() {
        let last = date(2026, 1, 31)              // 2026 non è bisestile: un mese dopo è il 28/02
        XCTAssertEqual(ScheduledCleanup.nextRun(after: last, frequency: .monthly, calendar: utc), date(2026, 2, 28))
        XCTAssertFalse(ScheduledCleanup.isDue(lastRun: last, now: date(2026, 2, 27), frequency: .monthly, calendar: utc))
        XCTAssertTrue(ScheduledCleanup.isDue(lastRun: last, now: date(2026, 2, 28), frequency: .monthly, calendar: utc))
    }

    func testClockMovedBack() {
        let now = date(2026, 12, 11)
        XCTAssertTrue(ScheduledCleanup.isDue(lastRun: now + 10 * day, now: now, frequency: .weekly, calendar: utc))
        XCTAssertFalse(ScheduledCleanup.isDue(lastRun: now + hour, now: now, frequency: .weekly, calendar: utc))
    }

    func testCatchUpOncePerPeriod() {
        let now = date(2026, 12, 12)
        XCTAssertTrue(ScheduledCleanup.isDue(lastRun: date(2026, 9, 12), now: now, frequency: .monthly, calendar: utc))
        // Dopo la corsa di recupero (lastRun = now) non si ripete per tutto il periodo.
        for d in 0...29 {
            XCTAssertFalse(ScheduledCleanup.isDue(lastRun: now, now: now + Double(d) * day,
                                                  frequency: .monthly, calendar: utc), "giorno \(d)")
        }
    }

    // MARK: - Categorie

    func testCategoriesSelectionAndMargins() {
        let cats = ScheduledCleanup.categories(selection: ["old-downloads", "user-caches", "sconosciuta"],
                                               downloadsDays: 60)
        XCTAssertEqual(cats.map(\.id), ["user-caches", "old-downloads"])   // ordine del catalogo
        XCTAssertEqual(cats.first { $0.id == "user-caches" }?.olderThanDays, 2)
        XCTAssertEqual(cats.first { $0.id == "old-downloads" }?.olderThanDays, 60)
        // Il resto della categoria resta quello del catalogo.
        XCTAssertEqual(cats.first { $0.id == "user-caches" }?.folders, ["~/Library/Caches"])
        XCTAssertTrue(ScheduledCleanup.categories(selection: [], downloadsDays: 90).isEmpty)
        // Categorie del catalogo fuori dal perimetro (es. backup di iPhone) non passano mai.
        XCTAssertTrue(ScheduledCleanup.categories(selection: ["ios-backups", "sandbox-caches"],
                                                  downloadsDays: 90).isEmpty)
    }

    func testDownloadsDaysFloor() {
        let cats = ScheduledCleanup.categories(selection: ["old-downloads"], downloadsDays: 0)
        XCTAssertEqual(cats.count, 1)
        XCTAssertEqual(cats.first?.olderThanDays, 7)
    }

    // MARK: - Idoneità

    func testEligibleSkipsRunningApps() {
        let chrome = finding("user-caches", bytes: 1_000, apps: ["com.google.Chrome"])
        XCTAssertTrue(ScheduledCleanup.eligible([chrome], running: ["com.google.Chrome", "com.apple.Safari"]).isEmpty)
        XCTAssertEqual(ScheduledCleanup.eligible([chrome], running: ["com.apple.Safari"]), [chrome])
        XCTAssertEqual(ScheduledCleanup.eligible([chrome], running: []), [chrome])
    }

    func testEligibleReviewPolicy() {
        let sandbox = finding("sandbox-caches", bytes: 1_000, risk: .review)
        let oldDownload = finding("old-downloads", bytes: 1_000, risk: .review)
        let reviewCache = finding("user-caches", bytes: 1_000, risk: .review)
        XCTAssertEqual(ScheduledCleanup.eligible([sandbox, oldDownload, reviewCache], running: []), [oldDownload])
    }

    // MARK: - Tetto

    func testPlanCap() {
        let gb: Int64 = 1_000_000_000
        let cap = 5 * gb
        let big = [finding("user-caches", bytes: 3 * gb), finding("old-downloads", bytes: 3 * gb)]
        XCTAssertEqual(ScheduledCleanup.plan(big, cap: cap), .overCap(total: 6 * gb))
        let small = [finding("user-caches", bytes: 1 * gb), finding("user-logs", bytes: 3 * gb)]
        XCTAssertEqual(ScheduledCleanup.plan(small, cap: cap), .run(items: small, total: 4 * gb))
        XCTAssertEqual(ScheduledCleanup.plan([], cap: cap), .nothing)
    }

    // MARK: - Testi

    func testSummaryText() {
        let a: Int64 = 1_100_000_000, b: Int64 = 1_200_000_000, t: Int64 = 2_300_000_000
        let text = ScheduledCleanup.summary(freedByCategory: [
            (name: ScheduledCleanup.shortName(for: "user-caches"), bytes: a),
            (name: ScheduledCleanup.shortName(for: "user-logs"), bytes: 0),
            (name: ScheduledCleanup.shortName(for: "old-downloads"), bytes: b),
        ], total: t)
        XCTAssertEqual(text, "Liberati " + Bytes.format(t) + ": cache " + Bytes.format(a)
                       + ", Download vecchi " + Bytes.format(b) + " \u{2014} tutto nel Cestino")
        XCTAssertEqual(ScheduledCleanup.shortName(for: "mail-downloads"), "allegati di Mail")
        XCTAssertEqual(ScheduledCleanup.shortName(for: "xcode-derived"), "Xcode")
        XCTAssertEqual(ScheduledCleanup.shortName(for: "sconosciuta"), "sconosciuta")
    }

    func testSelectionRoundTrip() {
        let ids: Set<String> = ["user-logs", "old-downloads", "user-caches"]
        let raw = ScheduledCleanup.encodeSelection(ids)
        XCTAssertEqual(raw, "old-downloads,user-caches,user-logs")
        XCTAssertEqual(ScheduledCleanup.decodeSelection(raw), ids)
        XCTAssertEqual(ScheduledCleanup.decodeSelection(""), [])
        XCTAssertEqual(ScheduledCleanup.encodeSelection([]), "")
        XCTAssertEqual(ScheduledCleanup.decodeSelection(" user-caches , ,user-logs,user-caches,"),
                       ["user-caches", "user-logs"])
    }
}
