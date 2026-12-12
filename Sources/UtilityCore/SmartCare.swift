import Foundation

// MARK: - Punteggio di salute

/// I dati da cui si calcola il punteggio di salute. Ogni valore è facoltativo:
/// quello che non si conosce (nil) non toglie punti e non compare tra i fattori.
public struct HealthInputs: Sendable, Equatable {
    public enum Backup: Sendable, Equatable {
        /// Nessun disco di backup.
        case notConfigured
        /// Il disco c'è ma non si sa quando è stato fatto l'ultimo backup.
        case dateUnknown
        /// Giorni passati dall'ultimo backup (0 = oggi).
        case days(Int)
    }

    public enum Protection: Sendable, Equatable {
        case on
        /// Attiva solo in parte (es. SIP personalizzato) o in corso di attivazione (FileVault).
        case partial
        case off
    }

    /// Spazio libero e capienza del disco, in byte.
    public var diskFree: Int64?
    public var diskTotal: Int64?
    public var backup: Backup?
    public var sip: Protection?
    public var gatekeeper: Protection?
    public var fileVault: Protection?
    public var firewall: Protection?
    /// App con una versione più recente disponibile (nil = non controllato).
    public var updatesBehind: Int?
    /// Capacità massima della batteria rispetto a quando era nuova, 0...1 (nil = nessuna batteria).
    public var batteryCapacity: Double?
    /// Byte che si possono liberare in modo sicuro (cache, log…).
    public var reclaimableBytes: Int64?

    public init(diskFree: Int64? = nil, diskTotal: Int64? = nil, backup: Backup? = nil,
                sip: Protection? = nil, gatekeeper: Protection? = nil, fileVault: Protection? = nil,
                firewall: Protection? = nil, updatesBehind: Int? = nil, batteryCapacity: Double? = nil,
                reclaimableBytes: Int64? = nil) {
        self.diskFree = diskFree
        self.diskTotal = diskTotal
        self.backup = backup
        self.sip = sip
        self.gatekeeper = gatekeeper
        self.fileVault = fileVault
        self.firewall = firewall
        self.updatesBehind = updatesBehind
        self.batteryCapacity = batteryCapacity
        self.reclaimableBytes = reclaimableBytes
    }
}

/// Il punteggio di salute del Mac, da 0 a 100.
///
/// Si parte da 100 e ogni area toglie al massimo i suoi punti (in tutto fanno 100):
/// spazio libero 30 · backup 25 · protezioni di sistema 25 · aggiornamenti 10 · batteria 6 ·
/// spazio recuperabile 4. Se c'è almeno un problema grave il punteggio non supera 69,
/// così un Mac con il disco pieno o senza backup non risulta mai «Buono».
public struct HealthScore: Sendable, Equatable {
    public enum Area: String, Sendable, CaseIterable {
        case space, backup, protection, updates, battery, reclaimable

        public var title: String {
            switch self {
            case .space: L("Spazio libero")
            case .backup: L("Backup")
            case .protection: L("Protezioni di sistema")
            case .updates: L("Aggiornamenti")
            case .battery: L("Batteria")
            case .reclaimable: L("Spazio recuperabile")
            }
        }

        /// I punti che quest'area può togliere al massimo.
        public var maxPenalty: Int {
            switch self {
            case .space: 30
            case .backup: 25
            case .protection: 25
            case .updates: 10
            case .battery: 6
            case .reclaimable: 4
            }
        }
    }

    public enum Severity: Int, Comparable, Sendable {
        case ok = 0, info = 1, warning = 2, critical = 3
        public static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
    }

    public enum Level: Int, Sendable {
        case attention = 0, fair = 1, good = 2, excellent = 3

        public var label: String {
            switch self {
            case .excellent: L("Ottimo")
            case .good: L("Buono")
            case .fair: L("Da sistemare")
            case .attention: L("Attenzione")
            }
        }
    }

    public struct Factor: Identifiable, Sendable, Equatable {
        public let area: Area
        /// Punti tolti (0 = tutto a posto).
        public let penalty: Int
        public let severity: Severity
        /// Frase per l'utente.
        public let text: String
        public var id: String { area.rawValue }

