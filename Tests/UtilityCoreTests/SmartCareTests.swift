import XCTest
@testable import UtilityCore

final class HealthScoreTests: XCTestCase {
    private let gb: Int64 = 1_000_000_000

    /// Un Mac in ordine: tutto noto e tutto a posto.
    private var healthy: HealthInputs {
        HealthInputs(diskFree: 400 * gb, diskTotal: 1000 * gb, backup: .days(1),
                     sip: .on, gatekeeper: .on, fileVault: .on, firewall: .on,
                     updatesBehind: 0, batteryCapacity: 0.95, reclaimableBytes: 200_000_000)
    }

    private func factor(_ score: HealthScore, _ area: HealthScore.Area) -> HealthScore.Factor? {
        score.factors.first { $0.area == area }
    }

    func testWeightsAddUpToOneHundred() {
        XCTAssertEqual(HealthScore.Area.allCases.reduce(0) { $0 + $1.maxPenalty }, 100)
    }

    func testHealthyMacIsExcellent() {
        let score = HealthScore.compute(healthy)
        XCTAssertEqual(score.score, 100)
        XCTAssertEqual(score.label, "Ottimo")
        XCTAssertTrue(score.issues.isEmpty)
        XCTAssertEqual(score.factors.count, HealthScore.Area.allCases.count)
        XCTAssertEqual(score.top(3).count, 3)
    }

    func testNothingKnownTakesNoPoints() {
        let score = HealthScore.compute(HealthInputs())
        XCTAssertEqual(score.score, 100)
        XCTAssertTrue(score.factors.isEmpty)
        XCTAssertTrue(score.top(3).isEmpty)
    }

    func testDiskThresholds() {
        func space(_ free: Int64) -> HealthScore.Factor? {
            factor(HealthScore.compute(HealthInputs(diskFree: free * gb, diskTotal: 1000 * gb)), .space)
        }
        XCTAssertEqual(space(200)?.penalty, 0)          // 20% esatto: a posto
        XCTAssertEqual(space(199)?.penalty, 8)
        XCTAssertEqual(space(199)?.severity, .warning)
        XCTAssertEqual(space(100)?.penalty, 8)          // 10% esatto: ancora solo avviso
        XCTAssertEqual(space(99)?.penalty, 22)
        XCTAssertEqual(space(99)?.severity, .critical)
        XCTAssertEqual(space(49)?.penalty, 30)
        XCTAssertEqual(space(0)?.penalty, 30)
        // Capienza sconosciuta o zero: nessun fattore (e nessuna divisione per zero).
        XCTAssertNil(factor(HealthScore.compute(HealthInputs(diskFree: 5, diskTotal: 0)), .space))
        XCTAssertNil(factor(HealthScore.compute(HealthInputs(diskFree: 5)), .space))
        // Spazio libero «negativo» o più grande del disco non rompe nulla.
        XCTAssertEqual(space(-5)?.penalty, 30)
        XCTAssertEqual(space(5000)?.penalty, 0)
    }

    func testBackupThresholds() {
        func backup(_ state: HealthInputs.Backup) -> HealthScore.Factor? {
            factor(HealthScore.compute(HealthInputs(backup: state)), .backup)
        }
        XCTAssertEqual(backup(.days(0))?.penalty, 0)
        XCTAssertEqual(backup(.days(7))?.penalty, 0)
        XCTAssertEqual(backup(.days(8))?.penalty, 10)
        XCTAssertEqual(backup(.days(8))?.severity, .warning)
        XCTAssertEqual(backup(.days(30))?.penalty, 10)
        XCTAssertEqual(backup(.days(31))?.penalty, 20)
        XCTAssertEqual(backup(.days(31))?.severity, .critical)
        XCTAssertEqual(backup(.notConfigured)?.penalty, 25)
        XCTAssertEqual(backup(.notConfigured)?.severity, .critical)
        XCTAssertEqual(backup(.dateUnknown)?.severity, .warning)
        XCTAssertEqual(backup(.days(-3))?.penalty, 0)   // orologio spostato: non è un problema
    }

