import XCTest
@testable import UtilityCore

final class SpaceLayoutTests: XCTestCase {
    private func node(_ name: String, _ bytes: Int64, role: SpaceNode.Role = .file, id: Int = 0,
                      children: [SpaceNode] = []) -> SpaceNode {
        SpaceNode(id: id, name: name, url: URL(fileURLWithPath: "/prova/" + name), role: role, bytes: bytes,
                  fileCount: 1, children: children)
    }

    // MARK: Mappa a riquadri

    func testSquarifyAreasSumToTotalAndAreNeverNegative() {
        let cases: [[Double]] = [
            [6, 6, 4, 3, 2, 2, 1],
            [1],
            [5, 5],
            [1000, 1, 1, 1, 1, 1, 1, 1],
            [3, 0, 7, 2, 0, 9, 4, 4, 4, 1, 1, 0.5],
            (1...200).map { Double($0 * $0 % 37 + 1) },
        ]
        let rects = [CGRect(x: 0, y: 0, width: 600, height: 400), CGRect(x: 10, y: 20, width: 120, height: 700)]
        for values in cases {
            for rect in rects {
                let out = SpaceLayout.squarify(values, in: rect)
                XCTAssertEqual(out.count, values.count)
                let total = values.reduce(0, +)
                let area = Double(rect.width * rect.height)
                var sum = 0.0
                for (value, r) in zip(values, out) {
                    // Chi vale zero non si disegna: riquadro vuoto, senza una posizione da controllare.
                    if value == 0 {
                        XCTAssertEqual(r, CGRect.zero)
                        continue
                    }
                    XCTAssertGreaterThanOrEqual(r.width, 0)
                    XCTAssertGreaterThanOrEqual(r.height, 0)
                    XCTAssertGreaterThanOrEqual(Double(r.minX), Double(rect.minX) - 0.001)
                    XCTAssertGreaterThanOrEqual(Double(r.minY), Double(rect.minY) - 0.001)
                    XCTAssertLessThanOrEqual(Double(r.maxX), Double(rect.maxX) + 0.001)
                    XCTAssertLessThanOrEqual(Double(r.maxY), Double(rect.maxY) + 0.001)
                    // Area proporzionale al valore.
                    XCTAssertEqual(Double(r.width * r.height), area * value / total, accuracy: area * 1e-6)
                    sum += Double(r.width * r.height)
                }
                XCTAssertEqual(sum, area, accuracy: area * 1e-6)
            }
        }
    }

    func testSquarifyDoesNotOverlap() {
        let out = SpaceLayout.squarify([6, 6, 4, 3, 2, 2, 1], in: CGRect(x: 0, y: 0, width: 600, height: 400))
        for i in out.indices {
            for j in out.indices where j > i {
                let common = out[i].intersection(out[j])
                XCTAssertTrue(common.isNull || common.width * common.height < 0.001, "\(i) e \(j) si sovrappongono")
            }
        }
    }

    func testSquarifyWithNothingToDraw() {
        XCTAssertTrue(SpaceLayout.squarify([], in: CGRect(x: 0, y: 0, width: 10, height: 10)).isEmpty)
        let zeros = SpaceLayout.squarify([0, 0], in: CGRect(x: 0, y: 0, width: 10, height: 10))
        XCTAssertEqual(zeros, [CGRect.zero, CGRect.zero])
        let flat = SpaceLayout.squarify([1, 2], in: CGRect(x: 0, y: 0, width: 0, height: 10))
        XCTAssertEqual(flat, [CGRect.zero, CGRect.zero])
    }

