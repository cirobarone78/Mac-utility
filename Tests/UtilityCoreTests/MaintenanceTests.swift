#if os(macOS)
import XCTest
@testable import UtilityCore

final class StartupActionTests: XCTestCase {
    private func item(_ label: String, plist: String, scope: StartupItem.Scope) -> StartupItem {
        StartupItem(plist: URL(fileURLWithPath: plist), label: label, program: "/usr/bin/true",
                    scope: scope, runAtLoad: true, disabled: false)
    }

    func testValidLabels() {
        XCTAssertTrue(StartupItems.isValidLabel("com.google.keystone.agent"))
        XCTAssertTrue(StartupItems.isValidLabel("homebrew.mxcl.postgresql_16"))
        XCTAssertTrue(StartupItems.isValidLabel("A-b_c.9"))
    }

    func testInvalidLabels() {
        XCTAssertFalse(StartupItems.isValidLabel(""))
        XCTAssertFalse(StartupItems.isValidLabel("com.example agent"))
        XCTAssertFalse(StartupItems.isValidLabel("com.example;rm"))
        XCTAssertFalse(StartupItems.isValidLabel("com.example/agent"))
        XCTAssertFalse(StartupItems.isValidLabel("$(id)"))
        XCTAssertFalse(StartupItems.isValidLabel("com.example\""))
        XCTAssertFalse(StartupItems.isValidLabel("com.example'"))
        // Un «a capo» finale passerebbe con la regex ^…$: qui no.
        XCTAssertFalse(StartupItems.isValidLabel("com.example\n"))
        XCTAssertFalse(StartupItems.isValidLabel("com.example\nrm"))
        // Lettere e cifre di altri alfabeti.
        XCTAssertFalse(StartupItems.isValidLabel("com.esempio.caffè"))
        XCTAssertFalse(StartupItems.isValidLabel("com.example.\u{0663}"))
        XCTAssertFalse(StartupItems.isValidLabel(String(repeating: "a", count: 256)))
    }

    func testSystemPlistPath() {
        XCTAssertTrue(StartupItems.isValidSystemPlistPath("/Library/LaunchDaemons/com.example.daemon.plist"))
        XCTAssertTrue(StartupItems.isValidSystemPlistPath("/Library/LaunchAgents/com.example.agent.plist"))
        XCTAssertFalse(StartupItems.isValidSystemPlistPath("/Library/LaunchDaemons/com example.plist"))
        XCTAssertFalse(StartupItems.isValidSystemPlistPath("/Library/LaunchDaemons/sub/com.example.plist"))
        XCTAssertFalse(StartupItems.isValidSystemPlistPath("/Library/LaunchDaemons/../../tmp/x.plist"))
        XCTAssertFalse(StartupItems.isValidSystemPlistPath("/Library/LaunchDaemons/.plist"))
        XCTAssertFalse(StartupItems.isValidSystemPlistPath("/Library/LaunchDaemons/com.example.daemon"))
        XCTAssertFalse(StartupItems.isValidSystemPlistPath("/tmp/com.example.daemon.plist"))
        XCTAssertFalse(StartupItems.isValidSystemPlistPath("/Library/LaunchDaemons/a.plist; rm -rf /"))
    }

    func testUserAgentPlan() throws {
        let agent = item("com.example.agent", plist: "/Users/me/Library/LaunchAgents/com.example.agent.plist", scope: .user)
        let disable = try StartupItems.launchctlPlan(for: agent, action: .disable, uid: 501)
        XCTAssertFalse(disable.needsAdmin)
        XCTAssertEqual(disable.target, "gui/501/com.example.agent")
        XCTAssertEqual(disable.steps.map(\.arguments), [["bootout", "gui/501/com.example.agent"],
                                                        ["disable", "gui/501/com.example.agent"]])
        XCTAssertEqual(disable.steps.map(\.required), [false, true])

        let enable = try StartupItems.launchctlPlan(for: agent, action: .enable, uid: 501)
        XCTAssertEqual(enable.steps.map(\.arguments),
                       [["enable", "gui/501/com.example.agent"],
                        ["bootstrap", "gui/501", "/Users/me/Library/LaunchAgents/com.example.agent.plist"]])
        XCTAssertEqual(enable.steps.map(\.required), [true, false])
    }

    func testAgentForAllUsersRunsInTheUserSession() throws {
        let agent = item("com.example.shared", plist: "/Library/LaunchAgents/com.example.shared.plist", scope: .allUsersAgent)
        let plan = try StartupItems.launchctlPlan(for: agent, action: .disable, uid: 502)
        XCTAssertFalse(plan.needsAdmin)
        XCTAssertEqual(plan.target, "gui/502/com.example.shared")
    }

