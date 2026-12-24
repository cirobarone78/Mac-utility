import XCTest
import SQLite3
@testable import UtilityCore

/// Una home finta in una cartella temporanea, con l'albero di Mail e Messaggi.
private final class FakeHome {
    let url: URL
    var path: String { url.path }

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("omnitools-mail-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    func file(_ relative: String, bytes: Int = 2048) throws -> URL {
        let target = url.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: bytes).write(to: target)
        return target
    }

    static let mailData = "Library/Mail/V10/ACC-1/INBOX.mbox/X1/Data/1"
    static let foto = mailData + "/Attachments/12345/2/foto.jpg"
    static let relazione = mailData + "/Attachments/12345/3/relazione.pdf"
    static let emlx = mailData + "/Messages/55.emlx"
    static let emlxpart = mailData + "/Attachments/9/1/part.emlxpart"
    static let envelope = "Library/Mail/V10/MailData/Envelope Index"
    static let legacyDownload = "Library/Mail Downloads/doc.pdf"
    static let containerDownload = "Library/Containers/com.apple.mail/Data/Library/Mail Downloads/p.key"
    static let video = "Library/Messages/Attachments/ab/cd/GUID-1/video.mov"
    static let plugin = "Library/Messages/Attachments/ab/cd/GUID-2/x.pluginPayloadAttachment"
    static let chatDB = "Library/Messages/chat.db"
    /// Documento-pacchetto (una cartella) tra gli allegati di Mail.
    static let pacchetto = mailData + "/Attachments/12345/4/tesi.pages"
    /// Documento-pacchetto in Messaggi: usato solo nei controlli sul percorso, non si crea su disco.
    static let pacchettoMsg = "Library/Messages/Attachments/ef/03/GUID-6/lucidi.key"

    /// Crea tutto l'albero di prova (chat.db finto, non un vero database).
    func populate() throws {
        for f in [Self.foto, Self.relazione, Self.emlx, Self.emlxpart, Self.envelope, Self.legacyDownload,
                  Self.containerDownload, Self.video, Self.plugin, Self.chatDB] {
            try file(f)
        }
        // Tre file interni da 2048 byte, uno in una sottocartella.
        for inner in ["Index.zip", "preview.jpg", "Data/x.json"] {
            try file(Self.pacchetto + "/" + inner)
        }
    }
}

final class MailAttachmentsTests: XCTestCase {
    /// Regole senza percorsi protetti: qui si prova il riconoscimento degli allegati, non le regole.
    private let permissive = SafetyPolicy(neverTouchPaths: [], neverTouchNames: [])

    // 1. La scansione trova solo gli allegati, mai messaggi, indici, database o dati delle app.
    func testScanFindsOnlyAttachments() throws {
        let home = try FakeHome()
        try home.populate()
        let r = MailAttachmentsScanner.scan(home: home.path, policy: permissive)
        XCTAssertEqual(r.items.count, 6)
        XCTAssertEqual(Set(r.items.map(\.url.lastPathComponent)),
                       ["foto.jpg", "relazione.pdf", "doc.pdf", "p.key", "video.mov", "tesi.pages"])
        XCTAssertTrue(r.unreadable.isEmpty)
        XCTAssertTrue(r.foundAnyRoot)

        func item(_ name: String) -> MailAttachment? { r.items.first { $0.url.lastPathComponent == name } }
        XCTAssertEqual(item("foto.jpg")?.source, .mail)
        XCTAssertEqual(item("foto.jpg")?.groupName, "INBOX")
        XCTAssertEqual(item("foto.jpg")?.kind, .images)
        XCTAssertEqual(item("doc.pdf")?.source, .mailDownloads)
        XCTAssertEqual(item("p.key")?.source, .mailDownloads)
        XCTAssertEqual(item("video.mov")?.source, .messages)
        // Il chat.db finto non si legge: la conversazione resta senza nome, il modulo funziona lo stesso.
        XCTAssertEqual(item("video.mov")?.groupName, "—")
        XCTAssertEqual(r.totalBytes, 5 * 2048 + 3 * 2048)

        // Il documento-pacchetto è una sola voce, con la somma del contenuto (anche Data/x.json).
        let tesi = item("tesi.pages")
        XCTAssertEqual(tesi?.bytes, 3 * 2048)
        XCTAssertEqual(tesi?.isPackage, true)
        XCTAssertEqual(tesi?.source, .mail)
        XCTAssertEqual(tesi?.groupName, "INBOX")
        XCTAssertEqual(tesi?.kind, .documents)
        XCTAssertEqual(item("foto.jpg")?.isPackage, false)
        // I suoi file interni non compaiono mai come voci separate.
        XCTAssertFalse(r.items.contains { $0.url.path.contains("tesi.pages/") })
    }