    func testTreemapNestsChildrenInsideTheirFolder() {
        let folder = node("cartella", 60, role: .folder, id: 2, children: [node("a", 40, id: 3), node("b", 20, id: 4)])
        let root = node("radice", 100, role: .folder, id: 1, children: [folder, node("c", 40, id: 5)])
        let cells = SpaceLayout.treemap(root, in: CGRect(x: 0, y: 0, width: 500, height: 300))
        XCTAssertEqual(cells.filter { $0.depth == 1 }.count, 2)
        let container = cells.first { $0.node.id == 2 }
        XCTAssertEqual(container?.isContainer, true)
        for cell in cells where cell.depth == 2 {
            XCTAssertEqual(cell.parent, container?.id)
            XCTAssertTrue(container!.rect.contains(cell.rect))
        }
        XCTAssertEqual(cells.filter { $0.depth == 2 }.count, 2)
        // Il punto dentro «a» trova «a», non la cartella che lo contiene.
        let a = cells.first { $0.node.id == 3 }!
        XCTAssertEqual(SpaceLayout.hit(cells, at: CGPoint(x: a.rect.midX, y: a.rect.midY))?.node.id, 3)
    }

    // MARK: Anelli

    func testAnglesAreProportional() {
        let parts = SpaceLayout.angles(for: [2, 1, 1])
        XCTAssertEqual(parts.count, 3)
        XCTAssertEqual(parts[0].start, 0, accuracy: 1e-9)
        XCTAssertEqual(parts[0].end, Double.pi, accuracy: 1e-9)
        XCTAssertEqual(parts[1].start, Double.pi, accuracy: 1e-9)
        XCTAssertEqual(parts[1].end, 1.5 * Double.pi, accuracy: 1e-9)
        XCTAssertEqual(parts[2].end, 2 * Double.pi, accuracy: 1e-9)

        // Dentro un settore, rispetto al totale di chi lo contiene: può restare spazio vuoto.
        let inner = SpaceLayout.angles(for: [1, 1], from: 1, to: 3, total: 4)
        XCTAssertEqual(inner[0].start, 1, accuracy: 1e-9)
        XCTAssertEqual(inner[0].end, 1.5, accuracy: 1e-9)
        XCTAssertEqual(inner[1].end, 2, accuracy: 1e-9)

        XCTAssertEqual(SpaceLayout.angles(for: [0, 0]).map { $0.end }, [0, 0])
    }

    func testSunburstSegments() {
        let folder = node("cartella", 50, role: .folder, id: 2, children: [node("a", 30, id: 3), node("b", 20, id: 4)])
        let root = node("radice", 100, role: .folder, id: 1,
                        children: [folder, node("c", 25, id: 5), node("d", 25, id: 6)])
        let segments = SpaceLayout.sunburst(root, levels: 4, minAngle: 0.01)
        XCTAssertEqual(segments.count, 5)

        let first = segments.filter { $0.depth == 1 }
        XCTAssertEqual(first.map { $0.node.id }, [2, 5, 6])
        XCTAssertEqual(first[0].start, 0, accuracy: 1e-9)
        XCTAssertEqual(first[0].end, Double.pi, accuracy: 1e-9)
        XCTAssertEqual(first[2].end, 2 * Double.pi, accuracy: 1e-9)
        XCTAssertEqual(first.reduce(0) { $0 + ($1.end - $1.start) }, 2 * Double.pi, accuracy: 1e-9)

        // I figli stanno dentro l'arco di chi li contiene e lo riempiono in proporzione.
        let second = segments.filter { $0.depth == 2 }
        XCTAssertEqual(second.map { $0.node.id }, [3, 4])
        XCTAssertEqual(second[0].parent, first[0].id)
        XCTAssertEqual(second[0].start, 0, accuracy: 1e-9)
        XCTAssertEqual(second[0].end, 0.6 * Double.pi, accuracy: 1e-9)
        XCTAssertEqual(second[1].end, Double.pi, accuracy: 1e-9)
    }