    func testDaemonPlanNeedsAdmin() throws {
        let daemon = item("com.example.daemon", plist: "/Library/LaunchDaemons/com.example.daemon.plist", scope: .systemDaemon)
        let disable = try StartupItems.launchctlPlan(for: daemon, action: .disable, uid: 501)
        XCTAssertTrue(disable.needsAdmin)
        XCTAssertEqual(disable.target, "system/com.example.daemon")
        XCTAssertEqual(disable.adminCommand,
                       "(/bin/launchctl bootout system/com.example.daemon || true) && /bin/launchctl disable system/com.example.daemon")

        let enable = try StartupItems.launchctlPlan(for: daemon, action: .enable, uid: 501)
        XCTAssertEqual(enable.adminCommand,
                       "/bin/launchctl enable system/com.example.daemon && (/bin/launchctl bootstrap system /Library/LaunchDaemons/com.example.daemon.plist || true)")

        let unload = try StartupItems.launchctlPlan(for: daemon, action: .unload, uid: 501)
        XCTAssertEqual(unload.adminCommand, "(/bin/launchctl bootout system/com.example.daemon || true)")
    }

    func testPlanRefusesUnsafeValues() {
        let badLabel = item("com.example; rm -rf /", plist: "/Library/LaunchDaemons/x.plist", scope: .systemDaemon)
        XCTAssertThrowsError(try StartupItems.launchctlPlan(for: badLabel, action: .disable, uid: 501)) { error in
            XCTAssertEqual(error as? StartupActionError, .invalidLabel("com.example; rm -rf /"))
        }
        let badPath = item("com.example.daemon", plist: "/Library/LaunchDaemons/com example.plist", scope: .systemDaemon)
        XCTAssertThrowsError(try StartupItems.launchctlPlan(for: badPath, action: .enable, uid: 501)) { error in
            XCTAssertEqual(error as? StartupActionError,
                           .invalidPlistPath("/Library/LaunchDaemons/com example.plist"))
        }
    }

    func testAdminCommandRechecksEveryWord() {
        let plan = StartupCommandPlan(action: .disable, target: "system/x", needsAdmin: true,
                                      steps: [.init(arguments: ["disable", "system/x; reboot"], required: true)])
        XCTAssertNil(plan.adminCommand)
        let quoted = StartupCommandPlan(action: .enable, target: "system/x", needsAdmin: true,
                                        steps: [.init(arguments: ["bootstrap", "system", "/Library/a b.plist"], required: false)])
        XCTAssertNil(quoted.adminCommand)
        let option = StartupCommandPlan(action: .disable, target: "system/x", needsAdmin: true,
                                        steps: [.init(arguments: ["-x", "system/x"], required: true)])
        XCTAssertNil(option.adminCommand)
    }

    func testJournalLine() throws {
        let agent = item("com.example.agent", plist: "/Users/me/Library/LaunchAgents/com.example.agent.plist", scope: .user)
        let plan = try StartupItems.launchctlPlan(for: agent, action: .disable, uid: 501)
        XCTAssertEqual(StartupItems.journalLine(plan, outcome: StartupActionOutcome(ok: true)),
                       "ECCEZIONE\tAvvio e sfondo (launchctl)\tdisattivato\tgui/501/com.example.agent\triuscito")
        XCTAssertTrue(StartupItems.journalLine(plan, outcome: StartupActionOutcome(ok: false, cancelled: true))
            .hasSuffix("\tannullato"))
    }

    func testKnownLabels() {
        XCTAssertEqual(StartupItems.knownLabel("com.google.keystone.agent")?.description,
                       "Aggiornamento automatico di Google")
        XCTAssertEqual(StartupItems.knownLabel("com.microsoft.update.agent")?.owner, "Microsoft")
        XCTAssertEqual(StartupItems.knownLabel("us.zoom.ZoomDaemon")?.description, "Servizio di Zoom")
        XCTAssertEqual(StartupItems.knownLabel("com.adobe.ARMDC.Communicator")?.description,
                       "Aggiornamento automatico di Adobe Acrobat")
        XCTAssertEqual(StartupItems.knownLabel("homebrew.mxcl.postgresql@16")?.description,
                       "Servizio «postgresql@16» avviato con Homebrew")
        XCTAssertNil(StartupItems.knownLabel("org.sconosciuto.qualcosa"))
    }

