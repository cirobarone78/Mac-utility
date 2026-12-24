import Foundation

/// Una raccomandazione del «Medico del Mac».
public struct DoctorFinding: Codable, Identifiable, Hashable, Sendable {
    public var id: String { title }
    public let title: String
    public let detail: String
    /// "alta" | "media" | "bassa"
    public let priority: String
    /// Schermata di OmniTools che risolve il problema (vedi `DoctorReport.actions`).
    public let action: String
    /// Elementi precisi (identificativi della fotografia) che il consiglio propone di spostare nel Cestino.
    public let items: [String]
}

/// Un elemento su cui il Medico può agire direttamente (sempre tramite Cestino e conferma).
public struct DoctorItem: Identifiable, Hashable, Sendable {
    public let id: String          // "c12", "d3"…
    public let title: String
    public let detail: String
    public let item: DiskItem
    public let risky: Bool
}

/// La fotografia del Mac: il testo inviato a Claude e gli elementi su cui si può agire.
public struct DoctorSnapshot: Sendable {
    public let text: String
    public let items: [String: DoctorItem]
}

public struct DoctorReport: Codable, Sendable {
    public let summary: String
    public let findings: [DoctorFinding]

    /// I nomi che l'AI può mettere in `action`: ognuno corrisponde a una schermata di OmniTools
    /// (la corrispondenza è in DoctorView.module(for:)); "nessuna" = nessuna schermata.
    public static let actions = ["pulizia", "intelligente", "spazio", "sviluppo", "riordino", "duplicati", "foto",
                                 "whatsapp", "disinstalla", "aggiornamenti", "sistema", "avvio", "batteria",
                                 "rete", "controllo", "sicurezza", "privacy", "sorveglianza", "cassaforte",
                                 "backup", "nessuna"]
}

