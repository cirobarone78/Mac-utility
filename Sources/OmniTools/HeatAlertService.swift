import Foundation
import UtilityCore

/// Avviso «il Mac è troppo caldo da troppo tempo». Si basa solo sul carico termico di macOS
/// (lo stesso dato su tutti i Mac), non sui gradi dei sensori: costa quasi nulla e funziona anche
/// a finestra chiusa, finché OmniTools resta nella barra dei menu.
/// La notifica parte solo se l'utente l'ha accesa (spenta di norma); il conteggio invece gira
/// sempre, così la schermata sa da quanto il Mac è caldo.
@MainActor
final class HeatAlertService: ObservableObject {
    static let shared = HeatAlertService()
    nonisolated static let enabledKey = "thermal.notify"
    /// Spento di default: regola di prodotto, gli automatismi non si accendono da soli.
    nonisolated static var enabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    /// Da quando il Mac è caldo (nil = non lo è), per la riga di stato nella schermata.
    @Published private(set) var hotSince: Date?

    private var engine = HeatAlertEngine()
    private var timer: Task<Void, Never>?
    private var observer: NSObjectProtocol?

    private init() {}

    /// Da chiamare una volta all'avvio dell'app.
    func start() {
        guard timer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification,
                                                          object: nil, queue: nil) { _ in
            Task { @MainActor in HeatAlertService.shared.sampleNow() }
        }
        sampleNow()
        timer = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if Task.isCancelled { break }
                self?.sampleNow()
            }
        }
    }

    /// Un campione subito (cambio del carico termico, accensione dell'avviso).
    func sampleNow() {
        let level = Self.level(ProcessInfo.processInfo.thermalState)
        let alert = engine.ingest(level: level, at: Date())
        if hotSince != engine.hotSince { hotSince = engine.hotSince }
        guard let alert, Self.enabled else { return }
        switch alert.kind {
        case .seriousProlonged:
            let minutes = max(1, Int((Date().timeIntervalSince(alert.since) / 60).rounded()))
            Notifier.post(L("Il Mac è molto caldo da un po'"),
                          L("Da circa \(minutes) minuti il Mac rallenta per raffreddarsi. Chiudi le app più pesanti e lascia respirare le prese d'aria."),
                          id: "thermal-serious", module: Module.thermal.rawValue)
        case .criticalProlonged:
            Notifier.post(L("Il Mac è troppo caldo"),
                          L("Il caldo è a livello critico da qualche minuto. Salva il lavoro, chiudi le app pesanti e sposta il Mac su una superficie rigida e fresca."),
                          id: "thermal-critical", module: Module.thermal.rawValue)
        }
    }

    /// Dal carico termico di macOS al livello del motore. Uno stato sconosciuto vale «leggermente alto»:
    /// mai avvisare per qualcosa che non si conosce.
    nonisolated static func level(_ state: ProcessInfo.ThermalState) -> Int {
        switch state {
        case .nominal: 0
        case .fair: 1
        case .serious: 2
        case .critical: 3
        @unknown default: 1
        }
    }
}
