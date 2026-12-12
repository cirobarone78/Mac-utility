#if os(macOS)
import XCTest
@testable import UtilityCore

/// Una cartella temporanea che si cancella da sola a fine test (come in CommandsTests).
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
    func file(_ relative: String, bytes: Int = 0) throws -> URL {
        let target = url.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: bytes).write(to: target)
        return target
    }

    func folder(_ relative: String) throws -> URL {
        let dir = url.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

final class FolderRulesTests: XCTestCase {
    let noRules = SafetyPolicy(neverTouchPaths: [], neverTouchNames: [])
    let fm = FileManager.default

    /// Un file con la data di modifica all'indietro: supera il filtro «toccato negli ultimi 2 minuti».
    @discardableResult
    private func oldFile(_ t: TempFolder, _ name: String, bytes: Int = 3, hoursAgo: Double = 1) throws -> URL {
        let url = try t.file(name, bytes: bytes)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -hoursAgo * 3600)],
                             ofItemAtPath: url.path)
        return url
    }

    // MARK: - Condizioni

    func testMatchingByExtensionKindNameAndSize() throws {
        let t = try TempFolder()
        let watched = try t.folder("Sorvegliata")
        func make(_ name: String, bytes: Int = 3) throws {
            let url = watched.appendingPathComponent(name)
            try Data(repeating: 0x41, count: bytes).write(to: url)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: url.path)
        }
        try make("Zoom.dmg")
        try make("setup.pkg")
        try make("relazione.pdf")
        try make("Schermata 2026-12-01.png")
        try make("grande.zip", bytes: 2_500_000)
        try fm.createDirectory(at: watched.appendingPathComponent("Sottocartella"), withIntermediateDirectories: true)
        try Data().write(to: watched.appendingPathComponent(".nascosto.dmg"))

        // Per estensione.
        var rule = FolderRule(name: "installer", folder: watched.path, extensions: ["dmg", ".PKG"], action: .trash)
        var names = FolderRules.preview(rule, policy: noRules).map { $0.url.lastPathComponent }
        XCTAssertEqual(Set(names), ["Zoom.dmg", "setup.pkg"])

        // Per famiglia (FileKind) + nome con alternative separate da virgola.
        rule = FolderRule(name: "screenshot", folder: watched.path, kind: .images,
                          nameContains: "Schermata, Screenshot, Istantanea", action: .trash)
        names = FolderRules.preview(rule, policy: noRules).map { $0.url.lastPathComponent }
        XCTAssertEqual(names, ["Schermata 2026-12-01.png"])

        // Per dimensione (sopra 2 MB): solo il file grande; mai cartelle o nascosti.
        rule = FolderRule(name: "grandi", folder: watched.path, minSizeMB: 2, action: .trash)
        names = FolderRules.preview(rule, policy: noRules).map { $0.url.lastPathComponent }
        XCTAssertEqual(names, ["grande.zip"])
    }

    func testAgeUsesAddedDateFirstThenModified() {
        let rule = FolderRule(name: "vecchi", folder: "/tmp/x", minAgeDays: 30, action: .trash)
        let now = Date()
        let url = URL(fileURLWithPath: "/tmp/x/a.pdf")
        let longAgo = now.addingTimeInterval(-40 * 86_400)

        // Vecchio abbastanza (data di aggiunta 40 giorni fa).
        XCTAssertTrue(FolderRules.matches(rule, .init(url: url, bytes: 10, date: longAgo, modified: longAgo), now: now))
        // Aggiunto da poco anche se la modifica è vecchia (es. download con data del server): non si tocca.
        XCTAssertFalse(FolderRules.matches(rule, .init(url: url, bytes: 10,
                                                       date: now.addingTimeInterval(-10 * 86_400),
                                                       modified: longAgo), now: now))
        // Senza alcuna data non si può giudicare l'età: per prudenza non corrisponde.
        XCTAssertFalse(FolderRules.matches(rule, .init(url: url, bytes: 10, date: nil, modified: longAgo), now: now))
    }

    func testSkipsPartialDownloadsAndFreshFiles() throws {
        let t = try TempFolder()
        let watched = try t.folder("Download")
        try oldFile(t, "Download/film.mp4.crdownload")
        try oldFile(t, "Download/pacchetto.part")
        try oldFile(t, "Download/safari.download")
        _ = try t.file("Download/appena-scritto.pdf", bytes: 3)   // modificato adesso
        try oldFile(t, "Download/pronto.pdf")

        let rule = FolderRule(name: "tutto", folder: watched.path, action: .trash)
        let names = FolderRules.preview(rule, policy: noRules).map { $0.url.lastPathComponent }
        XCTAssertEqual(names, ["pronto.pdf"])

        // Lo stesso filtro «ultimi 2 minuti», alla pura: modificato ora → mai.
        let fresh = FolderRules.Candidate(url: watched.appendingPathComponent("x.pdf"),
                                          bytes: 1, date: Date(), modified: Date())
        XCTAssertFalse(FolderRules.matches(rule, fresh, now: Date()))
    }

    // MARK: - Rifiuti di sicurezza

    func testRefusesProtectedAndSystemAndHomePaths() throws {
        let t = try TempFolder()
        let watched = try t.folder("Sorvegliata")
        let home = NSHomeDirectory()

        // La home intera, mai.
        XCTAssertNotNil(FolderRules.checkProblem(
            FolderRule(name: "r", folder: home, action: .trash), policy: noRules))
        // Cartelle di sistema, mai (anche con regole dell'utente svuotate).
        XCTAssertNotNil(FolderRules.checkProblem(
            FolderRule(name: "r", folder: "/usr", action: .trash), policy: noRules))
        XCTAssertNotNil(FolderRules.checkProblem(
            FolderRule(name: "r", folder: "/", action: .trash), policy: noRules))
        // Zone protette dalle Regole di sicurezza (es. la Posta), né come sorvegliata né come destinazione.
        XCTAssertNotNil(FolderRules.checkProblem(
            FolderRule(name: "r", folder: home + "/Library/Mail", action: .trash), policy: .default))
        XCTAssertNotNil(FolderRules.checkProblem(
            FolderRule(name: "r", folder: watched.path, action: .move, target: home + "/Library/Mail"),
            policy: .default))
        // Spostare senza destinazione non ha senso.
        XCTAssertNotNil(FolderRules.checkProblem(
            FolderRule(name: "r", folder: watched.path, action: .move), policy: noRules))
        // Una cartella normale nella home va benissimo.
        XCTAssertNil(FolderRules.checkProblem(
            FolderRule(name: "r", folder: home + "/Downloads", action: .trash), policy: .default))
    }

    func testRefusesTargetInsideWatchedFolder() throws {
        let t = try TempFolder()
        let watched = try t.folder("Sorvegliata")
        let inside = try t.folder("Sorvegliata/Dentro")
        let outside = try t.folder("Fuori")

        XCTAssertNotNil(FolderRules.checkProblem(
            FolderRule(name: "r", folder: watched.path, action: .move, target: inside.path), policy: noRules))
        XCTAssertNotNil(FolderRules.checkProblem(
            FolderRule(name: "r", folder: watched.path, action: .move, target: watched.path), policy: noRules))
        XCTAssertNil(FolderRules.checkProblem(
            FolderRule(name: "r", folder: watched.path, action: .move, target: outside.path), policy: noRules))
        // Con un problema, anteprima vuota ed esecuzione a vuoto con il motivo.
        let bad = FolderRule(name: "r", folder: watched.path, action: .move, target: inside.path)
        XCTAssertTrue(FolderRules.preview(bad, policy: noRules).isEmpty)
        let result = FolderRules.apply(bad, policy: noRules, recordsFolder: t.url.appendingPathComponent("op"))
        XCTAssertEqual(result.moved, 0)
        XCTAssertFalse(result.errors.isEmpty)
    }

    // MARK: - Esecuzione, collisioni, Cronologia

    func testApplyMovesWritesOneRestorableRecord() throws {
        let t = try TempFolder()
        let watched = try t.folder("Sorvegliata")
        let target = t.url.appendingPathComponent("Destinazione")   // non esiste: va creata
        let records = t.url.appendingPathComponent("operazioni")
        try oldFile(t, "Sorvegliata/a.pdf", bytes: 5)
        try oldFile(t, "Sorvegliata/b.pdf", bytes: 7)

        let rule = FolderRule(name: "PDF in ordine", folder: watched.path,
                              extensions: ["pdf"], action: .move, target: target.path)
        let result = FolderRules.apply(rule, policy: noRules, recordsFolder: records)
        XCTAssertEqual(result.moved, 2)
        XCTAssertEqual(result.bytes, 12)
        XCTAssertNotNil(result.operationID)
        XCTAssertTrue(fm.fileExists(atPath: target.appendingPathComponent("a.pdf").path))

        // UNA sola voce in Cronologia, del tipo giusto, con mosse che il ripristino accetterà.
        let list = OperationLog.list(in: records)
        XCTAssertEqual(list.count, 1)
        let record = list[0]
        XCTAssertEqual(record.kind, FolderRules.operationKind)
        XCTAssertEqual(record.moves.count, 2)
        XCTAssertFalse(record.createdFolders.isEmpty)
        for move in record.moves {
            XCTAssertTrue(OperationLog.isPlausible(move, kind: record.kind, policy: noRules))
        }

        // Il ripristino rimette tutto al suo posto e toglie la cartella creata (vuota).
        let restore = OperationLog.restore(record, in: records, policy: noRules)
        XCTAssertEqual(restore.restored, 2)
        XCTAssertTrue(fm.fileExists(atPath: watched.appendingPathComponent("a.pdf").path))
        XCTAssertFalse(fm.fileExists(atPath: target.path))
    }

    func testCollisionNamingNeverOverwrites() throws {
        let t = try TempFolder()
        let watched = try t.folder("Sorvegliata")
        let target = try t.folder("Destinazione")
        try t.file("Destinazione/a.txt", bytes: 1)
        try t.file("Destinazione/a 2.txt", bytes: 1)
        try oldFile(t, "Sorvegliata/a.txt", bytes: 9)

        let rule = FolderRule(name: "r", folder: watched.path, action: .move, target: target.path)
        let result = FolderRules.apply(rule, policy: noRules,
                                       recordsFolder: t.url.appendingPathComponent("op"))
        XCTAssertEqual(result.moved, 1)
        XCTAssertTrue(fm.fileExists(atPath: target.appendingPathComponent("a 3.txt").path))
        // Gli originali non vengono toccati.
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("a.txt")).count, 1)
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("a 3.txt")).count, 9)
    }

    func testTrashActionRecordsMovesForRestore() throws {
        let t = try TempFolder()
        let watched = try t.folder("Download")
        let fakeTrash = try t.folder(".Trash")
        let records = t.url.appendingPathComponent("operazioni")
        try oldFile(t, "Download/vecchio.dmg", bytes: 4)

        let rule = FolderRule(name: "installer", folder: watched.path, extensions: ["dmg"], action: .trash)
        // Cestino finto nei test: stesso contratto di FileManager.trashItem (restituisce il nuovo percorso).
        let result = FolderRules.apply(rule, policy: noRules, recordsFolder: records) { url in
            let dest = fakeTrash.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: dest)
            return dest.path
        }
        XCTAssertEqual(result.trashed, 1)
        XCTAssertFalse(fm.fileExists(atPath: watched.appendingPathComponent("vecchio.dmg").path))

        let record = OperationLog.list(in: records)[0]
        XCTAssertTrue(record.moves[0].toTrash)
        XCTAssertTrue(OperationLog.isPlausible(record.moves[0], kind: record.kind, policy: noRules))
        let restore = OperationLog.restore(record, in: records, policy: noRules)
        XCTAssertEqual(restore.restored, 1)
        XCTAssertTrue(fm.fileExists(atPath: watched.appendingPathComponent("vecchio.dmg").path))
    }

    func testMonthlySubfolder() throws {
        let t = try TempFolder()
        let watched = try t.folder("Sorvegliata")
        let target = try t.folder("Archivio")
        let records = t.url.appendingPathComponent("op")
        try oldFile(t, "Sorvegliata/foto.png", bytes: 2)

        let rule = FolderRule(name: "r", folder: watched.path, action: .move,
                              target: target.path, monthlySubfolder: true)
        let result = FolderRules.apply(rule, policy: noRules, recordsFolder: records)
        XCTAssertEqual(result.moved, 1)
        let subfolders = try fm.contentsOfDirectory(atPath: target.path)
        XCTAssertEqual(subfolders.count, 1)
        // «2026-12»: quattro cifre, trattino, due cifre.
        XCTAssertNotNil(subfolders[0].range(of: #"^\d{4}-\d{2}$"#, options: .regularExpression))
        XCTAssertTrue(fm.fileExists(atPath: target.appendingPathComponent(subfolders[0] + "/foto.png").path))
    }

    // MARK: - Salvataggio e regole pronte

    func testStoreRoundTripAndPermissions() throws {
        let t = try TempFolder()
        let file = t.url.appendingPathComponent("regole-automatiche.json")
        var rule = FolderRule(name: "Prova", enabled: false, folder: "~/Downloads",
                              kind: .installers, nameContains: "zoom", extensions: ["dmg"],
                              minAgeDays: 7, minSizeMB: 100,
                              action: .move, target: "~/Documents/Archivio", monthlySubfolder: true)
        rule.lastRun = Date(timeIntervalSince1970: 1_700_000_000)
        rule.lastResult = "2 spostati."
        FolderRulesStore.save([rule], to: file)

        let loaded = FolderRulesStore.load(from: file)
        XCTAssertEqual(loaded, [rule])
        let mode = (try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.int16Value
        XCTAssertEqual(mode, 0o600)
        // File mancante o rovinato: elenco vuoto, senza esplodere.
        XCTAssertEqual(FolderRulesStore.load(from: t.url.appendingPathComponent("manca.json")), [])
        try Data("rotto".utf8).write(to: file)
        XCTAssertEqual(FolderRulesStore.load(from: file), [])
    }

    func testTemplates() {
        let templates = FolderRules.templates(home: "/Users/prova")
        XCTAssertEqual(templates.count, 3)
        // Quella che cestina TUTTI i download vecchi si aggiunge spenta.
        XCTAssertFalse(templates[0].enabled)
        XCTAssertEqual(templates[0].action, .trash)
        XCTAssertEqual(templates[0].minAgeDays, 30)
        XCTAssertEqual(templates[1].target, "/Users/prova/Pictures/Screenshot")
        XCTAssertEqual(FolderRules.normalizedExtensions(templates[2].extensions), ["dmg", "pkg"])
    }
}
#endif