/// Raccoglie una "fotografia" del Mac (solo numeri e nomi, nessun contenuto di file)
/// e la fa leggere a Claude per avere consigli in ordine di importanza.
public enum MacDoctor {
    /// - Parameters:
    ///   - system: righe già pronte sullo stato del sistema (memoria, CPU, batteria…), fornite dall'app.
    ///   - updatesBehind: quante app hanno un aggiornamento disponibile, se l'app lo ha già controllato
    ///     (qui non si usa internet: nil = non si sa).
    public static func snapshot(policy: SafetyPolicy, system: String, updatesBehind: Int? = nil,
                                home: String = NSHomeDirectory(),
                                progress: (String) -> Void = { _ in }) -> DoctorSnapshot {
        var lines: [String] = ["# Fotografia del Mac", "macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)", system]
        var actionable: [String: DoctorItem] = [:]
        let day = DateFormatter()
        day.dateFormat = "yyyy-MM-dd"
        func describe(_ d: DoctorItem) -> String {
            "[\(d.id)] \(d.title) · \(Bytes.format(d.item.bytes))"
                + (d.item.modified.map { " · ultima modifica \(day.string(from: $0))" } ?? "")
                + (d.risky ? " · da controllare" : "")
        }

        func describeAnonymous(_ d: DoctorItem, folder: String) -> String {
            let ext = d.item.url.pathExtension.lowercased()
            let kind = d.item.isDirectory ? "cartella" : (ext.isEmpty ? "file" : "file .\(ext)")
            return "[\(d.id)] \(folder): \(kind) · \(Bytes.format(d.item.bytes))"
                + (d.item.modified.map { " · ultima modifica \(day.string(from: $0))" } ?? "")
                + " · file personale, nome non inviato"
        }

        if let v = try? URL(fileURLWithPath: home).resourceValues(forKeys: [.volumeTotalCapacityKey,
                                                                            .volumeAvailableCapacityForImportantUsageKey]) {
            lines.append("Disco: \(Bytes.format(v.volumeAvailableCapacityForImportantUsage ?? 0)) liberi su \(Bytes.format(Int64(v.volumeTotalCapacity ?? 0)))")
        }

        progress(L("Cache e residui…"))
        let findings = CleanupCatalog.scan(policy: policy, home: home)
        lines.append("\n## Pulizia possibile (categoria: totale)")
        for (name, items) in Dictionary(grouping: findings, by: { $0.category.name }).sorted(by: { $0.key < $1.key }) {
            lines.append("- \(name): \(Bytes.format(items.reduce(0) { $0 + $1.item.bytes })) in \(items.count) voci")
        }
        // Le 60 voci più pesanti diventano elementi su cui il Medico può agire.
        lines.append("Elementi eliminabili (identificativo, nome, peso; la versione più recente di Xcode, dei supporti dispositivo e degli archivi è già esclusa):")
        for (i, f) in findings.sorted(by: { $0.item.bytes > $1.item.bytes }).prefix(60).enumerated() {
            let d = DoctorItem(id: "c\(i + 1)", title: "\(f.category.name): \(f.info.title)", detail: f.info.effect,
                               item: f.item, risky: f.risk == .review)
            actionable[d.id] = d
            lines.append(describe(d))
        }

        let scanner = DiskScanner()
        // `label` va nella fotografia per l'AI (resta in italiano); `shown` è il nome mostrato all'utente.
        for (label, shown, sub) in [("Download", L("Download"), "Downloads"), ("Scrivania", L("Scrivania"), "Desktop"),
                                    ("Filmati", L("Filmati"), "Movies")] {
            progress("\(shown)…")
            let url = URL(fileURLWithPath: home).appendingPathComponent(sub)
            let kids = scanner.children(of: url)
            guard !kids.isEmpty else { continue }
            let total = kids.reduce(0) { $0 + $1.bytes }
            lines.append("\n## \(label): \(Bytes.format(total)) in \(kids.count) elementi")
            lines.append("Più grandi (file personali: proponi solo installer, archivi già estratti o copie evidenti):")
            for k in kids.prefix(8) where !policy.isProtected(k.url, home: home) {
                let d = DoctorItem(id: "d\(actionable.count + 1)", title: "\(shown): \(k.url.lastPathComponent)",
                                   detail: L("Elemento personale nella cartella \(shown)."), item: k, risky: true)
                actionable[d.id] = d
                // Privacy: all'AI non arriva il nome (per un medico può contenere dati di un paziente),
                // solo il tipo, la dimensione e la data. Il nome lo vede solo l'utente, in OmniTools.
                lines.append(describeAnonymous(d, folder: label))
            }
        }

        let trash = URL(fileURLWithPath: home).appendingPathComponent(".Trash")
        let trashSize = scanner.size(of: trash)
        if trashSize > 0 { lines.append("\nCestino: \(Bytes.format(trashSize))") }

        progress(L("Elementi all'avvio…"))
        let startup = StartupItems.list(home: home)
        lines.append("\n## Elementi all'avvio (\(startup.count))")
        lines.append(startup.prefix(40).map { "\($0.label) [\($0.scope.rawValue)\($0.disabled ? ", disattivato" : "")]" }
            .joined(separator: "; "))

        // Salute e protezione: solo numeri e stati letti da macOS, nessun nome di file.
        lines.append("\n## Salute e protezione")
        #if os(macOS)
        progress(L("Backup, protezioni e batteria…"))
        let now = Date()
        let backup = BackupCheck.run(home: home, now: now)
        switch SmartCare.backupState(backup, now: now) {
        case .notConfigured: lines.append("Backup: Time Machine non è configurato (nessun disco di backup)")
        case .dateUnknown: lines.append("Backup: Time Machine è configurato, ma la data dell'ultimo backup non si conosce")
        case .days(let days): lines.append("Backup: ultimo backup di Time Machine \(days) giorni fa (0 = oggi)")
        }
        if backup.autoBackup == false { lines.append("Backup automatici: spenti") }
        lines += SmartCare.protectionLines(SecurityAudit.systemProtections())
        let battery = Battery.read()
        if battery.present {
            var parts: [String] = []
            if let capacity = battery.maxCapacity {
                parts.append("capacità massima \(Int((capacity * 100).rounded()))% rispetto a nuova")
            }
            if let cycles = battery.cycles { parts.append("\(cycles) cicli di carica") }
            if let limit = battery.chargeLimit { parts.append("limite di carica \(limit)%") }
            if !parts.isEmpty { lines.append("Batteria: " + parts.joined(separator: ", ")) }
        } else {
            lines.append("Batteria: assente (Mac da scrivania)")
        }
        #endif
        if let updatesBehind {
            lines.append("App da aggiornare: \(updatesBehind)")
        } else {
            lines.append("App da aggiornare: non controllato (si vede nella schermata Aggiornamenti)")
        }
        return DoctorSnapshot(text: lines.joined(separator: "\n"), items: actionable)
    }

