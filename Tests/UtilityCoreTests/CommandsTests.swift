#if os(macOS)
import XCTest
@testable import UtilityCore

/// Una cartella temporanea che si cancella da sola a fine test.
private final class TempFolder {
    let url: URL
    var path: String { url.path }

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("omnitools-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    /// Crea un file (e le cartelle che servono) con `bytes` byte.
    @discardableResult
    func file(_ relative: String, bytes: Int = 0, text: String? = nil) throws -> URL {
        let target = url.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = text.map { Data($0.utf8) } ?? Data(repeating: 0x41, count: bytes)
        try data.write(to: target)
        return target
    }

    func folder(_ relative: String) throws {
        try FileManager.default.createDirectory(at: url.appendingPathComponent(relative), withIntermediateDirectories: true)
    }
}

final class ShellTests: XCTestCase {
    func testTimeoutStopsTheProgram() {
        let start = Date()
        let r = Shell.run("/bin/sleep", ["5"], timeout: 1)
        XCTAssertEqual(r.status, -2)
        XCTAssertTrue(r.timedOut)
        XCTAssertFalse(r.ok)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    func testOutputCollectedBeforeTimeoutIsKept() {
        let r = Shell.run("/bin/sh", ["-c", "echo prima; sleep 5; echo dopo"], timeout: 1)
        XCTAssertEqual(r.status, -2)
        XCTAssertTrue(r.output.contains("prima"))
        XCTAssertFalse(r.output.contains("dopo"))
    }

    func testEnvironmentIsClean() {
        setenv("OMNITOOLS_TEST_SEGRETO", "non-deve-passare", 1)
        setenv("DEVELOPER_DIR", "/tmp/finto-xcode", 1)
        defer {
            unsetenv("OMNITOOLS_TEST_SEGRETO")
            unsetenv("DEVELOPER_DIR")
        }
        let r = Shell.run("/usr/bin/env", [])
        XCTAssertTrue(r.ok)
        XCTAssertFalse(r.output.contains("OMNITOOLS_TEST_SEGRETO"))
        XCTAssertFalse(r.output.contains("DEVELOPER_DIR"))
        let lines = Set(r.output.split(separator: "\n").map(String.init))
        XCTAssertTrue(lines.contains("PATH=/usr/bin:/bin:/usr/sbin:/sbin"))
        XCTAssertTrue(lines.contains("HOME=" + NSHomeDirectory()))
        XCTAssertTrue(lines.contains("LANG=en_US.UTF-8"))
    }

    func testExtraEnvironmentIsPassed() {
        let r = Shell.run("/usr/bin/env", [], environment: ["OMNITOOLS_TEST_VOLUTA": "si"])
        XCTAssertTrue(r.output.contains("OMNITOOLS_TEST_VOLUTA=si"))
    }

    func testInputAndStatus() {
        let r = Shell.run("/bin/cat", [], input: Data("ciao".utf8))
        XCTAssertEqual(r.output, "ciao")
        XCTAssertEqual(r.status, 0)
        XCTAssertEqual(Shell.run("/usr/bin/false", []).status, 1)
        XCTAssertEqual(Shell.run("/percorso/che/non/esiste", []).status, -1)
    }

    func testInputToProgramThatDoesNotReadDoesNotCrash() {
        // Il programma finisce senza leggere: la scrittura fallisce ma l'app non deve chiudersi (SIGPIPE).
        let r = Shell.run("/usr/bin/true", [], input: Data(repeating: 0x41, count: 500_000))
        XCTAssertEqual(r.status, 0)
    }

    func testLargeOutputDoesNotBlock() {
        let r = Shell.run("/bin/sh", ["-c", "head -c 300000 /dev/zero | tr '\\0' 'a'"], timeout: 20)
        XCTAssertTrue(r.ok)
        XCTAssertEqual(r.output.count, 300_000)
    }
}

final class HomebrewDiskTests: XCTestCase {
    func testCleanupEstimateFromFakeCellar() throws {
        let tmp = try TempFolder()
        // «foo» ha due versioni (la 1.9 è vecchia), «bar» una sola.
        try tmp.file("brew/Cellar/foo/1.9/bin/foo", bytes: 100_000)
        try tmp.file("brew/Cellar/foo/1.10/bin/foo", bytes: 3_000_000)
        try tmp.file("brew/Cellar/bar/2.0/bin/bar", bytes: 3_000_000)
        try tmp.file("home/Library/Caches/Homebrew/downloads/foo.tar.gz", bytes: 50_000)
        let prefix = tmp.path + "/brew"

        XCTAssertEqual(DevTools.brewPrefix(candidates: [tmp.path + "/niente", prefix]), prefix)
        XCTAssertNil(DevTools.brewPrefix(candidates: [tmp.path + "/niente"]))

        let old = DevTools.brewOldVersions(prefix: prefix)
        XCTAssertEqual(old.map(\.lastPathComponent), ["1.9"])
        XCTAssertEqual(old.first?.deletingLastPathComponent().lastPathComponent, "foo")

        let estimate = DevTools.brewCleanupEstimate(prefix: prefix, home: tmp.path + "/home")
        XCTAssertGreaterThanOrEqual(estimate, 150_000)
        // Le versioni in uso (3 MB l'una) non contano.
        XCTAssertLessThan(estimate, 1_000_000)
    }

