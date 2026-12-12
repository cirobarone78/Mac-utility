import XCTest
@testable import UtilityCore

final class MemoryReliefTests: XCTestCase {
    private let mb: UInt64 = 1_000_000

    private func app(_ pid: Int32, _ name: String, _ path: String, id: String? = nil,
                     front: Bool = false) -> AppSample {
        AppSample(pid: pid, name: name, bundlePath: path, bundleID: id, isFrontmost: front)
    }

    private func proc(_ pid: Int32, _ path: String, _ bytes: UInt64) -> ProcessSample {
        ProcessSample(pid: pid, path: path, residentBytes: bytes)
    }

    private func row(_ pid: Int32, _ name: String, id: String?, bytes: UInt64, front: Bool = false) -> AppMemoryRow {
        AppMemoryRow(pid: pid, name: name, bundleID: id, bytes: bytes, processCount: 1, isFrontmost: front)
    }

    // MARK: - Memoria per app

    func testAiutantiSommatiSottoLApp() {
        let chrome = "/Applications/Google Chrome.app"
        let apps = [app(100, "Google Chrome", chrome, id: "com.google.Chrome")]
        let processes = [
            proc(100, chrome + "/Contents/MacOS/Google Chrome", 500 * mb),
            proc(101, chrome + "/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper", 300 * mb),
            proc(102, chrome + "/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)", 200 * mb),
            proc(200, "/usr/libexec/qualcosa", 999 * mb),
        ]
        let rows = MemoryRelief.aggregate(apps: apps, processes: processes)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.pid, 100)
        XCTAssertEqual(rows.first?.bytes, 1_000 * mb)
        XCTAssertEqual(rows.first?.processCount, 3)
    }

    func testPrefissoConBarra() {
        let apps = [app(10, "Safari", "/Applications/Safari.app")]
        let processes = [
            proc(10, "/Applications/Safari.app/Contents/MacOS/Safari", 100 * mb),
            proc(11, "/Applications/Safari.appX/bin/x", 400 * mb),
        ]
        let rows = MemoryRelief.aggregate(apps: apps, processes: processes)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.bytes, 100 * mb)
        XCTAssertEqual(rows.first?.processCount, 1)
    }

    func testBarraFinaleNelPercorsoDellApp() {
        let apps = [app(10, "Safari", "/Applications/Safari.app/")]
        let processes = [proc(11, "/Applications/Safari.app/Contents/XPCServices/x", 50 * mb)]
        XCTAssertEqual(MemoryRelief.aggregate(apps: apps, processes: processes).first?.bytes, 50 * mb)
    }

    func testAppAnnidateVinceIlPercorsoPiuLungo() {
        let outer = "/Applications/Suite.app"
        let inner = outer + "/Contents/Applications/Strumento.app"
        let apps = [app(1, "Suite", outer), app(2, "Strumento", inner)]
        let processes = [
            proc(1, outer + "/Contents/MacOS/Suite", 100 * mb),
            proc(2, inner + "/Contents/MacOS/Strumento", 200 * mb),
            proc(3, inner + "/Contents/XPCServices/Aiuto.xpc/Contents/MacOS/Aiuto", 50 * mb),
            proc(4, outer + "/Contents/XPCServices/Altro.xpc/Contents/MacOS/Altro", 10 * mb),
        ]
        let rows = MemoryRelief.aggregate(apps: apps, processes: processes)
        let suite = rows.first { $0.pid == 1 }
        let tool = rows.first { $0.pid == 2 }
        XCTAssertEqual(suite?.bytes, 110 * mb)
        XCTAssertEqual(suite?.processCount, 2)
        XCTAssertEqual(tool?.bytes, 250 * mb)
        XCTAssertEqual(tool?.processCount, 2)
    }

    func testPidPrincipaleContaAncheSenzaPercorso() {
        let apps = [app(42, "Note", "/System/Applications/Notes.app")]
        let processes = [proc(42, "", 80 * mb), proc(43, "", 70 * mb)]
        let rows = MemoryRelief.aggregate(apps: apps, processes: processes)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.bytes, 80 * mb)
        XCTAssertEqual(rows.first?.processCount, 1)
    }

    func testPidPrincipaleVinceSulPercorso() {
        // Percorso translocato: il pid è la verità, anche se il percorso punta altrove.
        let apps = [app(7, "Prova", "/Applications/Prova.app")]
        let processes = [proc(7, "/private/var/folders/xy/AppTranslocation/ABC/d/Prova.app/Contents/MacOS/Prova", 60 * mb)]
        XCTAssertEqual(MemoryRelief.aggregate(apps: apps, processes: processes).first?.bytes, 60 * mb)
    }

    func testPidRipetutoContatoUnaVolta() {
        let apps = [app(5, "A", "/Applications/A.app")]
        let processes = [proc(5, "", 10 * mb), proc(5, "", 10 * mb)]
        let rows = MemoryRelief.aggregate(apps: apps, processes: processes)
        XCTAssertEqual(rows.first?.bytes, 10 * mb)
        XCTAssertEqual(rows.first?.processCount, 1)
    }

    func testOrdinePerMemoria() {
        let apps = [app(1, "Piccola", "/Applications/P.app"), app(2, "Grande", "/Applications/G.app"),
                    app(3, "Media", "/Applications/M.app")]
        let processes = [proc(1, "", 10 * mb), proc(2, "", 900 * mb), proc(3, "", 300 * mb)]
        let rows = MemoryRelief.aggregate(apps: apps, processes: processes)
        XCTAssertEqual(rows.map(\.pid), [2, 3, 1])
    }

    func testAppSenzaProcessiEsclusa() {
        let apps = [app(1, "Aperta", "/Applications/A.app"), app(2, "Sparita", "/Applications/B.app")]
        let processes = [proc(1, "", 10 * mb)]
        let rows = MemoryRelief.aggregate(apps: apps, processes: processes)
        XCTAssertEqual(rows.map(\.pid), [1])
        XCTAssertTrue(MemoryRelief.aggregate(apps: [], processes: processes).isEmpty)
    }

    // MARK: - Candidati

    func testCandidatiEscludonoFinderESeStessi() {
        let rows = [
            row(1, "Finder", id: "com.apple.Finder", bytes: 900 * mb),
            row(2, "OmniTools", id: "it.esempio.OmniTools", bytes: 800 * mb),
            row(3, "Chrome", id: "com.google.Chrome", bytes: 700 * mb, front: true),
            row(4, "Leggera", id: "it.esempio.leggera", bytes: 149 * mb),
            row(5, "Senza identificativo", id: nil, bytes: 200 * mb),
        ]
        let picked = MemoryRelief.candidates(rows, ownBundleID: "it.esempio.omnitools")
        XCTAssertEqual(picked.map(\.pid), [3, 5])
        XCTAssertTrue(picked.first?.isFrontmost ?? false)
        // Senza identificativo proprio non si esclude nessuna app per errore.
        XCTAssertEqual(MemoryRelief.candidates(rows, ownBundleID: nil).map(\.pid), [2, 3, 5])
        // Soglia personalizzata.
        XCTAssertEqual(MemoryRelief.candidates(rows, ownBundleID: nil, minBytes: 100 * mb).map(\.pid), [2, 3, 4, 5])
    }

    // MARK: - Testi

    func testHeadlinePerOgniPressione() {
        let swap: UInt64 = 2_000_000_000
        for pressure in [MemoryPressure.normal, .warning, .critical] {
            let text = MemoryRelief.headline(pressure: pressure, swapUsed: swap, cached: 1_000_000_000)
            XCTAssertTrue(text.contains(pressure.title), "\(pressure)")
            XCTAssertTrue(text.contains(pressure.explanation), "\(pressure)")
        }
        let swapFormatted = Bytes.format(Int64(swap))
        XCTAssertFalse(MemoryRelief.headline(pressure: .normal, swapUsed: swap, cached: 0).contains("riserva"))
        XCTAssertTrue(MemoryRelief.headline(pressure: .warning, swapUsed: swap, cached: 0).contains(swapFormatted))
        XCTAssertTrue(MemoryRelief.headline(pressure: .critical, swapUsed: swap, cached: 0).contains("riserva"))
        XCTAssertFalse(MemoryRelief.headline(pressure: .warning, swapUsed: 0, cached: 0).contains("riserva"))
        XCTAssertFalse(MemoryRelief.headline(pressure: .critical, swapUsed: 0, cached: 0).contains("riserva"))
        XCTAssertTrue(MemoryRelief.headline(pressure: .normal, swapUsed: 0, cached: 1_000_000_000)
            .contains(Bytes.format(1_000_000_000)))
    }

    func testFreedTextQuandoScendeEQuandoNo() {
        let down = MemoryRelief.freedText(before: 8_000_000_000, after: 6_000_000_000)
        XCTAssertTrue(down.hasPrefix("Memoria usata scesa di"))
        XCTAssertTrue(down.contains(Bytes.format(2_000_000_000)))
        let same = MemoryRelief.freedText(before: 6_000_000_000, after: 6_000_000_000)
        XCTAssertTrue(same.hasPrefix("La memoria usata non è scesa"))
        let up = MemoryRelief.freedText(before: 6_000_000_000, after: 7_000_000_000)
        XCTAssertEqual(up, same)
    }

    func testSelectionTextDiceSempreCirca() {
        let text = MemoryRelief.selectionText([row(1, "A", id: nil, bytes: 300 * mb), row(2, "B", id: nil, bytes: 200 * mb)])
        XCTAssertTrue(text.hasPrefix("Chiudo 2 app"))
        XCTAssertTrue(text.contains("circa"))
        XCTAssertTrue(text.contains(Bytes.format(Int64(500 * mb))))
        XCTAssertEqual(MemoryRelief.selectionText([]), "Nessuna app selezionata.")
    }
}
