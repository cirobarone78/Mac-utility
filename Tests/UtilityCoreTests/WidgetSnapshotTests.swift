import XCTest
@testable import UtilityCore

final class WidgetSnapshotTests: XCTestCase {
    /// Secondi interi: il JSON salva le date in ISO 8601 senza frazioni.
    private let base = Date(timeIntervalSince1970: 1_797_000_000)
    private let day: TimeInterval = 86_400

    // MARK: - JSON

    func testRoundTrip() throws {
        let s = WidgetSnapshot(date: base, score: 82, label: "Buono", freeBytes: 80_000_000_000,
                               totalBytes: 500_000_000_000, lastBackupDate: base.addingTimeInterval(-2 * day),
                               backupConfigured: true)
        let data = try WidgetSnapshot.encode(s)
        XCTAssertEqual(WidgetSnapshot.decode(data), s)
    }

    func testRoundTripWithoutOptionalValues() throws {
        let s = WidgetSnapshot(date: base, score: 40, label: "Attenzione")
        XCTAssertEqual(WidgetSnapshot.decode(try WidgetSnapshot.encode(s)), s)
    }

    func testDecodeRejectsGarbage() {
        XCTAssertNil(WidgetSnapshot.decode(Data()))
        XCTAssertNil(WidgetSnapshot.decode(Data("{".utf8)))
        XCTAssertNil(WidgetSnapshot.decode(Data(#"{"score":80}"#.utf8)))
    }

    func testDecodeIgnoresUnknownKeys() {
        let json = #"{"date":"2026-12-11T10:00:00Z","score":91,"label":"Ottimo","nuovo":true}"#
        let s = WidgetSnapshot.decode(Data(json.utf8))
        XCTAssertEqual(s?.score, 91)
        XCTAssertNil(s?.freeBytes)
        XCTAssertNil(s?.backupConfigured)
    }

    func testRingFractionIsClamped() {
        XCTAssertEqual(WidgetSnapshot(date: base, score: 75, label: "").ringFraction, 0.75, accuracy: 1e-9)
        XCTAssertEqual(WidgetSnapshot(date: base, score: 130, label: "").ringFraction, 1)
        XCTAssertEqual(WidgetSnapshot(date: base, score: -5, label: "").ringFraction, 0)
    }

    // MARK: - Gruppo di app

    func testValidGroupID() {
        XCTAssertEqual(WidgetSnapshot.validGroupID("ABCDE12345.group.app.omnitools"),
                       "ABCDE12345.group.app.omnitools")
        XCTAssertEqual(WidgetSnapshot.validGroupID("  ABCDE12345.group.app.omnitools\n"),
                       "ABCDE12345.group.app.omnitools")
    }

    func testInvalidGroupIDs() {
        // Variabile non sostituita (build senza Xcode), prefisso vuoto (firma senza Team), senza prefisso.
        XCTAssertNil(WidgetSnapshot.validGroupID(nil))
        XCTAssertNil(WidgetSnapshot.validGroupID(""))
        XCTAssertNil(WidgetSnapshot.validGroupID("$(TeamIdentifierPrefix)group.app.omnitools"))
        XCTAssertNil(WidgetSnapshot.validGroupID(".group.app.omnitools"))
        XCTAssertNil(WidgetSnapshot.validGroupID("group.app.omnitools"))
        XCTAssertNil(WidgetSnapshot.validGroupID("abcde12345.group.app.omnitools"))   // minuscole
        XCTAssertNil(WidgetSnapshot.validGroupID("ABCDE1234.group.app.omnitools"))    // 9 caratteri
        XCTAssertNil(WidgetSnapshot.validGroupID("ABCDE12345.app.omnitools"))         // manca «group»
        XCTAssertNil(WidgetSnapshot.validGroupID("ABCDE12345.group."))
    }

    func testGroupIDFromBundleWithoutKey() {
        // Il bundle dei test non ha la chiave OmniAppGroup: niente gruppo, niente errori.
        XCTAssertNil(WidgetSnapshot.groupID(in: Bundle(for: WidgetSnapshotTests.self)))
    }

    // Niente test di scrittura nel contenitore: il processo dei test non ha il gruppo di app, e su
    // macOS 15+ accedere al contenitore di un gruppo altrui può far comparire una richiesta di permesso.

    // MARK: - Testi

    func testDaysAgoText() {
        XCTAssertEqual(WidgetSnapshot.daysAgoText(0), "oggi")
        XCTAssertEqual(WidgetSnapshot.daysAgoText(-3), "oggi")
        XCTAssertEqual(WidgetSnapshot.daysAgoText(1), "ieri")
        XCTAssertEqual(WidgetSnapshot.daysAgoText(12), "12 giorni fa")
    }

    func testWholeDaysLikeBackupTile() {
        XCTAssertEqual(WidgetSnapshot.wholeDays(from: base, to: base.addingTimeInterval(23 * 3600)), 0)
        XCTAssertEqual(WidgetSnapshot.wholeDays(from: base, to: base.addingTimeInterval(day)), 1)
        // Data nel futuro (orologio spostato): mai negativo.
        XCTAssertEqual(WidgetSnapshot.wholeDays(from: base.addingTimeInterval(day), to: base), 0)
    }

    func testBackupText() {
        let now = base
        XCTAssertEqual(WidgetSnapshot(date: now, score: 80, label: "").backupText(now: now),
                       "Backup non controllato")
        XCTAssertEqual(WidgetSnapshot(date: now, score: 80, label: "", backupConfigured: false).backupText(now: now),
                       "Backup non configurato")
        XCTAssertEqual(WidgetSnapshot(date: now, score: 80, label: "", backupConfigured: true).backupText(now: now),
                       "Ultimo backup: data sconosciuta")
        let old = WidgetSnapshot(date: now, score: 80, label: "",
                                 lastBackupDate: now.addingTimeInterval(-3 * day), backupConfigured: true)
        XCTAssertEqual(old.backupText(now: now), "Ultimo backup: 3 giorni fa")
        // Il widget ricalcola a ogni ora: due giorni dopo l'analisi il backup è più vecchio.
        XCTAssertEqual(old.backupText(now: now.addingTimeInterval(2 * day)), "Ultimo backup: 5 giorni fa")
    }

    func testBackupNeedsAttention() {
        let now = base
        XCTAssertFalse(WidgetSnapshot(date: now, score: 80, label: "").backupNeedsAttention(now: now))
        XCTAssertTrue(WidgetSnapshot(date: now, score: 80, label: "", backupConfigured: false)
            .backupNeedsAttention(now: now))
        let recent = WidgetSnapshot(date: now, score: 80, label: "",
                                    lastBackupDate: now.addingTimeInterval(-2 * day), backupConfigured: true)
        XCTAssertFalse(recent.backupNeedsAttention(now: now))
        XCTAssertTrue(recent.backupNeedsAttention(now: now.addingTimeInterval(7 * day)))
    }

    func testAnalysisText() {
        let s = WidgetSnapshot(date: base, score: 80, label: "")
        XCTAssertEqual(s.analysisText(now: base.addingTimeInterval(3600)), "Analisi di oggi")
        XCTAssertEqual(s.analysisText(now: base.addingTimeInterval(day + 60)), "Analisi di ieri")
        XCTAssertEqual(s.analysisText(now: base.addingTimeInterval(4 * day)), "Analisi di 4 giorni fa")
    }

    // MARK: - Da un'analisi completa

    func testFromHealthSnapshot() {
        let health = HealthSnapshot(date: base, score: 92, diskFree: 1_000, diskTotal: 5_000,
                                    backupConfigured: true, backupDays: 1)
        let last = base.addingTimeInterval(-day)
        let s = WidgetSnapshot(health: health, lastBackup: last)
        XCTAssertEqual(s.date, base)
        XCTAssertEqual(s.score, 92)
        XCTAssertEqual(s.label, "Ottimo")
        XCTAssertEqual(s.freeBytes, 1_000)
        XCTAssertEqual(s.totalBytes, 5_000)
        XCTAssertEqual(s.lastBackupDate, last)
        XCTAssertEqual(s.backupConfigured, true)
    }

    func testFromHealthSnapshotDropsBackupDateWhenNotConfigured() {
        let notConfigured = HealthSnapshot(date: base, score: 60, backupConfigured: false)
        let s = WidgetSnapshot(health: notConfigured, lastBackup: base)
        XCTAssertNil(s.lastBackupDate)
        XCTAssertEqual(s.backupConfigured, false)
        XCTAssertEqual(s.label, "Da sistemare")

        let unchecked = HealthSnapshot(date: base, score: 40)
        let u = WidgetSnapshot(health: unchecked, lastBackup: base)
        XCTAssertNil(u.lastBackupDate)
        XCTAssertNil(u.backupConfigured)
        XCTAssertEqual(u.label, "Attenzione")
    }
}