    func testOwningApp() {
        XCTAssertEqual(StartupItems.owningApp(of: "/Applications/Zoom.app/Contents/MacOS/zoom"), "/Applications/Zoom.app")
        XCTAssertEqual(StartupItems.owningApp(
            of: "/Applications/Google Chrome.app/Contents/Frameworks/Helper.app/Contents/MacOS/helper"),
                       "/Applications/Google Chrome.app")
        XCTAssertNil(StartupItems.owningApp(of: "/usr/local/bin/tool"))
        XCTAssertNil(StartupItems.owningApp(of: "relative/Thing.app/x"))
    }

    func testProgramMissing() {
        let orphan = StartupItem(plist: URL(fileURLWithPath: "/tmp/a.plist"), label: "a",
                                 program: "/percorso/che/non/esiste-" + UUID().uuidString,
                                 scope: .user, runAtLoad: true, disabled: false)
        XCTAssertTrue(orphan.programMissing)
        let present = StartupItem(plist: URL(fileURLWithPath: "/tmp/b.plist"), label: "b", program: "/bin/sh",
                                  scope: .user, runAtLoad: true, disabled: false)
        XCTAssertFalse(present.programMissing)
        // Un nome senza percorso lo cerca launchd: non si può dire che manchi.
        let relative = StartupItem(plist: URL(fileURLWithPath: "/tmp/c.plist"), label: "c", program: "tool",
                                   scope: .user, runAtLoad: true, disabled: false)
        XCTAssertFalse(relative.programMissing)
    }
}

final class SystemMaintenanceTests: XCTestCase {
    func testSnapshotDateValidation() {
        XCTAssertTrue(SystemMaintenance.isValidSnapshotDate("2024-05-01-101530"))
        XCTAssertFalse(SystemMaintenance.isValidSnapshotDate(""))
        XCTAssertFalse(SystemMaintenance.isValidSnapshotDate("2024-05-01-10153"))
        XCTAssertFalse(SystemMaintenance.isValidSnapshotDate("2024-05-01-1015300"))
        XCTAssertFalse(SystemMaintenance.isValidSnapshotDate("2024-05-01 101530"))
        XCTAssertFalse(SystemMaintenance.isValidSnapshotDate("2024/05/01-101530"))
        XCTAssertFalse(SystemMaintenance.isValidSnapshotDate("2024-05-01-10153a"))
        XCTAssertFalse(SystemMaintenance.isValidSnapshotDate("2024-05-01-101530\n"))
        XCTAssertFalse(SystemMaintenance.isValidSnapshotDate("2024-05-01-101530; reboot"))
        // Cifre di un altro alfabeto: \d le accetterebbe, qui no.
        XCTAssertFalse(SystemMaintenance.isValidSnapshotDate("2024-05-01-10153\u{0663}"))
    }

    func testParseSnapshotNames() {
        let output = """
        Snapshots for disk /:
        com.apple.TimeMachine.2024-05-02-081500.local
        com.apple.TimeMachine.2024-05-01-101530.local
        com.apple.os.update-0123456789ABCDEF
        """
        let found = SystemMaintenance.parseSnapshots(output)
        XCTAssertEqual(found.map(\.stamp), ["2024-05-01-101530", "2024-05-02-081500"])
        XCTAssertEqual(found.first?.name, "com.apple.TimeMachine.2024-05-01-101530.local")
        XCTAssertNotNil(found.first?.date)
    }

    func testParseSnapshotDatesAndDuplicates() {
        let names = "Snapshots for volume group containing disk /:\ncom.apple.TimeMachine.2024-05-01-101530.local\n"
        let dates = "Snapshot dates for disk /:\n2024-05-01-101530\n  2024-05-03-000001  \n"
        let found = SystemMaintenance.parseSnapshots(names + "\n" + dates)
        XCTAssertEqual(found.map(\.stamp), ["2024-05-01-101530", "2024-05-03-000001"])
    }

    func testParseSnapshotsIgnoresEverythingElse() {
        XCTAssertTrue(SystemMaintenance.parseSnapshots("").isEmpty)
        XCTAssertTrue(SystemMaintenance.parseSnapshots("Snapshots for disk /:\n").isEmpty)
        XCTAssertTrue(SystemMaintenance.parseSnapshots("com.apple.TimeMachine.non-una-data.local").isEmpty)
        XCTAssertTrue(SystemMaintenance.parseSnapshots("com.apple.TimeMachine.2024-05-01; rm.local").isEmpty)
    }

