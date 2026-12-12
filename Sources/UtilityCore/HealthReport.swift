#if os(macOS)
import Foundation

/// Il contenuto del «Report PDF»: lo stato del Mac in sezioni a ordine fisso, così due report
/// di date diverse si confrontano riga per riga. Solo testo: l'impaginazione è nell'app.
/// Contiene numeri, stati di sistema e nomi di app: mai file personali, Wi-Fi o numero di serie.
public struct HealthReport: Sendable, Equatable {
    public enum Tone: Sendable, Equatable { case normal, good, warning, critical }

    public struct Line: Sendable, Equatable {
        public let text: String
        public let tone: Tone
        public init(_ text: String, tone: Tone = .normal) {
            self.text = text
            self.tone = tone
        }
    }

    public struct Section: Sendable, Equatable {
        public let title: String
        public let lines: [Line]
        public init(title: String, lines: [Line]) {
            self.title = title
            self.lines = lines
        }
    }

    public static let sectionTitles = [
        "In sintesi", "Disco e spazio", "Backup (Time Machine)", "Protezioni di sistema",
        "Aggiornamenti delle app", "Batteria", "Programmi all'avvio", "Cosa contiene questo report",
    ]

    public let date: Date
    public let score: HealthScore
    /// Le 8 sezioni fisse, sempre nello stesso ordine (`sectionTitles`).
    public let sections: [Section]
    /// «Rispetto al …»: il confronto con un'analisi precedente. Sta fuori dalle sezioni fisse
    /// (che restano 8) e si mostra subito dopo «In sintesi». nil se non c'è nulla con cui confrontare.
    public let comparison: Section?

    public init(date: Date, score: HealthScore, sections: [Section], comparison: Section? = nil) {
        self.date = date
        self.score = score
        self.sections = sections
        self.comparison = comparison
    }

    /// Le sezioni nell'ordine in cui si leggono: «In sintesi», poi il confronto (se c'è), poi le altre.
    public var displaySections: [Section] {
        var all = sections
        if let comparison { all.insert(comparison, at: min(1, all.count)) }
        return all
    }

    /// Tutto il testo del report, una riga per voce (per i test e per un'eventuale copia).
    public var plainText: String {
        displaySections.map { ([$0.title] + $0.lines.map(\.text)).joined(separator: "\n") }.joined(separator: "\n\n")
    }

    // MARK: - Costruzione

    /// Costruisce il report dai dati già raccolti dalla Pulizia intelligente. Puro e sincrono.
    /// - Parameter previous: un'analisi precedente con cui confrontare (nil = nessun confronto).
    public static func build(from report: SmartCareReport,
                             previous: HealthSnapshot? = nil,
                             macOSVersion: String = ProcessInfo.processInfo.operatingSystemVersionString,
                             now: Date = Date()) -> HealthReport {
        let health = report.health
        let sections = [
            summary(health, macOSVersion: macOSVersion),
            disk(report),
            backup(report.backup, now: now),
            protections(report.protections),
            updates(report),
            battery(report.battery),
            startup(report.startup),
            Section(title: sectionTitles[7], lines: [
                Line("Questo report contiene solo numeri e stati letti da macOS e i nomi delle app installate. "
                     + "Non contiene nomi di file personali, documenti, reti Wi-Fi, numero di serie del Mac "
                     + "o altri dati identificativi."),
                Line("Generato da OmniTools il \(longDate(now))."),
            ]),
        ]
        let versus = previous.map { comparisonSection(old: $0, new: HealthSnapshot(from: report)) }
        return HealthReport(date: now, score: health, sections: sections, comparison: versus)
    }

    /// «OmniTools – Stato del Mac – 2026-12-11.pdf»
    public static func fileName(now: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return "OmniTools – Stato del Mac – \(f.string(from: now)).pdf"
    }

    // MARK: - Sezioni

