import Foundation

/// Le regole pure dell'«Analisi automatica con report»: quando tocca, quando rimandare,
/// che cosa merita una notifica e quali report vecchi spostare nel Cestino.
/// Niente file, niente orologio di sistema: tutto arriva da fuori, così si prova nei test.
public enum MonthlyCheck {
    /// Ogni quanto rifare l'analisi. Il valore grezzo sono i giorni (0 = spenta) ed è quello
    /// salvato nelle preferenze.
    public enum Interval: Int, CaseIterable, Sendable {
        case off = 0, biweekly = 14, monthly = 30
    }

    /// Margine di tolleranza: il controllo gira una volta all'ora, e senza margine l'analisi
    /// slitterebbe in avanti di quasi un'ora a ogni giro (stesso margine del Controllo periodico).
    public static let slack: TimeInterval = 600

    /// Batteria sotto questa carica (e senza alimentatore): si rimanda. L'analisi completa è pesante.
    public static let minimumCharge = 0.30

    /// Quanti report tenere nella cartella: i più vecchi vanno nel Cestino.
    public static let defaultKeep = 24

    /// Backup fermo da più di tanti giorni: si avvisa anche senza un'analisi precedente.
    public static let backupAlertDays = 14

    /// Calo minimo del punteggio di salute che merita una notifica.
    public static let scoreDropAlert = 5

    // MARK: - Scadenza

    /// Quando tocca la prossima analisi dopo `lastRun`.
    /// Mensile = un mese di calendario (31/01 → 28/02, senza derive); ogni 2 settimane = 14 giorni.
    /// nil se l'analisi è spenta.
    public static func nextRun(after lastRun: Date, interval: Interval,
                               calendar: Calendar = .current) -> Date? {
        switch interval {
        case .off:
            return nil
        case .biweekly:
            return calendar.date(byAdding: .day, value: 14, to: lastRun)
                ?? lastRun.addingTimeInterval(14 * 86_400)
        case .monthly:
            return calendar.date(byAdding: .month, value: 1, to: lastRun)
                ?? lastRun.addingTimeInterval(30 * 86_400)
        }
    }

    /// Scadenza: spenta → mai; mai eseguita → subito; poi quando `now` raggiunge la prossima
    /// scadenza (meno il margine `slack`).
    /// Il recupero dopo uno spegnimento è gratis: il giro orario trova la scadenza passata e,
    /// aggiornando `lastRun` a fine corsa, non può eseguire due volte nello stesso periodo.
    /// Se `lastRun` sta più di un giorno nel futuro (orologio del Mac spostato indietro) si
    /// considera scaduta: altrimenti l'analisi resterebbe ferma fino a quella data.
    public static func isDue(lastRun: Date?, now: Date, interval: Interval,
                             calendar: Calendar = .current) -> Bool {
        guard interval != .off else { return false }
        guard let lastRun else { return true }
        if lastRun.timeIntervalSince(now) > 86_400 { return true }
        guard let next = nextRun(after: lastRun, interval: interval, calendar: calendar) else { return false }
        return now >= next.addingTimeInterval(-slack)
    }

    /// true se conviene rimandare: un'analisi già in corso nella finestra, oppure Mac a batteria
    /// (senza alimentatore) sotto il 30%. Senza batteria (`charge` nil) non si rimanda.
    public static func shouldPostpone(pluggedIn: Bool, charge: Double?, scanBusy: Bool) -> Bool {
        if scanBusy { return true }
        if !pluggedIn, let charge, charge < minimumCharge { return true }
        return false
    }

    // MARK: - Che cosa è peggiorato

    /// Calo minimo della capacità della batteria che merita un avviso: la lettura oscilla di 1-2 punti da sola.
    public static let batteryDropAlert = 0.03