    func testNoRootsMeansNothingFound() throws {
        let home = try FakeHome()
        XCTAssertTrue(MailAttachmentsScanner.roots(home: home.path).isEmpty)
        let r = MailAttachmentsScanner.scan(home: home.path, policy: permissive)
        XCTAssertFalse(r.foundAnyRoot)
        XCTAssertTrue(r.items.isEmpty)
    }

    func testClassify() throws {
        let home = try FakeHome()
        try home.populate()
        let h = home.path
        XCTAssertTrue(MailAttachmentsScanner.classify(url: home.url.appendingPathComponent(FakeHome.foto), source: .mail, home: h))
        XCTAssertFalse(MailAttachmentsScanner.classify(url: home.url.appendingPathComponent(FakeHome.emlx), source: .mail, home: h))
        XCTAssertFalse(MailAttachmentsScanner.classify(url: home.url.appendingPathComponent(FakeHome.emlxpart), source: .mail, home: h))
        XCTAssertFalse(MailAttachmentsScanner.classify(url: home.url.appendingPathComponent(FakeHome.envelope), source: .mail, home: h))
        // Una cartella qualsiasi non è un allegato, nemmeno dentro Attachments…
        XCTAssertFalse(MailAttachmentsScanner.classify(url: home.url.appendingPathComponent(FakeHome.mailData + "/Attachments/12345"),
                                                       source: .mail, home: h))
        // …un documento-pacchetto sì.
        XCTAssertTrue(MailAttachmentsScanner.classify(url: home.url.appendingPathComponent(FakeHome.pacchetto),
                                                      source: .mail, home: h))
        XCTAssertTrue(MailAttachmentsScanner.classify(url: home.url.appendingPathComponent(FakeHome.video), source: .messages, home: h))
        XCTAssertFalse(MailAttachmentsScanner.classify(url: home.url.appendingPathComponent(FakeHome.plugin), source: .messages, home: h))
        XCTAssertFalse(MailAttachmentsScanner.classify(url: home.url.appendingPathComponent(FakeHome.chatDB), source: .messages, home: h))
        XCTAssertTrue(MailAttachmentsScanner.classify(url: home.url.appendingPathComponent(FakeHome.legacyDownload),
                                                      source: .mailDownloads, home: h))
    }

    // 2. Il nome della casella viene dalle cartelle .mbox; l'account resta solo nell'identificativo.
    func testMailGroup() {
        let home = "/Users/prova"
        let inbox = URL(fileURLWithPath: home + "/" + FakeHome.foto)
        XCTAssertEqual(MailAttachmentsScanner.mailGroup(url: inbox, home: home).name, "INBOX")
        XCTAssertEqual(MailAttachmentsScanner.mailGroup(url: inbox, home: home).id, "ACC-1/INBOX")
        let archive = URL(fileURLWithPath: home + "/Library/Mail/V10/ACC-1/Archivio.mbox/2019.mbox/X2/Data/Attachments/7/2/a.pdf")
        XCTAssertEqual(MailAttachmentsScanner.mailGroup(url: archive, home: home).name, "Archivio › 2019")
        XCTAssertEqual(MailAttachmentsScanner.messagesGroupKey(url: URL(fileURLWithPath: home + "/" + FakeHome.video), home: home),
                       "~/Library/Messages/Attachments/ab/cd/GUID-1/video.mov")
    }