    func testRevisionCountsAsNewer() throws {
        let tmp = try TempFolder()
        try tmp.file("brew/Cellar/python/3.12.4/x", bytes: 10)
        try tmp.file("brew/Cellar/python/3.12.4_1/x", bytes: 10)
        XCTAssertEqual(DevTools.brewOldVersions(prefix: tmp.path + "/brew").map(\.lastPathComponent), ["3.12.4"])
    }

    func testInstalledVersionsAndOutdatedFormulae() throws {
        let tmp = try TempFolder()
        try tmp.folder("Cellar/wget/1.21.4")
        try tmp.folder("Cellar/git/2.44.0")
        try tmp.folder("Cellar/git/2.45.1")
        try tmp.folder("Cellar/openssl@3/3.3.0_1")
        try tmp.folder("Cellar/bloccato/1.0")
        try tmp.folder("Cellar/vuoto")
        let installed = UpdateChecker.installedVersions(in: tmp.path + "/Cellar")
        XCTAssertEqual(installed["wget"], ["1.21.4"])
        XCTAssertEqual(Set(installed["git"] ?? []), ["2.44.0", "2.45.1"])
        XCTAssertNil(installed["vuoto"])

        let json = """
        [{"name":"wget","versions":{"stable":"1.24.5"},"revision":0},
         {"name":"git","versions":{"stable":"2.45.1"},"revision":0},
         {"name":"openssl@3","versions":{"stable":"3.3.0"},"revision":2},
         {"name":"bloccato","versions":{"stable":"9.0"},"revision":0},
         {"name":"senza-versione","versions":{"stable":null}}]
        """
        let catalog = UpdateChecker.parseFormulae(Data(json.utf8))
        XCTAssertEqual(catalog["openssl@3"], "3.3.0_2")
        XCTAssertNil(catalog["senza-versione"])

        let updates = UpdateChecker.outdatedFormulae(installed: installed, catalog: catalog, pinned: ["bloccato"])
            .sorted { $0.name < $1.name }
        XCTAssertEqual(updates.map(\.name), ["openssl@3", "wget"])
        XCTAssertEqual(updates.last?.installed, "1.21.4")
        XCTAssertEqual(updates.last?.available, "1.24.5")
        XCTAssertEqual(updates.last?.command, "brew upgrade wget")
        XCTAssertEqual(updates.last?.source, .homebrew)
    }
}

final class CaskCatalogTests: XCTestCase {
    private func app(_ file: String, version: String, build: String = "1") -> InstalledApp {
        let url = URL(fileURLWithPath: "/Applications/" + file)
        return InstalledApp(url: url, name: url.deletingPathExtension().lastPathComponent,
                            bundleID: "com.example.prova", version: version, build: build,
                            feedURL: nil, fromAppStore: false)
    }

