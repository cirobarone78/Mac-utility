import XCTest
@testable import UtilityCore

final class StatsMathTests: XCTestCase {
    // MARK: - Differenze tra campioni

    func testDeltaNormale() {
        XCTAssertEqual(StatsMath.delta(from: 100, to: 250), 150)
        XCTAssertEqual(StatsMath.delta(from: 100, to: 100), 0)
    }

    func testDeltaContatoreA64BitRipartitoDaZero() {
        // Un contatore a 64 bit che torna indietro è ripartito: niente picchi finti.
        XCTAssertEqual(StatsMath.delta(from: 5_000_000, to: 1_000), 0)
    }

    func testDeltaContatoreA32BitCheFaIlGiro() {
        let max32 = UInt64(UInt32.max)
        // Da 100 byte prima della fine a 50 dopo l'azzeramento: 100 + 1 + 50 - 1 = 150.
        XCTAssertEqual(StatsMath.delta(from: max32 - 99, to: 50, wraps32: true), 150)
        XCTAssertEqual(StatsMath.delta(from: max32, to: 0, wraps32: true), 1)
    }

    func testDeltaContatoreA32BitRipartitoNonEUnGiro() {
        // Da 1000 a 10: un «giro» varrebbe quasi 4 GB in un campione, non è credibile → ripartenza.
        XCTAssertEqual(StatsMath.delta(from: 1_000, to: 10, wraps32: true), 0)
    }

    func testDeltaSenzaGiroSeIlValorePrecedenteNonSta32Bit() {
        XCTAssertEqual(StatsMath.delta(from: (1 << 40), to: 5, wraps32: true), 0)
    }

    func testSommaDelleDifferenzePerInterfaccia() {
        let before: [String: UInt64] = ["en0": 1_000, "en1": 500]
        let after: [String: UInt64] = ["en0": 4_000, "en1": 500, "en5": 9_000_000]
        // en5 è comparsa adesso: i suoi 9 MB non sono traffico di questo intervallo.
        XCTAssertEqual(StatsMath.sumDeltas(previous: before, current: after), 3_000)
    }

    func testSommaDelleDifferenzeConInterfacciaSparitaEAzzerata() {
        let before: [String: UInt64] = ["en0": 9_000, "en1": 700]
        let after: [String: UInt64] = ["en0": 100]
        XCTAssertEqual(StatsMath.sumDeltas(previous: before, current: after), 0)
    }

    func testVelocita() {
        XCTAssertEqual(StatsMath.rate(3_000, elapsed: 2), 1_500, accuracy: 0.001)
        XCTAssertEqual(StatsMath.rate(3_000, elapsed: 0), 0)
        XCTAssertEqual(StatsMath.rate(3_000, elapsed: -1), 0)
    }

    // MARK: - Percentuali per core

    func testUsoDiUnCore() {
        let before = CoreTicks(user: 100, system: 50, idle: 800, nice: 0)
        let after = CoreTicks(user: 130, system: 60, idle: 860, nice: 0)
        // 40 tick di lavoro su 100 totali.
        XCTAssertEqual(StatsMath.usage(previous: before, current: after), 0.4, accuracy: 0.0001)
    }

    func testUsoDiUnCoreFermoOSenzaTempoTrascorso() {
        let t = CoreTicks(user: 10, system: 10, idle: 10, nice: 10)
        XCTAssertEqual(StatsMath.usage(previous: t, current: t), 0)
        let idleOnly = CoreTicks(user: 10, system: 10, idle: 110, nice: 10)
        XCTAssertEqual(StatsMath.usage(previous: t, current: idleOnly), 0)
    }

    func testUsoDiUnCoreConTickCheFannoIlGiro() {
        let max32 = UInt64(UInt32.max)
        let before = CoreTicks(user: max32 - 9, system: 0, idle: 1_000, nice: 0)
        let after = CoreTicks(user: 20, system: 0, idle: 1_070, nice: 0)
        // user: 10 fino all'azzeramento + 20 dopo = 30; idle: 70 → 30%.
        XCTAssertEqual(StatsMath.usage(previous: before, current: after), 0.3, accuracy: 0.0001)
    }

