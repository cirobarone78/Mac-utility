#if os(macOS)
import XCTest
@testable import UtilityCore

/// Una cartella temporanea che si cancella da sola a fine test.
private final class Wave2TempFolder {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("omnitools-w2-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    func file(_ relative: String, text: String) throws -> URL {
        let target = url.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: target)
        return target
    }
}

// MARK: - Dati personali esposti

final class ExposureChecksTests: XCTestCase {
    // Valori di prova costruiti a pezzi: nel sorgente non compare nessuna chiave dall'aspetto vero.
    private let fiscalCode = "RSSMRA85T10A562S"
    private let iban = "IT60X0542811101000000123456"
    private let card = "4111 1111 1111 1111"
    private var anthropicKey: String { "sk-" + "ant-api03-" + String(repeating: "aB3", count: 12) }
    private var openAIKey: String { "sk-" + "proj-" + String(repeating: "x9", count: 20) }
    private var githubKey: String { "ghp" + "_" + String(repeating: "a1B2", count: 9) }
    private var githubFineKey: String { "github" + "_pat_" + String(repeating: "a1B2_", count: 6) }
    private var awsKey: String { "AKIA" + "ABCDEFGHIJKLMNOP" }
    private var slackKey: String { "xoxb" + "-" + String(repeating: "1234-abcd-", count: 3) }
    private var googleKey: String { "AIza" + String(repeating: "aB3_-", count: 7) }
    private var privateKey: String { "-----BEGIN RSA " + "PRIVATE KEY-----" }

    func testFiscalCodeControlCharacter() {
        XCTAssertTrue(ExposureScan.isValidFiscalCode("RSSMRA85T10A562S"))
        XCTAssertTrue(ExposureScan.isValidFiscalCode("RSSMRA80A01H501U"))
        XCTAssertTrue(ExposureScan.isValidFiscalCode("rssmra85t10a562s"), "le minuscole valgono come le maiuscole")
        XCTAssertFalse(ExposureScan.isValidFiscalCode("RSSMRA85T10A562T"), "carattere di controllo sbagliato")
        XCTAssertFalse(ExposureScan.isValidFiscalCode("RSSMRA85T10A562"), "troppo corto")
        XCTAssertFalse(ExposureScan.isValidFiscalCode("RSSMRA85T10A562SS"), "troppo lungo")
        XCTAssertFalse(ExposureScan.isValidFiscalCode("1234567890123456"))
        XCTAssertFalse(ExposureScan.isValidFiscalCode("RSSMRA85Z10A562S"), "mese inesistente")
        XCTAssertFalse(ExposureScan.isValidFiscalCode(""))
    }

    func testIBANMod97() {
        XCTAssertTrue(ExposureScan.isValidIBAN("IT60X0542811101000000123456"))
        XCTAssertTrue(ExposureScan.isValidIBAN("IT60 X054 2811 1010 0000 0123 456"), "gli spazi non contano")
        XCTAssertTrue(ExposureScan.isValidIBAN("DE89370400440532013000"))
        XCTAssertTrue(ExposureScan.isValidIBAN("GB82WEST12345698765432"))
        XCTAssertTrue(ExposureScan.isValidIBAN("NL91ABNA0417164300"))
        XCTAssertFalse(ExposureScan.isValidIBAN("IT60X0542811101000000123457"), "una cifra cambiata")
        XCTAssertFalse(ExposureScan.isValidIBAN("IT61X0542811101000000123456"), "cifre di controllo cambiate")
        XCTAssertFalse(ExposureScan.isValidIBAN("IT60X054281110100000012345"), "lunghezza sbagliata per l'Italia")
        XCTAssertFalse(ExposureScan.isValidIBAN("XX60X0542811101000000123456"), "Paese sconosciuto")
        XCTAssertFalse(ExposureScan.isValidIBAN(""))
        XCTAssertEqual(ExposureScan.ibanRemainder("IT60X0542811101000000123456"), 1)
        XCTAssertNil(ExposureScan.ibanRemainder("IT60x054"), "solo maiuscole e cifre")
    }