    private let json = """
    [{"token":"google-chrome","version":"126.0.6478.127","auto_updates":true,
      "url":"https://dl.google.com/chrome/mac/universal/stable/GGRO/googlechrome.dmg","sha256":"no_check",
      "artifacts":[{"app":["Google Chrome.app"]},{"zap":[{"trash":["~/Library/Caches/Google/Chrome"]}]}]},
     {"token":"firefox","version":"127.0.2","auto_updates":true,"artifacts":[{"app":["Firefox.app"]}]},
     {"token":"firefox@esr","version":"115.12.0","auto_updates":true,"artifacts":[{"app":["Firefox.app"]}]},
     {"token":"rinominata","version":"2.0,345","auto_updates":false,
      "artifacts":[{"app":["Vecchio Nome.app",{"target":"Nuovo Nome.app"}]}]},
     {"token":"sempre-ultima","version":"latest","artifacts":[{"app":["Ultima.app"]}]},
     {"token":"solo-pkg","version":"1.0","artifacts":[{"pkg":["Installa.pkg"]}]}]
    """

    func testCaskVersionComparison() {
        XCTAssertEqual(UpdateChecker.caskVersion("125.0.1,4567"), "125.0.1")
        XCTAssertEqual(UpdateChecker.caskVersion("4.2"), "4.2")
        XCTAssertTrue(UpdateChecker.caskIsNewer("125.0.2,100", than: "125.0.1,900"))
        XCTAssertFalse(UpdateChecker.caskIsNewer("125.0.1,900", than: "125.0.2,100"))
        // A parità di versione conta il numero dopo la virgola.
        XCTAssertTrue(UpdateChecker.caskIsNewer("2.0,346", than: "2.0,345"))
        XCTAssertFalse(UpdateChecker.caskIsNewer("2.0,345", than: "2.0,345"))
        // La parte dopo la virgola non deve confondersi con quella prima.
        XCTAssertFalse(UpdateChecker.caskIsNewer("1.2,100", than: "1.2.1,50"))
        XCTAssertFalse(UpdateChecker.caskIsNewer("latest", than: "1.0"))
        XCTAssertFalse(UpdateChecker.caskIsNewer("2.0", than: "latest"))
    }

    func testParseCasks() {
        let casks = UpdateChecker.parseCasks(Data(json.utf8))
        XCTAssertEqual(casks.count, 6)
        XCTAssertEqual(casks.first?.token, "google-chrome")
        XCTAssertEqual(casks.first?.apps, ["Google Chrome.app"])
        XCTAssertEqual(casks.first?.autoUpdates, true)
        XCTAssertEqual(casks.first { $0.token == "rinominata" }?.apps, ["Vecchio Nome.app", "Nuovo Nome.app"])
        XCTAssertEqual(casks.first { $0.token == "solo-pkg" }?.apps, [])
        XCTAssertEqual(UpdateChecker.casksByAppName(casks)["Firefox.app"]?.count, 2)
    }

