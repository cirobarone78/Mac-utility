import Foundation

/// Un avviso di caldo prolungato da mostrare all'utente.
public struct HeatAlert: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case seriousProlonged   // carico termico «serio» ininterrotto da troppo
        case criticalProlonged  // carico termico «critico» ininterrotto da troppo
    }

    public let kind: Kind
    /// Da quando il Mac è caldo (inizio dell'episodio, per il testo della notifica).
    public let since: Date

    public init(kind: Kind, since: Date) {
        self.kind = kind
        self.since = since
    }
}

/// Decide quando avvisare che il Mac è rimasto troppo caldo troppo a lungo.
/// Livelli (dal carico termico di macOS): 0 = normale, 1 = leggermente alto, 2 = serio, 3 = critico.
/// Pura e deterministica: il tempo arriva da fuori, così si testa senza hardware.
///
/// Un «episodio» caldo comincia al primo campione a livello 2 o più e finisce solo quando il Mac
/// resta fresco (livello 0-1) per almeno `rearmAfter`: i saliscendi rapidi contano come un episodio solo.
/// Per episodio si avvisa al massimo una volta per il «serio» e una per il «critico»; tra un avviso
/// e l'altro devono passare almeno `cooldown` secondi, salvo il passaggio da «serio» a «critico».
public struct HeatAlertEngine: Equatable, Sendable {
    public let seriousAfter: TimeInterval
    public let criticalAfter: TimeInterval
    public let cooldown: TimeInterval
    public let rearmAfter: TimeInterval
    public let maxGap: TimeInterval

    /// Da quando dura l'episodio caldo in corso (livello ≥ 2), per la riga di stato della schermata.
    public private(set) var hotSince: Date?
    private var criticalSince: Date?
    private var lastSample: Date?
    private var firedSerious = false
    private var firedCritical = false
    private var lastAlertAt: Date?
    private var coolSince: Date?

    public init(seriousAfter: TimeInterval = 10 * 60,
                criticalAfter: TimeInterval = 3 * 60,
                cooldown: TimeInterval = 6 * 3600,
                rearmAfter: TimeInterval = 10 * 60,
                maxGap: TimeInterval = 180) {
        self.seriousAfter = max(0, seriousAfter)
        self.criticalAfter = max(0, criticalAfter)
        self.cooldown = max(0, cooldown)
        self.rearmAfter = max(0, rearmAfter)
        self.maxGap = max(0, maxGap)
    }

    /// Porta qualunque numero nella scala 0...3 (un livello sconosciuto sopra 3 vale «critico»,
    /// sotto 0 vale «normale»).
    public static func clamp(_ level: Int) -> Int {
        max(0, min(3, level))
    }

    /// Registra un campione. Restituisce l'avviso da mostrare, oppure nil.
    public mutating func ingest(level rawLevel: Int, at date: Date) -> HeatAlert? {
        let level = Self.clamp(rawLevel)

        if let last = lastSample {
            // Campione più vecchio dell'ultimo (orologio spostato, consegne in ritardo): si ignora.
            if date < last { return nil }
            // Buco nei campioni (Mac in stop, app ferma): non si può dire che il caldo sia stato ininterrotto.
            if date.timeIntervalSince(last) > maxGap { resetEpisode() }
        }
        lastSample = date

        if level >= 2 {
            if hotSince == nil { hotSince = date }
            coolSince = nil
            if level >= 3 {
                if criticalSince == nil { criticalSince = date }
            } else {
                // Anche il «critico» deve essere ininterrotto.
                criticalSince = nil
            }
        } else {
            criticalSince = nil
            if hotSince != nil {
                if let cool = coolSince {
                    if date.timeIntervalSince(cool) >= rearmAfter {
                        // Fresco abbastanza a lungo: l'episodio è finito.
                        hotSince = nil
                        firedSerious = false
                        firedCritical = false
                        coolSince = nil
                    }
                } else {
                    coolSince = date
                }
            }
        }

        let cooldownOver = lastAlertAt.map { date.timeIntervalSince($0) >= cooldown } ?? true

        // Critico (ha la precedenza): può seguire subito un avviso «serio» dello stesso episodio,
        // perché è un'informazione nuova e più grave. Al massimo uno per episodio.
        if let critical = criticalSince,
           date.timeIntervalSince(critical) >= criticalAfter,
           !firedCritical,
           cooldownOver || firedSerious {
            firedCritical = true
            lastAlertAt = date
            return HeatAlert(kind: .criticalProlonged, since: hotSince ?? critical)
        }

        // Serio: solo se il Mac è caldo proprio adesso (mai mentre si sta raffreddando).
        if level >= 2,
           let hot = hotSince,
           date.timeIntervalSince(hot) >= seriousAfter,
           !firedSerious,
           !firedCritical,
           cooldownOver {
            firedSerious = true
            lastAlertAt = date
            return HeatAlert(kind: .seriousProlonged, since: hot)
        }

        return nil
    }

    private mutating func resetEpisode() {
        hotSince = nil
        criticalSince = nil
        firedSerious = false
        firedCritical = false
        coolSince = nil
    }
}
