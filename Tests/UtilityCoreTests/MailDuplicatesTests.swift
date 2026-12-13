import XCTest
@testable import UtilityCore

/// Una cartella temporanea per i file di prova, cancellata alla fine.
private final class TempFolder {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("omnitools-maildup-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    func file(_ name: String, bytes: Int = 2048, fill: UInt8 = 7, modified: Date? = nil) throws -> URL {
        let target = url.appendingPathComponent(name)
        try Data(repeating: fill, count: bytes).write(to: target)
        if let modified {
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: target.path)
        }
        return target
    }
}

final class MailDuplicatesTests: XCTestCase {
    private func attachment(_ url: URL, bytes: Int64 = 2048, date: Date?,
                            source: MailAttachment.Source = .mail, isPackage: Bool = false) -> MailAttachment {
        MailAttachment(url: url, bytes: bytes, date: date, kind: .pdf, source: source,
                       group: "acc/INBOX", groupName: "INBOX", isPackage: isPackage)
    }

    private let old = Date(timeIntervalSince1970: 1_000_000_000)
    private let mid = Date(timeIntervalSince1970: 1_100_000_000)
    private let new = Date(timeIntervalSince1970: 1_200_000_000)

    // 1. Regola «si tiene»: origine, poi data più vecchia (senza data in fondo), poi percorso. Niente disco.
    func testKeepOrder() {
        let downloadsOld = attachment(URL(fileURLWithPath: "/x/dl.pdf"), date: old, source: .mailDownloads)
        let messagesOld = attachment(URL(fileURLWithPath: "/x/msg.pdf"), date: old, source: .messages)
        let mailNew = attachment(URL(fileURLWithPath: "/x/mail-new.pdf"), date: new, source: .mail)
        let mailMidB = attachment(URL(fileURLWithPath: "/x/b.pdf"), date: mid, source: .mail)
        let mailMidA = attachment(URL(fileURLWithPath: "/x/a.pdf"), date: mid, source: .mail)
        let mailNoDate = attachment(URL(fileURLWithPath: "/x/0-nodate.pdf"), date: nil, source: .mail)

        let sorted = [downloadsOld, mailNoDate, messagesOld, mailNew, mailMidB, mailMidA]
            .sorted(by: MailAttachmentDuplicates.keepOrder)
        XCTAssertEqual(sorted.map(\.url.lastPathComponent),
                       ["a.pdf", "b.pdf", "mail-new.pdf", "0-nodate.pdf", "msg.pdf", "dl.pdf"])
    }

    /// Tre copie identiche, una della stessa dimensione ma diversa, una di dimensione diversa.
    private func makeSet(_ folder: TempFolder) throws -> [MailAttachment] {
        let a1 = try folder.file("a1.pdf", modified: mid)
        let a2 = try folder.file("a2.pdf", modified: old)
        let a3 = try folder.file("a3.pdf", modified: new)
        let b = try folder.file("b.pdf", fill: 8, modified: old)
        let c = try folder.file("c.pdf", bytes: 4096, modified: old)
        return [
            attachment(a1, date: mid),
            attachment(a2, date: old),
            attachment(a3, date: new),
            attachment(b, date: old),
            attachment(c, bytes: 4096, date: old),
        ]
    }

    // 2. Raggruppamento: solo le copie identiche, la più vecchia per prima.
    func testGroupsIdenticalFiles() throws {
        let folder = try TempFolder()
        let items = try makeSet(folder)
        let groups = MailAttachmentDuplicates.find(in: items, minBytes: 1)
        XCTAssertEqual(groups.count, 1)
        let g = try XCTUnwrap(groups.first)
        XCTAssertEqual(g.items.count, 3)
        XCTAssertEqual(g.bytesEach, 2048)
        XCTAssertEqual(g.wasted, 4096)
        XCTAssertEqual(g.items.map(\.url.lastPathComponent), ["a2.pdf", "a1.pdf", "a3.pdf"])
        let names = Set(g.items.map(\.url.lastPathComponent))
        XCTAssertFalse(names.contains("b.pdf"))
        XCTAssertFalse(names.contains("c.pdf"))
        XCTAssertEqual(g.id.count, 64, "l'id è l'impronta SHA-256 completa")
    }

    // 3. I documenti-pacchetto non entrano mai in un gruppo.
    func testPackagesExcluded() throws {
        let folder = try TempFolder()
        var items = try makeSet(folder)
        let pkg = folder.url.appendingPathComponent("tesi.pages")
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 2048).write(to: pkg.appendingPathComponent("Index.zip"))
        items.append(attachment(pkg, date: .distantPast, isPackage: true))
        let groups = MailAttachmentDuplicates.find(in: items, minBytes: 1)
        XCTAssertEqual(groups.count, 1)
        XCTAssertFalse(groups.flatMap(\.items).contains { $0.isPackage })
        XCTAssertEqual(groups.first?.items.count, 3)
    }

    // 4. Soglia: con la soglia di default i file piccoli non si confrontano.
    func testDefaultThresholdSkipsSmallFiles() throws {
        let folder = try TempFolder()
        let items = try makeSet(folder)
        XCTAssertEqual(MailAttachmentDuplicates.minBytes, 100_000)
        XCTAssertTrue(MailAttachmentDuplicates.find(in: items).isEmpty)
    }

    // 5. Annullamento: nessun gruppo.
    func testCancelledReturnsNothing() throws {
        let folder = try TempFolder()
        let items = try makeSet(folder)
        XCTAssertTrue(MailAttachmentDuplicates.find(in: items, minBytes: 1, isCancelled: { true }).isEmpty)
    }

    // 6. L'id del gruppo è stabile tra due ricerche.
    func testStableIDs() throws {
        let folder = try TempFolder()
        let items = try makeSet(folder)
        let first = MailAttachmentDuplicates.find(in: items, minBytes: 1).map(\.id)
        let second = MailAttachmentDuplicates.find(in: Array(items.reversed()), minBytes: 1).map(\.id)
        XCTAssertFalse(first.isEmpty)
        XCTAssertEqual(first, second)
    }

    // 7. Hard link: lo stesso file con due nomi conta una volta sola.
    func testHardLinkCountsOnce() throws {
        let folder = try TempFolder()
        var items = try makeSet(folder)
        let link = folder.url.appendingPathComponent("a2-link.pdf")
        try FileManager.default.linkItem(at: folder.url.appendingPathComponent("a2.pdf"), to: link)
        items.append(attachment(link, date: .distantPast, source: .messages))
        let g = try XCTUnwrap(MailAttachmentDuplicates.find(in: items, minBytes: 1).first)
        XCTAssertEqual(g.items.count, 3)
        // Tra i due nomi resta quello preferito dalla regola «si tiene» (dentro Mail).
        XCTAssertEqual(g.items.first?.url.lastPathComponent, "a2.pdf")
    }
}
