import SwiftUI
import AppKit
import UniformTypeIdentifiers
import UtilityCore

@MainActor
final class UninstallModel: ObservableObject {
    enum Tab: String, CaseIterable {
        case apps = "App installate", orphans = "Avanzi di app già cancellate"
        /// Nome mostrato (tradotto); `rawValue` resta l'identificativo.
        var title: String {
            switch self {
            case .apps: return L("App installate")
            case .orphans: return L("Avanzi di app già cancellate")
            }
        }
    }
    enum Sort: String, CaseIterable {
        case size = "Dimensione", name = "Nome", used = "Ultimo uso"
        /// Nome mostrato (tradotto); `rawValue` resta l'identificativo.
        var title: String {
            switch self {
            case .size: return L("Dimensione")
            case .name: return L("Nome")
            case .used: return L("Ultimo uso")
            }
        }
    }

    @Published var tab: Tab = .apps
    @Published var sort: Sort = .size
    @Published var search = ""
    @Published var apps: [InstalledApp] = []
    @Published var loading = false
    @Published var selectedID: URL?
    @Published var leftovers: [Leftover] = []
    @Published var chosen: Set<URL> = []
    @Published var loadingLeftovers = false
    @Published var orphans: [OrphanGroup] = []
    @Published var orphanChosen: Set<URL> = []
    @Published var scanningOrphans = false
    @Published var orphansDone = false
    @Published var message: String?
    @Published var lastOperationID: String?
    /// App messe nel Cestino da poco (dal Finder): si propone di togliere anche i loro avanzi.
    @Published var trashed: [InstalledApp] = []
    /// L'app già nel Cestino di cui si stanno guardando gli avanzi.
    @Published var trashedTarget: InstalledApp?
    @Published var dropping = false

    private static let dismissedKey = "uninstall.dismissedTrashedApps.v2"

    var selected: InstalledApp? {
        if let t = trashedTarget, t.url == selectedID { return t }
        return apps.first { $0.url == selectedID }
    }

    /// true se l'app scelta è già nel Cestino: si tolgono solo gli avanzi.
    var selectedIsTrashed: Bool {
        guard let t = trashedTarget else { return false }
        return t.url == selectedID
    }

    var visibleApps: [InstalledApp] {
        let list = search.isEmpty ? apps : apps.filter { $0.name.localizedCaseInsensitiveContains(search) }
        switch sort {
        case .size: return list.sorted { $0.bytes > $1.bytes }
        case .name: return list
        case .used: return list.sorted { ($0.lastUsed ?? .distantPast) < ($1.lastUsed ?? .distantPast) }
        }
    }

    /// Gli avanzi spuntati (mai quelli «solo informazione»).
    var chosenLeftovers: [Leftover] { leftovers.filter { chosen.contains($0.url) && !$0.infoOnly } }

    var chosenBytes: Int64 {
        (selectedIsTrashed ? 0 : (selected?.bytes ?? 0)) + chosenLeftovers.reduce(0) { $0 + $1.bytes }
    }

    var orphanChosenBytes: Int64 {
        orphans.flatMap(\.items).filter { orphanChosen.contains($0.url) }.reduce(0) { $0 + $1.bytes }
    }

    func load() {
        guard apps.isEmpty, !loading else { return }
        loading = true
        Task {
            apps = await Self.installed()
            loading = false
        }
    }

    nonisolated static func installed() async -> [InstalledApp] {
        AppUninstaller.installedApps(isCancelled: { Task.isCancelled })
    }

    func select(_ id: URL?, policy: SafetyPolicy) {
        trashedTarget = nil
        selectedID = id
        loadLeftovers(policy: policy)
    }

    private func loadLeftovers(policy: SafetyPolicy) {
        leftovers = []
        chosen = []
        guard let app = selected else { return }
        loadingLeftovers = true
        Task {
            let found = await Self.leftovers(app, policy: policy)
            guard selectedID == app.url else { return }
            loadingLeftovers = false
            leftovers = found
            // Preselezionati solo quelli sicuramente dell'app: i «da controllare» li spunti tu.
            chosen = Set(found.filter { !$0.risky && !$0.infoOnly }.map(\.url))
        }
    }