    func testCatalogFindsUpdateByAppName() {
        let byApp = UpdateChecker.casksByAppName(UpdateChecker.parseCasks(Data(json.utf8)))

        let chrome = app("Google Chrome.app", version: "125.0.6422.142")
        guard case .update(let u) = UpdateChecker.catalogOutcome(for: chrome, casks: byApp["Google Chrome.app"] ?? []) else {
            return XCTFail("atteso un aggiornamento per Chrome")
        }
        XCTAssertEqual(u.available, "126.0.6478.127")
        XCTAssertEqual(u.installed, "125.0.6422.142")
        XCTAssertEqual(u.source, .catalog)
        XCTAssertEqual(u.appURL, chrome.url)
        XCTAssertNil(u.command)
        XCTAssertEqual(u.download?.url.host, "dl.google.com")
        XCTAssertNil(u.download?.sha256)          // «no_check»: nessuna impronta
        XCTAssertEqual(u.download?.appName, "Google Chrome.app")

        let current = app("Google Chrome.app", version: "126.0.6478.127")
        guard case .upToDate = UpdateChecker.catalogOutcome(for: current, casks: byApp["Google Chrome.app"] ?? []) else {
            return XCTFail("Chrome è aggiornato")
        }

        // App che il catalogo non conosce, o senza numero di versione: restano «da controllare a mano».
        guard case .unknown = UpdateChecker.catalogOutcome(for: app("Sconosciuta.app", version: "1.0"), casks: []) else {
            return XCTFail("app non in catalogo")
        }
        guard case .unknown = UpdateChecker.catalogOutcome(for: app("Ultima.app", version: "1.0"), casks: byApp["Ultima.app"] ?? []) else {
            return XCTFail("versione «latest» non confrontabile")
        }
    }

    /// Il catalogo scrive versione e build insieme, l'app le tiene separate: appena aggiornata non va segnalata.
    func testCatalogVersionWithBuildSuffix() {
        XCTAssertFalse(UpdateChecker.isNewerThanInstalled("6.1.0.35886", version: "6.1.0", build: "35886"))
        XCTAssertFalse(UpdateChecker.isNewerThanInstalled("6.1.0.35886", version: "6.1.0", build: "6.1.0.35886"))
        XCTAssertTrue(UpdateChecker.isNewerThanInstalled("6.1.0.40000", version: "6.1.0", build: "35886"))
        XCTAssertTrue(UpdateChecker.isNewerThanInstalled("6.2.0", version: "6.1.0", build: "35886"))
        // Una build con numeri alti non deve nascondere un aggiornamento vero.
        XCTAssertTrue(UpdateChecker.isNewerThanInstalled("126.0.6478.127", version: "125.0.6422.142", build: "6422.142"))
        XCTAssertFalse(UpdateChecker.isNewerThanInstalled("126.0", version: "126.0", build: "9"))
    }

    func testAppUpdaterArchiveRules() throws {
        XCTAssertEqual(AppUpdater.archiveName("../../evil.dmg", url: URL(string: "https://x.org/a")!), "evil.dmg")
        XCTAssertEqual(AppUpdater.archiveName(nil, url: URL(string: "https://x.org/Blender.dmg")!), "Blender.dmg")
        let tmp = try TempFolder()
        let zip = URL(fileURLWithPath: tmp.path + "/senza-estensione")
        try Data([0x50, 0x4B, 0x03, 0x04, 0, 0]).write(to: zip)
        XCTAssertEqual(AppUpdater.kind(of: zip), .zip)
        let pkg = URL(fileURLWithPath: tmp.path + "/installa.pkg")
        try Data("xar!".utf8).write(to: pkg)
        XCTAssertEqual(AppUpdater.kind(of: pkg), .unsupported("pkg"))
        try tmp.folder("vol/Sotto/Blender.app/Contents")
        try Data().write(to: URL(fileURLWithPath: tmp.path + "/vol/Sotto/Blender.app/Contents/Info.plist"))
        XCTAssertEqual(AppUpdater.findApp(named: "Blender.app", in: URL(fileURLWithPath: tmp.path + "/vol"))?.lastPathComponent, "Blender.app")
        XCTAssertNil(AppUpdater.findApp(named: "Altro.app", in: URL(fileURLWithPath: tmp.path + "/vol")))
    }

    func testAppStoreUsesOnlyMacRecord() {
        let ios: [String: Any] = ["kind": "software", "bundleId": "com.canva.app", "version": "4.238.0"]
        let mac: [String: Any] = ["kind": "mac-software", "bundleId": "com.canva.app", "version": "1.128.0"]
        XCTAssertNil(UpdateChecker.macRecord(in: [ios], bundleID: "com.canva.app"))
        XCTAssertEqual(UpdateChecker.macRecord(in: [ios, mac], bundleID: "com.canva.app")?["version"] as? String, "1.128.0")
        XCTAssertNil(UpdateChecker.macRecord(in: [mac], bundleID: "com.altro.app"))
    }