    func testProtections() {
        func protection(_ inputs: HealthInputs) -> HealthScore.Factor? {
            factor(HealthScore.compute(inputs), .protection)
        }
        XCTAssertEqual(protection(HealthInputs(sip: .on, gatekeeper: .on, fileVault: .on, firewall: .on))?.penalty, 0)
        // Tutto spento: il massimo dell'area.
        let allOff = protection(HealthInputs(sip: .off, gatekeeper: .off, fileVault: .off, firewall: .off))
        XCTAssertEqual(allOff?.penalty, HealthScore.Area.protection.maxPenalty)
        XCTAssertEqual(allOff?.severity, .critical)
        // Solo il firewall: poca cosa.
        let firewall = protection(HealthInputs(sip: .on, gatekeeper: .on, fileVault: .on, firewall: .off))
        XCTAssertEqual(firewall?.penalty, 2)
        XCTAssertEqual(firewall?.severity, .info)
        XCTAssertTrue(firewall?.text.contains("firewall") ?? false)
        // FileVault spento è un avviso, non un problema grave.
        XCTAssertEqual(protection(HealthInputs(fileVault: .off))?.severity, .warning)
        // SIP personalizzato pesa la metà; FileVault in corso di attivazione non pesa.
        XCTAssertEqual(protection(HealthInputs(sip: .partial))?.penalty, 5)
        XCTAssertEqual(protection(HealthInputs(fileVault: .partial))?.penalty, 0)
        // Nessuna protezione letta: nessun fattore.
        XCTAssertNil(protection(HealthInputs()))
    }

    func testUpdatesBatteryAndReclaimable() {
        func penalty(_ inputs: HealthInputs, _ area: HealthScore.Area) -> Int? {
            factor(HealthScore.compute(inputs), area)?.penalty
        }
        XCTAssertEqual(penalty(HealthInputs(updatesBehind: 0), .updates), 0)
        XCTAssertEqual(penalty(HealthInputs(updatesBehind: 1), .updates), 3)
        XCTAssertEqual(penalty(HealthInputs(updatesBehind: 3), .updates), 6)
        XCTAssertEqual(penalty(HealthInputs(updatesBehind: 40), .updates), 10)
        XCTAssertNil(penalty(HealthInputs(), .updates))

        XCTAssertEqual(penalty(HealthInputs(batteryCapacity: 0.80), .battery), 0)
        XCTAssertEqual(penalty(HealthInputs(batteryCapacity: 0.79), .battery), 4)
        XCTAssertEqual(penalty(HealthInputs(batteryCapacity: 0.50), .battery), 6)
        XCTAssertNil(penalty(HealthInputs(), .battery))      // Mac da scrivania

        XCTAssertEqual(penalty(HealthInputs(reclaimableBytes: 0), .reclaimable), 0)
        XCTAssertEqual(penalty(HealthInputs(reclaimableBytes: 2 * gb), .reclaimable), 2)
        XCTAssertEqual(penalty(HealthInputs(reclaimableBytes: 80 * gb), .reclaimable), 4)
    }

    func testCriticalProblemCapsTheScore() {
        // Solo il disco quasi pieno: 100 - 22 = 78, ma con un problema grave non si supera 69.
        var inputs = healthy
        inputs.diskFree = 80 * gb
        let score = HealthScore.compute(inputs)
        XCTAssertEqual(score.score, HealthScore.criticalCap)
        XCTAssertEqual(score.label, "Da sistemare")
        XCTAssertEqual(score.issues.first?.area, .space)
    }

    func testWorstCaseStaysInRange() {
        let worst = HealthInputs(diskFree: 0, diskTotal: 1000 * gb, backup: .notConfigured,
                                 sip: .off, gatekeeper: .off, fileVault: .off, firewall: .off,
                                 updatesBehind: 99, batteryCapacity: 0.4, reclaimableBytes: 90 * gb)
        let score = HealthScore.compute(worst)
        XCTAssertEqual(score.score, 0)
        XCTAssertEqual(score.label, "Attenzione")
        XCTAssertEqual(score.issues.count, HealthScore.Area.allCases.count)
        // I più pesanti per primi.
        XCTAssertEqual(score.top(3).map(\.area), [.space, .backup, .protection])
        XCTAssertEqual(score.top(0).count, 0)
    }

    func testLabels() {
        XCTAssertEqual(HealthScore.level(for: 100).label, "Ottimo")
        XCTAssertEqual(HealthScore.level(for: 90).label, "Ottimo")
        XCTAssertEqual(HealthScore.level(for: 89).label, "Buono")
        XCTAssertEqual(HealthScore.level(for: 75).label, "Buono")
        XCTAssertEqual(HealthScore.level(for: 74).label, "Da sistemare")
        XCTAssertEqual(HealthScore.level(for: 50).label, "Da sistemare")
        XCTAssertEqual(HealthScore.level(for: 49).label, "Attenzione")
        XCTAssertEqual(HealthScore.level(for: 0).label, "Attenzione")
    }