    func testSunburstStopsAtTheRequestedLevelAndGroupsThinSlices() {
        let deep = node("3", 10, role: .folder, id: 4, children: [node("file", 10, id: 5)])
        let mid = node("2", 10, role: .folder, id: 3, children: [deep])
        let top = node("1", 10, role: .folder, id: 2, children: [mid])
        let root = node("radice", 10, role: .folder, id: 1, children: [top])
        XCTAssertEqual(SpaceLayout.sunburst(root, levels: 2).map { $0.depth }, [1, 2])

        // 1 grande e 50 sottilissimi: i piccoli diventano un solo settore «altri».
        let many = [node("grande", 950, id: 2)] + (0..<50).map { node("p\($0)", 1, id: 10 + $0) }
        let crowded = node("radice", 1000, role: .folder, id: 1, children: many)
        let segments = SpaceLayout.sunburst(crowded, levels: 3, minAngle: 0.05)
        XCTAssertEqual(segments.count, 2)
        XCTAssertEqual(segments[1].node.role, .group)
        XCTAssertEqual(segments[1].node.bytes, 50)
        XCTAssertEqual(segments[1].end, 2 * Double.pi, accuracy: 1e-9)
    }

    func testAngleAndRingUnderThePointer() {
        // In alto = 0, a destra = π/2, in basso = π, a sinistra = 3π/2 (y cresce verso il basso).
        XCTAssertEqual(SpaceLayout.angle(dx: 0, dy: -1), 0, accuracy: 1e-9)
        XCTAssertEqual(SpaceLayout.angle(dx: 1, dy: 0), Double.pi / 2, accuracy: 1e-9)
        XCTAssertEqual(SpaceLayout.angle(dx: 0, dy: 1), Double.pi, accuracy: 1e-9)
        XCTAssertEqual(SpaceLayout.angle(dx: -1, dy: 0), 1.5 * Double.pi, accuracy: 1e-9)

        XCTAssertEqual(SpaceLayout.ring(radius: 10, hole: 50, outer: 250, levels: 4), 0)
        XCTAssertEqual(SpaceLayout.ring(radius: 60, hole: 50, outer: 250, levels: 4), 1)
        XCTAssertEqual(SpaceLayout.ring(radius: 249, hole: 50, outer: 250, levels: 4), 4)
        XCTAssertNil(SpaceLayout.ring(radius: 251, hole: 50, outer: 250, levels: 4))
        let bounds = SpaceLayout.ringBounds(2, hole: 50, outer: 250, levels: 4)
        XCTAssertEqual(bounds.inner, 100, accuracy: 1e-9)
        XCTAssertEqual(bounds.outer, 150, accuracy: 1e-9)

        let root = node("radice", 100, role: .folder, id: 1, children: [node("a", 75, id: 2), node("b", 25, id: 3)])
        let segments = SpaceLayout.sunburst(root)
        XCTAssertEqual(SpaceLayout.hit(segments, ring: 1, angle: Double.pi)?.node.id, 2)
        XCTAssertEqual(SpaceLayout.hit(segments, ring: 1, angle: 1.75 * Double.pi)?.node.id, 3)
        XCTAssertNil(SpaceLayout.hit(segments, ring: 2, angle: Double.pi))
    }

    // MARK: Tipi ed età

    func testKindsAndAges() {
        XCTAssertEqual(SpaceKind.of(URL(fileURLWithPath: "/a/Foto.HEIC")), .images)
        XCTAssertEqual(SpaceKind.of(URL(fileURLWithPath: "/a/film.mkv")), .video)
        XCTAssertEqual(SpaceKind.of(URL(fileURLWithPath: "/a/archivio.zip")), .archives)
        XCTAssertEqual(SpaceKind.of(URL(fileURLWithPath: "/a/main.swift")), .development)
        XCTAssertEqual(SpaceKind.of(URL(fileURLWithPath: "/a/senza-estensione")), .other)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(SpaceAge.of(nil, now: now), .unknown)
        XCTAssertEqual(SpaceAge.of(now.addingTimeInterval(-86_400 * 3), now: now), .month)
        XCTAssertEqual(SpaceAge.of(now.addingTimeInterval(-86_400 * 100), now: now), .halfYear)
        XCTAssertEqual(SpaceAge.of(now.addingTimeInterval(-86_400 * 300), now: now), .year)
        XCTAssertEqual(SpaceAge.of(now.addingTimeInterval(-86_400 * 500), now: now), .twoYears)
        XCTAssertEqual(SpaceAge.of(now.addingTimeInterval(-86_400 * 2000), now: now), .older)
    }