    /// Le frasi per la notifica, nell'ordine di `HealthComparison.Metric`; vuoto = nessuna notifica.
    /// Avvisa solo per peggioramenti veri: punteggio giù di almeno 5; Time Machine non configurato
    /// (solo quando è una novità, o alla prima corsa) o backup fermo da più di 14 giorni; una protezione
    /// di sistema spenta; batteria giù di almeno 3 punti. Le oscillazioni normali (spazio libero,
    /// spazio liberabile, Cestino, aggiornamenti usciti, programmi all'avvio, cicli) stanno nel report.
    public static func worsened(changes: [HealthComparison.Change],
                                old: HealthSnapshot?, new: HealthSnapshot) -> [String] {
        var out: [String] = []
        for metric in HealthComparison.Metric.allCases {
            let worse = changes.filter { $0.metric == metric && $0.direction == .worse }
            switch metric {
            case .score:
                if let old, old.score - new.score >= scoreDropAlert {
                    out.append(worse.first?.text ?? L("Punteggio di salute: da \(old.score) a \(new.score)"))
                }
            case .backup:
                if new.backupConfigured == false {
                    // Non si ripete a ogni analisi: solo quando cambia (o alla prima corsa).
                    if old?.backupConfigured != false {
                        out.append(worse.first?.text ?? L("Time Machine non è configurato"))
                    }
                } else if let days = new.backupDays, days > backupAlertDays {
                    out.append(worse.first?.text ?? L("Ultimo backup: \(HealthComparison.daysAgo(days))"))
                }
            case .protections:
                out += worse.map(\.text)
            case .batteryCapacity:
                if let before = old?.batteryCapacity, let after = new.batteryCapacity,
                   before - after >= batteryDropAlert - 1e-9 {
                    out.append(worse.first?.text
                        ?? L("Capacità della batteria: \(HealthComparison.percent(after)) (prima: \(HealthComparison.percent(before)))"))
                }
            case .diskFree, .updates, .startup, .reclaimable, .trash, .batteryCycles:
                break
            }
        }
        return out
    }

    // MARK: - Report vecchi

    /// Inizio e fine del nome dei report: «OmniTools – Stato del Mac – 2026-12-11.pdf»
    /// (lineette lunghe, come in `HealthReport.fileName`).
    public static let reportPrefix = "OmniTools \u{2013} Stato del Mac \u{2013} "
    public static let reportSuffix = ".pdf"

    /// true solo per i nomi esatti dei report: prefisso, data `yyyy-MM-dd` (solo cifre), «.pdf».
    /// Copie («… copia.pdf»), date scritte male o altri file non combaciano.
    public static func isReportFileName(_ name: String) -> Bool {
        reportDate(in: name) != nil
    }

    /// La data (`yyyy-MM-dd`) contenuta nel nome di un report, o nil se il nome non è un report.
    static func reportDate(in name: String) -> String? {
        guard name.hasPrefix(reportPrefix), name.hasSuffix(reportSuffix),
              name.count == reportPrefix.count + 10 + reportSuffix.count else { return nil }
        let middle = name.dropFirst(reportPrefix.count).dropLast(reportSuffix.count)
        for (i, ch) in middle.enumerated() {
            if i == 4 || i == 7 {
                guard ch == "-" else { return nil }
            } else {
                guard ch.isASCII, ch.isNumber else { return nil }
            }
        }
        return String(middle)
    }

    /// Tra i nomi dei file della cartella, quelli da spostare nel Cestino: solo i report veri
    /// (vedi `isReportFileName`), dal più vecchio, tenendo i `keep` più recenti.
    /// La data nel nome è in formato ISO, quindi l'ordine alfabetico è già quello cronologico.
    /// I file estranei non si toccano mai.
    public static func filesToPrune(names: [String], keep: Int = defaultKeep) -> [String] {
        let reports = names.compactMap { name in reportDate(in: name).map { (date: $0, name: name) } }
            .sorted { $0.date < $1.date }
        let excess = reports.count - max(0, keep)
        guard excess > 0 else { return [] }
        return reports.prefix(excess).map(\.name)
    }
}