        public init(area: Area, penalty: Int, severity: Severity, text: String) {
            self.area = area
            self.penalty = penalty
            self.severity = severity
            self.text = text
        }
    }

    public let score: Int
    /// Un fattore per ogni area di cui si conoscono i dati, nell'ordine delle aree.
    public let factors: [Factor]

    public init(score: Int, factors: [Factor]) {
        self.score = score
        self.factors = factors
    }

    /// Con un problema grave il punteggio si ferma qui.
    public static let criticalCap = 69

    public var level: Level { Self.level(for: score) }
    public var label: String { level.label }

    public static func level(for score: Int) -> Level {
        score >= 90 ? .excellent : score >= 75 ? .good : score >= 50 ? .fair : .attention
    }

    /// I fattori che tolgono punti, dal più pesante.
    public var issues: [Factor] {
        // A parità di punti resta l'ordine delle aree (spazio, backup, protezioni…).
        factors.enumerated().filter { $0.element.penalty > 0 }
            .sorted { a, b in
                a.element.penalty != b.element.penalty ? a.element.penalty > b.element.penalty : a.offset < b.offset
            }
            .map { $0.element }
    }

    /// I fattori più importanti: prima i problemi, poi (se avanza posto) quello che va bene.
    public func top(_ count: Int = 3) -> [Factor] {
        Array((issues + factors.filter { $0.penalty == 0 }).prefix(max(0, count)))
    }

    static func percent(_ fraction: Double) -> Int { Int((fraction * 100).rounded()) }