    func testDeleteSnapshotCommand() {
        XCTAssertEqual(SystemMaintenance.deleteSnapshotCommand(stamp: "2024-05-01-101530"),
                       "/usr/bin/tmutil deletelocalsnapshots 2024-05-01-101530")
        XCTAssertNil(SystemMaintenance.deleteSnapshotCommand(stamp: "2024-05-01-101530 /"))
        XCTAssertNil(SystemMaintenance.deleteSnapshotCommand(stamp: "$(reboot)"))
        XCTAssertNil(SystemMaintenance.deleteSnapshotCommand(stamp: ""))
    }

    func testAdminScriptSource() {
        XCTAssertEqual(AdminShell.scriptSource(for: "/usr/bin/mdutil -E /"),
                       "do shell script \"/usr/bin/mdutil -E /\" with administrator privileges")
        XCTAssertEqual(AdminShell.scriptSource(for: "echo \"a\\b\""),
                       "do shell script \"echo \\\"a\\\\b\\\"\" with administrator privileges")
        XCTAssertNil(AdminShell.scriptSource(for: ""))
        XCTAssertNil(AdminShell.scriptSource(for: "/usr/bin/true\n/sbin/reboot"))
        XCTAssertNil(AdminShell.scriptSource(for: "/usr/bin/true\t-x"))
    }

    func testFixedCommands() {
        XCTAssertEqual(SystemMaintenance.adminCommand(for: .flushDNS),
                       "/usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder")
        XCTAssertEqual(SystemMaintenance.adminCommand(for: .reindexSpotlight), "/usr/bin/mdutil -E /")
        XCTAssertNil(SystemMaintenance.adminCommand(for: .verifyDisk))
        XCTAssertEqual(SystemMaintenance.invocations(for: .verifyDisk).map(\.arguments), [["verifyVolume", "/"]])
        XCTAssertEqual(SystemMaintenance.invocations(for: .restartDock).map(\.arguments), [["Dock"]])
        XCTAssertEqual(SystemMaintenance.commandText(for: .rebuildFontCache), "atsutil databases -removeUser")
        XCTAssertEqual(SystemMaintenance.thinSnapshotsCommand, "/usr/bin/tmutil thinlocalsnapshots / 9999999999999 4")
        // Ogni operazione ha un comando, con o senza password, mai tutti e due.
        for kind in MaintenanceTask.Kind.allCases {
            XCTAssertNotEqual(SystemMaintenance.adminCommand(for: kind) == nil,
                              SystemMaintenance.invocations(for: kind).isEmpty, kind.rawValue)
        }
    }

    func testCatalogMatchesCommands() {
        XCTAssertEqual(Set(SystemMaintenance.allTasks.map(\.kind)), Set(MaintenanceTask.Kind.allCases))
        for task in SystemMaintenance.allTasks {
            XCTAssertEqual(task.needsAdmin, SystemMaintenance.adminCommand(for: task.kind) != nil, task.title)
        }
    }

    func testMissingProgramsHideTheTask() {
        let all = SystemMaintenance.availableTasks(fileExists: { _ in true })
        XCTAssertEqual(all.count, MaintenanceTask.Kind.allCases.count)
        let withoutLsregister = SystemMaintenance.availableTasks(fileExists: { $0 != SystemMaintenance.lsregisterPath })
        XCTAssertFalse(withoutLsregister.contains { $0.kind == .rebuildOpenWith })
        XCTAssertEqual(withoutLsregister.count, all.count - 1)
        XCTAssertTrue(SystemMaintenance.availableTasks(fileExists: { _ in false }).isEmpty)
    }

    func testTailKeepsTheLastLines() {
        let output = (1...30).map { "riga \($0)" }.joined(separator: "\n") + "\n\n"
        XCTAssertEqual(SystemMaintenance.tail(output, lines: 2), "riga 29\nriga 30")
        XCTAssertEqual(SystemMaintenance.tail("", lines: 5), "")
    }

    func testJournalLineStaysOnOneLine() {
        let line = SystemMaintenance.journalLine("Verifica\til disco\n(diskutil)", outcome: MaintenanceOutcome(ok: true))
        XCTAssertEqual(line, "ECCEZIONE\tManutenzione di sistema\tVerifica il disco (diskutil)\triuscito")
        XCTAssertTrue(SystemMaintenance.journalLine("x", outcome: MaintenanceOutcome(ok: false, cancelled: true))
            .hasSuffix("\tannullato"))
    }
}
#endif
