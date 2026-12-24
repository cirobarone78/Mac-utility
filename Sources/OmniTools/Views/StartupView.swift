import SwiftUI
import AppKit
import UtilityCore

/// Quello che si calcola in secondo piano per ogni elemento: lo script eseguito (se c'è), la firma,
/// l'app a cui appartiene e una descrizione semplice.
struct StartupDetail: Sendable {
    let target: String?
    let signature: CodeSignature?
    /// Il nome dell'app (o del produttore) a cui appartiene, se si riesce a capirlo.
    let owner: String?
    /// Che cos'è, in poche parole.
    let description: String?
}

enum StartupInspector {
    static func inspect(_ items: [StartupItem]) -> [URL: StartupDetail] {
        var out: [URL: StartupDetail] = [:]
        for item in items {
            let known = StartupItems.knownLabel(item.label)
            let owner = appName(of: item) ?? known?.owner
            let description = known?.description ?? owner.map { L("Servizio di \($0)") }
            out[item.id] = StartupDetail(target: item.target, signature: SecurityAudit.startupSignature(of: item),
                                         owner: owner, description: description)
        }
        return out
    }

    /// Il nome dell'app proprietaria: quella che contiene il programma, oppure quella che ha
    /// come identificativo l'etichetta dell'elemento (o il suo inizio).
    static func appName(of item: StartupItem) -> String? {
        var paths = item.arguments
        if let program = item.program { paths.insert(program, at: 0) }
        for path in paths {
            if let app = StartupItems.owningApp(of: path) { return displayName(app) }
        }
        var parts = item.label.split(separator: ".").map(String.init)
        while parts.count >= 2 {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: parts.joined(separator: ".")) {
                return displayName(url.path)
            }
            parts.removeLast()
        }
        return nil
    }

    static func displayName(_ appPath: String) -> String {
        let name = FileManager.default.displayName(atPath: appPath)
        return name.lowercased().hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}

/// L'azione in attesa di conferma.
enum StartupPending: Identifiable {
    case disable(StartupItem)
    case enable(StartupItem)
    case remove(StartupItem)

    var item: StartupItem {
        switch self {
        case .disable(let item), .enable(let item), .remove(let item): return item
        }
    }

    var id: String {
        switch self {
        case .disable(let item): return "disable:" + item.plist.path
        case .enable(let item): return "enable:" + item.plist.path
        case .remove(let item): return "remove:" + item.plist.path
        }
    }

    var isRemoval: Bool {
        if case .remove = self { return true }
        return false
    }
}

@MainActor
final class StartupModel: ObservableObject {
    @Published var items: [StartupItem] = []
    @Published var details: [URL: StartupDetail] = [:]
    @Published var helpers: [AppLoginHelpers] = []
    @Published var helpersLoaded = false
    @Published var busy = false
    @Published var message: String?
    @Published var lastOperationID: String?
    /// L'elenco completo restituito da macOS (sfltool), da mostrare così com'è.
    @Published var fullList: String?

    /// Elenco e firme si leggono in secondo piano: controllare una firma può richiedere qualche secondo.
    func load() async {
        let list = await Task.detached { StartupItems.list() }.value
        items = list
        let found = await Task.detached { StartupInspector.inspect(list) }.value
        details = found
        if !helpersLoaded {
            let apps = await Task.detached { StartupItems.appsWithLoginHelpers() }.value
            helpers = apps
            helpersLoaded = true
        }
    }

    /// Esegue l'azione già confermata dall'utente.
    func perform(_ pending: StartupPending, policy: SafetyPolicy) {
        guard !busy else { return }
        busy = true
        lastOperationID = nil
        Task {
            switch pending {
            case .disable(let item): await setEnabled(item, enable: false)
            case .enable(let item): await setEnabled(item, enable: true)
            case .remove(let item): await remove(item, policy: policy)
            }
            await load()
            busy = false
        }
    }

    /// Esegue i comandi launchctl e scrive l'esito nel registro (è un'eccezione dichiarata:
    /// non passa dal Cestino).
    private func execute(_ plan: StartupCommandPlan) async -> StartupActionOutcome {
        let outcome: StartupActionOutcome
        if plan.needsAdmin {
            if let command = plan.adminCommand {
                // Un attimo di pausa: così l'indicatore «Sto lavorando…» compare prima della password.
                try? await Task.sleep(nanoseconds: 200_000_000)
                let result = AdminShell.run(command)
                outcome = StartupActionOutcome(ok: result.ok, cancelled: result.cancelled, output: result.output)
            } else {
                outcome = StartupActionOutcome(ok: false, output: L("Comando non valido."))
            }
        } else {
            outcome = await Task.detached { StartupItems.run(plan) }.value
        }
        Journal.append(lines: [StartupItems.journalLine(plan, outcome: outcome)])
        return outcome
    }