    public static func compute(_ inputs: HealthInputs) -> HealthScore {
        var factors: [Factor] = []
        func add(_ area: Area, _ penalty: Int, _ severity: Severity, _ text: String) {
            factors.append(Factor(area: area, penalty: min(max(0, penalty), area.maxPenalty),
                                  severity: severity, text: text))
        }

        // Spazio libero: sotto il 10% il Mac rallenta e gli aggiornamenti possono fallire.
        if let free = inputs.diskFree, let total = inputs.diskTotal, total > 0 {
            let fraction = min(1, max(0, Double(free) / Double(total)))
            let freeText = Bytes.format(max(0, free))
            let percentText = "\(percent(fraction))%"
            let detail = L("\(freeText) liberi (\(percentText))")
            if fraction < 0.05 {
                add(.space, 30, .critical, L("Disco quasi pieno: solo \(detail). Libera spazio al più presto."))
            } else if fraction < 0.10 {
                let threshold = "10%"
                add(.space, 22, .critical, L("Poco spazio sul disco: \(detail). Sotto il \(threshold) il Mac rallenta."))
            } else if fraction < 0.20 {
                add(.space, 8, .warning, L("Lo spazio comincia a scarseggiare: \(detail)."))
            } else {
                add(.space, 0, .ok, L("Spazio sul disco a posto: \(detail)."))
            }
        }

        // Backup: oltre 7 giorni è un avviso, oltre 30 (o mai configurato) è grave.
        if let backup = inputs.backup {
            switch backup {
            case .notConfigured:
                add(.backup, 25, .critical, L("Nessun backup: Time Machine non è configurato. Se il Mac si rompe, i file si perdono."))
            case .dateUnknown:
                add(.backup, 8, .warning, L("Non si sa quando è stato fatto l'ultimo backup."))
            case .days(let days):
                let when = days <= 0 ? L("oggi") : days == 1 ? L("ieri") : L("\(days) giorni fa")
                if days > 30 {
                    add(.backup, 20, .critical, L("Ultimo backup \(when): è fermo da più di un mese."))
                } else if days > 7 {
                    add(.backup, 10, .warning, L("Ultimo backup \(when): collega il disco di backup."))
                } else {
                    add(.backup, 0, .ok, L("Backup aggiornato (\(when))."))
                }
            }
        }

        // Protezioni di sistema: SIP 10 · Gatekeeper 8 · FileVault 5 · firewall 2.
        let protections: [(name: String, state: HealthInputs.Protection?, off: Int, partial: Int, grave: Bool)] = [
            ("SIP", inputs.sip, 10, 5, true),
            ("Gatekeeper", inputs.gatekeeper, 8, 4, true),
            ("FileVault", inputs.fileVault, 5, 0, false),
            ("firewall", inputs.firewall, 2, 0, false),
        ]
        if protections.contains(where: { $0.state != nil }) {
            var penalty = 0
            var off: [String] = []
            var partial: [String] = []
            var grave = false
            for p in protections {
                switch p.state {
                case .off?:
                    penalty += p.off
                    off.append(p.name)
                    if p.grave { grave = true }
                case .partial?:
                    penalty += p.partial
                    if p.partial > 0 { partial.append(p.name) }
                case .on?, nil:
                    break
                }
            }
            if penalty == 0 {
                add(.protection, 0, .ok, L("Protezioni di sistema attive."))
            } else {
                var parts: [String] = []
                if !off.isEmpty {
                    let offList = off.joined(separator: ", ")
                    parts.append(off.count == 1 ? L("\(offList) non attivo") : L("\(offList) non attivi"))
                }
                if !partial.isEmpty {
                    let partialList = partial.joined(separator: ", ")
                    parts.append(L("\(partialList) solo in parte"))
                }
                let severity: Severity = grave ? .critical : penalty >= 5 ? .warning : .info
                let partsList = parts.joined(separator: "; ")
                add(.protection, penalty, severity, L("Protezioni da sistemare: \(partsList)."))
            }
        }

        // Aggiornamenti: le app vecchie sono la porta d'ingresso più usata dai malware.
        if let behind = inputs.updatesBehind {
            if behind <= 0 {
                add(.updates, 0, .ok, L("Le app controllate sono aggiornate."))
            } else {
                let text = behind == 1 ? L("1 app da aggiornare.") : L("\(behind) app da aggiornare.")
                if behind >= 10 {
                    add(.updates, 10, .warning, text)
                } else if behind >= 3 {
                    add(.updates, 6, .warning, text)
                } else {
                    add(.updates, 3, .info, text)
                }
            }
        }

        // Batteria: sotto l'80% della capacità Apple consiglia la sostituzione.
        if let capacity = inputs.batteryCapacity {
            let percentText = "\(percent(capacity))%"
            let text = L("capacità al \(percentText)")
            if capacity < 0.70 {
                add(.battery, 6, .warning, L("Batteria molto consumata: \(text)."))
            } else if capacity < 0.80 {
                let threshold = "80%"
                add(.battery, 4, .warning, L("Batteria consumata: \(text) (sotto l'\(threshold) conviene sostituirla)."))
            } else {
                add(.battery, 0, .ok, L("Batteria in buona salute: \(text)."))
            }
        }

        // Spazio che si può liberare senza rischi (cache, log…).
        if let bytes = inputs.reclaimableBytes {
            if bytes >= 5_000_000_000 {
                add(.reclaimable, 4, .info, L("\(Bytes.format(bytes)) si possono liberare in modo sicuro."))
            } else if bytes >= 1_000_000_000 {
                add(.reclaimable, 2, .info, L("\(Bytes.format(bytes)) si possono liberare in modo sicuro."))
            } else {
                add(.reclaimable, 0, .ok, L("Poco o nulla da ripulire."))
            }
        }

        var score = 100 - factors.reduce(0) { $0 + $1.penalty }
        if factors.contains(where: { $0.severity == .critical }) { score = min(score, criticalCap) }
        return HealthScore(score: min(100, max(0, score)), factors: factors)
    }
}

#if os(macOS)

// MARK: - Pulizia intelligente

/// Il risultato dell'analisi della «Pulizia intelligente».
public struct SmartCareReport: Sendable {
    public var date = Date()

