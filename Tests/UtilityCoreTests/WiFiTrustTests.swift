#if os(macOS)
import XCTest
@testable import UtilityCore

final class WiFiTrustTests: XCTestCase {
    private var temp: URL!

    override func setUpWithError() throws {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent("omnitools-wifitrust-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: temp)
    }

    /// Una memoria con una sola rete protetta (WPA2) e un punto di accesso noto.
    private func knownCasa() -> [String: KnownNetwork] {
        var known: [String: KnownNetwork] = [:]
        WiFiTrust.learn(&known, ssid: "CasaMia", bssid: "A4:91:B1:11:22:33",
                        securityLevel: .good, security: "WPA2 Personal", band: "5 GHz")
        return known
    }

    private func nearby(ssid: String, secure: Bool, bssid: String? = nil) -> NearbyNetwork {
        NearbyNetwork(ssid: ssid, bssid: bssid, rssi: -50, channel: 6, band: "2,4 GHz", secure: secure,
                      id: bssid ?? "\(ssid)|6|0")
    }

    // MARK: - Apprendimento

    func testLearnRecordsBSSIDAndSecurity() {
        let known = knownCasa()
        XCTAssertEqual(known["CasaMia"]?.securityLevel, WiFiInfo.SecurityLevel.good.rawValue)
        XCTAssertEqual(known["CasaMia"]?.bssids, ["a4:91:b1:11:22:33"])
        XCTAssertEqual(known["CasaMia"]?.band, "5 GHz")
    }

    func testLearnKeepsStrongestSecurity() {
        var known = knownCasa()
        // Una rete falsa aperta non deve abbassare la protezione ricordata.
        WiFiTrust.learn(&known, ssid: "CasaMia", bssid: "A4:91:B1:11:22:33",
                        securityLevel: .open, security: "Nessuna (rete aperta)", band: "5 GHz")
        XCTAssertEqual(known["CasaMia"]?.securityLevel, WiFiInfo.SecurityLevel.good.rawValue)
        // Ma un aggiornamento a WPA3 sì.
        WiFiTrust.learn(&known, ssid: "CasaMia", bssid: "A4:91:B1:11:22:33",
                        securityLevel: .strong, security: "WPA3 Personal", band: "5 GHz")
        XCTAssertEqual(known["CasaMia"]?.securityLevel, WiFiInfo.SecurityLevel.strong.rawValue)
    }

    func testLearnIgnoresEmptySSID() {
        var known: [String: KnownNetwork] = [:]
        WiFiTrust.learn(&known, ssid: nil, bssid: "A4:91:B1:00:00:00", securityLevel: .good, security: "WPA2", band: "5 GHz")
        WiFiTrust.learn(&known, ssid: "", bssid: "A4:91:B1:00:00:00", securityLevel: .good, security: "WPA2", band: "5 GHz")
        XCTAssertTrue(known.isEmpty)
    }

    // MARK: - (1) Protezione più debole

    func testSecurityDowngradeIsHigh() {
        let known = knownCasa()
        let w = WiFiTrust.assess(ssid: "CasaMia", bssid: "A4:91:B1:11:22:33", securityLevel: .open,
                                 nearby: [], known: known)
        XCTAssertEqual(w.count, 1)
        XCTAssertEqual(w.first?.id, "downgrade:CasaMia")
        XCTAssertEqual(w.first?.severity, .high)
    }

    func testNoDowngradeWhenSecuritySame() {
        let known = knownCasa()
        let w = WiFiTrust.assess(ssid: "CasaMia", bssid: "A4:91:B1:11:22:33", securityLevel: .good,
                                 nearby: [], known: known)
        XCTAssertTrue(w.isEmpty)
    }

    func testUnknownSecurityDoesNotTriggerDowngrade() {
        let known = knownCasa()
        // Protezione non leggibile: nessun falso allarme.
        let w = WiFiTrust.assess(ssid: "CasaMia", bssid: "A4:91:B1:11:22:33", securityLevel: .unknown,
                                 nearby: [], known: known)
        XCTAssertTrue(w.isEmpty)
    }

    // MARK: - (2) Gemella aperta

    func testOpenTwinIsMedium() {
        let known = knownCasa()
        let w = WiFiTrust.assess(ssid: "AltraRete", bssid: nil, securityLevel: .good,
                                 nearby: [nearby(ssid: "CasaMia", secure: false)], known: known)
        XCTAssertEqual(w.map(\.id), ["twin:CasaMia"])
        XCTAssertEqual(w.first?.severity, .medium)
    }

    func testOpenTwinNotReportedWhenNoProtectedMemory() {
        var known: [String: KnownNetwork] = [:]
        // Ricordata solo come aperta: nessuna gemella sospetta.
        WiFiTrust.learn(&known, ssid: "BarAperto", bssid: nil, securityLevel: .open, security: "Nessuna", band: "2,4 GHz")
        let w = WiFiTrust.assess(ssid: nil, bssid: nil, securityLevel: .unknown,
                                 nearby: [nearby(ssid: "BarAperto", secure: false)], known: known)
        XCTAssertTrue(w.isEmpty)
    }

    func testOpenTwinDeduplicatesBySSID() {
        let known = knownCasa()
        let w = WiFiTrust.assess(ssid: nil, bssid: nil, securityLevel: .unknown,
                                 nearby: [nearby(ssid: "CasaMia", secure: false, bssid: "aa:aa:aa:00:00:01"),
                                          nearby(ssid: "CasaMia", secure: false, bssid: "aa:aa:aa:00:00:02")],
                                 known: known)
        XCTAssertEqual(w.filter { $0.id == "twin:CasaMia" }.count, 1)
    }

    // MARK: - (3) BSSID / produttore

    func testNilBSSIDNoVendorAlarm() {
        let known = knownCasa()
        let w = WiFiTrust.assess(ssid: "CasaMia", bssid: nil, securityLevel: .good, nearby: [], known: known)
        XCTAssertTrue(w.isEmpty)
    }

    func testNewVendorPrefixIsLow() {
        let known = knownCasa()
        let w = WiFiTrust.assess(ssid: "CasaMia", bssid: "B8:27:EB:00:00:01", securityLevel: .good,
                                 nearby: [], known: known)
        XCTAssertEqual(w.map(\.id), ["vendor:b8:27:eb:00:00:01"])
        XCTAssertEqual(w.first?.severity, .low)
    }

    func testSameVendorPrefixNoAlarm() {
        let known = knownCasa()
        // Punto di accesso nuovo ma dello stesso produttore (mesh): niente avviso.
        let w = WiFiTrust.assess(ssid: "CasaMia", bssid: "A4:91:B1:99:88:77", securityLevel: .good,
                                 nearby: [], known: known)
        XCTAssertTrue(w.isEmpty)
    }

    func testKnownBSSIDNoAlarm() {
        let known = knownCasa()
        let w = WiFiTrust.assess(ssid: "CasaMia", bssid: "a4:91:b1:11:22:33", securityLevel: .good,
                                 nearby: [], known: known)
        XCTAssertTrue(w.isEmpty)
    }

    func testVendorPrefixHelper() {
        XCTAssertEqual(WiFiTrust.vendorPrefix("a4:91:b1:11:22:33"), "a4:91:b1")
        XCTAssertEqual(WiFiTrust.vendorPrefix("A4:91:B1:11:22:33"), "a4:91:b1")
        XCTAssertNil(WiFiTrust.vendorPrefix("a4:91"))
        XCTAssertNil(WiFiTrust.vendorPrefix(""))
        XCTAssertNil(WiFiTrust.normalizeBSSID(nil))
        XCTAssertNil(WiFiTrust.normalizeBSSID("   "))
        XCTAssertEqual(WiFiTrust.normalizeBSSID(" A4:91:B1:11:22:33 "), "a4:91:b1:11:22:33")
    }

    func testUnknownNetworkProducesNoWarnings() {
        let w = WiFiTrust.assess(ssid: "RetePubblica", bssid: "11:22:33:44:55:66", securityLevel: .open,
                                 nearby: [], known: [:])
        XCTAssertTrue(w.isEmpty)
    }

    func testWarningsSortedBySeverity() {
        let known = knownCasa()
        // Downgrade (alto) + gemella aperta (medio) insieme.
        let w = WiFiTrust.assess(ssid: "CasaMia", bssid: "A4:91:B1:11:22:33", securityLevel: .open,
                                 nearby: [nearby(ssid: "CasaMia", secure: false)], known: known)
        XCTAssertEqual(w.map(\.severity), [.high, .medium])
    }

    // MARK: - Persistenza

    func testSaveAndLoadWithTightPermissions() throws {
        let url = temp.appendingPathComponent("reti-note.json")
        WiFiTrust.saveKnown(knownCasa(), to: url)
        let loaded = WiFiTrust.loadKnown(from: url)
        XCTAssertEqual(loaded["CasaMia"]?.securityLevel, WiFiInfo.SecurityLevel.good.rawValue)
        XCTAssertEqual(loaded["CasaMia"]?.bssids, ["a4:91:b1:11:22:33"])
        let mode = (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(mode, 0o600)
        XCTAssertTrue(WiFiTrust.loadKnown(from: temp.appendingPathComponent("non-esiste.json")).isEmpty)
    }

    func testModifyKnownStartsFromFileNotFromStaleCopy() {
        let url = temp.appendingPathComponent("reti-note.json")
        WiFiTrust.saveKnown(knownCasa(), to: url)
        // Il controllo in sottofondo impara una rete nuova...
        WiFiTrust.modifyKnown(at: url) { known in
            WiFiTrust.learn(&known, ssid: "Ufficio", bssid: "00:11:22:33:44:55", securityLevel: .good,
                            security: "WPA3", band: "5 GHz")
        }
        // ...e «Dimentica» su CasaMia non la cancella.
        let result = WiFiTrust.modifyKnown(at: url) { $0["CasaMia"] = nil }
        XCTAssertNil(result["CasaMia"])
        XCTAssertNotNil(result["Ufficio"])
        XCTAssertEqual(Set(WiFiTrust.loadKnown(from: url).keys), ["Ufficio"])
    }
}
#endif