    func testRemovingNodesUpdatesTheTotals() {
        let folder = node("cartella", 60, role: .folder, id: 2, children: [node("a", 40, id: 3), node("b", 20, id: 4)])
        var root = node("radice", 100, role: .folder, id: 1, children: [folder, node("c", 40, id: 5)])
        root.fileCount = 3
        let after = root.removing([3])
        XCTAssertEqual(after.bytes, 60)
        XCTAssertEqual(after.fileCount, 2)
        // I figli restano ordinati dal più pesante: ora «c» (40) precede la cartella (20).
        XCTAssertEqual(after.children.map { $0.id }, [5, 2])
        XCTAssertEqual(after.children[1].children.map { $0.id }, [4])
        XCTAssertEqual(root.removing([99]).bytes, 100)
    }
}

final class SpaceScannerTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("spazio-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func write(_ name: String, bytes: Int, in directory: URL? = nil) throws -> URL {
        let url = (directory ?? folder).appendingPathComponent(name)
        // Contenuto non ripetitivo: così il disco non lo comprime e lo spazio occupato è prevedibile.
        var data = Data(count: bytes)
        for i in 0..<bytes { data[i] = UInt8(truncatingIfNeeded: i &* 31 &+ i / 7) }
        try data.write(to: url)
        return url
    }

    private func allocated(_ url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return 0 }
        return DiskScanner.allocatedSize(values)
    }

    private func options(minNodeBytes: Int64 = 100_000) -> SpaceScanner.Options {
        var o = SpaceScanner.Options()
        o.minNodeBytes = minNodeBytes
        return o
    }

    func testSmallFilesAreGroupedPerFolder() async throws {
        let big = try write("grande.mov", bytes: 300_000)
        let small = try [write("uno.txt", bytes: 100), write("due.txt", bytes: 200), write("tre.png", bytes: 300)]
        let sub = folder.appendingPathComponent("sotto")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let subSmall = try write("quattro.txt", bytes: 50, in: sub)

        let tree = await SpaceScanner.scan(root: folder, options: options())
        let root = tree.root
        XCTAssertFalse(tree.cancelled)
        XCTAssertFalse(tree.wholeDisk)
        XCTAssertEqual(tree.unattributed, 0)
        XCTAssertEqual(root.fileCount, 5)
        XCTAssertEqual(root.bytes, root.children.reduce(Int64(0)) { $0 + $1.bytes })
        let smallBytes: Int64 = small.reduce(Int64(0)) { $0 + allocated($1) }
        let expected: Int64 = allocated(big) + smallBytes + allocated(subSmall)
        XCTAssertEqual(root.bytes, expected)

        // Un nodo per il file grande, uno per la cartella, uno solo per i tre file piccoli.
        XCTAssertEqual(root.children.count, 3)
        let file = try XCTUnwrap(root.children.first { $0.role == .file })
        XCTAssertEqual(file.name, "grande.mov")
        XCTAssertEqual(file.kind, .video)
        XCTAssertEqual(file.bytes, allocated(big))
        let group = try XCTUnwrap(root.children.first { $0.role == .smallFiles })
        XCTAssertEqual(group.fileCount, 3)
        XCTAssertEqual(group.bytes, smallBytes)
        XCTAssertTrue(group.children.isEmpty)

        // La sottocartella ha il suo riepilogo, separato.
        let subNode = try XCTUnwrap(root.children.first { $0.role == .folder })
        XCTAssertEqual(subNode.name, "sotto")
        XCTAssertEqual(subNode.fileCount, 1)
        XCTAssertEqual(subNode.children.map { $0.role }, [.smallFiles])

        // Dal più pesante, e ogni nodo ha un numero diverso.
        XCTAssertEqual(root.children.map { $0.bytes }, root.children.map { $0.bytes }.sorted(by: >))
        let ids = [root.id] + root.children.map { $0.id } + subNode.children.map { $0.id }
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertEqual(root.kind, .video)
        XCTAssertNotNil(root.modified)
    }

    func testSmallFoldersCanBeFoldedToo() async throws {
        _ = try write("grande.zip", bytes: 300_000)
        let sub = folder.appendingPathComponent("piccola")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        _ = try write("nota.txt", bytes: 50, in: sub)

        var o = options()
        o.foldSmallFolders = true
        let root = await SpaceScanner.scan(root: folder, options: o).root
        XCTAssertNil(root.children.first { $0.role == .folder })
        XCTAssertEqual(root.children.first { $0.role == .smallFiles }?.fileCount, 1)
        XCTAssertEqual(root.fileCount, 2)
        XCTAssertEqual(root.bytes, root.children.reduce(Int64(0)) { $0 + $1.bytes })
    }

    func testHardLinksAreCountedOnce() async throws {
        let original = try write("originale.bin", bytes: 400_000)
        let sub = folder.appendingPathComponent("copie")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try FileManager.default.linkItem(at: original, to: sub.appendingPathComponent("collegamento.bin"))
        try FileManager.default.linkItem(at: original, to: folder.appendingPathComponent("altro-nome.bin"))
        let single = allocated(original)
        XCTAssertGreaterThan(single, 0)

        let progress = SpaceScanProgress()
        let root = await SpaceScanner.scan(root: folder, options: options(), progress: progress).root
        // Tre nomi, un solo file sul disco.
        XCTAssertEqual(root.fileCount, 3)
        XCTAssertEqual(root.bytes, single)
        XCTAssertEqual(root.children.filter { $0.role == .file }.count, 1)
        XCTAssertEqual(progress.snapshot.files, 3)
        XCTAssertEqual(progress.snapshot.bytes, single)
    }

    func testSymbolicLinksAreNotFollowed() async throws {
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("fuori-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        _ = try write("pesante.bin", bytes: 300_000, in: outside)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("scorciatoia"),
                                                   withDestinationURL: outside)
        let root = await SpaceScanner.scan(root: folder, options: options()).root
        XCTAssertEqual(root.bytes, 0)
        XCTAssertEqual(root.fileCount, 0)
        XCTAssertTrue(root.children.isEmpty)
    }

    func testAppBundlesAndDevelopmentFoldersForceTheKind() async throws {
        let app = folder.appendingPathComponent("Prova.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        _ = try write("video.mov", bytes: 200_000, in: app)
        let modules = folder.appendingPathComponent("node_modules")
        try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
        _ = try write("foto.png", bytes: 150_000, in: modules)

        let root = await SpaceScanner.scan(root: folder, options: options()).root
        XCTAssertEqual(root.children.first { $0.name == "Prova.app" }?.kind, .apps)
        XCTAssertEqual(root.children.first { $0.name == "node_modules" }?.kind, .development)
    }

    func testCancelledScanIsMarked() async throws {
        _ = try write("a.bin", bytes: 1000)
        let target = folder!
        let task = Task { () -> SpaceTree in
            // Annullata prima ancora di cominciare: così il risultato non dipende dai tempi.
            withUnsafeCurrentTask { $0?.cancel() }
            return await SpaceScanner.scan(root: target, options: SpaceScanner.Options())
        }
        let tree = await task.value
        XCTAssertTrue(tree.cancelled)
        XCTAssertTrue(tree.root.children.isEmpty)
    }
}