    // 3. Le regole predefinite aprono solo i file di allegato dentro Mail e Messaggi.
    func testSafetyPolicyAttachmentException() {
        let home = "/Users/prova"
        let p = SafetyPolicy.default
        func url(_ r: String) -> URL { URL(fileURLWithPath: home + "/" + r) }
        for r in [FakeHome.foto, FakeHome.relazione, FakeHome.legacyDownload, FakeHome.containerDownload, FakeHome.video,
                  FakeHome.pacchetto, FakeHome.pacchettoMsg] {
            XCTAssertFalse(p.isProtected(url(r), home: home), r)
        }
        for r in [FakeHome.chatDB, FakeHome.emlx, FakeHome.emlxpart, FakeHome.envelope,
                  "Library/Messages/Attachments", "Library/Mail/V10", FakeHome.mailData + "/Attachments",
                  "Library/Messages/Attachments/ab/cd/GUID-1/note.plist", FakeHome.mailData + "/Attachments/12345/2/note.plist",
                  FakeHome.plugin, "Library/Mail/V10/ACC-1/INBOX.mbox/Info.plist",
                  "Library/Mail/V10/ACC-1/INBOX.mbox/X1/Data/1/Messages/56.partial.emlx", "Library/Mail/V10/MailData/Envelope Index-wal",
                  "Library/Messages/chat.db-wal", "Library/Messages/Archive/vecchio.jpg",
                  // I file interni di un pacchetto, un .json nudo tra gli allegati e un .pages fuori
                  // da Attachments restano protetti.
                  FakeHome.pacchetto + "/Data/x.json", FakeHome.mailData + "/Attachments/12345/2/dati.json",
                  "Library/Mail/V10/MailData/vecchio.pages"] {
            XCTAssertTrue(p.isProtected(url(r), home: home), r)
        }
        // L'eccezione vale solo nella home: fuori restano le regole di sempre.
        XCTAssertTrue(p.isProtected(URL(fileURLWithPath: "/System/Library/Mail/V10/A/Attachments/1/a.jpg"), home: home))
        // Le regole sui nomi valgono anche dentro l'eccezione.
        XCTAssertTrue(p.isProtected(url("Library/Messages/Attachments/ab/cd/G/firma.p12"), home: home))
    }

    // 4. Dimensione di un documento-pacchetto: somma dei file interni, con tetto agli elementi.
    func testPackageSize() throws {
        let home = try FakeHome()
        try home.file("doc.pages/Index.zip", bytes: 1000)
        try home.file("doc.pages/preview.jpg", bytes: 2000)
        try home.file("doc.pages/Data/x.json", bytes: 3000)
        let doc = home.url.appendingPathComponent("doc.pages")
        XCTAssertEqual(MailAttachmentsScanner.packageSize(doc), 6000)
        // Oltre il tetto ci si ferma: la stima resta per difetto (l'ordine di lettura non è garantito).
        let capped = MailAttachmentsScanner.packageSize(doc, maxEntries: 1)
        XCTAssertGreaterThanOrEqual(capped, 0)
        XCTAssertLessThan(capped, 6000)
    }

    // 5. Nomi delle chat dal database di Messaggi, letto in sola lettura.
    func testChatNames() throws {
        let home = try FakeHome()
        try home.file(FakeHome.video)
        let dbURL = home.url.appendingPathComponent(FakeHome.chatDB)
        XCTAssertEqual(MailAttachmentsScanner.chatNames(dbURL: dbURL), [:])     // non esiste ancora

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        let sql = """
            CREATE TABLE attachment (ROWID INTEGER PRIMARY KEY, filename TEXT);
            CREATE TABLE message_attachment_join (message_id INTEGER, attachment_id INTEGER);
            CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
            CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, display_name TEXT, chat_identifier TEXT);
            INSERT INTO attachment VALUES (1, '~/Library/Messages/Attachments/ab/cd/GUID-1/video.mov');
            INSERT INTO attachment VALUES (2, '~/Library/Messages/Attachments/ef/01/GUID-3/foto.heic');
            INSERT INTO attachment VALUES (3, '~/Library/Messages/Attachments/ef/02/GUID-4/nota.pdf');
            INSERT INTO message_attachment_join VALUES (10, 1), (11, 2), (12, 3);
            INSERT INTO chat_message_join VALUES (5, 10), (6, 11), (7, 12);
            INSERT INTO chat VALUES (5, 'Mamma', '+393331112222'), (6, '', 'chat123456789'), (7, NULL, '+393334445555');
            """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        let names = MailAttachmentsScanner.chatNames(dbURL: dbURL)
        XCTAssertEqual(names["~/Library/Messages/Attachments/ab/cd/GUID-1/video.mov"], "Mamma")
        XCTAssertEqual(names["~/Library/Messages/Attachments/ef/01/GUID-3/foto.heic"], "Gruppo")
        XCTAssertEqual(names["~/Library/Messages/Attachments/ef/02/GUID-4/nota.pdf"], "+393334445555")

        // La scansione usa il nome della chat come conversazione.
        let r = MailAttachmentsScanner.scan(home: home.path, policy: permissive)
        XCTAssertEqual(r.items.map(\.groupName), ["Mamma"])
        XCTAssertEqual(r.items.first?.group, "messaggi/Mamma")
    }

