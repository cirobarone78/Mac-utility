#if os(macOS)
import XCTest
@testable import UtilityCore

final class ConnectionHistoryTests: XCTestCase {
    private var temp: URL!
    private let base = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUpWithError() throws {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent("omnitools-history-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: temp)
    }

    private func sample(_ offset: TimeInterval, ssid: String?, rssi: Int = -50, latency: Double? = 10) -> ConnectionSample {
        ConnectionSample(date: base.addingTimeInterval(offset), ssid: ssid, rssi: rssi, noise: -90,
                         txRate: 300, channel: 36, band: "5 GHz", latencyMs: latency)
    }

    // MARK: - Potatura

    func testPruneRemovesOldSamples() {
        let now = Date()
        let old = ConnectionSample(date: now.addingTimeInterval(-31 * 86_400), ssid: "A", rssi: -50, noise: -90,
                                   txRate: 300, channel: 36, band: "5 GHz", latencyMs: 10)
        let recent = ConnectionSample(date: now.addingTimeInterval(-86_400), ssid: "A", rssi: -50, noise: -90,
                                      txRate: 300, channel: 36, band: "5 GHz", latencyMs: 10)
        let pruned = ConnectionHistory.prune([old, recent], now: now, maxDays: 30)
        XCTAssertEqual(pruned.map(\.id), [recent.id])
    }

    func testAppendPrunesAndWritesTightPermissions() throws {
        let url = temp.appendingPathComponent("storico-rete.json")
        let now = Date()
        let old = ConnectionSample(date: now.addingTimeInterval(-40 * 86_400), ssid: "Vecchia", rssi: -60, noise: -90,
                                   txRate: 200, channel: 6, band: "2,4 GHz", latencyMs: 20)
        ConnectionHistory.save([old], to: url)
        let fresh = ConnectionSample(date: now, ssid: "Nuova", rssi: -45, noise: -92,
                                     txRate: 400, channel: 36, band: "5 GHz", latencyMs: 8)
        ConnectionHistory.append(fresh, to: url, now: now, maxDays: 30)

        let loaded = ConnectionHistory.load(from: url)
        XCTAssertEqual(loaded.map(\.ssid), ["Nuova"])
        let mode = (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(mode, 0o600)
    }

    func testIdIsTheSampleDate() {
        let s = sample(0, ssid: "A")
        XCTAssertEqual(s.id, s.date)
    }

    // MARK: - Aggregazione per rete

    func testUsageAggregatesPerNetwork() {
        let samples = [
            sample(0, ssid: "A"),
            sample(300, ssid: "A"),      // +300 su A
            sample(600, ssid: "B"),      // cambio rete: non si conta
            sample(900, ssid: "B"),      // +300 su B
            sample(3000, ssid: "A"),     // pausa di 2100 s (> gapCap): non si conta
        ]
        let usage = ConnectionHistory.usage(samples)
        XCTAssertEqual(usage.count, 2)
        XCTAssertEqual(usage[0].ssid, "A")
        XCTAssertEqual(usage[0].timeSpent, 300)
        XCTAssertEqual(usage[0].sampleCount, 3)
        XCTAssertEqual(usage[1].ssid, "B")
        XCTAssertEqual(usage[1].timeSpent, 300)
        XCTAssertEqual(usage[1].sampleCount, 2)
    }

    func testUsageAverages() {
        let samples = [
            sample(0, ssid: "A", rssi: -40, latency: 10),
            sample(300, ssid: "A", rssi: -60, latency: nil),   // latenza mancante esclusa dalla media
        ]
        let usage = ConnectionHistory.usage(samples)
        XCTAssertEqual(usage.count, 1)
        XCTAssertEqual(usage[0].averageRSSI, -50)
        XCTAssertEqual(usage[0].averageLatency, 10)
    }

    func testUsageHandlesNilSSIDSeparately() {
        let samples = [
            sample(0, ssid: "A"),
            sample(300, ssid: nil),
            sample(600, ssid: nil),
        ]
        let usage = ConnectionHistory.usage(samples)
        let unnamed = usage.first { $0.ssid == nil }
        XCTAssertNotNil(unnamed)
        XCTAssertEqual(unnamed?.sampleCount, 2)
        XCTAssertEqual(unnamed?.displayName, "rete senza nome")
    }

    func testUsageEmptyWhenNoSamples() {
        XCTAssertTrue(ConnectionHistory.usage([]).isEmpty)
    }
}
#endif
