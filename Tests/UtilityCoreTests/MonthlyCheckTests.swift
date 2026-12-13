import XCTest
@testable import UtilityCore

final class MonthlyCheckTests: XCTestCase {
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

    // MARK: - Scadenza

    func testNeverRunIsDueUnlessOff() {
        let now = date(2026, 12, 11)
        XCTAssertTrue(MonthlyCheck.isDue(lastRun: nil, now: now, interval: .monthly, calendar: utc))
        XCTAssertTrue(MonthlyCheck.isDue(lastRun: nil, now: now, interval: .biweekly, calendar: utc))
    }

    func testOffIsNeverDue() {
        let now = date(2026, 12, 11)
        XCTAssertFalse(MonthlyCheck.isDue(lastRun: nil, now: now, interval: .off, calendar: utc))
        XCTAssertFalse(MonthlyCheck.isDue(lastRun: date(2025, 1, 1), now: now, interval: .off, calendar: utc))
        XCTAssertNil(MonthlyCheck.nextRun(after: now, interval: .off, calendar: utc))
    }

    func testMonthlyUsesCalendarMonths() {
        let last = date(2026, 1, 31)             // 2026 non è bisestile: un mese dopo è il 28/02
        XCTAssertEqual(MonthlyCheck.nextRun(after: last, interval: .monthly, calendar: utc), date(2026, 2, 28))
        XCTAssertFalse(MonthlyCheck.isDue(lastRun: last, now: date(2026, 2, 27), interval: .monthly, calendar: utc))
        XCTAssertFalse(MonthlyCheck.isDue(lastRun: last, now: date(2026, 2, 27, 23, 59), interval: .monthly,
                                          calendar: utc))
        XCTAssertTrue(MonthlyCheck.isDue(lastRun: last, now: date(2026, 2, 28), interval: .monthly, calendar: utc))
    }

    func testBiweekly() {
        let last = date(2026, 11, 1)
        XCTAssertFalse(MonthlyCheck.isDue(lastRun: last, now: last.addingTimeInterval(13 * day + 23 * hour),
                                          interval: .biweekly, calendar: utc))
        XCTAssertTrue(MonthlyCheck.isDue(lastRun: last, now: last.addingTimeInterval(14 * day),
                                         interval: .biweekly, calendar: utc))
    }

    func testCatchUpRunsOncePerPeriod() {
        let now = date(2026, 12, 11)
        let threeMonthsAgo = utc.date(byAdding: .month, value: -3, to: now)!
        XCTAssertTrue(MonthlyCheck.isDue(lastRun: threeMonthsAgo, now: now, interval: .monthly, calendar: utc))
        // Dopo la corsa lastRun = adesso: al giro dopo (e per tutto il mese) non tocca più.
        XCTAssertFalse(MonthlyCheck.isDue(lastRun: now, now: now.addingTimeInterval(hour), interval: .monthly,
                                          calendar: utc))
        XCTAssertFalse(MonthlyCheck.isDue(lastRun: now, now: now.addingTimeInterval(29 * day), interval: .monthly,
                                          calendar: utc))
    }

    func testLastRunInTheFuture() {
        let now = date(2026, 12, 11)
        // Orologio spostato indietro di molto: si riparte invece di aspettare quella data.
        XCTAssertTrue(MonthlyCheck.isDue(lastRun: now.addingTimeInterval(10 * day), now: now, interval: .monthly,
                                         calendar: utc))
        // Piccolo scarto (un'ora): non è un motivo per rifare l'analisi.
        XCTAssertFalse(MonthlyCheck.isDue(lastRun: now.addingTimeInterval(hour), now: now, interval: .monthly,
                                          calendar: utc))
    }

    // MARK: - Che cosa è peggiorato

