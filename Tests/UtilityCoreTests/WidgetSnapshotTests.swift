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

    // MARK: - Riepilogo (campi aggiunti dopo)

    /// Calendario fisso: i test non dipendono dal fuso del Mac che li esegue.
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    /// 2026-12-15 12:00:00 UTC.
    private let mid = Date(timeIntervalSince1970: 1_797_336_000)

    func testDecodeOldSnapshotLeavesNewFieldsNil() {
        let json = #"{"backupConfigured":true,"date":"2026-12-11T10:00:00Z","freeBytes":1,"label":"Buono","lastBackupDate":"2026-12-10T10:00:00Z","score":82,"totalBytes":2}"#
        let s = WidgetSnapshot.decode(Data(json.utf8))
        XCTAssertNotNil(s)
        XCTAssertEqual(s?.score, 82)
        XCTAssertEqual(s?.backupConfigured, true)
        XCTAssertNil(s?.freedBytesThisMonth)
        XCTAssertNil(s?.freedMonthStart)
        XCTAssertNil(s?.cleanupFrequencyDays)
        XCTAssertNil(s?.nextCleanupDate)
        XCTAssertNil(s?.externalDisksCount)
        XCTAssertNil(s?.diskAlert)
    }

    func testRoundTripWithSummaryFields() throws {
        let s = WidgetSnapshot(date: base, score: 70, label: "Buono", freeBytes: 10, totalBytes: 20,
                               lastBackupDate: base.addingTimeInterval(-day), backupConfigured: true,
                               freedBytesThisMonth: 3_200_000_000, freedMonthStart: base.addingTimeInterval(-5 * day),
                               cleanupFrequencyDays: 7, nextCleanupDate: base.addingTimeInterval(2 * day),
                               externalDisksCount: 2,
                               diskAlert: WidgetSnapshot.DiskAlert(name: "Archivio", freeBytes: 50, totalBytes: 1_000))
        let decoded = WidgetSnapshot.decode(try WidgetSnapshot.encode(s))
        XCTAssertEqual(decoded, s)
        XCTAssertEqual(decoded?.diskAlert?.name, "Archivio")
    }

    func testFreedText() {
        let monthStart = Date(timeIntervalSince1970: 1_796_083_200)      // 2026-12-01 00:00 UTC
        let previousMonth = Date(timeIntervalSince1970: 1_793_491_200)   // 2026-11-01 00:00 UTC
        XCTAssertNil(WidgetSnapshot(date: mid, score: 80, label: "").freedText(now: mid, calendar: utc))
        let zero = WidgetSnapshot(date: mid, score: 80, label: "", freedBytesThisMonth: 0, freedMonthStart: monthStart)
        XCTAssertEqual(zero.freedText(now: mid, calendar: utc), "Niente liberato questo mese")
        let stale = WidgetSnapshot(date: mid, score: 80, label: "",
                                   freedBytesThisMonth: 5_000_000, freedMonthStart: previousMonth)
        XCTAssertEqual(stale.freedText(now: mid, calendar: utc), "Niente liberato questo mese")
        let noStart = WidgetSnapshot(date: mid, score: 80, label: "", freedBytesThisMonth: 5_000_000)
        XCTAssertEqual(noStart.freedText(now: mid, calendar: utc), "Niente liberato questo mese")
        let some = WidgetSnapshot(date: mid, score: 80, label: "",
                                  freedBytesThisMonth: 5_000_000, freedMonthStart: monthStart)
        XCTAssertTrue(some.freedText(now: mid, calendar: utc)?.hasPrefix("Liberati questo mese: ") == true)
    }

    func testCleanupText() {
        func text(_ frequency: Int?, _ next: Date?) -> String? {
            WidgetSnapshot(date: mid, score: 80, label: "", cleanupFrequencyDays: frequency, nextCleanupDate: next)
                .cleanupText(now: mid, calendar: utc)
        }
        XCTAssertNil(text(nil, nil))
        XCTAssertEqual(text(0, nil), "Pulizie programmate spente")
        XCTAssertEqual(text(0, mid.addingTimeInterval(day)), "Pulizie programmate spente")
        // Stesso giorno anche se più tardi; domani anche se mancano meno di 24 ore.
        XCTAssertEqual(text(7, mid.addingTimeInterval(6 * 3600)), "Prossima pulizia: oggi (ogni settimana)")
        XCTAssertEqual(text(7, mid.addingTimeInterval(13 * 3600)), "Prossima pulizia: domani (ogni settimana)")
        XCTAssertEqual(text(7, mid.addingTimeInterval(5 * day)), "Prossima pulizia: tra 5 giorni (ogni settimana)")
        XCTAssertEqual(text(30, mid.addingTimeInterval(20 * day)), "Prossima pulizia: tra 20 giorni (ogni mese)")
        XCTAssertEqual(text(14, mid.addingTimeInterval(3 * day)), "Prossima pulizia: tra 3 giorni")
        XCTAssertEqual(text(7, mid.addingTimeInterval(-day)), "Prossima pulizia: appena possibile")
        XCTAssertEqual(text(7, nil), "Prossima pulizia: a breve")
    }

    func testDisksText() {
        func text(_ count: Int?) -> String? {
            WidgetSnapshot(date: mid, score: 80, label: "", externalDisksCount: count).disksText()
        }
        XCTAssertNil(text(nil))
        XCTAssertEqual(text(0), "Nessun disco esterno collegato")
        XCTAssertEqual(text(1), "1 disco esterno collegato")
        XCTAssertEqual(text(3), "3 dischi esterni collegati")
    }

    func testDiskAlertText() {
        XCTAssertNil(WidgetSnapshot(date: mid, score: 80, label: "").diskAlertText())
        let s = WidgetSnapshot(date: mid, score: 80, label: "",
                               diskAlert: WidgetSnapshot.DiskAlert(name: "Archivio", freeBytes: 7_000_000, totalBytes: 100_000_000))
        XCTAssertTrue(s.diskAlertText()?.hasPrefix("«Archivio» quasi pieno: restano ") == true)
    }

    func testCalendarDaysAndSameMonth() {
        XCTAssertEqual(WidgetSnapshot.calendarDays(from: mid, to: mid.addingTimeInterval(-13 * 3600), calendar: utc), -1)
        XCTAssertEqual(WidgetSnapshot.calendarDays(from: mid, to: mid, calendar: utc), 0)
        XCTAssertTrue(WidgetSnapshot.sameMonth(mid, Date(timeIntervalSince1970: 1_796_083_200), calendar: utc))
        // Stesso mese, anno diverso: no.
        XCTAssertFalse(WidgetSnapshot.sameMonth(mid, mid.addingTimeInterval(-365 * day), calendar: utc))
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