    private func setEnabled(_ item: StartupItem, enable: Bool) async {
        let plan: StartupCommandPlan
        do {
            plan = try StartupItems.launchctlPlan(for: item, action: enable ? .enable : .disable, uid: getuid())
        } catch {
            message = error.localizedDescription
            return
        }
        let outcome = await execute(plan)
        if outcome.cancelled {
            message = L("Annullato: non è cambiato nulla.")
            return
        }
        guard outcome.ok else {
            let head = enable
                ? L("Non è stato possibile riattivare «\(item.label)»")
                : L("Non è stato possibile disattivare «\(item.label)»")
            message = head + (outcome.output.isEmpty ? "." : ": \(outcome.output)")
            return
        }
        message = enable
            ? L("«\(item.label)» è di nuovo attivo. Se non parte subito, partirà al prossimo accesso o riavvio.")
            : L("«\(item.label)» è disattivato: non partirà più da solo. Il suo file resta dov'è: puoi rimetterlo in funzione con «Riattiva».")
    }

    /// Ferma l'elemento e sposta il suo file nel Cestino (si rimette con «Ripristina»).
    private func remove(_ item: StartupItem, policy: SafetyPolicy) async {
        var note = ""
        if let plan = try? StartupItems.launchctlPlan(for: item, action: .unload, uid: getuid()) {
            let outcome = await execute(plan)
            if outcome.cancelled {
                message = L("Annullato: non è cambiato nulla.")
                return
            }
        } else {
            note = " " + L("Se era in funzione, si ferma al prossimo riavvio.")
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: item.plist.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        let report = SafeRemover(policy: policy)
            .moveToTrash([DiskItem(url: item.plist, bytes: size, isDirectory: false)], kind: "Elementi all'avvio")
        lastOperationID = report.operationID
        if report.moved.contains(item.plist) {
            message = L("«\(item.label)» è nel Cestino: non partirà più.") + note
                + " " + L("Per rimetterlo usa «Ripristina» (qui o nella Cronologia): tornerà attivo al prossimo accesso.")
        } else {
            let reason = report.skipped.first?.reason ?? L("errore sconosciuto")
            message = L("Non è stato possibile spostare nel Cestino il file di «\(item.label)»: \(reason).")
        }
    }

    func restoreLast() {
        guard let id = lastOperationID else { return }
        message = Restore.run(id) ?? L("Non c'è più nulla da ripristinare.")
        lastOperationID = nil
        Task { await load() }
    }

    /// Fa elencare a macOS tutti gli elementi di login e in background. Legge soltanto, ma macOS
    /// lo permette solo all'amministratore: chiede la password e viene scritto nel registro.
    func loadFullList() {
        guard !busy else { return }
        busy = true
        Task {
            try? await Task.sleep(nanoseconds: 200_000_000)
            let result = AdminShell.run(StartupItems.backgroundItemsDumpCommand)
            let outcome = result.cancelled ? "annullato" : result.ok ? "riuscito" : "non riuscito"
            Journal.append(lines: ["ECCEZIONE\tAvvio e sfondo\telenco completo, sola lettura (sfltool dumpbtm)\t\(outcome)"])
            if result.cancelled {
                message = L("Annullato.")
            } else if result.ok {
                fullList = result.output.isEmpty ? L("macOS non ha restituito nessun elemento.") : result.output
            } else {
                message = L("Non è stato possibile leggere l'elenco completo")
                    + (result.output.isEmpty ? "." : ": \(result.output)")
            }
            busy = false
        }
    }
}

@MainActor
struct StartupView: View {
    enum Tab: String, CaseIterable {
        case services = "Agenti e servizi"
        case apps = "Elementi di login delle app"
        /// Nome mostrato (tradotto); `rawValue` resta l'identificativo.
        var title: String {
            switch self {
            case .services: return L("Agenti e servizi")
            case .apps: return L("Elementi di login delle app")
            }
        }
    }