    private func snap(score: Int = 70, diskFree: Int64? = nil, backupConfigured: Bool? = nil,
                      backupDays: Int? = nil, protectionsOK: Int? = nil, protectionsTotal: Int? = nil,
                      batteryCapacity: Double? = nil, batteryCycles: Int? = nil) -> HealthSnapshot {
        HealthSnapshot(date: date(2026, 12, 11), score: score, diskFree: diskFree,
                       backupConfigured: backupConfigured, backupDays: backupDays,
                       protectionsOK: protectionsOK, protectionsTotal: protectionsTotal,
                       batteryCapacity: batteryCapacity, batteryCycles: batteryCycles)
    }

    private func worsened(old: HealthSnapshot?, new: HealthSnapshot) -> [String] {
        let changes = old.map { HealthComparison.compare(old: $0, new: new) } ?? []
        return MonthlyCheck.worsened(changes: changes, old: old, new: new)
    }

    func testSmallScoreDropIsSilent() {
        XCTAssertEqual(worsened(old: snap(score: 80), new: snap(score: 76)), [])
        XCTAssertEqual(worsened(old: snap(score: 80), new: snap(score: 75)), ["Punteggio di salute: da 80 a 75"])
    }

    func testRoutineFluctuationsAreSilent() {
        XCTAssertEqual(worsened(old: snap(diskFree: 50_000_000_000), new: snap(diskFree: 40_000_000_000)), [])
    }