    func testSmallWarningsKeepAGoodLabel() {
        var inputs = healthy
        inputs.backup = .days(10)       // -10
        inputs.updatesBehind = 2        // -3
        let score = HealthScore.compute(inputs)
        XCTAssertEqual(score.score, 87)
        XCTAssertEqual(score.label, "Buono")
        XCTAssertEqual(score.issues.map(\.area), [.backup, .updates])
    }
}

#if os(macOS)
final class SmartCareSelectionTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("omnitools-smartcare-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    @discardableResult
    private func write(_ relative: String, bytes: Int) throws -> URL {
        let url = dir.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: bytes).write(to: url)
        return url
    }

    private func dev(_ id: String, group: DevItem.Group = .caches, bytes: Int64 = 1000, suggested: Bool,
                     removal: DevItem.Removal) -> DevItem {
        DevItem(id: id, group: group, title: id, detail: "", bytes: bytes, lastUsed: nil,
                suggested: suggested, keepReason: nil, removal: removal)
    }

    private func finding(_ categoryID: String, _ path: String, bytes: Int64 = 1000,
                         info: CacheInfo? = nil) -> CleanupFinding {
        let category = CleanupCatalog.standard.first { $0.id == categoryID }!
        return CleanupFinding(category: category,
                              item: DiskItem(url: URL(fileURLWithPath: path), bytes: bytes, isDirectory: true),
                              info: info ?? CacheInfo("voce", what: "", effect: ""))
    }

    func testOnlySafeCategories() {
        let all = SmartCare.safeCategories()
        XCTAssertFalse(all.isEmpty)
        XCTAssertTrue(all.allSatisfy { $0.risk == .safe })
        let ids = Set(all.map(\.id))
        XCTAssertTrue(ids.contains("user-caches"))
        // Download, backup di iPhone e installatori sono file dell'utente: mai nella pulizia automatica.
        for personal in ["old-downloads", "ios-backups", "installed-installers", "sandbox-caches"] {
            XCTAssertFalse(ids.contains(personal), personal)
        }
        XCTAssertTrue(SmartCare.safeCategories(includeDeveloper: false).allSatisfy { !$0.forDevelopers })
    }

    func testSafeOnlyDropsEntriesToReview() {
        let safe = finding("user-caches", "/Users/prova/Library/Caches/com.esempio.app")
        let riskyEntry = finding("user-caches", "/Users/prova/Library/Caches/com.esempio.altro",
                                 info: CacheInfo("voce", what: "", effect: "", risk: .review))
        let riskyCategory = finding("old-downloads", "/Users/prova/Downloads/vecchio.zip")
        let never = finding("user-caches", "/Users/prova/Library/Caches/com.apple.cloudkit",
                            info: CacheInfo("iCloud", what: "", effect: "", neverPropose: true))
        let kept = SmartCare.safeOnly([safe, riskyEntry, riskyCategory, never])
        XCTAssertEqual(kept.map(\.id), [safe.id])
    }

    func testSafeCleanupOnDiskSkipsPersonalFolders() throws {
        try write("Library/Caches/com.esempio.app/dati.bin", bytes: 5000)
        try write("Library/Logs/esempio.log", bytes: 3000)
        try write("Downloads/vecchio.zip", bytes: 9000)
        try write("Documents/relazione.pdf", bytes: 9000)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -400 * 86_400)],
                                              ofItemAtPath: dir.appendingPathComponent("Downloads/vecchio.zip").path)
        let rules = SafetyPolicy(neverTouchPaths: [], neverTouchNames: [])
        let later = Date(timeIntervalSinceNow: 400 * 86_400)
        let found = SmartCare.safeCleanup(policy: rules, home: dir.path, now: later)
        let names = Set(found.map { $0.item.url.lastPathComponent })
        XCTAssertTrue(names.contains("com.esempio.app"), "\(names)")
        XCTAssertFalse(names.contains("vecchio.zip"))
        XCTAssertFalse(names.contains("relazione.pdf"))
        XCTAssertTrue(found.allSatisfy { $0.risk == .safe && $0.category.risk == .safe })
        // Niente fuori da Library: Download e Documenti non si toccano.
        XCTAssertTrue(found.allSatisfy { $0.item.url.path.contains("/Library/") })
    }

    func testDevPlanKeepsOnlySuggestedAndReversible() {
        let trashSuggested = dev("cestino-proposto", suggested: true, removal: .trash([URL(fileURLWithPath: "/Users/prova/lavoro/node_modules")]))
        let trashNotSuggested = dev("cestino-non-proposto", suggested: false, removal: .trash([URL(fileURLWithPath: "/Users/prova/lavoro/modello")]))
        let command = dev("comando", group: .simulators, suggested: true, removal: .commands([["/usr/bin/xcrun", "simctl", "delete", "X"]]))
        let terminal = dev("terminale", suggested: true, removal: .terminal("brew cleanup"))
        let commandNotSuggested = dev("comando-non-proposto", suggested: false, removal: .terminal("ollama rm x"))
        let empty = dev("vuoto", bytes: 0, suggested: true, removal: .trash([URL(fileURLWithPath: "/Users/prova/lavoro/vuoto")]))
        let noFiles = dev("senza-file", suggested: true, removal: .trash([]))

        let plan = SmartCare.devPlan([trashSuggested, trashNotSuggested, command, terminal,
                                      commandNotSuggested, empty, noFiles])
        XCTAssertEqual(plan.automatic.map(\.id), ["cestino-proposto"])
        XCTAssertTrue(plan.automatic.allSatisfy { $0.reversible && $0.suggested })
        // I comandi non si possono ripristinare: restano «da fare a mano».
        XCTAssertEqual(plan.manual.map(\.id), ["comando", "terminale"])
        XCTAssertTrue(plan.manual.allSatisfy { !$0.reversible })
    }

    func testDevPlanRespectsTheRules() {
        let home = "/Users/prova"
        let allowed = dev("libero", suggested: true, removal: .trash([URL(fileURLWithPath: home + "/Library/Caches/strumento")]))
        let protected = dev("protetto", suggested: true, removal: .trash([URL(fileURLWithPath: home + "/Documents")]))
        let plan = SmartCare.devPlan([allowed, protected], policy: SafetyPolicy.default, home: home)
        XCTAssertEqual(plan.automatic.map(\.id), ["libero"])
        XCTAssertTrue(plan.manual.isEmpty)
    }

    func testReportPlanHasNoCommandsAndNoDuplicates() {
        var report = SmartCareReport()
        report.cleanup = [
            finding("xcode-derived", "/Users/prova/Library/Developer/Xcode/DerivedData/App-abc", bytes: 300),
            finding("user-caches", "/Users/prova/Library/Caches/com.esempio.app", bytes: 500),
        ]
        let derived = dev("derived", group: .caches, bytes: 2000, suggested: true,
                          removal: .trash([URL(fileURLWithPath: "/Users/prova/Library/Developer/Xcode/DerivedData")]))
        let avd = dev("avd", group: .android, bytes: 4000, suggested: true,
                      removal: .trash([URL(fileURLWithPath: "/Users/prova/.android/avd/Pixel.avd"),
                                       URL(fileURLWithPath: "/Users/prova/.android/avd/Pixel.ini")]))
        let plan = SmartCare.devPlan([derived, avd, dev("comando", suggested: true, removal: .terminal("brew cleanup"))])
        report.devAutomatic = plan.automatic
        report.devManual = plan.manual

        let paths = Set(report.safeItems().map(\.url.path))
        // La cartella DerivedData contiene già il progetto: la voce interna non si conta due volte.
        XCTAssertEqual(paths, ["/Users/prova/Library/Developer/Xcode/DerivedData",
                               "/Users/prova/Library/Caches/com.esempio.app",
                               "/Users/prova/.android/avd/Pixel.avd", "/Users/prova/.android/avd/Pixel.ini"])
        XCTAssertEqual(report.safeBytes(), 2000 + 500 + 4000)
        XCTAssertEqual(report.devManual.map(\.id), ["comando"])
        // Con Android Studio aperto gli emulatori restano dove sono.
        XCTAssertEqual(report.safeBytes(excluding: [.android]), 2000 + 500)

        // Dopo la pulizia spariscono dall'elenco le voci spostate (anche quelle dentro una cartella spostata).
        report.remove(moved: [URL(fileURLWithPath: "/Users/prova/Library/Developer/Xcode/DerivedData")], bytes: 2000)
        XCTAssertEqual(report.cleanup.map { $0.item.url.lastPathComponent }, ["com.esempio.app"])
        XCTAssertEqual(report.devAutomatic.map(\.id), ["avd"])
        XCTAssertEqual(report.trashBytes, 2000)
    }

    func testDedupeDoesNotConfuseSimilarNames() {
        let a = DiskItem(url: URL(fileURLWithPath: "/Users/prova/lavoro/cache"), bytes: 10, isDirectory: true)
        let b = DiskItem(url: URL(fileURLWithPath: "/Users/prova/lavoro/cache-vecchia"), bytes: 20, isDirectory: true)
        let inside = DiskItem(url: URL(fileURLWithPath: "/Users/prova/lavoro/cache/dentro"), bytes: 5, isDirectory: true)
        let kept = SmartCare.dedupe([inside, a, b, a])
        XCTAssertEqual(Set(kept.map(\.url.path)), ["/Users/prova/lavoro/cache", "/Users/prova/lavoro/cache-vecchia"])
        XCTAssertEqual(kept.count, 2)
    }

    func testThirdPartyStartupItems() {
        func item(_ label: String, disabled: Bool) -> StartupItem {
            StartupItem(plist: URL(fileURLWithPath: "/Library/LaunchAgents/\(label).plist"), label: label,
                        program: "/usr/bin/true", scope: .allUsersAgent, runAtLoad: true, disabled: disabled)
        }
        let kept = SmartCare.thirdPartyStartup([item("com.apple.servizio", disabled: false),
                                                item("com.esempio.aiutante", disabled: false),
                                                item("com.esempio.spento", disabled: true)])
        XCTAssertEqual(kept.map(\.label), ["com.esempio.aiutante"])
    }

    func testOpenAppsUsingTheCaches() {
        let chrome = finding("user-caches", "/Users/prova/Library/Caches/Google",
                             info: CacheInfo("Chrome", what: "", effect: "", apps: ["com.google.Chrome"]))
        let other = finding("user-caches", "/Users/prova/Library/Caches/com.esempio.app",
                            info: CacheInfo("Esempio", what: "", effect: "", apps: ["com.esempio.app"]))
        XCTAssertEqual(SmartCare.openApps(using: [chrome, other, chrome],
                                          running: ["com.google.Chrome", "com.apple.finder"]),
                       ["com.google.Chrome"])
    }

    func testBackupState() {
        let now = Date()
        var report = BackupReport()
        XCTAssertEqual(SmartCare.backupState(report, now: now), .notConfigured)
        report.destinations = [.init(id: "1", name: "Disco", lastBackup: nil, bytesAvailable: nil, bytesUsed: nil)]
        XCTAssertEqual(SmartCare.backupState(report, now: now), .dateUnknown)
        report.lastBackup = now.addingTimeInterval(-9.5 * 86_400)
        XCTAssertEqual(SmartCare.backupState(report, now: now), .days(9))
        report.lastBackup = now.addingTimeInterval(3600)      // data nel futuro: mai giorni negativi
        XCTAssertEqual(SmartCare.backupState(report, now: now), .days(0))
    }

    func testProtectionsReadFromTheSystemFindings() {
        func f(_ level: SecurityFinding.Level, _ title: String) -> SecurityFinding {
            SecurityFinding(area: .system, level: level, title: title, detail: "", path: nil)
        }
        var inputs = HealthInputs()
        SmartCare.apply([
            f(.ok, "Protezione dell'integrità di sistema (SIP) attiva"),
            f(.suspicious, "Gatekeeper disattivato"),
            f(.warning, "FileVault non attivo"),
            f(.info, "Firewall non attivo"),
            f(.info, "Firewall non in modalità invisibile"),
            f(.ok, "Login automatico spento"),
        ], to: &inputs)
        XCTAssertEqual(inputs.sip, .on)
        XCTAssertEqual(inputs.gatekeeper, .off)
        XCTAssertEqual(inputs.fileVault, .off)
        XCTAssertEqual(inputs.firewall, .off)

        var second = HealthInputs()
        SmartCare.apply([
            f(.warning, "Protezione dell'integrità di sistema (SIP) con configurazione personalizzata"),
            f(.ok, "Gatekeeper attivo"),
            f(.info, "FileVault in corso di attivazione"),
            f(.ok, "Firewall attivo"),
            f(.ok, "Firewall in modalità invisibile"),
        ], to: &second)
        XCTAssertEqual(second.sip, .partial)
        XCTAssertEqual(second.gatekeeper, .on)
        XCTAssertEqual(second.fileVault, .partial)
        XCTAssertEqual(second.firewall, .on)

        // Stato di SIP non leggibile: resta sconosciuto, non «spento».
        var third = HealthInputs()
        SmartCare.apply([f(.warning, "Non è stato possibile leggere lo stato della protezione SIP")], to: &third)
        XCTAssertNil(third.sip)

        let lines = SmartCare.protectionLines([f(.ok, "Gatekeeper attivo"), f(.warning, "FileVault non attivo")])
        XCTAssertEqual(lines.first, "Protezioni di sistema a posto: 1 su 2")
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[1].contains("FileVault non attivo"))
    }
}
#endif