    func testLuhnAndCards() {
        XCTAssertTrue(ExposureScan.luhn("4111111111111111"))
        XCTAssertTrue(ExposureScan.luhn("5555555555554444"))
        XCTAssertTrue(ExposureScan.luhn("378282246310005"))
        XCTAssertFalse(ExposureScan.luhn("4111111111111112"))
        XCTAssertFalse(ExposureScan.luhn(""))
        XCTAssertFalse(ExposureScan.luhn("4111a111"))

        XCTAssertTrue(ExposureScan.isValidCard("4111 1111 1111 1111"))
        XCTAssertTrue(ExposureScan.isValidCard("5555-5555-5555-4444"))
        XCTAssertTrue(ExposureScan.isValidCard("378282246310005"))
        XCTAssertFalse(ExposureScan.isValidCard("4111 1111 1111 1112"), "controllo di Luhn sbagliato")
        XCTAssertFalse(ExposureScan.isValidCard("1234567812345670"), "nessun circuito comincia con 1")
        XCTAssertFalse(ExposureScan.isValidCard("0000000000000000"), "cifre tutte uguali")
        XCTAssertFalse(ExposureScan.isValidCard("411111111111"), "troppo corto")
    }

    func testTokenDetection() {
        XCTAssertEqual(ExposureScan.tokenServices(in: "ANTHROPIC_API_KEY=" + anthropicKey), ["Anthropic"],
                       "una chiave Anthropic non deve contare anche come «sk-» generica")
        XCTAssertEqual(ExposureScan.tokenServices(in: "key: " + openAIKey), ["OpenAI o simile"])
        XCTAssertEqual(ExposureScan.tokenServices(in: githubKey), ["GitHub"])
        XCTAssertEqual(ExposureScan.tokenServices(in: "token " + githubFineKey), ["GitHub"])
        XCTAssertEqual(ExposureScan.tokenServices(in: "aws=" + awsKey + ";"), ["Amazon AWS"])
        XCTAssertEqual(ExposureScan.tokenServices(in: slackKey), ["Slack"])
        XCTAssertEqual(ExposureScan.tokenServices(in: "\"" + googleKey + "\""), ["Google"])
        // Parole normali che contengono gli stessi inizi.
        XCTAssertEqual(ExposureScan.tokenServices(in: "task-force risk-assessment AKIAcorto ghp_corto sk-corto"), [])
        XCTAssertEqual(ExposureScan.tokenServices(in: "desk-" + String(repeating: "a", count: 30)), [])
    }

    func testAnalyzeReportsKindsAndNeverTheValue() {
        let text = """
        Intestatario: Mario Rossi, CF \(fiscalCode)
        IBAN: IT60 X054 2811 1010 0000 0123 456 causale affitto
        Carta: \(card) scadenza 12/29
        \(privateKey)
        export KEY=\(anthropicKey)
        """
        let hits = ExposureScan.analyze(text: text)
        XCTAssertEqual(Set(hits.map(\.kind)), [.fiscalCode, .iban, .card, .privateKey, .token])
        XCTAssertTrue(hits.allSatisfy { !$0.inName })
        XCTAssertEqual(hits.first { $0.kind == .card }?.masked, "•••• 1111")
        XCTAssertEqual(hits.first { $0.kind == .iban }?.masked, "IT •••• 3456")
        XCTAssertEqual(hits.first { $0.kind == .fiscalCode }?.masked, "••••")
        XCTAssertEqual(hits.first { $0.kind == .token }?.masked, "Anthropic ••••")
        for hit in hits {
            XCTAssertFalse(hit.masked.contains(fiscalCode))
            XCTAssertFalse(hit.masked.contains("0542811101"))
            XCTAssertFalse(hit.masked.contains("4111"))
            XCTAssertFalse(hit.masked.contains("api03"))
        }
    }