    /// «Rispetto al …»: una riga per ogni voce cambiata davvero (verde = meglio, arancione = peggio).
    static func comparisonSection(old: HealthSnapshot, new: HealthSnapshot) -> Section {
        let when = longDate(old.date)
        var lines = [Line("Confronto con l'analisi del \(when). Verde = migliorato, arancione = peggiorato.")]
        let changes = HealthComparison.compare(old: old, new: new)
        if changes.isEmpty {
            lines.append(Line("Niente di cambiato rispetto a quell'analisi.", tone: .good))
        }
        for change in changes {
            let lineTone: Tone
            switch change.direction {
            case .better: lineTone = .good
            case .worse: lineTone = .warning
            case .same: lineTone = .normal
            }
            lines.append(Line(change.text, tone: lineTone))
        }
        return Section(title: "Rispetto al \(when)", lines: lines)
    }

    static func summary(_ health: HealthScore, macOSVersion: String) -> Section {
        let scoreTone: Tone = health.score >= 75 ? .good : (health.score >= 50 ? .warning : .critical)
        var lines = [Line("Punteggio di salute: \(health.score) su 100 (\(health.label))", tone: scoreTone),
                     Line("macOS: \(macOSVersion)")]
        for factor in health.factors {
            lines.append(Line(factor.text, tone: tone(for: factor.severity)))
        }
        return Section(title: sectionTitles[0], lines: lines)
    }

    static func disk(_ r: SmartCareReport) -> Section {
        var lines: [Line] = []
        if let free = r.diskFree, let total = r.diskTotal, total > 0 {
            let low = Double(free) / Double(total) < 0.20 || free < 20_000_000_000
            lines.append(Line("Spazio libero: \(Bytes.format(free)) su \(Bytes.format(total))",
                              tone: low ? .warning : .good))
        } else {
            lines.append(Line("Spazio libero: non letto."))
        }
        lines.append(Line("Liberabile in sicurezza (cache, log…): \(Bytes.format(r.safeBytes()))"))
        lines.append(Line("Nel Cestino: \(Bytes.format(r.trashBytes))"))
        if r.devManualBytes > 0 {
            lines.append(Line("Strumenti di sviluppo rimovibili a mano: \(Bytes.format(r.devManualBytes))"))
        }
        return Section(title: sectionTitles[1], lines: lines)
    }

    static func backup(_ b: BackupReport?, now: Date) -> Section {
        guard let b else {
            return Section(title: sectionTitles[2], lines: [Line("Non controllato in questa analisi.")])
        }
        var lines: [Line] = []
        switch SmartCare.backupState(b, now: now) {
        case .notConfigured:
            lines.append(Line("Time Machine non è configurato: nessun disco di backup.", tone: .critical))
        case .dateUnknown:
            lines.append(Line("Configurato, ma la data dell'ultimo backup non si conosce.", tone: .warning))
        case .days(let d):
            let when = d == 0 ? "oggi" : (d == 1 ? "ieri" : "\(d) giorni fa")
            let recency: Tone = d <= 7 ? .good : (d <= 30 ? .warning : .critical)
            lines.append(Line("Ultimo backup: \(when)", tone: recency))
        }
        if !b.destinations.isEmpty {
            if let auto = b.autoBackup {
                lines.append(Line("Backup automatici: \(auto ? "attivi" : "spenti")", tone: auto ? .normal : .warning))
            }
            if b.running { lines.append(Line("Un backup è in corso.")) }
            for d in b.destinations {
                let last = d.lastBackup.map { "ultimo backup il \(longDate($0))" } ?? "data dell'ultimo backup sconosciuta"
                lines.append(Line("Disco «\(d.name)»: \(last)"))
            }
        }
        return Section(title: sectionTitles[2], lines: lines)
    }

