import SwiftUI
import AppKit
import UtilityCore

private var smartCareTitle: String { L("Pulizia intelligente") }
private let smartCareIcon = "wand.and.stars"
/// Consensi della Pulizia intelligente, letti anche dall'analisi automatica (`AutoReportService`).
let smartCareNetworkKey = "smartcare.network"
let smartCareDeveloperKey = "smartcare.developer"

@MainActor
final class SmartCareModel: ObservableObject {
    enum Phase { case idle, scanning, done }

    /// Una riga del riepilogo «che cosa verrà spostato».
    struct Row: Identifiable {
        let id: String
        let name: String
        let count: Int
        let bytes: Int64
    }

    @Published var phase: Phase = .idle
    @Published private(set) var report: SmartCareReport?
    /// Le aree che hanno già finito il controllo.
    @Published var finished: Set<SmartCare.Area> = []
    /// Il controllo degli aggiornamenti usa internet: si fa solo se l'utente lo permette.
    @Published var includeNetwork = UserDefaults.standard.bool(forKey: smartCareNetworkKey) {
        didSet { UserDefaults.standard.set(includeNetwork, forKey: smartCareNetworkKey) }
    }
    @Published var includeDeveloper = (UserDefaults.standard.object(forKey: smartCareDeveloperKey) as? Bool) ?? true {
        didSet { UserDefaults.standard.set(includeDeveloper, forKey: smartCareDeveloperKey) }
    }
    @Published var cleaning = false
    @Published var lastMessage: String?
    /// Ultima pulizia, ripristinabile con un clic.
    @Published var lastOperationID: String?
    /// App aperte in questo momento (identificativi), per avvisare prima di pulire.
    @Published var runningApps: Set<String> = []
    /// Quello che finirebbe nel Cestino (già senza doppioni).
    @Published private(set) var planItems: [DiskItem] = []
    @Published private(set) var rows: [Row] = []
    /// Strumenti di sviluppo lasciati stare perché il loro programma è aperto.
    @Published private(set) var excludedGroups: Set<DevItem.Group> = []
    @Published private(set) var developerNote: String?
    /// Le analisi passate (una per giorno), dalla più vecchia alla più recente.
    @Published private(set) var history: [HealthSnapshot] = []
    /// L'analisi scelta per il confronto; nil = scelta automatica (circa un mese prima).
    @Published var baselineDate: Date?
    /// La fotografia dell'analisi mostrata adesso.
    @Published private(set) var currentSnapshot: HealthSnapshot?

    init() {
        history = HealthHistory.load()
    }

    var planBytes: Int64 { planItems.reduce(0) { $0 + $1.bytes } }

    /// Quello che si sposta davvero, tolti gli strumenti di sviluppo il cui programma è aperto.
    var confirmedItems: [DiskItem] {
        excludedGroups.isEmpty ? planItems : (report?.safeItems(excluding: excludedGroups) ?? [])
    }

    var confirmedBytes: Int64 { confirmedItems.reduce(0) { $0 + $1.bytes } }

    func scan(policy: SafetyPolicy) {
        guard phase != .scanning, !cleaning else { return }
        phase = .scanning
        finished = []
        lastMessage = nil
        refreshRunningApps()
        let network = includeNetwork
        let developer = includeDeveloper
        let box = WeakRef(self)
        Task {
            // L'analisi gira fuori dal thread principale; l'interfaccia si aggiorna qui.
            let result = await Self.run(policy: policy, network: network, developer: developer) { area in
                Task { @MainActor in _ = box.value?.finished.insert(area) }
            }
            setReport(result)
            recordSnapshot(of: result)
            baselineDate = nil
            phase = .done
            HealthCenter.shared.merge(result.healthInputs)
        }
    }

    nonisolated static func run(policy: SafetyPolicy, network: Bool, developer: Bool,
                                progress: @escaping @Sendable (SmartCare.Area) -> Void) async -> SmartCareReport {
        await SmartCare.scan(policy: policy, includeNetwork: network, includeDeveloper: developer,
                             appName: { CleanupModel.appName(for: $0) }, progress: progress)
    }