    func testAnalyzeCountsAndAvoidsFalsePositives() {
        let twice = ExposureScan.analyze(text: "\(fiscalCode); RSSMRA80A01H501U")
        XCTAssertEqual(twice.first { $0.kind == .fiscalCode }?.count, 2)

        // Le cifre di un IBAN non devono sembrare un numero di carta.
        let ibans = ExposureScan.analyze(text: "\(iban)\nDE89 3704 0044 0532 0130 00")
        XCTAssertEqual(ibans.map(\.kind), [.iban])
        XCTAssertEqual(ibans.first?.count, 2)

        XCTAssertEqual(ExposureScan.analyze(text: "Numero d'ordine 1234567890123456, cliente RSSMRA85T10A562T"), [])
        XCTAssertEqual(ExposureScan.analyze(text: "IT60X0542811101000000123457"), [], "IBAN con controllo sbagliato")
        XCTAssertEqual(ExposureScan.analyze(text: "Telefono 0039 333 1234567, protocollo 2024-03-15-103045"), [])
        XCTAssertEqual(ExposureScan.analyze(text: ""), [])
    }

    func testAnalyzeFileNames() {
        let name = ExposureScan.analyze(text: "CF_\(fiscalCode).pdf", inName: true)
        XCTAssertEqual(name.map(\.kind), [.fiscalCode])
        XCTAssertEqual(name.first?.inName, true)
        XCTAssertEqual(ExposureScan.analyze(text: "bonifico \(iban).pdf", inName: true).map(\.kind), [.iban])
        XCTAssertEqual(ExposureScan.analyze(text: "IMG_20240315_103045.jpg", inName: true), [])
        XCTAssertEqual(ExposureScan.analyze(text: "Schermata 2024-03-15 alle 10.30.45.png", inName: true), [])
    }

    func testEnvFilesAndProjectFolders() {
        XCTAssertTrue(ExposureScan.isEnvFile(".env"))
        XCTAssertTrue(ExposureScan.isEnvFile(".env.local"))
        XCTAssertTrue(ExposureScan.isEnvFile(".ENV.production"))
        XCTAssertFalse(ExposureScan.isEnvFile(".env.example"))
        XCTAssertFalse(ExposureScan.isEnvFile(".env.sample"))
        XCTAssertFalse(ExposureScan.isEnvFile("env.txt"))
        XCTAssertFalse(ExposureScan.isEnvFile(".environment"))

        XCTAssertTrue(ExposureScan.isProjectFolder(["src", "package.json"]))
        XCTAssertTrue(ExposureScan.isProjectFolder(["App.xcodeproj", "App"]))
        XCTAssertTrue(ExposureScan.isProjectFolder([".git", "README.md"]))
        XCTAssertFalse(ExposureScan.isProjectFolder(["Fatture", "contratto.pdf"]))
    }

    func testInspectFiles() throws {
        let tmp = try Wave2TempFolder()
        let notes = try tmp.file("appunti.txt", text: "Codice fiscale: \(fiscalCode)\n")
        XCTAssertEqual(ExposureScan.inspect(notes, bytes: 40, inProject: false).map(\.kind), [.fiscalCode])

        let env = try tmp.file(".env", text: "API=" + anthropicKey + "\n")
        XCTAssertEqual(Set(ExposureScan.inspect(env, bytes: 60, inProject: true).map(\.kind)), [.envFile, .token])

        let store = try tmp.file("firma.p12", text: "binario")
        XCTAssertEqual(ExposureScan.inspect(store, bytes: 7, inProject: false).map(\.kind), [.keystore])
        XCTAssertEqual(ExposureScan.inspect(store, bytes: 7, inProject: true), [], "dentro un progetto è normale")

        // Un file che non è testo non viene letto: conta solo il nome.
        let image = try tmp.file("foto.jpg", text: "CF \(fiscalCode)")
        XCTAssertEqual(ExposureScan.inspect(image, bytes: 20, inProject: false), [])
    }

