import XCTest
@testable import UtilityCore

final class UnionFindTests: XCTestCase {
    func testComponents() {
        var sets = UnionFind(count: 6)
        sets.union(0, 1)
        sets.union(1, 2)
        sets.union(4, 5)
        XCTAssertEqual(sets.components(minSize: 2), [[0, 1, 2], [4, 5]])
        XCTAssertEqual(sets.find(3), 3)
        XCTAssertEqual(sets.components(minSize: 1), [[0, 1, 2], [3], [4, 5]])
    }
}

final class DHashBufferTests: XCTestCase {
    private func buffer(_ value: (Int, Int) -> Int) -> [UInt8] {
        var p = [UInt8](repeating: 0, count: 72)
        for r in 0..<8 { for c in 0..<9 { p[r * 9 + c] = UInt8(value(r, c)) } }
        return p
    }

    func testIncreasingDecreasingAndMixed() {
        XCTAssertEqual(PhotoScanner.dHash(gray9x8: buffer { _, c in c * 10 }), 0)
        XCTAssertEqual(PhotoScanner.dHash(gray9x8: buffer { _, c in 80 - c * 10 }), UInt64.max)
        // Riga 0 decrescente (8 bit a 1, i più alti); righe 1-6 crescenti (0);
        // riga 7 alternata 0,10,0,10…: i bit valgono 0,1,0,1,0,1,0,1 = 0x55 (i più bassi).
        let mixed = buffer { r, c in
            if r == 0 { return 80 - c * 10 }
            if r == 7 { return c % 2 == 0 ? 0 : 10 }
            return c * 10
        }
        XCTAssertEqual(PhotoScanner.dHash(gray9x8: mixed), 0xFF00_0000_0000_0055)
        XCTAssertEqual(PhotoScanner.dHash(gray9x8: [1, 2, 3]), 0)   // misura sbagliata
    }
}

final class ClusterSpeedTests: XCTestCase {
    let base: UInt64 = 0xA5A5_5A5A_F0F0_0F0F

    func testDuplicatesCollapsedGiveSameGroups() {
        let r = 4.0 / 3.0
        let groups = PhotoScanner.cluster(hashes: [base, base, base ^ 0b111, base ^ 0xF_FFFF],
                                          ratios: [r, r, r, r], similarity: 6)
        XCTAssertEqual(groups, [[0, 1, 2]])

        // Quattro copie esatte sparse tra altre voci, nessun vicino: un gruppo di 4.
        let four = PhotoScanner.cluster(hashes: [base, ~base, base, base, base],
                                        ratios: [1.5, 1.5, 1.5, 1.5, 1.5], similarity: 6)
        XCTAssertEqual(four, [[0, 2, 3, 4]])

        // Stessa impronta ma proporzioni diverse: nessun gruppo.
        XCTAssertEqual(PhotoScanner.cluster(hashes: [base, base], ratios: [1.5, 0.75], similarity: 6), [])
    }

    func testCancelledReturnsEmpty() {
        let hashes = [base, base, base ^ 1]
        let ratios = [1.0, 1.0, 1.0]
        XCTAssertEqual(PhotoScanner.cluster(hashes: hashes, ratios: ratios, similarity: 6, isCancelled: { true }), [])
        var calls = 0
        let groups = PhotoScanner.cluster(hashes: hashes, ratios: ratios, similarity: 6,
                                          isCancelled: { calls += 1; return calls > 1 })
        XCTAssertEqual(groups, [[0, 1, 2]])   // una sola fascia: un solo controllo, non interrotta
    }

    /// Confronto con il calcolo di riferimento (tutte le coppie, un thread), su più fasce di righe.
    func testMatchesReferenceOnManyItems() {
        var state: UInt64 = 42
        func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state >> 11
        }
        let bases = (0..<40).map { _ in next() | (next() << 32) }
        let shapes = [4.0 / 3.0, 0.75, 1.5]
        var hashes: [UInt64] = []
        var ratios: [Double] = []
        for _ in 0..<1_500 {
            var h = bases[Int(next() % 40)]
            for _ in 0..<Int(next() % 10) { h ^= 1 << (next() % 64) }
            hashes.append(h)
            ratios.append(shapes[Int(next() % 3)])
        }
        for similarity in [0, 3, 6, 12] {
            XCTAssertEqual(PhotoScanner.cluster(hashes: hashes, ratios: ratios, similarity: similarity),
                           reference(hashes, ratios, similarity), "somiglianza \(similarity)")
        }
    }

    private func reference(_ hashes: [UInt64], _ ratios: [Double], _ similarity: Int) -> [[Int]] {
        var sets = UnionFind(count: hashes.count)
        for i in hashes.indices {
            for j in (i + 1)..<hashes.count
            where (hashes[i] ^ hashes[j]).nonzeroBitCount <= similarity && abs(ratios[i] - ratios[j]) < 0.03 {
                sets.union(i, j)
            }
        }
        return sets.components(minSize: 2)
    }
}