    @StateObject private var model = StartupModel()
    @EnvironmentObject var state: AppState
    @State private var selection = Set<StartupItem.ID>()
    @State private var tab = Tab.services
    @State private var pending: StartupPending?

    var body: some View {
        ModulePage(.startup,
                   subtitle: L("Programmi che partono da soli. Puoi disattivarli, riattivarli o toglierli: nulla viene cancellato.")) {
            Picker("", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 420)
            Spacer()
            if model.busy {
                ProgressView().controlSize(.small)
                Text("Sto lavorando…").font(.callout).foregroundStyle(.secondary)
            }
        } content: {
            // Un solo contenitore: il riquadro greedy di ModulePage va al blocco intero, non a ogni figlio.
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

                switch tab {
                case .services: servicesTab
                case .apps: appsTab
                }
            }
        }
        .task { await model.load() }
        .confirmationDialog(Text(pending.map { confirmTitle($0) } ?? ""),
                            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible, presenting: pending) { p in
            Button(confirmButton(p), role: p.isRemoval ? .destructive : nil) {
                model.perform(p, policy: state.policy)
            }
            Button("Annulla", role: .cancel) {}
        } message: { p in
            Text(confirmText(p))
        }
        .sheet(isPresented: Binding(get: { model.fullList != nil }, set: { if !$0 { model.fullList = nil } })) {
            fullListSheet
        }
    }

    // MARK: - Agenti e servizi

    private var servicesTab: some View {
        VStack(alignment: .leading, spacing: 0) {
            Table(model.items, selection: $selection) {
                TableColumn("Nome") { i in
                    Text(i.label).lineLimit(1).truncationMode(.middle)
                }
                TableColumn("Cos'è") { i in
                    Text(descriptionLabel(i)).lineLimit(1).foregroundStyle(.secondary)
                }
                TableColumn("Programma") { i in
                    Text(model.details[i.id]?.target ?? i.program ?? "–").lineLimit(1).truncationMode(.middle)
                        .help(i.commandLine(limit: 400))
                }
                TableColumn("Tipo") { i in
                    Text(scopeLabel(i.scope))
                }
                .width(140)
                TableColumn("Firma") { i in
                    Text(signatureLabel(i)).lineLimit(1).foregroundStyle(signatureColor(i))
                }
                .width(170)
                TableColumn("Stato") { i in
                    Text(stateLabel(i)).foregroundStyle(stateColor(i))
                }
                .width(110)
            }
            .contextMenu(forSelectionType: StartupItem.ID.self) { ids in
                if let id = ids.first, let item = model.items.first(where: { $0.id == id }) {
                    actionButtons(item)
                    Divider()
                    Button("Chiedi all'AI cos'è", systemImage: "sparkles") { ask(item) }
                    Button("Mostra nel Finder") { Finder.reveal(id) }
                }
            }
            if let item = selected {
                selectedRow(item)
                    .padding(.horizontal, 16).padding(.top, 10)
            }
            Text("Disattivare non cancella nulla e si annulla con «Riattiva». Togliere sposta il file nel Cestino e si annulla con «Ripristina». Se non sai cos'è un elemento, chiedi prima all'AI.")
                .font(.callout).foregroundStyle(.secondary).padding(16)
        }
    }