    func testProtectionTurnedOffNotifies() {
        let lines = worsened(old: snap(protectionsOK: 5, protectionsTotal: 5),
                             new: snap(protectionsOK: 4, protectionsTotal: 5))
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines[0].hasPrefix("Protezioni di sistema"), lines.first ?? "")
    }

    func testBatteryCapacityDropThreshold() {
        XCTAssertEqual(worsened(old: snap(batteryCapacity: 0.90), new: snap(batteryCapacity: 0.88)), [])
        XCTAssertEqual(worsened(old: snap(batteryCapacity: 0.90), new: snap(batteryCapacity: 0.87)),
                       ["Capacità della batteria: 87% (prima: 90%)"])
    }

    func testTimeMachineNotConfiguredNotifiesOnlyWhenNew() {
        XCTAssertEqual(worsened(old: snap(backupConfigured: true), new: snap(backupConfigured: false)),
                       ["Backup: non è più configurato (prima lo era)"])
        XCTAssertEqual(worsened(old: snap(backupConfigured: false), new: snap(backupConfigured: false)), [])
    }

    func testHealthyBackupRecencyChangeIsSilent() {
        XCTAssertEqual(worsened(old: snap(backupConfigured: true, backupDays: 2),
                                new: snap(backupConfigured: true, backupDays: 4)), [])
    }

    func testOnlyBetterOrSameIsSilent() {
        let old = snap(score: 70, diskFree: 40_000_000_000, batteryCycles: 100)
        let new = snap(score: 80, diskFree: 50_000_000_000, batteryCycles: 120)
        XCTAssertFalse(HealthComparison.compare(old: old, new: new).isEmpty)   // qualcosa è cambiato…
        XCTAssertEqual(worsened(old: old, new: new), [])                       // …ma niente in peggio
    }

    func testBackupWithoutBaseline() {
        XCTAssertEqual(worsened(old: nil, new: snap(backupConfigured: true, backupDays: 16)),
                       ["Ultimo backup: 16 giorni fa"])
        XCTAssertEqual(worsened(old: nil, new: snap(backupConfigured: false)),
                       ["Time Machine non è configurato"])
        XCTAssertEqual(worsened(old: nil, new: snap(backupConfigured: true, backupDays: 10)), [])
        XCTAssertEqual(worsened(old: nil, new: snap(backupConfigured: true, backupDays: 14)), [])
        // Backup non controllato in quell'analisi: niente da dire.
        XCTAssertEqual(worsened(old: nil, new: snap()), [])
    }

    func testBackupLineNotDuplicatedAndOrder() {
        let old = snap(score: 82, backupConfigured: true, backupDays: 2)
        let new = snap(score: 71, backupConfigured: true, backupDays: 16)
        XCTAssertEqual(worsened(old: old, new: new),
                       ["Punteggio di salute: da 82 a 71", "Ultimo backup: 16 giorni fa (prima: 2 giorni fa)"])
    }

    // MARK: - Report vecchi

    private func reportName(_ iso: String) -> String {
        "OmniTools \u{2013} Stato del Mac \u{2013} \(iso).pdf"
    }

    func testPruneKeepsNewestAndIgnoresOtherFiles() {
        let valid = (1...30).map { reportName(String(format: "2026-11-%02d", $0)) }
        let strangers = [
            "altro.pdf",
            reportName("2026-1-1"),                                         // data scritta male
            "OmniTools \u{2013} Stato del Mac \u{2013} 2025-01-01 copia.pdf",   // copia del Finder
            "OmniTools \u{2013} Stato del Mac \u{2013} 2025-01-01.PDF",
            "OmniTools - Stato del Mac - 2025-01-01.pdf",                     // trattini corti
            "Note.txt",
        ]
        // Mescolati: prima i validi al contrario, poi gli estranei in mezzo.
        var names = Array(valid.reversed())
        for (i, s) in strangers.enumerated() { names.insert(s, at: min(names.count, i * 5)) }

        let out = MonthlyCheck.filesToPrune(names: names, keep: 24)
        XCTAssertEqual(out, Array(valid.prefix(6)))
        for s in strangers { XCTAssertFalse(out.contains(s), s) }
    }

    func testPruneKeepLimits() {
        let ten = (1...10).map { reportName(String(format: "2026-03-%02d", $0)) }
        XCTAssertEqual(MonthlyCheck.filesToPrune(names: ten, keep: 24), [])
        XCTAssertEqual(MonthlyCheck.filesToPrune(names: ten.reversed(), keep: 0), ten)
        XCTAssertEqual(MonthlyCheck.filesToPrune(names: ten, keep: -3), ten)
        XCTAssertEqual(MonthlyCheck.filesToPrune(names: [], keep: 24), [])
    }

    func testReportFileName() {
        XCTAssertTrue(MonthlyCheck.isReportFileName(reportName("2026-12-11")))
        XCTAssertFalse(MonthlyCheck.isReportFileName(reportName("2026-12-1")))
        XCTAssertFalse(MonthlyCheck.isReportFileName(reportName("2026/12/11")))
        XCTAssertFalse(MonthlyCheck.isReportFileName(reportName("２０２６-12-11")))   // cifre non ASCII
    }

    #if os(macOS)
    /// Il nome scritto dal report e quello riconosciuto dalla potatura devono restare uguali.
    func testMatchesHealthReportFileName() {
        XCTAssertTrue(MonthlyCheck.isReportFileName(HealthReport.fileName(now: date(2026, 12, 11))))
        XCTAssertTrue(MonthlyCheck.isReportFileName(HealthReport.fileName()))
    }
    #endif

    // MARK: - Quando rimandare

    func testShouldPostpone() {
        XCTAssertTrue(MonthlyCheck.shouldPostpone(pluggedIn: false, charge: 0.25, scanBusy: false))
        XCTAssertFalse(MonthlyCheck.shouldPostpone(pluggedIn: true, charge: 0.25, scanBusy: false))
        XCTAssertFalse(MonthlyCheck.shouldPostpone(pluggedIn: false, charge: nil, scanBusy: false))
        XCTAssertFalse(MonthlyCheck.shouldPostpone(pluggedIn: false, charge: 0.30, scanBusy: false))
        XCTAssertFalse(MonthlyCheck.shouldPostpone(pluggedIn: false, charge: 0.9, scanBusy: false))
        XCTAssertTrue(MonthlyCheck.shouldPostpone(pluggedIn: true, charge: 0.9, scanBusy: true))
        XCTAssertTrue(MonthlyCheck.shouldPostpone(pluggedIn: false, charge: nil, scanBusy: true))
    }
}