    private func setReport(_ new: SmartCareReport?) {
        report = new
        planItems = new?.safeItems() ?? []
        excludedGroups = []
        developerNote = nil
        var out: [Row] = []
        if let new {
            let byCategory = Dictionary(grouping: new.cleanup, by: { $0.category.id })
            for category in CleanupCatalog.standard {
                guard let items = byCategory[category.id] else { continue }
                out.append(Row(id: "c:" + category.id, name: category.name, count: items.count,
                               bytes: items.reduce(0) { $0 + $1.item.bytes }))
            }
            let byGroup = Dictionary(grouping: new.devAutomatic, by: { $0.group })
            for group in DevItem.Group.allCases {
                guard let items = byGroup[group] else { continue }
                out.append(Row(id: "d:" + group.rawValue, name: group.title, count: items.count,
                               bytes: items.reduce(0) { $0 + $1.bytes }))
            }
        }
        rows = out
    }

    // MARK: Confronto nel tempo

    /// Salva la fotografia dell'analisi nello storico (una per giorno) e la rende quella corrente.
    /// Nello storico vanno solo le analisi complete: questa e l'analisi automatica con report
    /// (`AutoReportService`), mai il Controllo periodico, che non fa l'analisi completa.
    private func recordSnapshot(of report: SmartCareReport) {
        let snap = HealthSnapshot(from: report)
        HealthHistory.record(snap)
        history = HealthHistory.load()
        currentSnapshot = snap
        WidgetBridge.publish(report, snapshot: snap)   // widget sulla scrivania (se c'è)
    }

    /// Rilegge lo storico dal disco (dopo un'analisi automatica fatta in sottofondo).
    func reloadHistory() {
        history = HealthHistory.load()
    }

    /// Le analisi precedenti a quella corrente, dalla più recente.
    var olderSnapshots: [HealthSnapshot] {
        guard let current = currentSnapshot else { return [] }
        return history.filter { $0.date < current.date }.sorted { $0.date > $1.date }
    }

    /// Il termine di paragone: quello scelto, altrimenti quello automatico.
    var baseline: HealthSnapshot? {
        guard let current = currentSnapshot else { return nil }
        if let chosen = baselineDate,
           let match = history.first(where: { $0.date == chosen && $0.date < current.date }) {
            return match
        }
        return HealthHistory.baseline(in: history, before: current.date)
    }

    var changes: [HealthComparison.Change] {
        guard let current = currentSnapshot, let base = baseline else { return [] }
        return HealthComparison.compare(old: base, new: current)
    }

    func refreshRunningApps() {
        runningApps = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }

    /// Nomi delle app aperte che usano le cache da pulire.
    var openApps: [String] {
        guard let report else { return [] }
        return SmartCare.openApps(using: report.cleanup, running: runningApps)
            .map { CleanupModel.appName(for: $0) ?? $0 }
            .sorted()
    }

    /// Da chiamare subito prima della conferma: guarda quali programmi sono aperti adesso.
    /// Con Xcode, Android Studio o un emulatore aperti gli strumenti di sviluppo non si toccano.
    func prepare() {
        refreshRunningApps()
        excludedGroups = []
        developerNote = nil
        guard let report, !report.devAutomatic.isEmpty else { return }
        var open: [String] = []
        if runningApps.contains("com.apple.dt.Xcode") { open.append("Xcode") }
        if runningApps.contains("com.google.android.studio") { open.append("Android Studio") }
        if report.devAutomatic.contains(where: { $0.group == .android || $0.group == .androidImages }),
           DevTools.emulatorRunning() {
            open.append(L("un emulatore Android"))
        }
        guard !open.isEmpty else { return }
        excludedGroups = Set(DevItem.Group.allCases)
        developerNote = L("\(open.joined(separator: ", ")) è in funzione: gli strumenti di sviluppo restano dove sono (potrai toglierli dopo da «Strumenti di sviluppo»).")
    }

    func clean(policy: SafetyPolicy) {
        let items = confirmedItems
        guard !items.isEmpty, !cleaning else { return }
        cleaning = true
        Task {
            let result = await Trash.move(items, policy: policy, kind: "Pulizia intelligente")
            lastOperationID = result.operationID
            var text = L("Spostati nel Cestino \(result.moved.count) elementi: \(Bytes.format(result.bytes)) liberati.")
            if !result.skipped.isEmpty {
                let reasons: [String] = result.skipped.prefix(3).map { "\($0.url.lastPathComponent) (\($0.reason))" }
                text += " " + L("Saltati \(result.skipped.count): \(reasons.joined(separator: "; ")).")
            }
            lastMessage = text + " " + L("Lo spazio torna davvero libero quando svuoti il Cestino.")
            if var updated = report {
                updated.remove(moved: result.moved, bytes: result.bytes)
                setReport(updated)
                // Stesso giorno: sostituisce la fotografia di prima, così Cestino e liberabile restano veri.
                recordSnapshot(of: updated)
                HealthCenter.shared.merge(updated.healthInputs)
            }
            cleaning = false
            HealthCenter.shared.reloadLastOperation()
        }
    }