    func testSparkleComparesBuildNumbers() {
        typealias Item = AppcastParser.Item
        let items = [Item(version: "123", shortVersion: "5.0.1 (123)"), Item(version: "120", shortVersion: "5.0")]
        // Stessa build: aggiornata anche se la versione «per le persone» ha un formato diverso.
        XCTAssertNil(UpdateChecker.sparkleUpdate(items, version: "5.0.1", build: "123"))
        // Build più vecchia: aggiornamento.
        XCTAssertEqual(UpdateChecker.sparkleUpdate(items, version: "5.0", build: "120")?.version, "123")
        // Build diversa ma stessa versione dichiarata: non si segnala.
        XCTAssertNil(UpdateChecker.sparkleUpdate([Item(version: "900", shortVersion: "2.4")], version: "2.4", build: "17"))
        // Senza build si confronta la versione.
        XCTAssertEqual(UpdateChecker.sparkleUpdate([Item(version: "3.1", shortVersion: nil)], version: "3.0", build: "")?.version, "3.1")
    }

    func testSeveralCasksWithSameAppName() {
        let byApp = UpdateChecker.casksByAppName(UpdateChecker.parseCasks(Data(json.utf8)))
        let casks = byApp["Firefox.app"] ?? []
        // Versione a lungo supporto installata e aggiornata: non va proposta quella normale.
        guard case .upToDate = UpdateChecker.catalogOutcome(for: app("Firefox.app", version: "115.12.0"), casks: casks) else {
            return XCTFail("ESR aggiornata")
        }
        // Versione a lungo supporto indietro: si propone la sua, non la 127.
        guard case .update(let esr) = UpdateChecker.catalogOutcome(for: app("Firefox.app", version: "115.11.0"), casks: casks) else {
            return XCTFail("ESR da aggiornare")
        }
        XCTAssertEqual(esr.available, "115.12.0")
        guard case .update(let normal) = UpdateChecker.catalogOutcome(for: app("Firefox.app", version: "126.0"), casks: casks) else {
            return XCTFail("versione normale da aggiornare")
        }
        XCTAssertEqual(normal.available, "127.0.2")
    }

    func testOutdatedCasksFromDisk() throws {
        let tmp = try TempFolder()
        try tmp.folder("Caskroom/google-chrome/120.0.1")
        try tmp.folder("Caskroom/google-chrome/.metadata")
        try tmp.folder("Caskroom/rinominata/2.0,344")
        try tmp.folder("Caskroom/firefox/127.0.2")
        try tmp.folder("Caskroom/sempre-ultima/latest")
        let installed = UpdateChecker.installedVersions(in: tmp.path + "/Caskroom")
        XCTAssertEqual(installed["google-chrome"], ["120.0.1"])
        let catalog = UpdateChecker.parseCasks(Data(json.utf8))

        let plain = UpdateChecker.outdatedCasks(installed: installed, catalog: catalog).sorted { $0.name < $1.name }
        XCTAssertEqual(plain.map(\.name), ["google-chrome", "rinominata"])
        XCTAssertEqual(plain.first?.command, "brew upgrade --cask google-chrome")

        // Chrome si aggiorna da solo: se l'app sul disco è già all'ultima versione non va segnalato.
        let smart = UpdateChecker.outdatedCasks(installed: installed, catalog: catalog) { name in
            name == "Google Chrome.app" ? ("126.0.6478.127", "6478.127") : nil
        }
        XCTAssertEqual(smart.map(\.name), ["rinominata"])
    }
}

final class SparkleRulesTests: XCTestCase {
    func testOnlyHTTPSFeeds() {
        XCTAssertEqual(UpdateChecker.secureFeedURL(URL(string: "https://example.com/appcast.xml")!)?.absoluteString,
                       "https://example.com/appcast.xml")
        XCTAssertEqual(UpdateChecker.secureFeedURL(URL(string: "http://example.com/appcast.xml")!)?.absoluteString,
                       "https://example.com/appcast.xml")
        XCTAssertNil(UpdateChecker.secureFeedURL(URL(string: "file:///tmp/appcast.xml")!))
        XCTAssertNil(UpdateChecker.secureFeedURL(URL(string: "ftp://example.com/appcast.xml")!))
    }