    func testUsoPerCore() {
        let before = [CoreTicks(user: 0, system: 0, idle: 0, nice: 0),
                      CoreTicks(user: 0, system: 0, idle: 0, nice: 0)]
        let after = [CoreTicks(user: 50, system: 25, idle: 25, nice: 0),
                     CoreTicks(user: 0, system: 0, idle: 200, nice: 0)]
        let usage = StatsMath.coreUsage(previous: before, current: after)
        XCTAssertEqual(usage.count, 2)
        XCTAssertEqual(usage[0], 0.75, accuracy: 0.0001)
        XCTAssertEqual(usage[1], 0, accuracy: 0.0001)
    }

    func testUsoPerCoreConNumeroDiCoreDiverso() {
        let one = [CoreTicks(user: 1, system: 1, idle: 1, nice: 1)]
        let two = one + one
        XCTAssertEqual(StatsMath.coreUsage(previous: one, current: two), [0, 0])
        XCTAssertEqual(StatsMath.coreUsage(previous: [], current: []), [])
    }

    func testMedia() {
        XCTAssertNil(StatsMath.average([]))
        XCTAssertEqual(StatsMath.average([40, 50, 60]) ?? 0, 50, accuracy: 0.0001)
    }

    // MARK: - Storico

    func testStoricoTieneSoloGliUltimiCampioni() {
        var values: [Double] = []
        for i in 0..<70 { StatsMath.push(Double(i), into: &values, limit: 60) }
        XCTAssertEqual(values.count, 60)
        XCTAssertEqual(values.first, 10)
        XCTAssertEqual(values.last, 69)
        StatsMath.push(.nan, into: &values, limit: 60)
        XCTAssertEqual(values.last, 0)
    }

    // MARK: - Testi

    func testVelocitaLeggibileConVirgolaItaliana() {
        XCTAssertEqual(StatsMath.speed(0), "0 B/s")
        XCTAssertEqual(StatsMath.speed(640), "640 B/s")
        XCTAssertEqual(StatsMath.speed(340_000), "340 KB/s")
        XCTAssertEqual(StatsMath.speed(1_200_000), "1,2 MB/s")
        XCTAssertEqual(StatsMath.speed(25_400_000), "25,4 MB/s")
        XCTAssertEqual(StatsMath.speed(150_000_000), "150 MB/s")
        XCTAssertEqual(StatsMath.speed(2_600_000_000), "2,6 GB/s")
    }

    func testVelocitaAiConfiniTraLeUnita() {
        XCTAssertEqual(StatsMath.speed(999), "999 B/s")
        XCTAssertEqual(StatsMath.speed(1_000), "1 KB/s")
        XCTAssertEqual(StatsMath.speed(999_900), "1,0 MB/s")
        XCTAssertEqual(StatsMath.speed(1_000_000), "1,0 MB/s")
        XCTAssertFalse(StatsMath.speed(123_456_789).contains("."))
    }

    func testVelocitaConValoriNonValidi() {
        XCTAssertEqual(StatsMath.speed(-5), "0 B/s")
        XCTAssertEqual(StatsMath.speed(.nan), "0 B/s")
        XCTAssertEqual(StatsMath.speed(.infinity), "0 B/s")
    }

    func testPercentualeETemperatura() {
        XCTAssertEqual(StatsMath.percent(0.234), "23%")
        XCTAssertEqual(StatsMath.percent(1.7), "100%")
        XCTAssertEqual(StatsMath.percent(-1), "0%")
        XCTAssertEqual(StatsMath.temperature(53.6), "54 °C")
        XCTAssertEqual(StatsMath.decimal(3.14159, places: 2), "3,14")
    }