final class PhotoHashCacheTests: XCTestCase {
    private func wholeSecond(_ d: Date) -> Date { Date(timeIntervalSince1970: floor(d.timeIntervalSince1970)) }

    func testKeysChangeWithFile() {
        let t1 = Date(timeIntervalSince1970: 1_700_000_000), t2 = Date(timeIntervalSince1970: 1_700_000_005)
        XCTAssertNotEqual(PhotoHashCache.key(path: "/a.jpg", size: 10, modified: t1),
                          PhotoHashCache.key(path: "/a.jpg", size: 10, modified: t2))
        XCTAssertNotEqual(PhotoHashCache.key(path: "/a.jpg", size: 10, modified: t1),
                          PhotoHashCache.key(path: "/a.jpg", size: 11, modified: t1))
        XCTAssertEqual(PhotoHashCache.key(path: "/a.jpg", size: 10, modified: t1),
                       PhotoHashCache.key(path: "/a.jpg", size: 10, modified: t1))
        XCTAssertNotEqual(PhotoHashCache.key(assetID: "A/L0/001", modified: t1),
                          PhotoHashCache.key(assetID: "A/L0/001", modified: t2))
        XCTAssertNotEqual(PhotoHashCache.key(assetID: "A/L0/001", modified: t1),
                          PhotoHashCache.key(assetID: "B/L0/001", modified: t1))
    }

    func testRoundTripAndCorruptFile() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("impronte-" + UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let url = dir.appendingPathComponent("impronte-foto.json")
        let now = wholeSecond(Date())
        let entries: [String: PhotoHashCache.Entry] = [
            "f|/x/a.jpg|10|1": .init(hash: UInt64.max, width: 4032, height: 3024,
                                     date: Date(timeIntervalSince1970: 1_700_000_000), hasCaptureDate: true, used: now),
            "f|/x/b.png|20|2": .init(hash: nil, width: 0, height: 0, date: nil, hasCaptureDate: false, used: now),
        ]
        PhotoHashCache(entries: entries).save(to: url)
        let loaded = PhotoHashCache.load(from: url)
        XCTAssertEqual(loaded.entries, entries)
        XCTAssertEqual(loaded.entries["f|/x/a.jpg|10|1"]?.hash, UInt64.max)

        try Data("{".utf8).write(to: url)
        XCTAssertTrue(PhotoHashCache.load(from: url).entries.isEmpty)
        XCTAssertTrue(PhotoHashCache.load(from: dir.appendingPathComponent("assente.json")).entries.isEmpty)
    }

    func testPruning() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var entries: [String: PhotoHashCache.Entry] = [:]
        for i in 0..<1_000 {
            entries["k\(i)"] = .init(hash: UInt64(i), width: 1, height: 1, date: nil, hasCaptureDate: false,
                                     used: now.addingTimeInterval(-Double(i) * 60))
        }
        let kept = PhotoHashCache.pruned(entries, max: 100, now: now)
        XCTAssertEqual(Set(kept.keys), Set((0..<100).map { "k\($0)" }))

