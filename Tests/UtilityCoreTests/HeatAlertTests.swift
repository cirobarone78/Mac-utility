import XCTest
@testable import UtilityCore

final class HeatAlertTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 0)

    /// Un avviso con l'istante (in secondi da t0) in cui è arrivato.
    private struct Fired {
        let alert: HeatAlert
        let at: TimeInterval
    }

    /// Inietta un campione ogni `step` secondi, a partire da `clock` (secondi da t0), e sposta `clock`
    /// al prossimo campione. Restituisce gli avvisi arrivati.
    @discardableResult
    private func feed(engine: inout HeatAlertEngine, levels: [Int], step: TimeInterval = 60,
                      clock: inout TimeInterval) -> [Fired] {
        var fired: [Fired] = []
        for level in levels {
            if let alert = engine.ingest(level: level, at: t0.addingTimeInterval(clock)) {
                fired.append(Fired(alert: alert, at: clock))
            }
            clock += step
        }
        return fired
    }

    private func repeated(_ level: Int, _ count: Int) -> [Int] {
        Array(repeating: level, count: count)
    }

    // MARK: - Casi

    func testMaiAvvisiSeIlMacRestaFresco() {
        var engine = HeatAlertEngine()
        var clock: TimeInterval = 0
        let levels = (0..<600).map { $0 % 2 }   // 0 e 1 alternati per 10 ore
        let fired = feed(engine: &engine, levels: levels, clock: &clock)
        XCTAssertTrue(fired.isEmpty)
        XCTAssertNil(engine.hotSince)
    }

    func testNoveMinutiDiCaldoNonBastano() {
        var engine = HeatAlertEngine()
        var clock: TimeInterval = 0
        var fired = feed(engine: &engine, levels: repeated(2, 10), clock: &clock)   // da 0 a 9 minuti
        fired += feed(engine: &engine, levels: repeated(0, 30), clock: &clock)
        XCTAssertTrue(fired.isEmpty, "Un Mac che si sta raffreddando non deve far partire l'avviso")
        XCTAssertNil(engine.hotSince, "Dopo 10 minuti di fresco l'episodio è chiuso")
    }

    func testDieciMinutiDiCaldoUnSoloAvviso() {
        var engine = HeatAlertEngine()
        var clock: TimeInterval = 0
        let first = feed(engine: &engine, levels: repeated(2, 11), clock: &clock)   // da 0 a 10 minuti
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first.first?.alert, HeatAlert(kind: .seriousProlonged, since: t0))
        XCTAssertEqual(first.first?.at, 600)
        XCTAssertEqual(engine.hotSince, t0)
        let later = feed(engine: &engine, levels: repeated(2, 30), clock: &clock)
        XCTAssertTrue(later.isEmpty)
    }

    func testPassaggioACriticoAvvisaAncheDentroLaPausa() {
        var engine = HeatAlertEngine()
        var clock: TimeInterval = 0
        let serious = feed(engine: &engine, levels: repeated(2, 11), clock: &clock)
        XCTAssertEqual(serious.map(\.alert.kind), [.seriousProlonged])
        let critical = feed(engine: &engine, levels: repeated(3, 4), clock: &clock)   // da 11 a 14 minuti
        XCTAssertEqual(critical.count, 1)
        XCTAssertEqual(critical.first?.alert, HeatAlert(kind: .criticalProlonged, since: t0))
        XCTAssertEqual(critical.first?.at, 840)
        let later = feed(engine: &engine, levels: repeated(3, 20), clock: &clock)
        XCTAssertTrue(later.isEmpty)
    }

    func testCriticoDirettoSenzaPassareDalSerio() {
        var engine = HeatAlertEngine()
        var clock: TimeInterval = 0
        let fired = feed(engine: &engine, levels: repeated(3, 4), clock: &clock)   // da 0 a 3 minuti
        XCTAssertEqual(fired.count, 1)
        XCTAssertEqual(fired.first?.alert, HeatAlert(kind: .criticalProlonged, since: t0))
        XCTAssertEqual(fired.first?.at, 180)
        // Dopo il critico non arriva anche il «serio» dello stesso episodio.
        let later = feed(engine: &engine, levels: repeated(3, 20) + repeated(2, 20), clock: &clock)
        XCTAssertTrue(later.isEmpty)
    }

    func testSaliscendiBreviContanoComeUnSoloEpisodio() {
        var engine = HeatAlertEngine()
        var clock: TimeInterval = 0
        // 3 minuti caldo, 2 minuti appena più fresco, e così via: i rientri sono più brevi di 10 minuti.
        let pattern = [2, 2, 2, 1, 1]
        let levels = (0..<4).flatMap { _ in pattern }
        let fired = feed(engine: &engine, levels: levels, clock: &clock)
        XCTAssertEqual(fired.count, 1)
        XCTAssertEqual(fired.first?.alert, HeatAlert(kind: .seriousProlonged, since: t0))
        XCTAssertEqual(fired.first?.at, 600)
        XCTAssertEqual(engine.hotSince, t0)
    }

    func testRiarmoDopoIlFrescoERispettoDellaPausa() {
        var engine = HeatAlertEngine()
        var clock: TimeInterval = 0
        XCTAssertEqual(feed(engine: &engine, levels: repeated(2, 11), clock: &clock).count, 1)   // avviso a 600 s
        // 10 minuti di fresco chiudono l'episodio.
        XCTAssertTrue(feed(engine: &engine, levels: repeated(0, 11), clock: &clock).isEmpty)
        XCTAssertNil(engine.hotSince)
        // Nuovo caldo entro le 6 ore: nessun nuovo avviso «serio».
        let reheatStart = clock
        XCTAssertTrue(feed(engine: &engine, levels: repeated(2, 30), clock: &clock).isEmpty)
        XCTAssertEqual(engine.hotSince, t0.addingTimeInterval(reheatStart))
        // Lungo fresco fino a oltre 6 ore dal primo avviso.
        XCTAssertTrue(feed(engine: &engine, levels: repeated(0, 330), clock: &clock).isEmpty)
        XCTAssertGreaterThan(clock, 600 + 6 * 3600)
        XCTAssertNil(engine.hotSince)
        // Passata la pausa, un nuovo episodio di 10 minuti avvisa di nuovo.
        let start = clock
        let fired = feed(engine: &engine, levels: repeated(2, 11), clock: &clock)
        XCTAssertEqual(fired.count, 1)
        XCTAssertEqual(fired.first?.alert, HeatAlert(kind: .seriousProlonged, since: t0.addingTimeInterval(start)))
    }

    func testBucoNeiCampioniFaRipartireIlConteggio() {
        var engine = HeatAlertEngine()
        var clock: TimeInterval = 0
        XCTAssertTrue(feed(engine: &engine, levels: repeated(2, 6), clock: &clock).isEmpty)   // da 0 a 5 minuti
        clock += 1800   // il Mac va in stop per mezz'ora
        let restart = clock
        XCTAssertTrue(feed(engine: &engine, levels: repeated(2, 10), clock: &clock).isEmpty)
        XCTAssertEqual(engine.hotSince, t0.addingTimeInterval(restart))
        // Solo dopo 10 minuti dal nuovo inizio arriva l'avviso.
        let fired = feed(engine: &engine, levels: [2], clock: &clock)
        XCTAssertEqual(fired.first?.alert, HeatAlert(kind: .seriousProlonged, since: t0.addingTimeInterval(restart)))
        XCTAssertEqual(fired.first?.at, restart + 600)
    }

    func testCampioneRetrodatatoIgnorato() {
        var engine = HeatAlertEngine()
        var clock: TimeInterval = 0
        feed(engine: &engine, levels: repeated(2, 5), clock: &clock)   // ultimo campione a 240 s
        let before = engine
        XCTAssertNil(engine.ingest(level: 3, at: t0.addingTimeInterval(100)))
        XCTAssertEqual(engine, before)
        XCTAssertNil(engine.ingest(level: 0, at: t0.addingTimeInterval(-50)))
        XCTAssertEqual(engine, before)
    }

    func testLivelliFuoriScala() {
        XCTAssertEqual(HeatAlertEngine.clamp(7), 3)
        XCTAssertEqual(HeatAlertEngine.clamp(-1), 0)
        XCTAssertEqual(HeatAlertEngine.clamp(2), 2)

        var engine = HeatAlertEngine()
        var clock: TimeInterval = 0
        // -1 vale «normale»: ore intere senza avvisi.
        XCTAssertTrue(feed(engine: &engine, levels: repeated(-1, 300), clock: &clock).isEmpty)
        XCTAssertNil(engine.hotSince)
        // 7 vale «critico».
        let start = clock
        let fired = feed(engine: &engine, levels: repeated(7, 4), clock: &clock)
        XCTAssertEqual(fired.count, 1)
        XCTAssertEqual(fired.first?.alert, HeatAlert(kind: .criticalProlonged, since: t0.addingTimeInterval(start)))
    }
}
