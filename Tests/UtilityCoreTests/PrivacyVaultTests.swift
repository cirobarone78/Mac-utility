#if os(macOS)
import XCTest
@testable import UtilityCore

/// Prove per la revisione di sicurezza: furti di dati, registro, copia verificata della cassaforte.
final class PrivacyVaultTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("OmniToolsTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func breach(_ data: [String]) -> Breach {
        Breach(name: "Prova", title: "Prova", domain: "esempio.it", date: "2024-01-01",
               accounts: 1, data: data, description: "")
    }

    // MARK: Furti di dati

    func testPasswordHintsAreNotPasswords() {
        XCTAssertFalse(breach(["Email addresses", "Password hints"]).includesPasswords)
        XCTAssertFalse(breach(["Indirizzi email", "Suggerimenti password"]).includesPasswords)
        XCTAssertFalse(breach([]).includesPasswords)
        XCTAssertTrue(breach(["Email addresses", "Passwords"]).includesPasswords)
        XCTAssertTrue(breach(["Indirizzi email", "Password"]).includesPasswords)
        // La traduzione usata dall'app porta «Passwords» a «Password» e lascia distinti i suggerimenti.
        XCTAssertTrue(breach(["Passwords"].map(BreachCheck.translate)).includesPasswords)
        XCTAssertFalse(breach(["Password hints"].map(BreachCheck.translate)).includesPasswords)
    }

    func testEmailEncodingForHIBP() throws {
        let plus = try XCTUnwrap(BreachCheck.encodeAccount("  nome+etichetta@esempio.it "))
        XCTAssertFalse(plus.contains("+"))
        XCTAssertTrue(plus.contains("%2B"))
        XCTAssertEqual(plus.removingPercentEncoding, "nome+etichetta@esempio.it")

        let odd = try XCTUnwrap(BreachCheck.encodeAccount("a/b?c#d@esempio.it"))
        XCTAssertFalse(odd.contains("/"))
        XCTAssertFalse(odd.contains("?"))
        XCTAssertFalse(odd.contains("#"))
        XCTAssertEqual(odd.removingPercentEncoding, "a/b?c#d@esempio.it")
        // L'indirizzo web che ne esce resta valido e con un solo pezzo dopo «breachedaccount».
        let url = try XCTUnwrap(URL(string: "https://haveibeenpwned.com/api/v3/breachedaccount/\(odd)?truncateResponse=false"))
        XCTAssertEqual(url.query, "truncateResponse=false")
        XCTAssertNil(url.fragment)
        XCTAssertTrue(url.absoluteString.hasPrefix("https://haveibeenpwned.com/api/v3/breachedaccount/\(odd)?"))

        XCTAssertNil(BreachCheck.encodeAccount("   "))
    }

    // MARK: Registro

    func testJournalRotation() throws {
        let fm = FileManager.default
        let log = folder.appendingPathComponent("registro.log")
        let archive = folder.appendingPathComponent("registro.1.log")
        XCTAssertEqual(Journal.archiveURL(for: log).path, archive.path)

        Journal.append(lines: ["PRIMA\tuno"], to: log, maxBytes: 200)
        XCTAssertTrue(fm.fileExists(atPath: log.path))
        XCTAssertFalse(fm.fileExists(atPath: archive.path))
        let mode = try XCTUnwrap(try fm.attributesOfItem(atPath: log.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(mode.intValue & 0o777, 0o600)

        // Sotto la soglia si continua ad aggiungere allo stesso file.
        Journal.append(lines: ["PRIMA\tdue"], to: log, maxBytes: 200)
        XCTAssertFalse(fm.fileExists(atPath: archive.path))
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8).split(separator: "\n").count, 2)

        // Oltre la soglia: il file pieno diventa registro.1.log e si riparte da capo.
        Journal.append(lines: [String(repeating: "x", count: 300)], to: log, maxBytes: 200)
        XCTAssertFalse(fm.fileExists(atPath: archive.path))   // la rotazione avviene prima della scrittura successiva
        Journal.append(lines: ["DOPO\ttre"], to: log, maxBytes: 200)
        XCTAssertTrue(fm.fileExists(atPath: archive.path))
        let old = try String(contentsOf: archive, encoding: .utf8)
        let new = try String(contentsOf: log, encoding: .utf8)
        XCTAssertTrue(old.contains("PRIMA\tuno"))
        XCTAssertFalse(old.contains("DOPO"))
        XCTAssertTrue(new.contains("DOPO\ttre"))
        XCTAssertFalse(new.contains("PRIMA"))
        let newMode = try XCTUnwrap(try fm.attributesOfItem(atPath: log.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(newMode.intValue & 0o777, 0o600)

        // Una seconda rotazione sovrascrive l'archivio precedente.
        Journal.append(lines: [String(repeating: "y", count: 300)], to: log, maxBytes: 200)
        Journal.append(lines: ["ANCORA\tquattro"], to: log, maxBytes: 200)
        let older = try String(contentsOf: archive, encoding: .utf8)
        XCTAssertTrue(older.contains("DOPO\ttre"))
        XCTAssertFalse(older.contains("PRIMA"))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path).sorted(), ["registro.1.log", "registro.log"])
    }

    // MARK: Cassaforte

    func testVaultCopyVerificationOnFiles() throws {
        let fm = FileManager.default
        let original = folder.appendingPathComponent("referto.pdf")
        try Data("contenuto delicato".utf8).write(to: original)
        let vault = folder.appendingPathComponent("cassaforte", isDirectory: true)
        try fm.createDirectory(at: vault, withIntermediateDirectories: true)

        let copy = vault.appendingPathComponent("referto.pdf")
        try Vault.copyVerified(original, to: copy)
        XCTAssertTrue(fm.fileExists(atPath: copy.path))
        XCTAssertTrue(fm.fileExists(atPath: original.path), "la copia verificata non tocca l'originale")
        XCTAssertNil(Vault.verifyCopy(original: original, copy: copy))
        XCTAssertEqual(try Vault.sha256(of: original), try Vault.sha256(of: copy))

        // Stessa dimensione, contenuto diverso: lo scopre l'impronta.
        try Data("contenuto delicatO".utf8).write(to: copy)
        XCTAssertNotNil(Vault.verifyCopy(original: original, copy: copy))
        // Dimensione diversa.
        try Data("corto".utf8).write(to: copy)
        XCTAssertNotNil(Vault.verifyCopy(original: original, copy: copy))
        // Copia mancante.
        try fm.removeItem(at: copy)
        XCTAssertNotNil(Vault.verifyCopy(original: original, copy: copy))

        // Una sorgente che non esiste: errore, e nessuna copia a metà lasciata in giro.
        XCTAssertThrowsError(try Vault.copyVerified(folder.appendingPathComponent("non-esiste.txt"), to: copy))
        XCTAssertFalse(fm.fileExists(atPath: copy.path))

        // Se al posto della copia c'è già un file, non viene né sovrascritto né cancellato.
        try Data("già qui".utf8).write(to: copy)
        XCTAssertThrowsError(try Vault.copyVerified(original, to: copy))
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "già qui")
        XCTAssertTrue(fm.fileExists(atPath: original.path))
    }

    func testVaultCopyVerificationOnFolders() throws {
        let fm = FileManager.default
        let original = folder.appendingPathComponent("Documenti delicati", isDirectory: true)
        let sub = original.appendingPathComponent("sotto/ancora", isDirectory: true)
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data("uno".utf8).write(to: original.appendingPathComponent("a.txt"))
        try Data("due due".utf8).write(to: sub.appendingPathComponent("b.txt"))
        try Data().write(to: original.appendingPathComponent(".nascosto"))

        try Data("finder".utf8).write(to: original.appendingPathComponent(".DS_Store"))

        let manifest = try XCTUnwrap(Vault.manifest(of: original))
        XCTAssertNil(manifest[".DS_Store"], "i file di servizio del Finder non contano nel confronto")
        XCTAssertEqual(manifest["a.txt"], 3)
        XCTAssertEqual(manifest["sotto/ancora/b.txt"], 7)
        XCTAssertEqual(manifest[".nascosto"], 0)
        XCTAssertEqual(manifest["sotto"], -1)

        let copy = folder.appendingPathComponent("cassaforte/Documenti delicati", isDirectory: true)
        try fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Vault.copyVerified(original, to: copy)
        XCTAssertNil(Vault.verifyCopy(original: original, copy: copy))

        // Un file con dimensione diversa nella copia.
        try Data("due".utf8).write(to: copy.appendingPathComponent("sotto/ancora/b.txt"))
        XCTAssertNotNil(Vault.verifyCopy(original: original, copy: copy))
        try Data("due due".utf8).write(to: copy.appendingPathComponent("sotto/ancora/b.txt"))
        XCTAssertNil(Vault.verifyCopy(original: original, copy: copy))

        // Un file mancante nella copia.
        try fm.removeItem(at: copy.appendingPathComponent("a.txt"))
        XCTAssertNotNil(Vault.verifyCopy(original: original, copy: copy))

        // Una cartella non è «uguale» a un file con lo stesso nome.
        let file = folder.appendingPathComponent("file.txt")
        try Data("x".utf8).write(to: file)
        XCTAssertNotNil(Vault.verifyCopy(original: original, copy: file))
    }

    func testVaultFreeNameAndCloudPaths() throws {
        try Data("x".utf8).write(to: folder.appendingPathComponent("nota.txt"))
        XCTAssertEqual(Vault.freeURL(for: "altra.txt", in: folder).lastPathComponent, "altra.txt")
        XCTAssertEqual(Vault.freeURL(for: "nota.txt", in: folder).lastPathComponent, "nota 2.txt")
        let taken: Set<String> = [folder.appendingPathComponent("nota 2.txt").path]
        XCTAssertEqual(Vault.freeURL(for: "nota.txt", in: folder, taken: taken).lastPathComponent, "nota 3.txt")

        let home = "/Users/prova"
        XCTAssertTrue(Vault.isCloudPath(URL(fileURLWithPath: home + "/Library/Mobile Documents/com~apple~CloudDocs/a.pdf"), home: home))
        XCTAssertTrue(Vault.isCloudPath(URL(fileURLWithPath: home + "/Library/CloudStorage/GoogleDrive-x/Il mio Drive/a.pdf"), home: home))
        XCTAssertFalse(Vault.isCloudPath(URL(fileURLWithPath: home + "/Documents/a.pdf"), home: home))
    }
}
#endif