    func testScanFindsFilesInTheUsualFolders() throws {
        let tmp = try Wave2TempFolder()
        try tmp.file("Documents/banca/coordinate.txt", text: "IBAN \(iban)")
        try tmp.file("Documents/banca/lista.txt", text: "niente di speciale")
        try tmp.file("Downloads/node_modules/pacchetto/esempio.txt", text: "CF \(fiscalCode)")
        try tmp.file("Desktop/CF_\(fiscalCode).txt", text: "vuoto")
        let found = ExposureScan.scan(home: tmp.url.path)
        XCTAssertEqual(Set(found.map(\.url.lastPathComponent)), ["coordinate.txt", "CF_\(fiscalCode).txt"])
        XCTAssertEqual(found.first { $0.url.lastPathComponent == "coordinate.txt" }?.place, "Documenti")
        XCTAssertEqual(found.first { $0.url.lastPathComponent == "coordinate.txt" }?.worst, .iban)
    }
}

// MARK: - Estensioni

final class ExtensionsParsingTests: XCTestCase {
    private let pluginKitOutput = """
    +    com.example.Blocker.Extension(2.1)
    \t            Path = /Applications/Blocker.app/Contents/PlugIns/Extension.appex
    \t            UUID = 11111111-2222-3333-4444-555555555555
    \t       Timestamp = 2025-01-01 10:00:00 +0000
    \t             SDK = com.apple.Safari.web-extension
    \t   Parent Bundle = /Applications/Blocker.app
    \t    Display Name = Blocker per Safari
    \t      Short Name = Blocker
    \t     Parent Name = Blocker

    -    com.example.Sync.FinderSync(1.0.3)
    \t            Path = /Applications/Sync.app/Contents/PlugIns/FinderSync.appex
    \t             SDK = com.apple.FinderSync
    \t   Parent Bundle = /Applications/Sync.app
    \t    Display Name = (null)

         com.apple.share.Mail.compose(1.0)
    \t            Path = /System/Library/PrivateFrameworks/MailShareExtension.appex
    \t             SDK = com.apple.share-services
    riga che non c'entra
    """

    func testParsePluginKit() {
        let entries = Extensions.parsePluginKit(pluginKitOutput)
        XCTAssertEqual(entries.map(\.id), ["com.example.Blocker.Extension", "com.example.Sync.FinderSync", "com.apple.share.Mail.compose"])
        XCTAssertEqual(entries.map(\.version), ["2.1", "1.0.3", "1.0"])
        XCTAssertEqual(entries.map(\.election), [Character("+"), Character("-"), nil])

        let first = entries[0]
        XCTAssertEqual(first.path, "/Applications/Blocker.app/Contents/PlugIns/Extension.appex")
        XCTAssertEqual(first.sdk, "com.apple.Safari.web-extension")
        XCTAssertEqual(first.parentBundle, "/Applications/Blocker.app")
        XCTAssertEqual(first.displayName, "Blocker per Safari")
        XCTAssertEqual(first.shortName, "Blocker")
        XCTAssertEqual(first.parentName, "Blocker")
        XCTAssertNil(entries[1].displayName, "«(null)» vuol dire che il nome manca")

        XCTAssertFalse(Extensions.isApple(entries[0]))
        XCTAssertFalse(Extensions.isApple(entries[1]))
        XCTAssertTrue(Extensions.isApple(entries[2]))
        XCTAssertEqual(Extensions.parsePluginKit(""), [])
        XCTAssertEqual(Extensions.parsePluginKit("No matching plug-ins found.\n"), [])
    }