    static func protections(_ findings: [SecurityFinding]) -> Section {
        guard !findings.isEmpty else {
            return Section(title: sectionTitles[3], lines: [Line("Non controllate in questa analisi.")])
        }
        let ok = findings.filter { $0.level == .ok }.count
        var lines = [Line("A posto: \(ok) su \(findings.count)", tone: ok == findings.count ? .good : .warning)]
        for f in findings {
            if f.level == .ok {
                lines.append(Line("\(f.title): \(f.level.label)", tone: .good))
            } else {
                let detail = anonymized(f.detail)
                let text = detail.isEmpty ? "\(f.title): \(f.level.label)" : "\(f.title): \(f.level.label) (\(detail))"
                lines.append(Line(text, tone: f.level == .suspicious ? .critical : (f.level == .info ? .normal : .warning)))
            }
        }
        return Section(title: sectionTitles[3], lines: lines)
    }

    static func updates(_ r: SmartCareReport) -> Section {
        guard r.updatesChecked else {
            return Section(title: sectionTitles[4], lines: [
                Line("Non controllato (si attiva con «Controlla anche gli aggiornamenti delle app» nella Pulizia intelligente)."),
            ])
        }
        guard !r.updates.isEmpty else {
            return Section(title: sectionTitles[4], lines: [Line("Tutte le app controllate sono aggiornate.", tone: .good)])
        }
        let count = r.updates.count
        var text = (count == 1 ? "1 app da aggiornare: " : "\(count) app da aggiornare: ")
            + r.updates.prefix(15).joined(separator: ", ")
        if count > 15 { text += " e altre \(count - 15)" }
        return Section(title: sectionTitles[4], lines: [Line(text, tone: .warning)])
    }

    static func battery(_ b: BatteryHealth?) -> Section {
        guard let b else {
            return Section(title: sectionTitles[5], lines: [Line("Non controllata in questa analisi.")])
        }
        guard b.present else {
            return Section(title: sectionTitles[5], lines: [Line("Nessuna batteria (Mac da scrivania).")])
        }
        var lines: [Line] = []
        if let c = b.maxCapacity {
            let pct = Int((c * 100).rounded())
            lines.append(Line("Capacità massima: \(pct)% rispetto a nuova", tone: c < 0.8 ? .warning : .good))
        }
        if let cycles = b.cycles {
            let of = b.designCycles.map { " (su \($0) previsti)" } ?? ""
            lines.append(Line("Cicli di carica: \(cycles)\(of)"))
        }
        if let cond = b.condition, !cond.isEmpty {
            lines.append(Line("Condizione: \(cond)", tone: cond.lowercased().contains("normal") ? .normal : .warning))
        }
        if let limit = b.chargeLimit { lines.append(Line("Limite di carica impostato: \(limit)%")) }
        if lines.isEmpty { lines.append(Line("Batteria presente, dati non disponibili.")) }
        return Section(title: sectionTitles[5], lines: lines)
    }

    /// Solo l'etichetta: il percorso del programma contiene il nome dell'utente.
    static func startup(_ items: [StartupItem]) -> Section {
        let count = items.count
        guard count > 0 else {
            return Section(title: sectionTitles[6], lines: [Line("Nessun programma non di Apple parte da solo.", tone: .good)])
        }
        let head = count == 1 ? "1 programma non di Apple parte da solo" : "\(count) programmi non di Apple partono da soli"
        var lines = [Line(head, tone: count > 5 ? .warning : .normal)]
        for item in items.prefix(20) { lines.append(Line("• " + anonymized(item.label))) }
        if count > 20 { lines.append(Line("e altri \(count - 20)")) }
        return Section(title: sectionTitles[6], lines: lines)
    }

    // MARK: - Aiuti

    static func tone(for severity: HealthScore.Severity) -> Tone {
        switch severity {
        case .ok: .good
        case .info: .normal
        case .warning: .warning
        case .critical: .critical
        }
    }

    /// Toglie dal testo i percorsi della cartella utente («/Users/nome/…» → «~/…»).
    static func anonymized(_ text: String) -> String {
        text.replacingOccurrences(of: #"/Users/[^/\s]+"#, with: "~", options: .regularExpression)
    }

    static func longDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "it_IT")
        f.dateStyle = .long
        f.timeStyle = .short
        return f.string(from: date)
    }
}
#endif