    // MARK: App cestinate da poco e trascinamento

    /// Le app per cui non proporre gli avanzi (già fatto o rifiutato), con il momento della scelta.
    /// Dopo tre giorni la scelta scade: tanto il Cestino si guarda solo per gli ultimi due.
    private static func dismissedApps() -> [String: Double] {
        let all = (UserDefaults.standard.dictionary(forKey: dismissedKey) as? [String: Double]) ?? [:]
        let now = Date().timeIntervalSince1970
        return all.filter { now - $0.value < 3 * 86_400 }
    }

    private func rememberDismissed(_ bundleID: String) {
        var list = Self.dismissedApps()
        list[bundleID] = Date().timeIntervalSince1970
        UserDefaults.standard.set(list, forKey: Self.dismissedKey)
    }

    func refreshTrashed() {
        let dismissed = Self.dismissedApps()
        Task {
            let found = await Self.findTrashed().filter { dismissed[$0.bundleID] == nil }
            if found != trashed { trashed = found }
        }
    }

    nonisolated static func findTrashed() async -> [InstalledApp] {
        AppUninstaller.recentlyTrashedApps()
    }

    /// Non proporre più gli avanzi di quest'app.
    func dismissTrashed(_ app: InstalledApp) {
        rememberDismissed(app.bundleID)
        trashed.removeAll { $0.bundleID == app.bundleID }
    }

    /// Apre la ricerca degli avanzi di un'app che è già nel Cestino.
    func openTrashed(_ app: InstalledApp, policy: SafetyPolicy) {
        tab = .apps
        trashedTarget = app
        selectedID = app.url
        loadLeftovers(policy: policy)
    }

    func closeTrashed() {
        trashedTarget = nil
        selectedID = nil
        leftovers = []
        chosen = []
    }

    /// Un'app trascinata sull'elenco: la seleziona (se è nel Cestino, cerca solo gli avanzi).
    func dropped(_ url: URL, policy: SafetyPolicy) {
        let url = url.standardizedFileURL
        guard url.pathExtension == "app" else {
            message = L("«\(url.lastPathComponent)» non è un'app: trascina qui un'app per vedere cosa lascia sul disco.")
            return
        }
        if let known = apps.first(where: { $0.url.standardizedFileURL.path == url.path }) {
            tab = .apps
            search = ""
            select(known.url, policy: policy)
            return
        }
        guard let app = AppUninstaller.app(at: url) else {
            message = L("Non riesco a leggere «\(url.lastPathComponent)».")
            return
        }
        if url.path.contains("/.Trash/") || url.path.contains("/.Trashes/") {
            openTrashed(app, policy: policy)
        } else {
            // Un'app fuori dalle cartelle Applicazioni (es. in Download): si aggiunge all'elenco.
            apps.append(app)
            tab = .apps
            search = ""
            select(app.url, policy: policy)
        }
    }

    /// Sposta nel Cestino solo gli avanzi spuntati di un'app che è già nel Cestino.
    func removeLeftoversOnly(policy: SafetyPolicy) {
        guard let app = trashedTarget else { return }
        let items = chosenLeftovers
            .map { DiskItem(url: $0.url, bytes: $0.bytes, isDirectory: true, modified: $0.modified) }
        guard !items.isEmpty else { return }
        let report = SafeRemover(policy: policy).moveToTrash(items, kind: "Disinstallazione")
        lastOperationID = report.operationID
        message = L("Spostati nel Cestino \(report.moved.count) avanzi di \(app.name) (\(Bytes.format(report.bytes))).")
            + (report.skipped.isEmpty ? "" : " " + L("Saltati \(report.skipped.count)."))
        dismissTrashed(app)
        closeTrashed()
    }

    nonisolated static func leftovers(_ app: InstalledApp, policy: SafetyPolicy) async -> [Leftover] {
        AppUninstaller.leftovers(of: app, policy: policy)
    }