    // Spazio
    /// Solo voci sicure (cache, log…): si ricreano da sole.
    public var cleanup: [CleanupFinding] = []
    /// Strumenti di sviluppo proposti che finiscono nel Cestino (ripristinabili).
    public var devAutomatic: [DevItem] = []
    /// Strumenti di sviluppo proposti che si tolgono solo con un comando (non ripristinabili):
    /// la pulizia intelligente non li tocca, si fanno a mano in «Strumenti di sviluppo».
    public var devManual: [DevItem] = []
    public var trashBytes: Int64 = 0
    public var diskFree: Int64?
    public var diskTotal: Int64?

    // Aggiornamenti
    /// false se l'utente non ha permesso l'uso di internet.
    public var updatesChecked = false
    /// Nomi delle app con una versione più recente disponibile.
    public var updates: [String] = []

    // Protezione
    public var protections: [SecurityFinding] = []

    // Backup
    public var backup: BackupReport?

    // Batteria
    public var battery: BatteryHealth?

    // Prestazioni
    /// Elementi all'avvio attivi e non di Apple.
    public var startup: [StartupItem] = []

    public init() {}

    /// Quello che la pulizia intelligente sposta nel Cestino, senza doppioni.
    /// - Parameter groups: gruppi degli strumenti di sviluppo da lasciare stare (es. Xcode è aperto).
    public func safeItems(excluding groups: Set<DevItem.Group> = []) -> [DiskItem] {
        var items = cleanup.map(\.item)
        for dev in devAutomatic where !groups.contains(dev.group) {
            items += SmartCare.diskItems(of: dev)
        }
        return SmartCare.dedupe(items)
    }

    public func safeBytes(excluding groups: Set<DevItem.Group> = []) -> Int64 {
        safeItems(excluding: groups).reduce(0) { $0 + $1.bytes }
    }

    public var cleanupBytes: Int64 { cleanup.reduce(0) { $0 + $1.item.bytes } }
    public var devAutomaticBytes: Int64 { devAutomatic.reduce(0) { $0 + $1.bytes } }
    public var devManualBytes: Int64 { devManual.reduce(0) { $0 + $1.bytes } }

    public var protectionWarnings: Int { protections.filter { $0.level == .warning }.count }
    public var protectionSuspicious: Int { protections.filter { $0.level == .suspicious }.count }

    /// Giorni dall'ultimo backup (nil se non si sa o non è configurato).
    public var backupDays: Int? {
        guard let backup, case .days(let days) = SmartCare.backupState(backup, now: date) else { return nil }
        return days
    }

    public var healthInputs: HealthInputs {
        var inputs = HealthInputs(diskFree: diskFree, diskTotal: diskTotal)
        if let backup { inputs.backup = SmartCare.backupState(backup, now: date) }
        SmartCare.apply(protections, to: &inputs)
        if updatesChecked { inputs.updatesBehind = updates.count }
        if let battery, battery.present { inputs.batteryCapacity = battery.maxCapacity }
        inputs.reclaimableBytes = safeBytes()
        return inputs
    }

    public var health: HealthScore { HealthScore.compute(healthInputs) }