        let old: [String: PhotoHashCache.Entry] = [
            "nuova": .init(hash: 1, width: 1, height: 1, date: nil, hasCaptureDate: false, used: now),
            "vecchia": .init(hash: 2, width: 1, height: 1, date: nil, hasCaptureDate: false,
                             used: now.addingTimeInterval(-200 * 86_400)),
        ]
        XCTAssertEqual(Set(PhotoHashCache.pruned(old, max: 100, now: now).keys), ["nuova"])
    }

    func testMergeReplaces() {
        let d = Date(timeIntervalSince1970: 1_700_000_000)
        var cache = PhotoHashCache(entries: ["a": .init(hash: 1, width: 1, height: 1, date: nil, hasCaptureDate: false, used: d)])
        cache.merge(["a": .init(hash: 2, width: 1, height: 1, date: nil, hasCaptureDate: false, used: d),
                     "b": .init(hash: 3, width: 1, height: 1, date: nil, hasCaptureDate: false, used: d)])
        XCTAssertEqual(cache.entries.count, 2)
        XCTAssertEqual(cache.entries["a"]?.hash, 2)
    }
}

final class PhotoScanCacheTests: XCTestCase {
    func testSecondScanUsesCache() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("foto-" + UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        // Non sono immagini: si leggono, l'impronta manca, ma la voce va in cache lo stesso.
        try Data(String(repeating: "non è una foto ", count: 80).utf8).write(to: dir.appendingPathComponent("uno.jpg"))
        try Data(String(repeating: "nemmeno questa ", count: 90).utf8).write(to: dir.appendingPathComponent("due.jpg"))
        let policy = SafetyPolicy(neverTouchPaths: [], neverTouchNames: [], allowedPaths: [])

        let (first, cache1) = await PhotoScanner().scan(dir, policy: policy, cache: PhotoHashCache(),
                                                        progress: { _, _ in }, isCancelled: { false })
        XCTAssertEqual(first.items.count, 2)
        XCTAssertEqual(first.fromCache, 0)
        XCTAssertEqual(cache1?.entries.count, 2)

        let (second, cache2) = await PhotoScanner().scan(dir, policy: policy, cache: cache1,
                                                         progress: { _, _ in }, isCancelled: { false })
        XCTAssertEqual(second.items.count, 2)
        XCTAssertEqual(second.fromCache, 2)
        XCTAssertEqual(cache2?.entries.count, 2)
        XCTAssertEqual(Set(second.items.map(\.url.lastPathComponent)), ["uno.jpg", "due.jpg"])
        XCTAssertEqual(second.items.map(\.visualHash), first.items.map(\.visualHash))

        // Senza cache: nessuna cache restituita.
        let (_, none) = await PhotoScanner().scan(dir, policy: policy, cache: nil,
                                                  progress: { _, _ in }, isCancelled: { false })
        XCTAssertNil(none)
    }
}

final class ExactCopiesPrefilterTests: XCTestCase {
    func testSampleThenFullHash() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("copie-" + UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        let pdf = Data(repeating: 3, count: 50_000), video = Data(repeating: 9, count: 70_000)
        try pdf.write(to: dir.appendingPathComponent("contratto.pdf"))
        try pdf.write(to: dir.appendingPathComponent("sub/contratto copia.pdf"))
        try video.write(to: dir.appendingPathComponent("vacanza.mov"))
        try video.write(to: dir.appendingPathComponent("sub/vacanza 2.mov"))
        // Stessa dimensione, contenuto diverso: a metà file (si separano già ai campioni)
        // e fuori dai campioni (si separano solo con l'impronta completa).
        let same = Data(repeating: 1, count: 300_000)
        var middle = same; middle[150_000] = 2
        var outside1 = same; outside1[70_000] = 2
        var outside2 = same; outside2[80_000] = 2
        try same.write(to: dir.appendingPathComponent("a.pdf"))
        try middle.write(to: dir.appendingPathComponent("b.pdf"))
        try outside1.write(to: dir.appendingPathComponent("c.pdf"))
        try outside2.write(to: dir.appendingPathComponent("d.pdf"))
        let policy = SafetyPolicy(neverTouchPaths: [], neverTouchNames: [], allowedPaths: [])

        let all = PhotoScanner(includeAllFiles: true).scan(dir, policy: policy)
        XCTAssertEqual(all.items.count, 8)
        let groups = PhotoScanner.groups(all.items)
        XCTAssertEqual(groups.count, 2)
        XCTAssertTrue(groups.allSatisfy { $0.kind == .exact && $0.items.count == 2 })
        let names = Set(groups.flatMap { $0.items.map(\.url.lastPathComponent) })
        XCTAssertEqual(names, ["contratto.pdf", "contratto copia.pdf", "vacanza.mov", "vacanza 2.mov"])
    }
}