    func testMinimumSystemVersion() {
        let xml = """
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
        <item><sparkle:version>100</sparkle:version><sparkle:shortVersionString>1.0</sparkle:shortVersionString>
          <sparkle:minimumSystemVersion>12.0</sparkle:minimumSystemVersion></item>
        <item><sparkle:version>200</sparkle:version><sparkle:shortVersionString>2.0</sparkle:shortVersionString>
          <sparkle:minimumSystemVersion>99.0</sparkle:minimumSystemVersion></item>
        <item><enclosure url="a" sparkle:version="150" sparkle:shortVersionString="1.5" sparkle:minimumSystemVersion="14.0.0"/></item>
        </channel></rss>
        """
        let items = AppcastParser.parse(Data(xml.utf8))
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(items.first?.minimumSystemVersion, "12.0")
        let usable = UpdateChecker.installable(items, on: "14.5.0")
        XCTAssertEqual(usable.compactMap(\.shortVersion), ["1.0", "1.5"])
        XCTAssertEqual(UpdateChecker.installable(items, on: "13.6.0").compactMap(\.shortVersion), ["1.0"])
        // Stessa versione del sistema: va bene.
        XCTAssertEqual(UpdateChecker.installable(items, on: "14.0").count, 2)
    }
}

final class BundleIDValidationTests: XCTestCase {
    func testGenericDomainsAreRejected() {
        XCTAssertFalse(AppUninstaller.isSpecificBundleID("com.google"))
        XCTAssertFalse(AppUninstaller.isSpecificBundleID("com.microsoft"))
        XCTAssertFalse(AppUninstaller.isSpecificBundleID("com.adobe"))
        XCTAssertFalse(AppUninstaller.isSpecificBundleID("com"))
        XCTAssertFalse(AppUninstaller.isSpecificBundleID(""))
        XCTAssertFalse(AppUninstaller.isSpecificBundleID("com..Chrome"))
        XCTAssertFalse(AppUninstaller.isSpecificBundleID("com.google.Chrome Canary"))
    }

    func testRealIdentifiersAreAccepted() {
        XCTAssertTrue(AppUninstaller.isSpecificBundleID("com.google.Chrome"))
        XCTAssertTrue(AppUninstaller.isSpecificBundleID("com.microsoft.Word"))
        XCTAssertTrue(AppUninstaller.isSpecificBundleID("ai.perplexity.mac"))
        XCTAssertTrue(AppUninstaller.isSpecificBundleID("eu.exelban.Stats"))
        XCTAssertTrue(AppUninstaller.isSpecificBundleID("at.obdev.littlesnitch"))
        XCTAssertTrue(AppUninstaller.isSpecificBundleID("sh.brew.example"))
        XCTAssertTrue(AppUninstaller.isSpecificBundleID("tech.example.app"))
    }

    func testReceiptsOfTheApp() {
        let list = """
        com.apple.pkg.Core
        com.example.App
        com.example.App.helper
        com.example.Application
        com.example
        """
        XCTAssertEqual(AppUninstaller.receiptIDs(in: list, bundleID: "com.example.App"),
                       ["com.example.App", "com.example.App.helper"])
    }