    // 6. Filtri e totali.
    func testFiltersAndGroupTotals() {
        let now = Date()
        let twoYears = Calendar.current.date(byAdding: .year, value: -2, to: now)!
        let oneYear = Calendar.current.date(byAdding: .year, value: -1, to: now)!
        func make(_ name: String, _ source: MailAttachment.Source, _ kind: FileKind, _ bytes: Int64, _ date: Date?,
                  _ group: String) -> MailAttachment {
            MailAttachment(url: URL(fileURLWithPath: "/tmp/\(name)"), bytes: bytes, date: date, kind: kind,
                           source: source, group: group, groupName: group)
        }
        let a = make("a.jpg", .mail, .images, 5_000_000, twoYears, "ACC/INBOX")
        let b = make("b.mov", .messages, .video, 50_000_000, now, "messaggi/Mamma")
        let c = make("c.pdf", .mailDownloads, .pdf, 1_000, nil, "aperti-da-mail")
        let d = make("d.png", .mail, .images, 1_000_000, twoYears, "ACC/INBOX")
        let all = [a, b, c, d]

        XCTAssertEqual(MailAttachmentsScanner.filter(all).map(\.url), [b, a, d, c].map(\.url))
        XCTAssertEqual(MailAttachmentsScanner.filter(all, minBytes: 2_000_000).map(\.url), [b, a].map(\.url))
        // Più vecchi di un anno: i file senza data restano fuori.
        XCTAssertEqual(MailAttachmentsScanner.filter(all, cutoff: oneYear).map(\.url), [a, d].map(\.url))
        XCTAssertEqual(MailAttachmentsScanner.filter(all, source: .messages).map(\.url), [b.url])
        XCTAssertEqual(MailAttachmentsScanner.filter(all, kind: .pdf).map(\.url), [c.url])
        XCTAssertEqual(MailAttachmentsScanner.filter(all, group: "ACC/INBOX", minBytes: 2_000_000).map(\.url), [a.url])

        let totals = MailAttachmentsScanner.groupTotals(all)
        XCTAssertEqual(totals.map(\.group), ["messaggi/Mamma", "ACC/INBOX", "aperti-da-mail"])
        XCTAssertEqual(totals.map(\.bytes), [50_000_000, 6_000_000, 1_000])
        XCTAssertEqual(totals.map(\.count), [1, 2, 1])
    }

    // 7. Un allegato nella home finta non è bloccato dalle regole (le email e chat.db sì).
    // Non si sposta niente davvero: il Cestino e il registro dell'utente restano intatti.
    func testPolicyAllowsAttachmentButNotMailData() throws {
        let home = try FakeHome()
        try home.populate()
        let foto = home.url.appendingPathComponent(FakeHome.foto)
        let emlx = home.url.appendingPathComponent(FakeHome.emlx)
        XCTAssertFalse(SafetyPolicy.default.isProtected(foto, home: home.path))
        XCTAssertTrue(SafetyPolicy.default.isProtected(emlx, home: home.path))
        XCTAssertTrue(SafetyPolicy.default.isProtected(home.url.appendingPathComponent(FakeHome.chatDB), home: home.path))

    }
}