    func restoreLast() {
        guard let id = lastOperationID else { return }
        lastMessage = Restore.run(id) ?? L("Questa pulizia è già stata ripristinata.")
        lastOperationID = nil
        // I file sono tornati al loro posto: i numeri di prima non valgono più.
        // Lo storico non si tocca: si aggiorna alla prossima analisi.
        setReport(nil)
        currentSnapshot = nil
        baselineDate = nil
        phase = .idle
        HealthCenter.shared.reloadLastOperation()
    }
}

/// Il contenuto di un riquadro, una volta finita l'analisi.
struct SmartCareTileData {
    struct Link: Identifiable {
        let label: String
        let module: Module
        var id: String { label }
    }

    let severity: HealthScore.Severity
    let number: String
    let detail: String
    let links: [Link]
}

struct SmartCareView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject private var model = ModelStore.shared.smartCare
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: DS.s4) {
                    switch model.phase {
                    case .idle:
                        start
                    case .scanning, .done:
                        tiles
                        if model.phase == .done, let report = model.report {
                            summary(report)
                            comparisonCard
                            fixCard(report)
                        } else {
                            Text("Sto controllando spazio, protezione, backup e prestazioni. Non viene toccato nulla.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(DS.s5)
            }
        }
        .modulePageFrame(.wide)   // testata propria: colonna larga, ancorata in alto
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshRunningApps()
        }
        .confirmationDialog("Spostare nel Cestino \(model.confirmedItems.count) elementi?", isPresented: $confirming) {
            Button("Sposta nel Cestino (\(Bytes.format(model.confirmedBytes)))", role: .destructive) {
                model.clean(policy: state.policy)
            }
        } message: {
            Text(confirmMessage)
        }
    }

    private var confirmMessage: String {
        var text = ""
        let open = model.openApps
        if !open.isEmpty {
            text += L("Sono ancora aperte: \(open.joined(separator: ", ")). Chiudile prima, o alcuni file verranno saltati.") + " "
        }
        if let note = model.developerNote { text += note + " " }
        return text + L("Niente viene cancellato per sempre: potrai recuperare tutto con «Ripristina» o dal Cestino, finché non lo svuoti.")
    }

    // MARK: Intestazione e avvio

    /// Il gruppo della Pulizia intelligente (per il colore e il ritorno alla pagina del gruppo).
    private var group: SidebarGroup? { Module.smartCare.group.map { SidebarGroup($0) } }

    private var header: some View {
        let color = group?.color ?? Color.dsTeal
        return VStack(alignment: .leading, spacing: DS.s2) {
            if let group {
                Button {
                    state.selection = nil   // torna alla pagina del gruppo, come in ModuleHeader
                } label: {
                    HStack(spacing: DS.s1) {
                        Image(systemName: "chevron.backward")
                        Text(group.title)
                    }
                    .font(.callout.weight(.medium))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(color)
            }
            HStack(spacing: 14) {
                IconBadge(symbol: smartCareIcon, color: color, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(smartCareTitle).font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Un solo controllo per spazio, protezione, aggiornamenti, backup e prestazioni.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .padding([.horizontal, .top], DS.s5)
        .padding(.bottom, DS.s2)
    }

    private var start: some View {
        VStack(spacing: 18) {
            Button { model.scan(policy: state.policy) } label: {
                VStack(spacing: DS.s2) {
                    Image(systemName: smartCareIcon)
                        .symbolRenderingMode(.hierarchical)
                        .font(.system(size: 36, weight: .semibold))   // icona, non testo
                    Text("Analizza").font(.title2.bold())
                }
                .foregroundStyle(Brand.background)
                .frame(width: 176, height: 176)
                .background(Color.dsTeal.gradient, in: Circle())
                // Alone morbido attorno al pulsante: il teal resta, ma senza urlare.
                .padding(DS.s3)
                .background(Color.dsTeal.opacity(0.12), in: Circle())
                .overlay(Circle().strokeBorder(Color.dsTeal.opacity(0.15)))
                .shadow(color: Color.dsTeal.opacity(0.22), radius: 16)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Controlla il Mac. Non sposta e non cancella nulla.")

            Text("L'analisi guarda soltanto: prima di spostare qualcosa nel Cestino ti viene sempre chiesta conferma.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Text("Dopo l'analisi puoi salvare un report PDF con lo stato del Mac, da conservare e confrontare nel tempo.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)

            // Le due opzioni raccolte in un riquadro.
            options
                .padding(DS.s4)
                .frame(maxWidth: 560, alignment: .leading)
                .omniCard(accent: .dsTeal)

            if let message = model.lastMessage {
                messageBox(message)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, DS.s6)
    }

    /// Messaggio dopo una pulizia o un salvataggio, su fondo teal morbido.
    private func messageBox(_ message: String) -> some View {
        Text(message).font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .padding(10)
            .background(Color.dsTeal.opacity(0.12), in: RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous))
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: DS.s2) {
            Toggle("Controlla anche gli aggiornamenti delle app (usa internet)", isOn: $model.includeNetwork)
            Toggle("Includi gli strumenti di sviluppo (Xcode, simulatori, node_modules)", isOn: $model.includeDeveloper)
        }
        .disabled(model.phase == .scanning || model.cleaning)
    }

    // MARK: Riquadri

    private var tiles: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: DS.s4)], spacing: DS.s4) {
            ForEach(SmartCare.Area.allCases) { area in
                SmartCareTile(area: area,
                              data: model.phase == .done ? model.report.map { tile(area, $0) } : nil,
                              finished: model.finished.contains(area)) { module in
                    state.selection = module
                }
            }
        }
    }

    private func plural(_ n: Int, _ one: String, _ many: String) -> String {
        n == 1 ? "1 \(one)" : "\(n) \(many)"
    }

    private func tile(_ area: SmartCare.Area, _ report: SmartCareReport) -> SmartCareTileData {
        switch area {
        case .space: spaceTile(report)
        case .protection: protectionTile(report)
        case .updates: updatesTile(report)
        case .backup: backupTile(report)
        case .performance: performanceTile(report)
        }
    }

    private func spaceTile(_ report: SmartCareReport) -> SmartCareTileData {
        let bytes = model.planBytes
        var detail = bytes > 0 ? L("si possono liberare senza rischi: cache, log e file che si ricreano da soli.")
            : L("Niente da ripulire: è già tutto in ordine.")
        if report.trashBytes > 100_000_000 {
            detail += " " + L("Nel Cestino ci sono \(Bytes.format(report.trashBytes)).")
        }
        if !report.devManual.isEmpty {
            let entries = plural(report.devManual.count, L("voce"), L("voci"))
            detail += " " + L("Altre \(entries) (\(Bytes.format(report.devManualBytes))) si tolgono a mano in Strumenti di sviluppo.")
        }
        var links = [SmartCareTileData.Link(label: L("Vedi"), module: .cleanup)]
        if !report.devAutomatic.isEmpty || !report.devManual.isEmpty {
            links.append(.init(label: L("Strumenti di sviluppo"), module: .devtools))
        }
        return SmartCareTileData(severity: bytes >= 1_000_000_000 ? .info : .ok,
                                 number: Bytes.format(bytes), detail: detail, links: links)
    }

    private func protectionTile(_ report: SmartCareReport) -> SmartCareTileData {
        let links = [SmartCareTileData.Link(label: L("Vedi"), module: .security)]
        guard !report.protections.isEmpty else {
            return SmartCareTileData(severity: .info, number: "–",
                                     detail: L("Non è stato possibile leggere le protezioni di sistema."), links: links)
        }
        let warnings = report.protectionWarnings
        let suspicious = report.protectionSuspicious
        if warnings + suspicious == 0 {
            let good = report.protections.filter { $0.level == .ok }.count
            return SmartCareTileData(severity: .ok, number: L("A posto"),
                                     detail: L("\(good) protezioni di sistema attive. Per un controllo completo di app e programmi apri Controllo sicurezza."),
                                     links: links)
        }
        let names = report.protections.filter { $0.level >= .warning }.prefix(2).map(\.title)
        let warningCount = plural(warnings, L("avviso"), L("avvisi"))
        let suspiciousCount = plural(suspicious, L("sospetto"), L("sospetti"))
        let detail = L("da guardare tra le protezioni di sistema (\(warningCount), \(suspiciousCount)):") + " "
            + names.joined(separator: "; ") + (warnings + suspicious > names.count ? "…" : ".")
        return SmartCareTileData(severity: suspicious > 0 ? .critical : .warning,
                                 number: "\(warnings + suspicious)", detail: detail, links: links)
    }

    private func updatesTile(_ report: SmartCareReport) -> SmartCareTileData {
        let links = [SmartCareTileData.Link(label: L("Vedi"), module: .updates)]
        guard report.updatesChecked else {
            return SmartCareTileData(severity: .info, number: "–",
                                     detail: L("Non controllati: serve internet. Attiva l'opzione qui sotto e analizza di nuovo, oppure apri Aggiornamenti."),
                                     links: links)
        }
        let count = report.updates.count
        if count == 0 {
            return SmartCareTileData(severity: .ok, number: L("A posto"),
                                     detail: L("Le app controllate sono aggiornate."), links: links)
        }
        let names = report.updates.prefix(4).joined(separator: ", ")
        let detail = count > 4 ? L("app da aggiornare: \(names) e altre \(count - 4).") : L("app da aggiornare: \(names).")
        return SmartCareTileData(severity: count >= 3 ? .warning : .info, number: "\(count)", detail: detail, links: links)
    }

    private func backupTile(_ report: SmartCareReport) -> SmartCareTileData {
        let links = [SmartCareTileData.Link(label: L("Vedi"), module: .backup)]
        guard let backup = report.backup else {
            return SmartCareTileData(severity: .info, number: "–", detail: L("Non controllato."), links: links)
        }
        switch SmartCare.backupState(backup, now: report.date) {
        case .notConfigured:
            return SmartCareTileData(severity: .critical, number: L("Assente"),
                                     detail: L("Time Machine non è configurato: se il Mac si rompe, i file che non sono su iCloud si perdono."),
                                     links: links)
        case .dateUnknown:
            return SmartCareTileData(severity: .warning, number: "?",
                                     detail: L("Non si sa quando è stato fatto l'ultimo backup: collega il disco di backup."),
                                     links: links)
        case .days(let days):
            if days > 30 {
                return SmartCareTileData(severity: .critical, number: L("\(days) giorni"),
                                         detail: L("dall'ultimo backup: è fermo da più di un mese."), links: links)
            }
            if days > 7 {
                return SmartCareTileData(severity: .warning, number: L("\(days) giorni"),
                                         detail: L("dall'ultimo backup: collega il disco di backup."), links: links)
            }
            return SmartCareTileData(severity: .ok, number: days <= 0 ? L("Oggi") : days == 1 ? L("Ieri") : L("\(days) giorni fa"),
                                     detail: L("Ultimo backup di Time Machine: tutto regolare."), links: links)
        }
    }

    private func performanceTile(_ report: SmartCareReport) -> SmartCareTileData {
        var severity = HealthScore.Severity.ok
        let count = report.startup.count
        var parts = [count == 1 ? L("programma di altre app parte da solo all'avvio.")
                                : L("programmi di altre app partono da soli all'avvio.")]
        if count > 15 { severity = max(severity, .info) }
        if let free = report.diskFree, let total = report.diskTotal, total > 0 {
            let fraction = Double(free) / Double(total)
            let freePercent = "\(Int((fraction * 100).rounded()))%"
            parts.append(L("Spazio libero: \(Bytes.format(free)) (\(freePercent))."))
            if fraction < 0.10 { severity = max(severity, .critical) } else if fraction < 0.20 { severity = max(severity, .warning) }
        }
        var links = [SmartCareTileData.Link(label: L("Vedi"), module: .startup)]
        if let battery = report.battery, battery.present {
            var bits: [String] = []
            if let capacity = battery.maxCapacity {
                let capacityPercent = "\(Int((capacity * 100).rounded()))%"
                bits.append(L("capacità \(capacityPercent)"))
                if capacity < 0.80 { severity = max(severity, .warning) }
            }
            if let cycles = battery.cycles { bits.append(L("\(cycles) cicli")) }
            switch battery.limitStatus {
            case .set(let limit):
                let limitPercent = "\(limit)%"
                bits.append(L("limite di carica \(limitPercent)"))
            case .holding(let level):
                let levelPercent = "\(level)%"
                bits.append(L("carica trattenuta al \(levelPercent)"))
            case .full: bits.append(L("nessun limite di carica"))
            case .unknown: break
            }
            if !bits.isEmpty { parts.append(L("Batteria: \(bits.joined(separator: ", ")).")) }
            links.append(.init(label: L("Batteria"), module: .battery))
        }
        return SmartCareTileData(severity: severity, number: "\(count)", detail: parts.joined(separator: " "), links: links)
    }

    // MARK: Riepilogo e pulizia

    private func summary(_ report: SmartCareReport) -> some View {
        let health = report.health
        return HStack(spacing: DS.s4) {
            HealthRing(score: health.score, size: 64, lineWidth: 8)
            VStack(alignment: .leading, spacing: 4) {
                Text("Salute del Mac: \(health.label)").font(.headline)
                Text(health.issues.first?.text ?? L("Nessun problema importante."))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button { exportPDF(report) } label: {
                Label("Salva report PDF", systemImage: "doc.richtext")
            }
            .buttonStyle(.bordered)
            .help("Un PDF con lo stato del Mac, da conservare e confrontare nel tempo. Niente file personali.")
        }
        .padding(DS.s4)
        .background(
            LinearGradient(colors: [Color.dsTeal.opacity(0.10), .clear],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: DS.radiusCard, style: .continuous))
        .omniCard(accent: .dsTeal)
    }

    private func exportPDF(_ report: SmartCareReport) {
        do {
            if let url = try ReportPDF.save(report: HealthReport.build(from: report, previous: model.baseline,
                                                                       now: report.date)) {
                model.lastMessage = L("Report salvato: \(url.lastPathComponent).")
            }
        } catch {
            model.lastMessage = L("Non sono riuscito a salvare il PDF: \(error.localizedDescription)")
        }
    }

    // MARK: Confronto nel tempo

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = AppLocalization.displayLocale
        f.dateStyle = .long
        f.timeStyle = .none
        return f
    }()

    private var comparisonCard: some View {
        let base = model.baseline
        let older = model.olderSnapshots
        let all = model.changes
        // Prima ciò che è migliorato o peggiorato, poi le voci neutre; al massimo 6 righe.
        let shown = Array((all.filter { $0.direction != .same } + all.filter { $0.direction == .same }).prefix(6))
        return VStack(alignment: .leading, spacing: 10) {
            if let base {
                HStack(alignment: .center, spacing: DS.s3) {
                    IconBadge(symbol: "chart.line.uptrend.xyaxis", color: .dsTeal, size: 36, style: .soft)
                    Text("Rispetto al \(Self.dayFormatter.string(from: base.date))").font(.headline)
                    Spacer(minLength: 8)
                    if older.count > 1 {
                        Picker("Confronta con", selection: $model.baselineDate) {
                            Text("Automatico").tag(Date?.none)
                            ForEach(older) { snapshot in
                                Text(Self.dayFormatter.string(from: snapshot.date)).tag(Optional(snapshot.date))
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .fixedSize()
                        .help("Scegli con quale analisi precedente confrontare")
                    }
                }
                if shown.isEmpty {
                    Label("Niente di cambiato rispetto a quell'analisi: tutto com'era.", systemImage: "checkmark.circle")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(shown) { change in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: Self.changeIcon(change))
                                .foregroundStyle(Self.changeColor(change.direction))
                            Text(change.text)
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            } else {
                HStack(alignment: .center, spacing: DS.s3) {
                    IconBadge(symbol: "chart.line.uptrend.xyaxis", color: .dsTeal, size: 36, style: .soft)
                    Text("Nessuna analisi precedente da confrontare: questo è il primo controllo. Dal prossimo vedrai qui che cosa è migliorato o peggiorato.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DS.s4)
        .omniCard(accent: .dsTeal)
    }

    /// La freccia segue il numero (su o giù); il colore dice se è un bene o un male.
    private static func changeIcon(_ change: HealthComparison.Change) -> String {
        if change.direction == .same { return "equal.circle" }
        return change.increased ? "arrow.up.circle.fill" : "arrow.down.circle.fill"
    }

    private static func changeColor(_ direction: HealthComparison.Direction) -> Color {
        switch direction {
        case .better: .dsGreen
        case .worse: .red
        case .same: .secondary
        }
    }

    private func fixCard(_ report: SmartCareReport) -> some View {
        let count = model.planItems.count
        let open = model.openApps
        let manual = report.devManual.count == 1 ? L("1 voce") : L("\(report.devManual.count) voci")
        return VStack(alignment: .leading, spacing: DS.s3) {
            HStack(spacing: DS.s3) {
                IconBadge(symbol: smartCareIcon, color: .dsTeal, size: 36)
                Text("Sistema in un colpo solo").font(.headline)
            }
            if count == 0 {
                Label("Niente da spostare: quello che si poteva ripulire in modo sicuro è già pulito.",
                      systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            } else {
                Text("Solo cache, log e file che si ricreano da soli. Tutto finisce nel Cestino: niente viene cancellato per sempre e puoi tornare indietro con «Ripristina».")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                DisclosureGroup("Che cosa verrà spostato (\(count) elementi)") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(model.rows) { row in
                            HStack {
                                Text(row.name)
                                Spacer()
                                Text(row.count == 1 ? L("1 voce") : L("\(row.count) voci")).foregroundStyle(.secondary)
                                Text(Bytes.format(row.bytes)).monospacedDigit().frame(width: 90, alignment: .trailing)
                            }
                            .font(.callout)
                        }
                    }
                    .padding(.top, 6)
                }
                if !open.isEmpty {
                    Label("Sono aperte: \(open.joined(separator: ", ")). Chiudile prima di pulire, o alcuni file verranno saltati.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(Color.dsOrange)
                }
            }
            if !report.devManual.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    Text("Da fare a mano in Strumenti di sviluppo: \(manual) (\(Bytes.format(report.devManualBytes))). Si tolgono con un comando e non si possono ripristinare: per questo qui non vengono toccate.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Apri") { state.selection = .devtools }.buttonStyle(.link)
                }
            }
            if let message = model.lastMessage {
                messageBox(message)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider().opacity(0.5)
            options
            HStack {
                if model.lastOperationID != nil {
                    Button("Ripristina") { model.restoreLast() }.disabled(model.cleaning)
                }
                if model.cleaning { ProgressView().controlSize(.small) }
                Spacer()
                Button("Analizza di nuovo") { model.scan(policy: state.policy) }
                    .disabled(model.cleaning)
                Button {
                    model.prepare()
                    confirming = true
                } label: {
                    Text("Sistema ciò che è sicuro (\(Bytes.format(model.planBytes)))").frame(minHeight: 30)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.dsTeal)
                .controlSize(.large)
                .disabled(count == 0 || model.cleaning)
            }
        }
        .padding(DS.s4)
        .omniCard(accent: .dsTeal)
    }
}

/// Un riquadro della pulizia intelligente: stato, numero e pulsanti che portano alla schermata dedicata.
struct SmartCareTile: View {
    let area: SmartCare.Area
    /// nil finché l'analisi non è finita.
    let data: SmartCareTileData?
    let finished: Bool
    let open: (Module) -> Void

    private var icon: String {
        switch area {
        case .space: "internaldrive"
        case .protection: "checkmark.shield"
        case .updates: "arrow.down.app"
        case .backup: "externaldrive.badge.timemachine"
        case .performance: "speedometer"
        }
    }

    /// Il colore del gruppo in cui porta il riquadro (lo stesso della home e della barra laterale).
    private var color: Color {
        switch area {
        case .space: .dsBlue
        case .protection, .backup: .dsGreen
        case .updates: .dsIndigo
        case .performance: .dsOrange
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.s2) {
            HStack(spacing: DS.s3) {
                IconBadge(symbol: icon, color: color, size: 36, style: .soft)
                Text(area.title).font(.headline)
                Spacer()
                if let data {
                    Image(systemName: data.severity.symbol).foregroundStyle(data.severity.color)
                } else if finished {
                    Image(systemName: "checkmark").foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            if let data {
                Text(data.number)
                    .font(.system(.title, design: .rounded).weight(.bold))
                    .foregroundStyle(data.severity.color)
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text(data.detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    ForEach(data.links) { link in
                        if link.label == L("Vedi") {
                            Button(link.label) { open(link.module) }.buttonStyle(.bordered).tint(color)
                        } else {
                            Button(link.label) { open(link.module) }.buttonStyle(.link)
                        }
                    }
                }
            } else {
                Text(finished ? L("Controllo finito.") : L("Controllo in corso…"))
                    .font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
        .padding(DS.s4)
        .frame(maxWidth: .infinity, minHeight: 190, alignment: .topLeading)
        .omniCard(accent: color)
    }
}