    func testNestedApps() throws {
        let tmp = try TempFolder()
        try tmp.folder("Uno.app/Contents")
        try tmp.folder("Suite/Due.app/Contents")
        try tmp.folder("Suite/Strumenti/Tre.app/Contents")
        try tmp.folder("Suite/Strumenti/Altro/Quattro.app/Contents")
        try tmp.folder("Uno.app/Contents/Helpers/Dentro.app")
        try tmp.folder("Utilities/Sistema.app")
        let found = AppUninstaller.appBundles(in: tmp.url).map(\.lastPathComponent).sorted()
        XCTAssertEqual(found, ["Due.app", "Tre.app", "Uno.app"])
    }
}

final class OllamaDiskTests: XCTestCase {
    func testModelsFromManifests() throws {
        let tmp = try TempFolder()
        let base = ".ollama/models"
        try tmp.file(base + "/blobs/sha256-aaa", bytes: 4_000)
        try tmp.file(base + "/blobs/sha256-bbb", bytes: 600)
        try tmp.file(base + "/blobs/sha256-ccc", bytes: 50)
        try tmp.file(base + "/blobs/sha256-ddd", bytes: 9_000)
        try tmp.file(base + "/manifests/registry.ollama.ai/library/llama3/latest", text: """
        {"schemaVersion":2,"config":{"digest":"sha256:ccc","size":50},
         "layers":[{"digest":"sha256:aaa","size":4000},{"digest":"sha256:bbb","size":600}]}
        """)
        try tmp.file(base + "/manifests/registry.ollama.ai/utente/mio-modello/q4", text: """
        {"schemaVersion":2,"layers":[{"digest":"sha256:ddd","size":9000},{"digest":"sha256:mancante","size":123}]}
        """)
        // Un manifest rovinato e uno che prova a uscire dalla cartella: non devono dare problemi.
        try tmp.file(base + "/manifests/registry.ollama.ai/library/rotto/latest", text: "non è json")
        try tmp.file(base + "/manifests/registry.ollama.ai/library/furbo/latest", text: """
        {"layers":[{"digest":"../../../../etc/passwd"}]}
        """)

        let models = DevTools.ollamaModelsOnDisk(home: tmp.path)
        XCTAssertEqual(models.map(\.name), ["utente/mio-modello:q4", "llama3:latest", "furbo:latest"])
        XCTAssertEqual(models.map(\.bytes), [9_000, 4_650, 0])
        XCTAssertNotNil(models.first?.modified)
    }

    func testNoOllamaFolder() throws {
        let tmp = try TempFolder()
        XCTAssertEqual(DevTools.ollamaModelsOnDisk(home: tmp.path), [])
    }

    func testTerminalCommandsAreQuoted() {
        XCTAssertEqual(DevTools.terminalCommand(["/usr/local/bin/ollama", "rm", "llama3:latest"]), "ollama rm llama3:latest")
        XCTAssertEqual(DevTools.terminalCommand(["/usr/local/bin/ollama", "rm", "x; rm -rf ~"]), "ollama rm 'x; rm -rf ~'")
        XCTAssertEqual(DevTools.terminalCommand(["/bin/echo", "l'ora"]), "echo 'l'\\''ora'")
        XCTAssertTrue(DevTools.isShellSafe("utente/modello:7b-q4_K_M"))
        XCTAssertFalse(DevTools.isShellSafe("a b"))
        XCTAssertFalse(DevTools.isShellSafe("$(curl x)"))
        XCTAssertFalse(DevTools.isShellSafe("-rf"))
        XCTAssertFalse(DevTools.isShellSafe(""))
    }

    func testTerminalRemovalRunsNothing() {
        let item = DevItem(id: "brew", group: .caches, title: "Homebrew", detail: "", bytes: 1_000,
                           lastUsed: nil, suggested: true, keepReason: nil, removal: .terminal("brew cleanup --prune=all"))
        XCTAssertFalse(item.reversible)
        XCTAssertEqual(item.terminalCommand, "brew cleanup --prune=all")
        let result = DevTools.remove([item, item], policy: .default)
        XCTAssertEqual(result.terminalCommands, ["brew cleanup --prune=all"])
        XCTAssertEqual(result.commandItems, 0)
        XCTAssertEqual(result.commandBytes, 0)
        XCTAssertTrue(result.failures.isEmpty)
    }
}
#endif