    // MARK: - Pressione della memoria

    func testPressioneDellaMemoria() {
        XCTAssertEqual(MemoryPressure(kernelLevel: 1), .normal)
        XCTAssertEqual(MemoryPressure(kernelLevel: 2), .warning)
        XCTAssertEqual(MemoryPressure(kernelLevel: 4), .critical)
        XCTAssertEqual(MemoryPressure(kernelLevel: 0), .normal)
        XCTAssertTrue(MemoryPressure.warning < MemoryPressure.critical)
        XCTAssertEqual(max(MemoryPressure.normal, MemoryPressure.warning), .warning)
    }

    // MARK: - Sensori

    func testTipoDiSensoreDalNome() {
        XCTAssertEqual(StatsMath.sensorKind("pACC MTR Temp Sensor3"), .cpu)
        XCTAssertEqual(StatsMath.sensorKind("eACC MTR Temp Sensor0"), .cpu)
        XCTAssertEqual(StatsMath.sensorKind("PMU tdie2"), .cpu)
        XCTAssertEqual(StatsMath.sensorKind("GPU MTR Temp Sensor1"), .gpu)
        XCTAssertEqual(StatsMath.sensorKind("gas gauge battery"), .battery)
        XCTAssertEqual(StatsMath.sensorKind("NAND CH0 temp"), .storage)
        XCTAssertEqual(StatsMath.sensorKind("PMU tcal"), .other)
    }

    func testTemperaturaCredibile() {
        XCTAssertTrue(StatsMath.plausibleTemperature(42))
        XCTAssertFalse(StatsMath.plausibleTemperature(0))
        XCTAssertFalse(StatsMath.plausibleTemperature(-20))
        XCTAssertFalse(StatsMath.plausibleTemperature(300))
        XCTAssertFalse(StatsMath.plausibleTemperature(.nan))
    }

    func testCodiceDiQuattroLettere() {
        XCTAssertEqual(StatsMath.fourCC("TC0P"), 0x5443_3050)
        XCTAssertEqual(StatsMath.fourCCString(0x5443_3050), "TC0P")
        XCTAssertEqual(StatsMath.fourCCString(StatsMath.fourCC("flt")), "flt ")
    }

    func testValoriSMC() {
        // sp78: 0x2D80 = 45,5 °C
        XCTAssertEqual(StatsMath.smcValue(type: "sp78", bytes: [0x2D, 0x80]) ?? 0, 45.5, accuracy: 0.001)
        // sp78 negativo: 0xFF00 = -1
        XCTAssertEqual(StatsMath.smcValue(type: "sp78", bytes: [0xFF, 0x00]) ?? 0, -1, accuracy: 0.001)
        // fpe2: 0x1F40 = 8000 / 4 = 2000 giri
        XCTAssertEqual(StatsMath.smcValue(type: "fpe2", bytes: [0x1F, 0x40]) ?? 0, 2000, accuracy: 0.001)
        // flt: 1200,0 in virgola mobile, byte dal meno significativo
        let bits = Float(1200).bitPattern
        let bytes = [UInt8(bits & 0xFF), UInt8((bits >> 8) & 0xFF), UInt8((bits >> 16) & 0xFF), UInt8((bits >> 24) & 0xFF)]
        XCTAssertEqual(StatsMath.smcValue(type: "flt ", bytes: bytes) ?? 0, 1200, accuracy: 0.001)
        XCTAssertEqual(StatsMath.smcValue(type: "ui8 ", bytes: [2]) ?? 0, 2, accuracy: 0.001)
        XCTAssertEqual(StatsMath.smcValue(type: "ui16", bytes: [0x01, 0x00]) ?? 0, 256, accuracy: 0.001)
        XCTAssertNil(StatsMath.smcValue(type: "sp78", bytes: [0x2D]))
        XCTAssertNil(StatsMath.smcValue(type: "ch8*", bytes: [1, 2, 3, 4]))
    }
}