    func testPluginKitItems() {
        let entries = Extensions.parsePluginKit(pluginKitOutput)
        let safari = Extensions.item(for: entries[0])
        XCTAssertEqual(safari.kind, .safari)
        XCTAssertEqual(safari.name, "Blocker per Safari")
        XCTAssertEqual(safari.container, "Blocker")
        XCTAssertEqual(safari.type, "Estensione web di Safari")
        XCTAssertEqual(safari.status, .active)
        XCTAssertEqual(safari.pluginKitID, "com.example.Blocker.Extension")
        // Safari dice che è spenta: vale quello.
        XCTAssertEqual(Extensions.item(for: entries[0], safariState: ["com.example.Blocker.Extension": false]).status, .inactive)

        let finder = Extensions.item(for: entries[1])
        XCTAssertEqual(finder.kind, .app)
        XCTAssertEqual(finder.type, "Estensione del Finder")
        XCTAssertEqual(finder.status, .inactive)
        XCTAssertEqual(finder.container, "Sync", "senza nome dell'app si usa quello della cartella")
        XCTAssertEqual(finder.name, "com.example.Sync.FinderSync")

        XCTAssertEqual(Extensions.status(election: nil), .automatic)
        XCTAssertEqual(Extensions.typeLabel(sdk: "com.apple.widgetkit-extension"), "Widget")
        XCTAssertEqual(Extensions.typeLabel(sdk: "com.example.sconosciuto"), "Altro (com.example.sconosciuto)")
        XCTAssertEqual(Extensions.typeLabel(sdk: nil), "Estensione di un'app")
    }

    func testIdentifierValidation() {
        XCTAssertTrue(Extensions.isValidIdentifier("com.example.App-1_beta.Extension"))
        XCTAssertFalse(Extensions.isValidIdentifier(""))
        XCTAssertFalse(Extensions.isValidIdentifier("com.example app"))
        XCTAssertFalse(Extensions.isValidIdentifier("com.example;rm"))
        XCTAssertFalse(Extensions.isValidIdentifier("-e"))
        XCTAssertFalse(Extensions.isValidIdentifier("com.example/../x"))
        XCTAssertFalse(Extensions.isValidIdentifier("com.esempio.città"))
        // Un identificativo non valido non arriva mai a pluginkit.
        let result = Extensions.setEnabled(false, id: "x; rm -rf ~", name: "prova")
        XCTAssertFalse(result.ok)
    }

    func testParseSystemExtensions() {
        let output = """
        2 extension(s)
        --- com.apple.system_extension.network_extension
        enabled\tactive\tteamID\tbundleID (version)\tname\t[state]
        *\t*\tABCDE12345\tcom.example.vpn.tunnel (3.2/45)\tEsempio VPN\t[activated enabled]
        \t\tABCDE12345\tcom.example.vpn.old (3.0/40)\tEsempio VPN\t[terminated waiting to uninstall on reboot]
        --- com.apple.system_extension.endpoint_security
        enabled\tactive\tteamID\tbundleID (version)\tname\t[state]
        """
        let entries = Extensions.parseSystemExtensions(output)
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].bundleID, "com.example.vpn.tunnel")
        XCTAssertEqual(entries[0].teamID, "ABCDE12345")
        XCTAssertEqual(entries[0].name, "Esempio VPN")
        XCTAssertEqual(entries[0].state, "activated enabled")
        XCTAssertEqual(entries[0].category, "com.apple.system_extension.network_extension")
        XCTAssertTrue(entries[0].enabled && entries[0].active)
        XCTAssertFalse(entries[1].enabled)

        XCTAssertEqual(Extensions.item(for: entries[0]).status, .active)
        XCTAssertEqual(Extensions.item(for: entries[0]).signature, "Sviluppatore ABCDE12345")
        XCTAssertEqual(Extensions.item(for: entries[1]).status, .inactive)
        XCTAssertEqual(Extensions.parseSystemExtensions("0 extension(s)\n"), [])
    }

    func testChromiumStatus() {
        let settings: [String: Any] = [
            "accesa": ["state": 1],
            "spenta": ["state": 0],
            "motivo": ["disable_reasons": [1]],
            "nuova": ["manifest": ["name": "x"]],
        ]
        XCTAssertEqual(Extensions.chromiumStatus(id: "accesa", settings: settings), .active)
        XCTAssertEqual(Extensions.chromiumStatus(id: "spenta", settings: settings), .inactive)
        XCTAssertEqual(Extensions.chromiumStatus(id: "motivo", settings: settings), .inactive)
        XCTAssertEqual(Extensions.chromiumStatus(id: "nuova", settings: settings), .active)
        XCTAssertEqual(Extensions.chromiumStatus(id: "assente", settings: settings), .unknown)
    }
}