    /// L'app è aperta in questo momento?
    func running(_ app: InstalledApp) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).first
    }

    /// Motivo per cui l'app non si può disinstallare da qui, se c'è.
    func blocked(_ app: InstalledApp) -> String? {
        if app.isApple { return L("È un'app di Apple: fa parte di macOS o si toglie dall'App Store.") }
        if app.bundleID == AppUninstaller.selfBundleID { return L("È OmniTools stessa.") }
        return nil
    }

    func uninstall(policy: SafetyPolicy) {
        guard let app = selected, !selectedIsTrashed else { return }
        var items = [DiskItem(url: app.url, bytes: app.bytes, isDirectory: true)]
        items += chosenLeftovers
            .map { DiskItem(url: $0.url, bytes: $0.bytes, isDirectory: true, modified: $0.modified) }
        let report = SafeRemover(policy: policy).moveToTrash(items, kind: "Disinstallazione")
        lastOperationID = report.operationID
        if report.moved.contains(app.url) {
            message = L("\(app.name) è nel Cestino insieme a \(report.moved.count - 1) file che aveva lasciato (\(Bytes.format(report.bytes))).")
                + (report.skipped.isEmpty ? "" : " " + L("Saltati \(report.skipped.count) elementi."))
            apps.removeAll { $0.url == app.url }
            selectedID = nil
            leftovers = []
            // Gli avanzi sono già stati proposti qui: non serve richiederlo quando si vede l'app nel Cestino.
            rememberDismissed(app.bundleID)
        } else {
            let reason = report.skipped.first { $0.url == app.url }?.reason ?? L("errore sconosciuto")
            message = L("Non è stato possibile spostare \(app.name) nel Cestino: \(reason). Prova a trascinarla nel Cestino dal Finder.")
        }
    }

    func scanOrphans(policy: SafetyPolicy) {
        scanningOrphans = true
        let known = apps
        Task {
            let list = known.isEmpty ? await Self.installed() : known
            if apps.isEmpty { apps = list }
            orphans = await Self.findOrphans(list, policy: policy)
            orphanChosen = []
            scanningOrphans = false
            orphansDone = true
        }
    }

    nonisolated static func findOrphans(_ apps: [InstalledApp], policy: SafetyPolicy) async -> [OrphanGroup] {
        AppUninstaller.orphans(apps: apps, policy: policy, isCancelled: { Task.isCancelled })
    }

    func removeOrphans(policy: SafetyPolicy) {
        let items = orphans.flatMap(\.items).filter { orphanChosen.contains($0.url) }
            .map { DiskItem(url: $0.url, bytes: $0.bytes, isDirectory: true, modified: $0.modified) }
        let report = SafeRemover(policy: policy).moveToTrash(items, kind: "Disinstallazione")
        lastOperationID = report.operationID
        message = L("Spostati nel Cestino \(report.moved.count) avanzi (\(Bytes.format(report.bytes))).")
            + (report.skipped.isEmpty ? "" : " " + L("Saltati \(report.skipped.count)."))
        let moved = Set(report.moved)
        orphans = orphans.compactMap { g in
            let rest = g.items.filter { !moved.contains($0.url) }
            return rest.isEmpty ? nil : OrphanGroup(bundleID: g.bundleID, items: rest)
        }
        orphanChosen.subtract(moved)
    }

    func restoreLast() {
        guard let id = lastOperationID else { return }
        message = Restore.run(id)
        lastOperationID = nil
        apps = []
        load()
    }
}