    static let doctorSystem = """
    Sei il "Medico del Mac" di OmniTools. Ricevi una fotografia del Mac dell'utente (spazio, cache, \
    cartelle pesanti, elementi all'avvio, memoria e processore, backup, protezioni di sistema, batteria, \
    app da aggiornare). Dai al massimo 8 consigli concreti, in \
    italiano semplice, dal più utile al meno utile. Per ognuno: "title" breve, "detail" (2-3 frasi con \
    numeri presi dalla fotografia: cosa hai visto e cosa conviene fare), "priority" (alta/media/bassa) e \
    "action" = la schermata di OmniTools che lo risolve: pulizia (cache, log, residui: l'utente sceglie \
    voce per voce), intelligente (pulizia intelligente: un solo controllo generale che sistema ciò che è \
    sicuro), spazio (analisi delle cartelle pesanti), sviluppo (strumenti di sviluppo: simulatori, \
    emulatori, Xcode, node_modules, cache di Homebrew), riordino (cartelle disordinate come Download), \
    duplicati, foto (doppioni di foto e cloud), whatsapp, disinstalla (togliere un'app con i suoi residui), \
    aggiornamenti (app non aggiornate), sistema (memoria/processore), avvio (elementi all'avvio), batteria \
    (salute e limite di carica), rete (Wi-Fi e connessione), controllo (controllo periodico automatico), \
    sicurezza (protezioni di sistema come SIP, Gatekeeper, FileVault, firewall, e programmi sospetti), \
    privacy (permessi delle app e dati dei browser), sorveglianza (programmi che partono da soli, chi \
    legge la tastiera, certificati aggiunti, proxy e DNS), cassaforte (mettere al sicuro file riservati), backup (Time Machine), nessuna. \
    "summary": 1-2 frasi sullo stato generale. Non inventare dati che non ci sono; se il Mac è in ordine \
    dillo. Prudenza: non suggerire mai di eliminare documenti personali. Un backup assente o fermo da \
    più di 30 giorni e una protezione di sistema spenta sono sempre priorità alta. Se il numero di app da \
    aggiornare è «non controllato», non dire che le app sono aggiornate.
    "items": gli identificativi tra parentesi quadre (es. "c3", "d1") degli elementi precisi che il consiglio \
    propone di spostare nel Cestino; OmniTools li mostrerà all'utente e li sposterà solo dopo la sua conferma. \
    Usa solo identificativi presenti nella fotografia; lista vuota se il consiglio non riguarda elementi \
    precisi. Nel "detail" cita gli elementi con il loro nome e la versione (es. "Supporto per iOS 16.4"), \
    così l'utente sa esattamente cosa verrà tolto. Dei file personali (identificativi "d…") conosci solo \
    tipo, dimensione e data, non il nome: non inventarlo e citali per tipo e dimensione.
    """

    static let schema: [String: Any] = [
        "type": "object", "additionalProperties": false, "required": ["summary", "findings"],
        "properties": [
            "summary": ["type": "string"],
            "findings": ["type": "array", "items": [
                "type": "object", "additionalProperties": false,
                "required": ["title", "detail", "priority", "action", "items"],
                "properties": [
                    "title": ["type": "string"], "detail": ["type": "string"],
                    "items": ["type": "array", "items": ["type": "string"]],
                    "priority": ["type": "string", "enum": ["alta", "media", "bassa"]],
                    "action": ["type": "string", "enum": DoctorReport.actions],
                ],
            ]],
        ],
    ]

    public static func diagnose(snapshot: String, client: ClaudeClient) async throws -> (DoctorReport, ClaudeReply) {
        let reply = try await client.send(system: doctorSystem, messages: [ClaudeMessage(role: "user", text: snapshot)],
                                          schema: schema, maxTokens: 8000, effort: "medium")
        return (try ClaudeClient.decode(DoctorReport.self, from: reply), reply)
    }

    /// Chat libera: la fotografia del Mac fa da contesto (in cache tra un messaggio e l'altro).
    public static func chat(snapshot: String, history: [ClaudeMessage], client: ClaudeClient) async throws -> ClaudeReply {
        let system = """
        Sei l'assistente di OmniTools, un'utility per macOS. Rispondi in italiano semplice e conciso alle \
        domande dell'utente sul suo Mac, usando i dati della fotografia qui sotto quando servono. Se un dato \
        non c'è, dillo e suggerisci quale schermata di OmniTools usare (Pulizia intelligente, Pulizia disco, \
        Analisi spazio, Strumenti di sviluppo, Riordina cartelle, Duplicati, Foto e cloud, WhatsApp, \
        Disinstalla app, Aggiornamenti, Stato del sistema, Elementi all'avvio, Batteria, Rete e Wi-Fi, \
        Controllo periodico, Controllo sicurezza, Privacy, Fotocamera e microfono, Cassaforte, Backup). \
        OmniTools non cancella mai nulla senza conferma: non dire di aver fatto azioni.

        \(snapshot)
        """
        return try await client.send(system: system, messages: history, maxTokens: 4000, effort: "low")
    }
}