// MARK: - Strumenti di sviluppo: versioni da tenere

final class DevToolsVersionsTests: XCTestCase {
    func testNDKKeepsTheNewest() {
        let split = DevTools.splitVersions(["25.1.8937393", "26.1.10909125", "21.4.7075529"], keep: 1)
        XCTAssertEqual(split.keep, ["26.1.10909125"])
        XCTAssertEqual(Set(split.old), ["25.1.8937393", "21.4.7075529"])
    }

    func testBuildToolsKeepTheTwoNewest() {
        let split = DevTools.splitVersions(["30.0.3", "33.0.1", "34.0.0", "35.0.0"], keep: 2)
        XCTAssertEqual(split.keep, ["35.0.0", "34.0.0"])
        XCTAssertEqual(split.old, ["30.0.3", "33.0.1"])
        XCTAssertEqual(DevTools.newestVersions(["30.0.3", "33.0.1", "34.0.0", "35.0.0"], count: 2), ["35.0.0", "34.0.0"])
        // Con una sola versione non c'è nulla da togliere.
        XCTAssertEqual(DevTools.splitVersions(["34.0.0"], keep: 2).old, [])
        XCTAssertEqual(DevTools.splitVersions([], keep: 2).old, [])
    }

    func testPlatformsCompareNumbersAndKeepUnknownNames() {
        let split = DevTools.splitVersions(["android-33", "android-34", "android-9", "android-UpsideDownCake"], keep: 2)
        XCTAssertEqual(split.keep, ["android-34", "android-33", "android-UpsideDownCake"],
                       "9 è più vecchia di 33 (si confrontano i numeri) e i nomi senza numero si tengono")
        XCTAssertEqual(split.old, ["android-9"])
    }

    func testNvmKeepsDefaultAndNewest() {
        let versions = ["v18.19.0", "v20.11.0", "v20.9.0", "v21.5.0"]
        XCTAssertEqual(Set(DevTools.nvmKeep(versions: versions, defaultAlias: "20\n").keys), ["v21.5.0", "v20.11.0"])
        XCTAssertEqual(DevTools.nvmKeep(versions: versions, defaultAlias: "20")["v20.11.0"], "la versione predefinita di nvm")
        XCTAssertEqual(Set(DevTools.nvmKeep(versions: versions, defaultAlias: "v18.19.0").keys), ["v21.5.0", "v18.19.0"])
        XCTAssertEqual(Set(DevTools.nvmKeep(versions: versions, defaultAlias: nil).keys), ["v21.5.0"])
        XCTAssertEqual(Set(DevTools.nvmKeep(versions: versions, defaultAlias: "system").keys), ["v21.5.0"])
        XCTAssertEqual(DevTools.nvmKeep(versions: [], defaultAlias: "20"), [:])

        XCTAssertEqual(DevTools.nvmDefaultVersion(alias: "node", versions: versions), "v21.5.0")
        XCTAssertEqual(DevTools.nvmDefaultVersion(alias: "lts/*", versions: versions,
                                                  aliases: ["lts/*": "lts/iron", "lts/iron": "v20.9.0\n"]), "v20.9.0")
        XCTAssertNil(DevTools.nvmDefaultVersion(alias: "lts/iron", versions: versions), "alias che non si riesce a seguire")
        XCTAssertNil(DevTools.nvmDefaultVersion(alias: "16", versions: versions), "versione non installata")
        XCTAssertNil(DevTools.nvmDefaultVersion(alias: "", versions: versions))
    }

