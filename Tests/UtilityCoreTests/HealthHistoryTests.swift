#if os(macOS)
import XCTest
@testable import UtilityCore

final class HealthHistoryTests: XCTestCase {
    private var temp: URL!
    /// 14:40 UTC: aggiungendo giorni interi si resta lontani dalla mezzanotte.
    private let base = Date(timeIntervalSince1970: 1_797_000_000)
    private let day: TimeInterval = 86_400

    /// Calendario fisso: le mezzanotte non dipendono dal fuso del Mac che fa girare i test.
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    override func setUpWithError() throws {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent("omnitools-health-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: temp)
    }

    private var storeURL: URL { temp.appendingPathComponent("storico-salute.json") }

    private func snap(daysAgo: Double, score: Int = 70) -> HealthSnapshot {
        HealthSnapshot(date: base.addingTimeInterval(-daysAgo * day), score: score)
    }

    // MARK: - Snapshot

    func testCodableRoundTrip() throws {
        let s = HealthSnapshot(date: base, score: 82, diskFree: 80_000_000_000, diskTotal: 500_000_000_000,
                               reclaimableBytes: 3_200_000_000, trashBytes: 500_000_000,
                               backupConfigured: true, backupDays: 2, protectionsOK: 6, protectionsTotal: 7,
                               updatesChecked: true, updatesCount: 2, batteryCapacity: 0.86, batteryCycles: 180,
                               startupCount: 8)
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        let back = try d.decode(HealthSnapshot.self, from: e.encode(s))
        XCTAssertEqual(back, s)
        XCTAssertEqual(back.id, base)
    }

    func testSnapshotFromReport() {
        var report = SmartCareReport()
        report.date = base.addingTimeInterval(0.75)
        report.trashBytes = 2_000_000_000
        report.startup = (1...3).map { i in
            StartupItem(plist: URL(fileURLWithPath: "/Library/LaunchAgents/prova\(i).plist"), label: "prova\(i)",
                        program: "/usr/local/bin/prova\(i)", scope: .allUsersAgent, runAtLoad: true, disabled: false)
        }
        report.protections = (1...7).map { i in
            SecurityFinding(area: .system, level: i <= 5 ? .ok : .warning, title: "Prova \(i)",
                            detail: "", path: nil)
        }
        report.backup = BackupReport()
        report.updatesChecked = false
        report.updates = ["Una", "Due"]

        let s = HealthSnapshot(from: report)
        XCTAssertEqual(s.date, base)                   // arrotondata al secondo
        XCTAssertEqual(s.score, report.health.score)
        XCTAssertEqual(s.trashBytes, 2_000_000_000)
        XCTAssertEqual(s.startupCount, 3)
        XCTAssertEqual(s.protectionsOK, 5)
        XCTAssertEqual(s.protectionsTotal, 7)
        XCTAssertEqual(s.backupConfigured, false)
        XCTAssertNil(s.backupDays)
        XCTAssertFalse(s.updatesChecked)
        XCTAssertEqual(s.updatesCount, 0)
        XCTAssertNil(s.batteryCapacity)
        XCTAssertNil(s.batteryCycles)
        XCTAssertEqual(s.reclaimableBytes, 0)

        // Niente controllato: i dati facoltativi restano nil.
        let empty = HealthSnapshot(from: SmartCareReport())
        XCTAssertNil(empty.backupConfigured)
        XCTAssertNil(empty.protectionsOK)
        XCTAssertNil(empty.protectionsTotal)
    }

    // MARK: - Storico

    func testRecordSameDayKeepsLast() {
        HealthHistory.record(HealthSnapshot(date: base, score: 60), to: storeURL, calendar: utc)
        HealthHistory.record(HealthSnapshot(date: base.addingTimeInterval(3_600), score: 75), to: storeURL, calendar: utc)
        let list = HealthHistory.load(from: storeURL)
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list.first?.score, 75)
    }

    func testRecordPrunesToMaxCount() {
        for i in 0..<121 {
            HealthHistory.record(HealthSnapshot(date: base.addingTimeInterval(Double(i) * day), score: i),
                                 to: storeURL, calendar: utc, maxCount: 120)
        }
        let list = HealthHistory.load(from: storeURL)
        XCTAssertEqual(list.count, 120)
        XCTAssertEqual(list.first?.date, base.addingTimeInterval(day))         // sparita la più vecchia
        XCTAssertEqual(list.last?.date, base.addingTimeInterval(120 * day))
    }

