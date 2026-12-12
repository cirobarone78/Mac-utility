#if os(macOS)
import XCTest
@testable import UtilityCore

final class HealthReportTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_797_000_000)   // dicembre 2026

    private func lines(_ r: HealthReport, _ title: String) -> [HealthReport.Line] {
        r.sections.first { $0.title == title }?.lines ?? []
    }

    func testFileName() {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        XCTAssertEqual(HealthReport.fileName(now: now), "OmniTools – Stato del Mac – \(f.string(from: now)).pdf")
    }

    func testAlwaysEightSectionsInFixedOrder() {
        let r = HealthReport.build(from: SmartCareReport(), macOSVersion: "15.0", now: now)
        XCTAssertEqual(r.sections.map(\.title), HealthReport.sectionTitles)
        XCTAssertEqual(r.sections.count, 8)
    }

    func testScoreIsFirstLine() {
        let report = SmartCareReport()
        let r = HealthReport.build(from: report, macOSVersion: "15.0", now: now)
        XCTAssertTrue(r.sections[0].lines[0].text.contains("\(report.health.score) su 100"))
    }

    func testBackupStates() {
        var report = SmartCareReport()
        report.backup = BackupReport()
        var backup = lines(HealthReport.build(from: report, now: now), "Backup (Time Machine)")
        XCTAssertEqual(backup.first?.tone, .critical)
        XCTAssertTrue(backup.first?.text.contains("non è configurato") ?? false)

        var b = BackupReport()
        b.destinations = [.init(id: "1", name: "Disco", lastBackup: now.addingTimeInterval(-2 * 86_400),
                                bytesAvailable: nil, bytesUsed: nil)]
        b.lastBackup = now.addingTimeInterval(-2 * 86_400)
        report.backup = b
        backup = lines(HealthReport.build(from: report, now: now), "Backup (Time Machine)")
        XCTAssertEqual(backup.first?.text, "Ultimo backup: 2 giorni fa")
        XCTAssertEqual(backup.first?.tone, .good)
    }

    func testUpdates() {
        var report = SmartCareReport()
        XCTAssertTrue(lines(HealthReport.build(from: report, now: now), "Aggiornamenti delle app")
            .first?.text.hasPrefix("Non controllato") ?? false)
        report.updatesChecked = true
        report.updates = (1...20).map { "App\($0)" }
        let line = lines(HealthReport.build(from: report, now: now), "Aggiornamenti delle app").first
        XCTAssertTrue(line?.text.hasPrefix("20 app da aggiornare: App1, ") ?? false)
        XCTAssertTrue(line?.text.hasSuffix("App15 e altre 5") ?? false)
        XCTAssertEqual(line?.tone, .warning)
    }

    func testBattery() {
        var report = SmartCareReport()
        report.battery = BatteryHealth()
        XCTAssertEqual(lines(HealthReport.build(from: report, now: now), "Batteria").first?.text,
                       "Nessuna batteria (Mac da scrivania).")
        var b = BatteryHealth()
        b.present = true
        b.maxCapacity = 0.74
        report.battery = b
        let first = lines(HealthReport.build(from: report, now: now), "Batteria").first
        XCTAssertEqual(first?.text, "Capacità massima: 74% rispetto a nuova")
        XCTAssertEqual(first?.tone, .warning)
    }

    func testNoUserPathsLeak() {
        var report = SmartCareReport()
        report.startup = [StartupItem(plist: URL(fileURLWithPath: "/Users/mario/Library/LaunchAgents/x.plist"),
                                      label: "com.esempio.agente", program: "/Users/mario/strano",
                                      arguments: ["/Users/mario/strano", "--segreto"],
                                      scope: .user, runAtLoad: true, disabled: false)]
        report.protections = [SecurityFinding(area: .system, level: .warning, title: "Prova",
                                              detail: "Trovato in /Users/mario/Documenti", path: nil)]
        let text = HealthReport.build(from: report, now: now).plainText
        XCTAssertTrue(text.contains("com.esempio.agente"))
        XCTAssertFalse(text.contains("/Users"))
        XCTAssertFalse(text.contains("mario"))
        XCTAssertFalse(text.contains("--segreto"))
    }

    // MARK: - Confronto con un'analisi precedente

    func testComparisonKeepsEightSections() throws {
        let report = SmartCareReport()
        let current = report.health.score
        let previous = HealthSnapshot(date: now.addingTimeInterval(-30 * 86_400), score: current - 10, startupCount: 5)
        let r = HealthReport.build(from: report, previous: previous, macOSVersion: "15.0", now: now)
        XCTAssertEqual(r.sections.count, 8)
        XCTAssertEqual(r.sections.map(\.title), HealthReport.sectionTitles)
        let comparison = try XCTUnwrap(r.comparison)
        XCTAssertTrue(comparison.title.contains(HealthReport.longDate(previous.date)))
        XCTAssertEqual(r.displaySections.count, 9)
        XCTAssertEqual(r.displaySections[0].title, HealthReport.sectionTitles[0])
        XCTAssertEqual(r.displaySections[1], comparison)
        XCTAssertTrue(r.plainText.contains("Punteggio di salute: da \(current - 10) a \(current)"))
        XCTAssertTrue(r.plainText.contains("Programmi che partono da soli (non di Apple): 0 (prima: 5)"))
        XCTAssertEqual(comparison.lines.first(where: { $0.text.hasPrefix("Punteggio") })?.tone, .good)
    }

    func testComparisonWithNothingChanged() throws {
        let report = SmartCareReport()
        let previous = HealthSnapshot(from: report)
        let r = HealthReport.build(from: report, previous: previous, now: now)
        let comparison = try XCTUnwrap(r.comparison)
        XCTAssertEqual(comparison.lines.count, 2)
        XCTAssertEqual(comparison.lines.last?.text, "Niente di cambiato rispetto a quell'analisi.")
        XCTAssertEqual(comparison.lines.last?.tone, .good)
    }

    func testNoComparisonWithoutPrevious() {
        let r = HealthReport.build(from: SmartCareReport(), now: now)
        XCTAssertNil(r.comparison)
        XCTAssertEqual(r.displaySections, r.sections)
    }
}
#endif