    func testGradleKeepsNewestPerMajorVersion() {
        let names = ["gradle-7.4-bin", "gradle-7.6.3-bin", "gradle-8.5-bin", "gradle-8.5-all", "gradle-8.2-all", "strano"]
        XCTAssertEqual(DevTools.gradleDistsToKeep(names), ["gradle-7.6.3-bin", "gradle-8.5-bin", "gradle-8.5-all", "strano"])
        XCTAssertEqual(DevTools.gradleVersion("gradle-8.10.2-bin"), "8.10.2")
        XCTAssertNil(DevTools.gradleVersion("maven-3.9"))
        XCTAssertEqual(DevTools.gradleDistsToKeep(["gradle-8.9-bin", "gradle-8.10-bin"]), ["gradle-8.10-bin"],
                       "8.10 è più recente di 8.9")
    }

    func testRustupDefaultToolchain() {
        let settings = """
        default_host_triple = "aarch64-apple-darwin"
        default_toolchain = "stable-aarch64-apple-darwin"
        profile = "default"
        version = "12"
        """
        XCTAssertEqual(DevTools.rustupDefaultToolchain(settings: settings), "stable-aarch64-apple-darwin")
        XCTAssertNil(DevTools.rustupDefaultToolchain(settings: "profile = \"default\""))
    }

    func testUnavailableSimulators() {
        let devices: [String: [[String: Any]]] = [
            "com.apple.CoreSimulator.SimRuntime.iOS-17-0": [
                ["udid": "A", "isAvailable": false, "dataPathSize": 1_000],
                ["udid": "B", "isAvailable": true, "dataPathSize": 5_000],
            ],
            "com.apple.CoreSimulator.SimRuntime.iOS-15-0": [
                ["udid": "C", "availability": "(unavailable, runtime profile not found)", "dataPathSize": 2_000],
            ],
        ]
        let stale = DevTools.unavailableSimulators(devices)
        XCTAssertEqual(stale.count, 2)
        XCTAssertEqual(stale.bytes, 3_000)
    }

    func testNewProjectArtifactsNeedTheirMarker() {
        XCTAssertEqual(DevTools.artifacts["target"], ["Cargo.toml", "pom.xml"])
        XCTAssertEqual(DevTools.artifacts["vendor"], ["composer.json"])
        XCTAssertEqual(DevTools.artifacts[".venv"], ["requirements.txt", "pyproject.toml"])
        XCTAssertEqual(DevTools.artifacts["build"]?.contains("pubspec.yaml"), true)
        XCTAssertEqual(DevTools.artifacts["node_modules"], ["package.json"], "le regole di prima restano")
        for name in DevTools.artifacts.keys {
            XCTAssertNotNil(DevTools.rebuildHint[name], "manca la spiegazione per \(name)")
        }
        // Docker si pulisce solo dal Terminale, mai da OmniTools.
        XCTAssertFalse(DevTools.dockerInstalled(candidates: ["/percorso/che/non/esiste/docker"]))
        XCTAssertEqual(DevTools.dockerPruneCommand, "docker system prune -a")
    }
}

// MARK: - Spazio nel cloud