    func testPruneKeepsMostRecent() {
        let list = [snap(daysAgo: 1), snap(daysAgo: 3), snap(daysAgo: 2)]
        XCTAssertEqual(HealthHistory.prune(list, maxCount: 2).map(\.date), [snap(daysAgo: 2).date, snap(daysAgo: 1).date])
        XCTAssertEqual(HealthHistory.prune(list, maxCount: 0), [])
    }

    func testRecordWritesTightPermissionsAndLoads() throws {
        let s = HealthSnapshot(date: base, score: 88, trashBytes: 1_000)
        HealthHistory.record(s, to: storeURL, calendar: utc)
        let mode = (try FileManager.default.attributesOfItem(atPath: storeURL.path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(mode, 0o600)
        XCTAssertEqual(HealthHistory.load(from: storeURL), [s])
    }

    func testLoadMissingOrCorruptIsEmpty() throws {
        XCTAssertEqual(HealthHistory.load(from: storeURL), [])
        try Data("non è JSON".utf8).write(to: storeURL)
        XCTAssertEqual(HealthHistory.load(from: storeURL), [])
    }

    func testLoadSortsByDate() {
        HealthHistory.save([snap(daysAgo: 1), snap(daysAgo: 5)], to: storeURL)
        XCTAssertEqual(HealthHistory.load(from: storeURL).map(\.date), [snap(daysAgo: 5).date, snap(daysAgo: 1).date])
    }

    // MARK: - Termine di paragone

    func testBaselinePicksClosestToThirtyDays() {
        let list = [snap(daysAgo: 45), snap(daysAgo: 29), snap(daysAgo: 5)]
        XCTAssertEqual(HealthHistory.baseline(in: list, before: base)?.date, snap(daysAgo: 29).date)

        // Stessa distanza (un giorno): vince la più recente.
        let tie = [snap(daysAgo: 31), snap(daysAgo: 29)]
        XCTAssertEqual(HealthHistory.baseline(in: tie, before: base)?.date, snap(daysAgo: 29).date)
        XCTAssertEqual(HealthHistory.baseline(in: Array(tie.reversed()), before: base)?.date, snap(daysAgo: 29).date)
    }

    func testBaselineFallbacks() {
        XCTAssertEqual(HealthHistory.baseline(in: [snap(daysAgo: 5)], before: base)?.date, snap(daysAgo: 5).date)
        XCTAssertNil(HealthHistory.baseline(in: [], before: base))
        XCTAssertNil(HealthHistory.baseline(in: [snap(daysAgo: 0)], before: base))     // solo quella corrente
    }

    // MARK: - Confronto

    func testCompareDiskThreshold() {
        let old = HealthSnapshot(date: base, score: 70, diskFree: 80_000_000_000)
        let small = HealthSnapshot(date: base, score: 70, diskFree: 80_500_000_000)
        XCTAssertTrue(HealthComparison.compare(old: old, new: small).isEmpty)

        let more = HealthSnapshot(date: base, score: 70, diskFree: 82_000_000_000)
        let changes = HealthComparison.compare(old: old, new: more)
        XCTAssertEqual(changes.map(\.metric), [.diskFree])
        XCTAssertEqual(changes.first?.direction, .better)
        XCTAssertTrue(changes.first?.text.contains("in più") ?? false)
        XCTAssertEqual(changes.first?.increased, true)

        let less = HealthComparison.compare(old: more, new: old)
        XCTAssertEqual(less.first?.direction, .worse)
        XCTAssertTrue(less.first?.text.contains("in meno") ?? false)
    }

    func testCompareBattery() {
        let a = HealthSnapshot(date: base, score: 70, batteryCapacity: 0.855)
        let b = HealthSnapshot(date: base, score: 70, batteryCapacity: 0.86)
        XCTAssertTrue(HealthComparison.compare(old: a, new: b).isEmpty)

        let c = HealthSnapshot(date: base, score: 70, batteryCapacity: 0.80)
        let changes = HealthComparison.compare(old: b, new: c)
        XCTAssertEqual(changes.map(\.metric), [.batteryCapacity])
        XCTAssertEqual(changes.first?.direction, .worse)
        XCTAssertEqual(changes.first?.text, "Capacità della batteria: 80% (prima: 86%)")
    }

    func testCompareBackup() {
        let none = HealthSnapshot(date: base, score: 70, backupConfigured: false)
        let yesterday = HealthSnapshot(date: base, score: 70, backupConfigured: true, backupDays: 1)
        let changes = HealthComparison.compare(old: none, new: yesterday)
        XCTAssertEqual(changes.map(\.metric), [.backup])
        XCTAssertEqual(changes.first?.direction, .better)
        XCTAssertTrue(changes.first?.text.contains("ora è configurato") ?? false)

        let three = HealthSnapshot(date: base, score: 70, backupConfigured: true, backupDays: 3)
        let four = HealthSnapshot(date: base, score: 70, backupConfigured: true, backupDays: 4)
        XCTAssertTrue(HealthComparison.compare(old: three, new: four).isEmpty)

        let twelve = HealthSnapshot(date: base, score: 70, backupConfigured: true, backupDays: 12)
        let two = HealthSnapshot(date: base, score: 70, backupConfigured: true, backupDays: 2)
        let recent = HealthComparison.compare(old: twelve, new: two)
        XCTAssertEqual(recent.first?.text, "Ultimo backup: 2 giorni fa (prima: 12 giorni fa)")
        XCTAssertEqual(recent.first?.direction, .better)

        // Non controllato da una delle due parti: nessuna voce.
        let unknown = HealthSnapshot(date: base, score: 70)
        XCTAssertTrue(HealthComparison.compare(old: unknown, new: yesterday).isEmpty)
    }

    func testCompareUpdatesOnlyWhenCheckedBothTimes() {
        let unchecked = HealthSnapshot(date: base, score: 70, updatesChecked: false, updatesCount: 0)
        let checked = HealthSnapshot(date: base, score: 70, updatesChecked: true, updatesCount: 7)
        XCTAssertTrue(HealthComparison.compare(old: unchecked, new: checked).isEmpty)

        let fewer = HealthSnapshot(date: base, score: 70, updatesChecked: true, updatesCount: 2)
        let changes = HealthComparison.compare(old: checked, new: fewer)
        XCTAssertEqual(changes.first?.text, "App da aggiornare: 2 (prima: 7)")
        XCTAssertEqual(changes.first?.direction, .better)
        XCTAssertEqual(changes.first?.increased, false)
    }

    func testCompareOrderAndCycles() {
        let old = HealthSnapshot(date: base, score: 72, batteryCycles: 180, startupCount: 5)
        let new = HealthSnapshot(date: base, score: 85, batteryCycles: 192, startupCount: 8)
        let changes = HealthComparison.compare(old: old, new: new)
        XCTAssertEqual(changes.map(\.metric), [.score, .startup, .batteryCycles])
        XCTAssertEqual(changes.map(\.direction), [.better, .worse, .same])
        XCTAssertEqual(changes[0].text, "Punteggio di salute: da 72 a 85")
        XCTAssertEqual(changes[1].text, "Programmi che partono da soli (non di Apple): 8 (prima: 5)")
        XCTAssertEqual(changes[2].text, "Cicli di carica: 192 (prima: 180)")

        let fewCycles = HealthSnapshot(date: base, score: 72, batteryCycles: 185, startupCount: 5)
        XCTAssertTrue(HealthComparison.compare(old: old, new: fewCycles).isEmpty)
    }

    func testCompareSpaceThresholds() {
        let old = HealthSnapshot(date: base, score: 70, reclaimableBytes: 8_900_000_000, trashBytes: 500_000_000)
        let near = HealthSnapshot(date: base, score: 70, reclaimableBytes: 8_500_000_000, trashBytes: 900_000_000)
        XCTAssertTrue(HealthComparison.compare(old: old, new: near).isEmpty)

        let new = HealthSnapshot(date: base, score: 70, reclaimableBytes: 3_200_000_000, trashBytes: 4_100_000_000)
        let changes = HealthComparison.compare(old: old, new: new)
        XCTAssertEqual(changes.map(\.metric), [.reclaimable, .trash])
        XCTAssertEqual(changes.map(\.direction), [.better, .worse])
    }

    func testCompareIdenticalIsEmpty() {
        let s = HealthSnapshot(date: base, score: 80, diskFree: 1, diskTotal: 2, backupConfigured: true, backupDays: 1,
                               protectionsOK: 6, protectionsTotal: 7, updatesChecked: true, updatesCount: 1,
                               batteryCapacity: 0.9, batteryCycles: 10, startupCount: 4)
        XCTAssertTrue(HealthComparison.compare(old: s, new: s).isEmpty)
    }
}
#endif