    /// Riga dell'elemento selezionato: nome con stato e tipo accanto, descrizione, stato reale e firma
    /// sotto; comando e script dietro «Mostra i dettagli»; azioni (Disattiva/Riattiva/Cestino) sempre visibili.
    private func selectedRow(_ item: StartupItem) -> some View {
        let detail = model.details[item.id]
        var reasonParts: [String] = []
        if let description = detail?.description { reasonParts.append(description) }
        reasonParts.append(stateText(item))
        reasonParts.append(L("Firma: \(signatureLabel(item))"))
        var details: [String] = [L("Comando: \(item.commandLine(limit: 200))")]
        if let target = detail?.target { details.append(L("Script eseguito: \(target)")) }
        return VStack(alignment: .leading, spacing: DS.s1) {
            ResultRow(title: item.label,
                      badges: [(text: stateLabel(item), color: stateColor(item)),
                               (text: scopeLabel(item.scope), color: .secondary)],
                      reason: reasonParts.joined(separator: " · "),
                      path: item.plist.path,
                      details: details,
                      fallbackSymbol: Module.startup.icon,
                      askAI: { ask(item) }) {
                actionButtons(item)
                    .buttonStyle(.bordered)
                    .foregroundStyle(.primary)
            }
            // Un elemento nuovo riparte chiuso (lo stato «dettagli aperti» è della riga).
            .id(item.id)
            if item.programMissing {
                Text("Il programma indicato non esiste più: di solito è il resto di un'app disinstallata. Puoi spostare questo elemento nel Cestino.")
                    .font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func actionButtons(_ item: StartupItem) -> some View {
        if item.disabled {
            Button("Riattiva", systemImage: "play.circle") { pending = .enable(item) }
                .disabled(model.busy)
        } else {
            Button("Disattiva", systemImage: "pause.circle") { pending = .disable(item) }
                .disabled(model.busy)
        }
        Button("Sposta nel Cestino…", systemImage: "trash", role: .destructive) { pending = .remove(item) }
            .disabled(model.busy)
    }

    private var selected: StartupItem? {
        guard selection.count == 1, let id = selection.first else { return nil }
        return model.items.first { $0.id == id }
    }

    // MARK: - Elementi di login delle app

    private var appsTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Molte app portano con sé piccoli programmi che partono all'accesso o restano attivi in background. Non hanno un file da spostare: si accendono e si spengono da Impostazioni di Sistema › Generali › Elementi login.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Gestisci in Impostazioni › Generali › Elementi login", systemImage: "gearshape") {
                    openLoginSettings()
                }
                if StartupItems.backgroundItemsDumpAvailable {
                    Button("Elenco completo (chiede la password)", systemImage: "list.bullet.rectangle") {
                        model.loadFullList()
                    }
                    .disabled(model.busy)
                    .help("Fa elencare a macOS tutti gli elementi di login e in background che conosce. Legge soltanto: non cambia nulla.")
                }
                Spacer()
            }
            if model.helpersLoaded && model.helpers.isEmpty {
                EmptyStateCard(symbol: Module.startup.icon, color: .dsIndigo,
                               title: Text("Nessuna app con elementi di login propri"),
                               detail: Text("Nelle cartelle Applicazioni non ci sono app che portano con sé programmi da avviare all'accesso."))
            } else {
                List(model.helpers) { helper in
                    HStack(spacing: 10) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: helper.app.path))
                            .resizable().frame(width: 24, height: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(helper.name)
                            Text(helperText(helper)).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(2).truncationMode(.tail)
                        }
                        Spacer()
                        Button("Mostra nel Finder") { Finder.reveal(helper.app) }.buttonStyle(.link)
                    }
                }
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 16)
    }

    private var fullListSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Elenco completo di macOS").font(.headline)
            Text("È il testo grezzo che macOS tiene sugli elementi di login e in background, in inglese. Serve per controllare: da qui non si modifica nulla.")
                .font(.callout).foregroundStyle(.secondary)
            TextEditor(text: .constant(model.fullList ?? ""))
                .font(.system(.caption, design: .monospaced))
            HStack {
                Button("Copia tutto") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.fullList ?? "", forType: .string)
                }
                Spacer()
                Button("Chiudi") { model.fullList = nil }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 760, height: 560)
    }

    private func helperText(_ helper: AppLoginHelpers) -> String {
        var parts: [String] = []
        if !helper.loginItems.isEmpty {
            parts.append(L("Elementi di login: \(helper.loginItems.joined(separator: ", "))"))
        }
        if !helper.services.isEmpty {
            parts.append(L("Servizi in background: \(helper.services.joined(separator: ", "))"))
        }
        return parts.joined(separator: " · ")
    }

    private func openLoginSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Testi

    private func confirmTitle(_ pending: StartupPending) -> String {
        switch pending {
        case .disable(let item): return L("Disattivare «\(item.label)»?")
        case .enable(let item): return L("Riattivare «\(item.label)»?")
        case .remove(let item): return L("Spostare nel Cestino «\(item.plist.lastPathComponent)»?")
        }
    }

    private func confirmButton(_ pending: StartupPending) -> String {
        switch pending {
        case .disable: return L("Disattiva")
        case .enable: return L("Riattiva")
        case .remove: return L("Sposta nel Cestino")
        }
    }

    private func confirmText(_ pending: StartupPending) -> String {
        let item = pending.item
        let system = item.scope == .systemDaemon
        var text: String
        switch pending {
        case .disable:
            text = L("Viene fermato e non partirà più da solo. L'app a cui appartiene potrebbe non aggiornarsi più da sola o perdere qualche funzione.")
                + "\n\n" + L("Non passa dal Cestino: è un'impostazione di macOS (launchctl). Non viene cancellato nulla, si annulla con «Riattiva» e resta annotato nel registro delle operazioni (in Regole di sicurezza).")
            if item.scope == .allUsersAgent { text += "\n\n" + L("Vale solo per il tuo utente.") }
        case .enable:
            text = L("Tornerà a partire da solo, come prima.")
                + "\n\n" + L("Non passa dal Cestino: è un'impostazione di macOS (launchctl), annotata nel registro delle operazioni (in Regole di sicurezza).")
        case .remove:
            text = L("L'elemento viene fermato e il suo file va nel Cestino. Resta recuperabile con «Ripristina» finché non svuoti il Cestino.")
            if item.scope != .user { text += "\n\n" + L("Il file è condiviso da tutti gli utenti: il Finder ti chiederà la password.") }
        }
        if system { text += "\n\n" + L("È un servizio di sistema: macOS chiederà la password di amministratore.") }
        if item.label.lowercased().hasPrefix("com.apple.") {
            text += "\n\n" + L("Attenzione: porta il nome di un elemento di Apple. Se è davvero di Apple, spegnerlo può rompere funzioni di macOS; se non lo è, è un trucco dei malware: chiedi prima all'AI e guarda la firma.")
        }
        return text
    }

    private func descriptionLabel(_ item: StartupItem) -> String {
        guard let detail = model.details[item.id] else { return "…" }
        return detail.description ?? "–"
    }

    private func stateLabel(_ item: StartupItem) -> String {
        if item.disabled { return L("Disattivato") }
        if item.programMissing { return L("Orfano") }
        return item.runAtLoad ? L("All'avvio") : L("Su richiesta")
    }

    private func stateColor(_ item: StartupItem) -> Color {
        if item.disabled { return .secondary }
        return item.programMissing ? .orange : .primary
    }

    /// Stato reale: quello che dice macOS (launchctl), non solo il file.
    private func stateText(_ item: StartupItem) -> String {
        let current = item.disabled ? L("disattivato") : item.runAtLoad ? L("attivo, parte all'avvio") : L("attivo, parte su richiesta")
        var text = L("Stato reale: \(current)")
        if item.disabled != item.plistDisabled {
            text += " " + (item.disabled ? L("(disattivato nelle impostazioni di macOS; nel file risulta attivo)")
                                        : L("(riattivato nelle impostazioni di macOS; nel file risulta disattivato)"))
        }
        return text + "."
    }

    private func signatureLabel(_ item: StartupItem) -> String {
        guard let detail = model.details[item.id] else { return "…" }
        guard let signature = detail.signature else { return "–" }
        if item.isInterpreter && detail.target == nil { return L("comandi senza script") }
        if detail.target != nil && signature.kind == .unsigned { return L("script (non firmato)") }
        return signature.shortLabel
    }

    /// Tipo dell'elemento, tradotto (il `rawValue` di `StartupItem.Scope` resta italiano).
    private func scopeLabel(_ scope: StartupItem.Scope) -> String {
        switch scope {
        case .user: return L("Utente")
        case .allUsersAgent: return L("Tutti gli utenti")
        case .systemDaemon: return L("Servizio di sistema")
        }
    }

    private func signatureColor(_ item: StartupItem) -> Color {
        guard let detail = model.details[item.id], let signature = detail.signature else { return .secondary }
        if item.isInterpreter && (detail.target == nil || signature.kind == .unsigned) { return .orange }
        switch signature.kind {
        case .apple, .developer: return .primary
        case .noDeveloper, .unsigned: return .red
        }
    }

    /// All'AI vanno prima i fatti calcolati qui (firma, proprietario, cartella), poi i dati scritti
    /// nell'elemento, che chi l'ha creato può aver scelto apposta per ingannare.
    private func ask(_ item: StartupItem) {
        let finding = SecurityAudit.startupFinding(for: item, signature: model.details[item.id]?.signature)
        ExplainCenter.shared.ask(SecurityAudit.sanitizeForAI(item.label, limit: 120),
                                 context: SecurityAudit.aiContext(for: finding))
    }
}