final class CloudEvictTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    func testStaleByDate() {
        XCTAssertTrue(CloudEvict.isStale(lastUsed: daysAgo(400), months: 6, now: now))
        XCTAssertTrue(CloudEvict.isStale(lastUsed: daysAgo(200), months: 6, now: now))
        XCTAssertFalse(CloudEvict.isStale(lastUsed: daysAgo(150), months: 6, now: now))
        XCTAssertFalse(CloudEvict.isStale(lastUsed: daysAgo(1), months: 6, now: now))
        XCTAssertFalse(CloudEvict.isStale(lastUsed: nil, months: 6, now: now), "senza data nota non si propone mai")
        XCTAssertTrue(CloudEvict.isStale(lastUsed: daysAgo(100), months: 3, now: now))
        XCTAssertFalse(CloudEvict.isStale(lastUsed: daysAgo(400), months: 24, now: now))
    }

    func testLastUseIsTheMostRecentKnownDate() {
        XCTAssertEqual(CloudEvict.lastUse([daysAgo(300), nil, daysAgo(10), daysAgo(90)]), daysAgo(10))
        XCTAssertNil(CloudEvict.lastUse([nil, nil]))
        // Aperto un anno fa ma modificato ieri: non è «non usato».
        let last = CloudEvict.lastUse([daysAgo(365), daysAgo(1)])
        XCTAssertFalse(CloudEvict.isStale(lastUsed: last, months: 6, now: now))
    }

    func testStaleItemsFilterAndOrder() {
        func item(_ name: String, _ bytes: Int64, _ days: Double?) -> CloudDownload {
            CloudDownload(url: URL(fileURLWithPath: "/tmp/icloud/" + name), bytes: bytes, lastUsed: days.map { daysAgo($0) })
        }
        let items = [
            item("piccolo-vecchio.txt", 10_000, 500),
            item("grande-vecchio.mov", 900_000_000, 400),
            item("grande-recente.mov", 800_000_000, 20),
            item("medio-vecchio.pdf", 50_000_000, 300),
            item("senza-data.zip", 700_000_000, nil),
        ]
        let stale = CloudEvict.staleItems(items, months: 6, minBytes: 1_000_000, now: now)
        XCTAssertEqual(stale.map(\.url.lastPathComponent), ["grande-vecchio.mov", "medio-vecchio.pdf"])
        XCTAssertEqual(CloudEvict.staleItems(items, months: 6, now: now).count, 3, "senza soglia entra anche il file piccolo")
        XCTAssertEqual(CloudEvict.staleItems(items, months: 24, now: now), [])

        var report = CloudSpaceReport()
        report.candidates = stale
        XCTAssertEqual(report.freeableBytes, 950_000_000)
    }

    func testEvictRefusesFilesOutsideICloud() throws {
        let tmp = try Wave2TempFolder()
        let file = try tmp.file("Documents/nota.txt", text: "ciao")
        let result = CloudEvict.evict([CloudDownload(url: file, bytes: 4, lastUsed: nil)], policy: .default, home: tmp.url.path)
        XCTAssertEqual(result.evicted, [])
        XCTAssertEqual(result.skipped.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "il file non si tocca")
    }

    func testProviderNamesAndLocalFiles() throws {
        XCTAssertEqual(CloudEvict.providerName("GoogleDrive-nome@esempio.it"), "Google Drive (nome@esempio.it)")
        XCTAssertEqual(CloudEvict.providerName("OneDrive-Personale"), "OneDrive (Personale)")
        XCTAssertEqual(CloudEvict.providerName("Dropbox"), "Dropbox")
        let tmp = try Wave2TempFolder()
        let file = try tmp.file("locale.txt", text: "ciao")
        XCTAssertFalse(CloudEvict.isDataless(file.path), "un file normale è sul Mac")
        XCTAssertFalse(CloudEvict.isDataless(tmp.url.path + "/non-esiste"))
        // Senza iCloud e senza altri cloud il rapporto è vuoto.
        let report = CloudEvict.scan(home: tmp.url.path)
        XCTAssertFalse(report.iCloudFound)
        XCTAssertEqual(report.downloadedBytes, 0)
        XCTAssertTrue(report.candidates.isEmpty && report.others.isEmpty)
    }
}
#endif