    /// Dopo la pulizia: toglie dall'elenco quello che è finito nel Cestino.
    public mutating func remove(moved: [URL], bytes: Int64) {
        let paths = moved.map { $0.standardizedFileURL.path }
        guard !paths.isEmpty else { return }
        func gone(_ url: URL) -> Bool {
            let path = url.standardizedFileURL.path
            return paths.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
        cleanup.removeAll { gone($0.item.url) }
        devAutomatic.removeAll { dev in
            let urls = SmartCare.diskItems(of: dev).map(\.url)
            return !urls.isEmpty && urls.allSatisfy(gone)
        }
        trashBytes += bytes
    }
}

/// «Pulizia intelligente»: un solo controllo che guarda spazio, protezione, aggiornamenti,
/// backup e prestazioni. Qui si analizza soltanto: non si sposta e non si cancella nulla.
public enum SmartCare {
    /// I cinque riquadri della schermata.
    public enum Area: String, CaseIterable, Identifiable, Sendable {
        case space, protection, updates, backup, performance
        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .space: L("Spazio")
            case .protection: L("Protezione")
            case .updates: L("Aggiornamenti")
            case .backup: L("Backup")
            case .performance: L("Prestazioni")
            }
        }
    }

    private enum Part: Sendable {
        case cleanup([CleanupFinding])
        case dev([DevItem])
        case trash(Int64)
        case updates([String])
        case protections([SecurityFinding])
        case backup(BackupReport)
        case battery(BatteryHealth)
        case startup([StartupItem])
    }

    /// Esegue tutti i controlli insieme.
    /// - Parameters:
    ///   - includeNetwork: true solo se l'utente permette di usare internet (aggiornamenti delle app).
    ///   - includeDeveloper: false per lasciare stare del tutto gli strumenti di sviluppo.
    ///   - appName: nome dell'app installata con un certo identificativo (lo fornisce l'app).
    ///   - progress: chiamata quando un'area ha finito.
    public static func scan(policy: SafetyPolicy, includeNetwork: Bool = false, includeDeveloper: Bool = true,
                            home: String = NSHomeDirectory(), now: Date = Date(),
                            appName: @escaping @Sendable (String) -> String? = { _ in nil },
                            progress: @escaping @Sendable (Area) -> Void = { _ in }) async -> SmartCareReport {
        var report = SmartCareReport()
        report.date = now
        report.updatesChecked = includeNetwork
        if let disk = diskSpace(home: home) {
            report.diskFree = disk.free
            report.diskTotal = disk.total
        }

        // Quanti controlli mancano per ogni area: a zero l'area è finita.
        var pending: [Area: Int] = [.space: includeDeveloper ? 3 : 2, .protection: 1, .backup: 1, .performance: 2]
        if includeNetwork { pending[.updates] = 1 } else { progress(.updates) }

        await withTaskGroup(of: Part.self) { group in
            group.addTask {
                Part.cleanup(SmartCare.safeCleanup(policy: policy, home: home, includeDeveloper: includeDeveloper,
                                                   appName: appName, isCancelled: { Task.isCancelled }))
            }
            if includeDeveloper {
                group.addTask {
                    Part.dev(DevTools.scan(home: home, isCancelled: { Task.isCancelled }))
                }
            }
            group.addTask {
                Part.trash(DiskScanner().size(of: URL(fileURLWithPath: home + "/.Trash"),
                                              isCancelled: { Task.isCancelled }))
            }
            if includeNetwork {
                group.addTask {
                    let apps = AppUninstaller.installedApps(home: home, withSizes: false,
                                                            isCancelled: { Task.isCancelled })
                    let found = await UpdateChecker.check(apps: apps)
                    return Part.updates(found.updates.map(\.name))
                }
            }
            group.addTask { Part.protections(SecurityAudit.systemProtections()) }
            group.addTask { Part.backup(BackupCheck.run(home: home, now: now)) }
            group.addTask { Part.battery(Battery.read()) }
            group.addTask { Part.startup(SmartCare.thirdPartyStartup(StartupItems.list(home: home))) }

            for await part in group {
                let area: Area
                switch part {
                case .cleanup(let found):
                    report.cleanup = found
                    area = .space
                case .dev(let items):
                    let plan = SmartCare.devPlan(items, policy: policy, home: home)
                    report.devAutomatic = plan.automatic
                    report.devManual = plan.manual
                    area = .space
                case .trash(let bytes):
                    report.trashBytes = bytes
                    area = .space
                case .updates(let names):
                    report.updates = names
                    area = .updates
                case .protections(let findings):
                    report.protections = findings
                    area = .protection
                case .backup(let backup):
                    report.backup = backup
                    area = .backup
                case .battery(let battery):
                    report.battery = battery
                    area = .performance
                case .startup(let items):
                    report.startup = items
                    area = .performance
                }
                let left = (pending[area] ?? 1) - 1
                pending[area] = left
                if left == 0 { progress(area) }
            }
        }
        return report
    }

    /// I dati rapidi per il punteggio in Panoramica: niente internet e niente scansione delle cartelle.
    public static func quickInputs(home: String = NSHomeDirectory(), now: Date = Date()) async -> HealthInputs {
        async let backupReport = BackupCheck.run(home: home, now: now)
        async let protectionFindings = SecurityAudit.systemProtections()
        async let batteryHealth = Battery.read()

        var inputs = HealthInputs()
        if let disk = diskSpace(home: home) {
            inputs.diskFree = disk.free
            inputs.diskTotal = disk.total
        }
        inputs.backup = backupState(await backupReport, now: now)
        apply(await protectionFindings, to: &inputs)
        let battery = await batteryHealth
        if battery.present { inputs.batteryCapacity = battery.maxCapacity }
        return inputs
    }

    // MARK: Regole di scelta (pure, verificate dai test)

    /// Le sole categorie sicure del catalogo.
    public static func safeCategories(includeDeveloper: Bool = true) -> [CleanupCategory] {
        CleanupCatalog.standard.filter { $0.risk == .safe && (includeDeveloper || !$0.forDevelopers) }
    }

    /// Tra le voci trovate tiene solo quelle sicure (categoria sicura E voce sicura).
    public static func safeOnly(_ findings: [CleanupFinding]) -> [CleanupFinding] {
        findings.filter { $0.category.risk == .safe && $0.risk == .safe && !$0.info.neverPropose }
    }

    /// Analisi della pulizia limitata a ciò che è sicuro.
    public static func safeCleanup(policy: SafetyPolicy, home: String = NSHomeDirectory(),
                                   includeDeveloper: Bool = true, now: Date = Date(),
                                   appName: (String) -> String? = { _ in nil },
                                   isCancelled: () -> Bool = { false }) -> [CleanupFinding] {
        safeOnly(CleanupCatalog.scan(safeCategories(includeDeveloper: includeDeveloper), policy: policy,
                                     home: home, now: now, appName: appName, isCancelled: isCancelled))
    }

    /// Divide gli strumenti di sviluppo proposti: quelli che vanno nel Cestino (ripristinabili) entrano
    /// nella pulizia automatica; quelli che si tolgono con un comando restano «da fare a mano».
    /// Tutto ciò che non è proposto (`suggested == false`) non compare da nessuna parte.
    public static func devPlan(_ items: [DevItem], policy: SafetyPolicy? = nil,
                               home: String = NSHomeDirectory()) -> (automatic: [DevItem], manual: [DevItem]) {
        var automatic: [DevItem] = []
        var manual: [DevItem] = []
        // SDK Android e versioni dei linguaggi: si riscaricano, ma senza rete una build fallirebbe.
        // Restano proposte nella schermata Strumenti di sviluppo, non nella pulizia automatica.
        let manualGroups: Set<DevItem.Group> = [.androidSDK, .languages, .docker]
        for item in items where item.suggested && item.bytes > 0 {
            if manualGroups.contains(item.group) { manual.append(item); continue }
            guard item.reversible, case .trash(let urls) = item.removal else {
                manual.append(item)
                continue
            }
            if urls.isEmpty { continue }
            if let policy, urls.contains(where: { policy.isProtected($0, home: home) }) { continue }
            automatic.append(item)
        }
        return (automatic, manual)
    }

    /// I file di un elemento «nel Cestino» (il peso è diviso tra i suoi file, come fa DevTools.remove).
    public static func diskItems(of item: DevItem) -> [DiskItem] {
        guard case .trash(let urls) = item.removal, !urls.isEmpty else { return [] }
        let share = item.bytes / Int64(urls.count)
        return urls.map { DiskItem(url: $0, bytes: share, isDirectory: $0.hasDirectoryPath, modified: item.lastUsed) }
    }

    /// Toglie i doppioni e le voci che stanno dentro un'altra voce dell'elenco
    /// (la cartella più esterna le contiene già, peso compreso).
    public static func dedupe(_ items: [DiskItem]) -> [DiskItem] {
        var kept: [DiskItem] = []
        var paths: [String] = []
        let ordered = items.sorted { $0.url.standardizedFileURL.pathComponents.count < $1.url.standardizedFileURL.pathComponents.count }
        for item in ordered {
            let path = item.url.standardizedFileURL.path
            if paths.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { continue }
            paths.append(path)
            kept.append(item)
        }
        return kept
    }

    /// Elementi all'avvio che contano per le prestazioni: attivi e non di Apple.
    public static func thirdPartyStartup(_ items: [StartupItem]) -> [StartupItem] {
        items.filter { !$0.disabled && !$0.label.lowercased().hasPrefix("com.apple.") }
    }

    /// Identificativi delle app aperte che usano le cache da pulire (conviene chiuderle prima).
    public static func openApps(using findings: [CleanupFinding], running: Set<String>) -> [String] {
        var out: [String] = []
        for finding in findings {
            for id in finding.info.bundleIDs where running.contains(id) && !out.contains(id) {
                out.append(id)
            }
        }
        return out
    }

    public static func backupState(_ report: BackupReport, now: Date = Date()) -> HealthInputs.Backup {
        if report.destinations.isEmpty { return .notConfigured }
        guard let last = report.lastBackup else { return .dateUnknown }
        return .days(max(0, Int(now.timeIntervalSince(last) / 86_400)))
    }

    /// Legge SIP, Gatekeeper, FileVault e firewall dall'elenco delle protezioni di sistema.
    /// Si riconoscono dal titolo scritto da `SecurityAudit.systemProtections()`.
    public static func apply(_ findings: [SecurityFinding], to inputs: inout HealthInputs) {
        // I titoli possono arrivare tradotti: oltre all'italiano si riconosce anche la loro traduzione
        // (stesse chiavi della tabella del motore usate da SecurityAudit.systemProtections()).
        let sipTitles = [L("Protezione dell'integrità di sistema (SIP) attiva"),
                         L("Protezione dell'integrità di sistema (SIP) con configurazione personalizzata"),
                         L("Protezione dell'integrità di sistema (SIP) disattivata")]
        let gatekeeperTitles = [L("Gatekeeper attivo"), L("Gatekeeper disattivato")]
        let fileVaultTitles = [L("FileVault attivo"), L("FileVault in corso di attivazione"), L("FileVault non attivo")]
        let firewallOn = L("Firewall attivo")
        let firewallOff = L("Firewall non attivo")
        for f in findings where f.area == .system {
            if f.title.contains("(SIP)") || sipTitles.contains(f.title) {
                inputs.sip = f.level == .ok ? .on : f.level == .suspicious ? .off : .partial
            } else if f.title.hasPrefix("Gatekeeper") || gatekeeperTitles.contains(f.title) {
                inputs.gatekeeper = f.level == .ok ? .on : .off
            } else if f.title.hasPrefix("FileVault") || fileVaultTitles.contains(f.title) {
                inputs.fileVault = f.level == .ok ? .on : f.level == .info ? .partial : .off
            } else if f.title.hasPrefix("Firewall attivo") || f.title == firewallOn {
                inputs.firewall = .on
            } else if f.title.hasPrefix("Firewall non attivo") || f.title == firewallOff {
                inputs.firewall = .off
            }
        }
    }

    /// Righe brevi sulle protezioni, per il Medico del Mac: quante sono a posto e quali no.
    public static func protectionLines(_ findings: [SecurityFinding]) -> [String] {
        let good = findings.filter { $0.level == .ok }.count
        var lines = ["Protezioni di sistema a posto: \(good) su \(findings.count)"]
        for f in findings where f.level != .ok {
            lines.append("- \(f.title) [\(f.level.label)]")
        }
        return lines
    }

    /// Spazio del volume dei dati (quello della home).
    public static func diskSpace(home: String = NSHomeDirectory()) -> (free: Int64, total: Int64)? {
        guard let v = try? URL(fileURLWithPath: home).resourceValues(forKeys: [
            .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
        ]), let total = v.volumeTotalCapacity, total > 0 else { return nil }
        let free = v.volumeAvailableCapacityForImportantUsage ?? Int64(v.volumeAvailableCapacity ?? 0)
        return (free, Int64(total))
    }
}
#endif