struct UninstallView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject private var model = ModelStore.shared.uninstall
    @State private var confirm = false
    @State private var confirmOrphans = false
    @State private var askQuit = false
    @State private var confirmLeftovers = false

    var body: some View {
        ModulePage(.uninstall,
                   subtitle: L("Toglie un'app insieme ai file che lascia nella Libreria. Tutto passa dal Cestino.")) {
            Picker("", selection: $model.tab) {
                ForEach(UninstallModel.Tab.allCases, id: \.self) { Text($0.title) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 420)
            Spacer()
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                if let m = model.message {
                    HStack {
                        Text(m).font(.callout)
                        Spacer()
                        if model.lastOperationID != nil {
                            Button("Ripristina") { model.restoreLast() }
                        }
                    }
                    .padding(10).background(Brand.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    .padding(.horizontal, 20).padding(.bottom, 8)
                }

                ForEach(Array(model.trashed.prefix(3))) { app in trashedBanner(app) }

                switch model.tab {
                case .apps: appsTab
                case .orphans: orphansTab
                }
            }
        }
        .onAppear {
            model.load()
            model.refreshTrashed()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshTrashed()
        }
    }

    /// «Hai cestinato X: vuoi togliere anche i suoi avanzi?»
    private func trashedBanner(_ app: InstalledApp) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "trash").foregroundStyle(Brand.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text("Hai cestinato \(app.name): vuoi togliere anche i suoi avanzi?").font(.callout)
                Text("L'app è già nel Cestino: qui si cercano solo i file che ha lasciato nella Libreria. Prima di spostarli vedi l'elenco.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Cerca gli avanzi") { model.openTrashed(app, policy: state.policy) }
            Button("No, grazie") { model.dismissTrashed(app) }
        }
        .padding(10).background(Brand.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 20).padding(.bottom, 8)
    }

    // MARK: - App installate

    private var appsTab: some View {
        HStack(spacing: 0) {
            VStack(spacing: 6) {
                HStack {
                    TextField("Cerca", text: $model.search).textFieldStyle(.roundedBorder)
                    Picker("", selection: $model.sort) {
                        ForEach(UninstallModel.Sort.allCases, id: \.self) { Text($0.title) }
                    }
                    .labelsHidden().frame(width: 120)
                }
                .padding(.horizontal, 10)
                if model.loading {
                    ProgressView("Leggo le app…").frame(maxHeight: .infinity)
                } else {
                    // Con un'app del Cestino aperta l'elenco non ha una riga scelta: un «nessuna selezione»
                    // che arriva dall'elenco in quel momento non deve chiudere il dettaglio.
                    List(model.visibleApps, selection: Binding(
                        get: { model.selectedIsTrashed ? nil : model.selectedID },
                        set: { id in
                            if id != nil || !model.selectedIsTrashed { model.select(id, policy: state.policy) }
                        })) { app in
                        HStack(spacing: 8) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                                .resizable().frame(width: 22, height: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(app.name).lineLimit(1)
                                Text(usedText(app.lastUsed)).font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(Bytes.format(app.bytes)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        .tag(app.url)
                    }
                }
            }
            .frame(width: 300)
            .overlay {
                if model.dropping {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Brand.accent, lineWidth: 2).padding(4)
                }
            }
            // Si può trascinare qui un'app dal Finder (anche dal Cestino) per sceglierla.
            .onDrop(of: [.fileURL], isTargeted: $model.dropping) { providers in
                guard let provider = providers.first else { return false }
                let policy = state.policy
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url { Task { @MainActor in model.dropped(url, policy: policy) } }
                }
                return true
            }
            Divider()
            detail.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var detail: some View {
        if let app = model.selected {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path)).resizable().frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.name).font(.title3.bold())
                        Text("Versione \(app.version) · \(app.bundleID)").font(.caption).foregroundStyle(.secondary)
                        if model.selectedIsTrashed {
                            Text("Già nel Cestino: qui si tolgono solo i file che ha lasciato.").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text(usedText(app.lastUsed)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if model.selectedIsTrashed { Button("Chiudi") { model.closeTrashed() } }
                }
                if let why = model.blocked(app) {
                    Label(why, systemImage: "lock").foregroundStyle(.secondary)
                    Spacer()
                } else {
                    Text("File che l'app ha lasciato fuori dal suo pacchetto").font(.headline)
                    if model.loadingLeftovers {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if model.leftovers.isEmpty {
                        Text(model.selectedIsTrashed ? L("Nessun avanzo trovato: non c'è altro da togliere.")
                             : L("Nessuno: si toglie solo l'app.")).foregroundStyle(.secondary)
                    }
                    List(model.leftovers) { l in leftoverRow(l, chosen: $model.chosen) }
                        .frame(minHeight: 120)
                    HStack {
                        Text("Totale: \(Bytes.format(model.chosenBytes))").font(.callout.monospacedDigit())
                        Spacer()
                        Button("Mostra l'app nel Finder") { Finder.reveal(app.url) }
                        if model.selectedIsTrashed {
                            Button("Sposta gli avanzi nel Cestino") { confirmLeftovers = true }
                                .buttonStyle(.borderedProminent).disabled(model.chosenLeftovers.isEmpty)
                        } else {
                            Button("Disinstalla \(app.name)") {
                                if model.running(app) != nil { askQuit = true } else { confirm = true }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }
            }
            .padding(16)
            .confirmationDialog("Disinstallare \(app.name)?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Sposta nel Cestino", role: .destructive) { model.uninstall(policy: state.policy) }
            } message: {
                Text(confirmText(app))
            }
            .confirmationDialog("Spostare nel Cestino \(model.chosenLeftovers.count) avanzi di \(app.name)?",
                                isPresented: $confirmLeftovers, titleVisibility: .visible) {
                Button("Sposta nel Cestino", role: .destructive) { model.removeLeftoversOnly(policy: state.policy) }
            } message: {
                Text(confirmText(app))
            }
            .alert("\(app.name) è aperta", isPresented: $askQuit) {
                Button("Chiudi \(app.name)") { model.running(app)?.terminate() }
                Button("Annulla", role: .cancel) {}
            } message: {
                Text("Chiudila prima di disinstallarla, poi premi di nuovo «Disinstalla».")
            }
        } else {
            EmptyStateCard(symbol: Module.uninstall.icon, color: .dsIndigo,
                           title: Text("Scegli un'app"),
                           detail: Text("Vedrai l'elenco preciso di cosa verrebbe spostato nel Cestino prima di confermare."),
                           highlights: [
                               EmptyStateHighlight("list.bullet", title: Text("Come funziona"),
                                                   text: Text("Scegli un'app dall'elenco: vedi il dettaglio preciso di cosa verrebbe spostato nel Cestino, prima di confermare.")),
                               EmptyStateHighlight("magnifyingglass", title: Text("Da sapere"),
                                                   text: Text("La scheda «Avanzi» trova i file dimenticati dalle app già disinstallate.")),
                               EmptyStateHighlight("arrow.uturn.backward", title: Text("Niente si perde"),
                                                   text: Text("Tutto resta recuperabile con «Ripristina» finché non svuoti il Cestino."))
                           ])
        }
    }

    private func confirmText(_ app: InstalledApp) -> String {
        let list = model.chosenLeftovers
        var lines = model.selectedIsTrashed ? [String]() : ["• \(Finder.short(app.url)) (\(Bytes.format(app.bytes)))"]
        lines += list.prefix(12).map { "• \(Finder.short($0.url)) (\(Bytes.format($0.bytes)))" }
        if list.count > 12 { lines.append(L("…e altri \(list.count - 12)")) }
        var text = lines.joined(separator: "\n")
        if list.contains(where: \.needsAdmin) { text += "\n\n" + L("Alcuni file sono condivisi da tutti gli utenti: il Finder ti chiederà la password.") }
        if app.fromAppStore { text += "\n\n" + L("L'app viene dall'App Store: puoi riscaricarla quando vuoi.") }
        return text + "\n\n" + L("Tutto resta recuperabile con «Ripristina» finché non svuoti il Cestino.")
    }

    // MARK: - Avanzi

    private var orphansTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(model.orphansDone ? L("Cerca di nuovo") : L("Cerca avanzi")) { model.scanOrphans(policy: state.policy) }
                    .buttonStyle(.borderedProminent).disabled(model.scanningOrphans)
                if !model.orphanChosen.isEmpty {
                    Button("Sposta nel Cestino (\(Bytes.format(model.orphanChosenBytes)))") { confirmOrphans = true }
                }
                Spacer()
            }
            Text("File nella Libreria di app che non risultano più installate. Si ignorano quelli di Apple e quelli usati nell'ultimo mese. Nessuno è preselezionato: controlla il nome prima di spuntare (tasto destro › «Chiedi all'AI cos'è»).")
                .font(.caption).foregroundStyle(.secondary)
            if model.scanningOrphans {
                ProgressView("Cerco…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.orphansDone && model.orphans.isEmpty {
                EmptyStateCard(symbol: "checkmark.circle", color: .dsIndigo,
                               title: Text("Nessun avanzo trovato"))
            } else {
                List {
                    ForEach(model.orphans) { g in
                        Section {
                            ForEach(g.items) { l in leftoverRow(l, chosen: $model.orphanChosen) }
                        } header: {
                            HStack {
                                Toggle(isOn: Binding(
                                    get: { g.items.allSatisfy { model.orphanChosen.contains($0.url) } },
                                    set: { on in
                                        let urls = g.items.map(\.url)
                                        if on { model.orphanChosen.formUnion(urls) } else { model.orphanChosen.subtract(urls) }
                                    })) {
                                    Text(g.bundleID).font(.callout.bold())
                                }
                                Spacer()
                                Text(Bytes.format(g.bytes)).font(.caption.monospacedDigit())
                                if let d = g.lastModified { Text(L("ultimo uso \(d.formatted(date: .abbreviated, time: .omitted))")).font(.caption) }
                            }
                            .explainMenu(g.bundleID, context: "Avanzo nella Libreria del Mac di un'app che non risulta più installata (identificativo \(g.bundleID)). Elementi: " + g.items.map(\.place).joined(separator: ", "))
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 12)
        .confirmationDialog("Spostare nel Cestino \(model.orphanChosen.count) avanzi?", isPresented: $confirmOrphans,
                            titleVisibility: .visible) {
            Button("Sposta nel Cestino", role: .destructive) { model.removeOrphans(policy: state.policy) }
        } message: {
            Text("Tutto resta recuperabile con «Ripristina» finché non svuoti il Cestino.")
        }
    }

    // MARK: - Righe

    /// Spunta (o «i» per le voci solo informative) + riga standard: nome, dove sta e avvisi accanto
    /// al nome, motivo in chiaro, peso a destra; percorso dietro il chevron. Selezione invariata.
    private func leftoverRow(_ l: Leftover, chosen: Binding<Set<URL>>) -> some View {
        HStack(alignment: .top, spacing: DS.s2) {
            Group {
                if l.infoOnly {
                    // Solo un'informazione: non si può spuntare.
                    Image(systemName: "info.circle").foregroundStyle(.secondary).frame(width: 18)
                } else {
                    Toggle("", isOn: Binding(get: { chosen.wrappedValue.contains(l.url) },
                                             set: { if $0 { chosen.wrappedValue.insert(l.url) } else { chosen.wrappedValue.remove(l.url) } }))
                        .labelsHidden()
                }
            }
            .padding(.top, DS.s2 + 8)
            ResultRow(title: l.url.lastPathComponent,
                      badges: leftoverBadges(l),
                      reason: l.reason,
                      metric: Bytes.format(l.bytes),
                      path: l.url.path,
                      fallbackSymbol: "doc",
                      accent: .dsIndigo,
                      askAI: {
                          ExplainCenter.shared.ask(l.url.lastPathComponent,
                                                   context: "File lasciato da un'app nella Libreria del Mac (\(l.place)). Percorso: \(Finder.short(l.url)). Motivo: \(l.reason).")
                      })
        }
    }

    /// Le etichette di prima, accanto al nome: dove sta, se è solo informativo o da controllare, se chiede la password.
    private func leftoverBadges(_ l: Leftover) -> [(text: String, color: Color)] {
        var out: [(text: String, color: Color)] = [(text: l.place, color: Color.secondary)]
        if l.infoOnly {
            out.append((text: L("solo informazione"), color: Color.secondary))
        } else if l.risky {
            out.append((text: L("da controllare"), color: Color.orange))
        }
        if l.needsAdmin {
            out.append((text: l.infoOnly ? L("chiederà la password") : L("password"), color: Color.blue))
        }
        return out
    }

    private func usedText(_ d: Date?) -> String {
        guard let d else { return L("uso sconosciuto") }
        let days = Int(Date().timeIntervalSince(d) / 86_400)
        switch days {
        case ..<1: return L("usata oggi")
        case 1: return L("usata ieri")
        case ..<60: return L("usata \(days) giorni fa")
        default: return L("non usata da \(days / 30) mesi")
        }
    }
}
