import SwiftUI
import AppKit
import UtilityCore

/// Tutto quello che «Analizza tutto» raccoglie, in secondo piano.
struct GuardianAnalysis: Sendable {
    var items: [GuardianItem] = []
    var taps: [GuardianTap] = []
    var needsFullDiskAccess = false
    var certificates: [GuardianCertificate] = []
    var network = GuardianNetworkReport()
    var processes: [GuardianProcess] = []
    var apps: [GuardianApp] = []
}

@MainActor
final class GuardianModel: ObservableObject {
    static let shared = GuardianModel()

    enum Tab: String, CaseIterable, Identifiable {
        case alerts = "Avvisi recenti"
        case persistence = "Persistenza"
        case keyboard = "Tastiera"
        case certificates = "Certificati"
        case network = "Rete"
        case processes = "Processi"
        var id: String { rawValue }

        /// Nome mostrato (tradotto); il rawValue resta l'identificativo.
        var title: String {
            switch self {
            case .alerts: L("Avvisi recenti")
            case .persistence: L("Persistenza")
            case .keyboard: L("Tastiera")
            case .certificates: L("Certificati")
            case .network: L("Rete")
            case .processes: L("Processi")
            }
        }
    }

    @Published var tab: Tab = .alerts
    @Published var analysis = GuardianAnalysis()
    @Published var baseline: GuardianBaseline?
    @Published private(set) var diff = GuardianDiff()
    @Published private(set) var addedKeys = Set<String>()
    @Published private(set) var changedKeys = Set<String>()
    @Published var running = false
    @Published var done = false
    @Published var status = ""
    /// «Solo quelli da guardare»: nasconde ciò che è a posto.
    @Published var onlyNotable = true
    @Published var message: String?
    @Published var lastOperationID: String?
    @Published var working = false

    init() {
        baseline = GuardianBaseline.load()
    }

    // MARK: Analisi

    func analyze() {
        guard !running else { return }
        running = true
        message = nil
        status = ""
        let box = WeakRef(self)
        Task {
            let result = await Self.collect { text in Task { @MainActor in box.value?.status = text } }
            analysis = result
            running = false
            done = true
            refreshDiff()
        }
    }

    /// Solo lettura: non modifica nulla sul Mac.
    nonisolated static func collect(progress: @escaping @Sendable (String) -> Void) async -> GuardianAnalysis {
        var result = GuardianAnalysis()
        result.items = Guardian.inventory(progress: progress, isCancelled: { Task.isCancelled })
        progress(L("Programmi che leggono la tastiera…"))
        let privacy = PrivacyPermissions.list()
        result.needsFullDiskAccess = privacy.needsFullDiskAccess
        result.taps = Guardian.eventTaps(grants: privacy.grants)
        progress(L("Certificati aggiunti…"))
        result.certificates = Guardian.addedCertificates()
        progress(L("Proxy, server dei nomi e file hosts…"))
        result.network = Guardian.network()
        progress(L("Programmi in esecuzione…"))
        result.processes = Guardian.processes(progress: progress, isCancelled: { Task.isCancelled })
        progress(L("App senza quarantena…"))
        result.apps = Guardian.unquarantinedApps(isCancelled: { Task.isCancelled })
        return result
    }

    // MARK: Linea di base

    private func refreshDiff() {
        guard done, let baseline else {
            diff = GuardianDiff()
            addedKeys = []
            changedKeys = []
            return
        }
        let fresh = Guardian.compare(analysis.items, with: baseline)
        diff = fresh
        addedKeys = Set(fresh.added.map(\.key))
        changedKeys = Set(fresh.changed.map(\.key))
    }

    private func store(_ updated: GuardianBaseline) -> Bool {
        do {
            try updated.save()
            baseline = updated
            refreshDiff()
            return true
        } catch {
            message = L("Non è stato possibile salvare la linea di base: \(error.localizedDescription)")
            return false
        }
    }

    /// «Salva come normale»: da ora ciò che c'è adesso è considerato normale.
    func saveBaseline() {
        guard done else { return }
        let suspicious = analysis.items.filter { $0.level == .suspicious }.count
        guard store(GuardianBaseline(items: analysis.items)) else { return }
        var text = L("Linea di base salvata: \(analysis.items.count) elementi considerati normali. Da ora ti avviso di ciò che si aggiunge, cambia o sparisce.")
        if suspicious > 0 {
            text += " " + L("Attenzione: tra questi ci sono \(suspicious) elementi segnati come sospetti. Guardali comunque: averli salvati non li rende sicuri.")
        }
        message = text
    }

    /// «Accetta come normale» / «Va bene» per una sola voce. Restituisce false se non c'è ancora una linea di base.
    @discardableResult
    func accept(_ item: GuardianItem) -> Bool {
        guard var updated = baseline else {
            message = L("Non c'è ancora una linea di base. Premi «Analizza tutto» e poi «Salva come normale»: così OmniTools sa com'è il tuo Mac oggi.")
            return false
        }
        updated.accept(item)
        return store(updated)
    }

    /// Toglie dalla linea di base un elemento che non c'è più sul Mac.
    func forget(_ entry: GuardianBaseline.Entry) {
        guard var updated = baseline else { return }
        updated.forget(entry.key)
        _ = store(updated)
    }

    // MARK: Disattivare

    func disable(_ item: GuardianItem) {
        guard !working else { return }
        working = true
        message = nil
        let policy = AppState.shared.policy
        Task {
            let result = await Self.performDisable(item, policy: policy)
            message = result.message
            lastOperationID = result.operationID
            if result.ok {
                analysis.items.removeAll { $0.key == item.key }
                refreshDiff()
                GuardianService.shared.dismiss(key: item.key)
            }
            working = false
        }
    }

    /// Fuori dal filo principale: la richiesta della password può restare aperta a lungo.
    nonisolated static func performDisable(_ item: GuardianItem, policy: SafetyPolicy) async -> Guardian.DisableResult {
        Guardian.disable(item, policy: policy)
    }

    func restoreLast() {
        guard let id = lastOperationID else { return }
        let text = Restore.run(id) ?? L("Operazione già ripristinata o non più disponibile.")
        message = text + " " + L("Riavvia il Mac (o esci e rientra) perché il programma riparta.")
        lastOperationID = nil
    }

    // MARK: Conteggi

    func visible<T>(_ list: [T], level: (T) -> GuardianLevel) -> [T] {
        onlyNotable ? list.filter { level($0) > .ok } : list
    }

    var visibleItems: [GuardianItem] {
        guard onlyNotable else { return analysis.items }
        return analysis.items.filter { $0.level > .ok || addedKeys.contains($0.key) || changedKeys.contains($0.key) }
    }

    /// Quante voci «da guardare» ci sono in una scheda (per il numero accanto al nome).
    func notableCount(_ tab: Tab, events: Int) -> Int {
        switch tab {
        case .alerts: events + diff.added.count + diff.changed.count + diff.removed.count
        case .persistence: analysis.items.filter { $0.level > .info }.count
        case .keyboard: analysis.taps.filter { $0.level > .info }.count
        case .certificates: analysis.certificates.filter { $0.level > .info }.count
        case .network: analysis.network.notes.filter { $0.level > .info }.count
        case .processes: analysis.processes.filter { $0.level > .info }.count + analysis.apps.filter { $0.level > .info }.count
        }
    }
}

/// Una riga della Sorveglianza: giudizio, titolo, spiegazione, percorso e (a destra) i pulsanti.
private struct GuardianRow<Actions: View>: View {
    let note: GuardianNote
    let tag: String?
    let caption: String?
    let actions: () -> Actions

    init(note: GuardianNote, tag: String? = nil, caption: String? = nil,
         @ViewBuilder actions: @escaping () -> Actions) {
        self.note = note
        self.tag = tag
        self.caption = caption
        self.actions = actions
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Badge(text: note.level.label, color: GuardianView.color(note.level))
                .frame(width: 80, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(note.title).lineLimit(2)
                    if let tag { Badge(text: tag, color: .purple) }
                }
                if let caption {
                    Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Text(note.detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let path = note.path {
                    Text(path).font(.caption2.monospaced()).foregroundStyle(.tertiary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                actions()
                Menu {
                    menuItems
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Mostra nel Finder, chiedi all'AI cos'è")
            }
        }
        .contextMenu { menuItems }
    }

    @ViewBuilder
    private var menuItems: some View {
        Button("Chiedi all'AI cos'è", systemImage: "sparkles") {
            // Prima i fatti calcolati in locale, poi i dati scelti da chi ha creato l'elemento (tra <<< e >>>):
            // i nomi possono essere ingannevoli, e l'AI viene avvisata.
            ExplainCenter.shared.ask(note.aiSubject, context: note.aiContext)
        }
        if let path = note.path {
            Button("Mostra nel Finder", systemImage: "folder") { Finder.reveal(URL(fileURLWithPath: path)) }
        }
    }
}

private extension GuardianRow where Actions == EmptyView {
    /// Riga senza pulsanti propri (resta il menu con «Chiedi all'AI» e «Mostra nel Finder»).
    init(note: GuardianNote, caption: String? = nil) {
        self.init(note: note, tag: nil, caption: caption, actions: { EmptyView() })
    }
}

struct GuardianView: View {
    @ObservedObject private var model = GuardianModel.shared
    @ObservedObject private var service = GuardianService.shared
    @State private var disabling: GuardianItem?

    /// Icona della sezione (la stessa da usare nella barra laterale).
    static let icon = "binoculars"

    var body: some View {
        ModulePage(.guardian,
                   subtitle: L("Tiene d'occhio ciò che parte da solo sul Mac e ti avvisa quando si aggiunge qualcosa: programmi all'avvio, chi legge la tastiera, certificati, rete, processi.")) {
            controls
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: DS.s2) {
                    Image(systemName: "info.circle").foregroundStyle(accent).accessibilityHidden(true)
                    Text(Guardian.limitsText)
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(DS.s3)
                .omniCard(accent: accent)
                .padding(.horizontal, 20).padding(.bottom, 8)
                if let message = model.message {
                    HStack(alignment: .top) {
                        Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if model.lastOperationID != nil {
                            Button("Ripristina") { model.restoreLast() }
                        }
                        Button("Chiudi") { model.message = nil }
                    }
                    .padding(DS.s3)
                    .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous))
                    .padding(.horizontal, 20).padding(.bottom, 8)
                }
                Picker("Sezione", selection: $model.tab) {
                    ForEach(GuardianModel.Tab.allCases) { tab in
                        Text(tabLabel(tab)).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 20).padding(.bottom, 8)

                if model.running {
                    ProgressView(model.status.isEmpty ? L("Analisi in corso…") : model.status)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    content
                }
            }
        }
        .confirmationDialog("Disattivare questo programma?",
                            isPresented: Binding(get: { disabling != nil }, set: { if !$0 { disabling = nil } }),
                            titleVisibility: .visible, presenting: disabling) { item in
            Button("Disattiva «\(item.label ?? item.name)»", role: .destructive) { model.disable(item) }
        } message: { item in
            Text(disableWarning(item))
        }
    }

    // MARK: Intestazione e comandi

    /// Colore del gruppo (Protezione): lo stesso della testata.
    private var accent: Color { Module.guardian.group.map { SidebarGroup($0).color } ?? Brand.accent }

    /// Riga dei comandi: va nello spazio `toolbar` di ModulePage, che dà già spaziatura e margini.
    @ViewBuilder
    private var controls: some View {
        Button(model.done ? L("Ripeti l'analisi") : L("Analizza tutto")) { model.analyze() }
            .buttonStyle(.borderedProminent).disabled(model.running)
        Button("Salva come normale (linea di base)") { model.saveBaseline() }
            .disabled(!model.done || model.running)
            .help("Da ora ciò che c'è adesso è considerato normale: ti avviso solo di ciò che cambia.")
        Toggle("Solo quelli da guardare", isOn: $model.onlyNotable)
        Spacer()
        if model.working { ProgressView().controlSize(.small) }
        Toggle("Sorveglianza in tempo reale", isOn: $service.enabled)
            .toggleStyle(.switch)
            .help("Avvisa con una notifica appena un programma si aggiunge all'avvio.")
    }

    private func tabLabel(_ tab: GuardianModel.Tab) -> String {
        let count = model.notableCount(tab, events: service.events.count)
        return count > 0 ? "\(tab.title) (\(count))" : tab.title
    }

    private func disableWarning(_ item: GuardianItem) -> String {
        var text = L("Il programma viene fermato e il suo file di avvio viene spostato nel Cestino: non partirà più da solo. Il programma in sé non viene cancellato.")
        text += "\n\n" + L("Si torna indietro da Cronologia › Ripristina; dopo il ripristino serve un riavvio del Mac perché riparta.")
        if item.kind == .launchDaemon {
            text += "\n\n" + L("È un servizio di sistema: macOS chiederà la password di amministratore (anche due volte: per fermarlo e per spostare il file).")
        } else if item.kind == .launchAgentAll {
            text += "\n\n" + L("Vale per tutti gli utenti: il Finder può chiedere la password di amministratore per spostare il file.")
        }
        return text
    }

    static func color(_ level: GuardianLevel) -> Color {
        switch level {
        case .ok: .dsGreen
        case .info: .dsBlue
        case .warning: .dsOrange
        case .suspicious: .red
        }
    }

    // MARK: Contenuto

    @ViewBuilder
    private var content: some View {
        switch model.tab {
        case .alerts: alertsList
        case .persistence: analyzed { persistenceList }
        case .keyboard: analyzed { keyboardList }
        case .certificates: analyzed { certificatesList }
        case .network: analyzed { networkList }
        case .processes: analyzed { processesList }
        }
    }

    /// Le schede che hanno bisogno dell'analisi mostrano un invito finché non è stata fatta.
    @ViewBuilder
    private func analyzed<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if model.done {
            content()
        } else {
            EmptyStateCard(symbol: Self.icon, color: accent,
                           title: Text("Premi «Analizza tutto»"),
                           detail: Text("Richiede circa un minuto. Guarda soltanto: non modifica nulla."),
                           highlights: [
                               EmptyStateHighlight("eye", title: Text("Cosa controlla"),
                                                   text: Text("Ciò che parte da solo sul Mac: programmi all'avvio, chi legge la tastiera, certificati, rete e processi.")),
                               EmptyStateHighlight("checkmark.seal", title: Text("Come funziona"),
                                                   text: Text("Con «Salva come normale» fissi la situazione di adesso: da lì in poi ti segnala solo ciò che cambia.")),
                               EmptyStateHighlight("bell", title: Text("Da sapere"),
                                                   text: Text("La sorveglianza in tempo reale è spenta finché non la accendi tu: quando è attiva, ti avvisa con una notifica."))
                           ]) {
                Button("Analizza tutto") { model.analyze() }
                    .buttonStyle(.borderedProminent).disabled(model.running)
            }
        }
    }

    private func nothing(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary)
    }

    private func time(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    // MARK: Avvisi recenti

    private var alertsList: some View {
        List {
            Section("Appena successo") {
                if !service.enabled {
                    nothing(L("La sorveglianza in tempo reale è spenta: accendila con l'interruttore in alto per ricevere gli avvisi."))
                } else if service.events.isEmpty {
                    nothing(L("Nessun avviso da quando OmniTools è aperto."))
                }
                ForEach(service.events) { event in eventRow(event) }
                if service.events.count > 1 {
                    Button("Togli tutti gli avvisi dall'elenco") { service.clearEvents() }
                }
            }
            Section("Diverso dalla linea di base") {
                if model.baseline == nil {
                    nothing(L("Non hai ancora salvato una linea di base. Premi «Analizza tutto», guarda cosa c'è e poi «Salva come normale»: da quel momento qui vedi ciò che si aggiunge, cambia o sparisce."))
                } else if !model.done {
                    nothing(model.baseline.map { L("Premi «Analizza tutto» per confrontare il Mac di adesso con la linea di base salvata il \(time($0.saved)).") }
                            ?? L("Premi «Analizza tutto» per confrontare il Mac di adesso con la linea di base."))
                } else if model.diff.isEmpty {
                    nothing(L("Nessuna differenza: tutto è come quando hai salvato la linea di base."))
                }
                ForEach(model.diff.added) { item in itemRow(item) }
                ForEach(model.diff.changed) { item in itemRow(item) }
                ForEach(model.diff.removed) { entry in removedRow(entry) }
            }
            Section("Cosa viene sorvegliato in tempo reale") {
                if service.watched.isEmpty {
                    nothing(L("Niente, in questo momento."))
                } else {
                    Text(service.watched.map { Finder.short(URL(fileURLWithPath: $0)) }.joined(separator: " · "))
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    nothing(L("Attività pianificate, estensioni di sistema ed elementi di login delle app non si possono sorvegliare in tempo reale: li vedi con «Analizza tutto» e nel controllo periodico."))
                        .font(.caption)
                }
            }
        }
    }

    private func eventRow(_ event: GuardianEvent) -> some View {
        let item = event.item
        let caption = "\(time(event.date)) · \(item.kind.title) · " + L("Firma: \(item.signatureLabel)")
        return GuardianRow(note: item.note, tag: event.change.label, caption: caption) {
            Button("Va bene") {
                // Per ciò che è stato tolto basta levare l'avviso; il resto entra nella linea di base.
                if event.change != .removed { model.accept(item) }
                service.dismiss(event)
            }
            .controlSize(.small)
            .help("Lo riconosco: aggiungilo alla linea di base e togli l'avviso.")
            if event.change != .removed, item.canDisable {
                Button("Disattiva…") { disabling = item }.controlSize(.small)
            }
        }
    }

    private func itemTag(_ item: GuardianItem) -> String? {
        if model.addedKeys.contains(item.key) { return L("nuovo") }
        if model.changedKeys.contains(item.key) { return L("modificato") }
        return nil
    }

    private func itemRow(_ item: GuardianItem) -> some View {
        let tag = itemTag(item)
        var caption = L("Firma: \(item.signatureLabel)")
        if let program = item.program, item.kind != .shellFile, item.kind != .cron {
            caption += " · " + L("Programma: \(program)")
        }
        return GuardianRow(note: item.note, tag: tag, caption: caption) {
            if tag != nil {
                Button("Accetta come normale") { model.accept(item) }.controlSize(.small)
            }
            if item.canDisable {
                Button("Disattiva…") { disabling = item }.controlSize(.small)
            }
        }
    }

    private func removedRow(_ entry: GuardianBaseline.Entry) -> some View {
        let kind = GuardianItem.Kind(rawValue: entry.kind)?.title ?? L("Elemento")
        let note = GuardianNote(id: "tolto-" + entry.key, level: .info, title: entry.name,
                                detail: L("C'era quando hai salvato la linea di base (\(time(entry.date))) e ora non c'è più. È normale dopo aver disinstallato un'app."),
                                path: nil, facts: ["Tipo: \(kind).", "Elemento non più presente sul Mac."],
                                raw: ["Nome: \(entry.name)", "Percorso: \(entry.path)"])
        return GuardianRow(note: note, tag: L("tolto"), caption: "\(kind) · \(entry.path)") {
            Button("Va bene") { model.forget(entry) }.controlSize(.small)
        }
    }

    // MARK: Persistenza

    private var persistenceList: some View {
        let items = model.visibleItems
        return List {
            nothing(L("Tutto ciò che può far partire un programma senza che tu lo apra. La maggior parte appartiene ad app che hai installato tu: guarda soprattutto ciò che è segnato «attenzione» o «sospetto» e ciò che non riconosci."))
                .font(.caption)
            if items.isEmpty {
                nothing(model.analysis.items.isEmpty ? L("Nessun elemento trovato.")
                                                     : L("Niente da guardare: i \(model.analysis.items.count) elementi trovati sono a posto."))
            }
            ForEach(GuardianItem.Kind.allCases, id: \.self) { kind in
                let group = items.filter { $0.kind == kind }
                if !group.isEmpty {
                    Section("\(kind.title) (\(group.count))") {
                        ForEach(group) { item in itemRow(item) }
                    }
                }
            }
        }
    }

    // MARK: Tastiera

    private var keyboardList: some View {
        let taps = model.visible(model.analysis.taps) { $0.level }
        return List {
            nothing(L("I programmi che in questo momento ricevono i tasti o i movimenti del mouse prima delle app. Qui compaiono i gestori di scorciatoie e gli strumenti di accessibilità; un programma sconosciuto che legge la tastiera è un possibile «keylogger»."))
                .font(.caption)
            if model.analysis.needsFullDiskAccess {
                nothing(L("Senza «Accesso completo al disco» OmniTools non può leggere quali permessi di Privacy hanno questi programmi."))
                    .font(.caption)
            }
            if taps.isEmpty {
                nothing(model.analysis.taps.isEmpty ? L("Nessun programma sta intercettando tastiera o mouse.")
                                                    : L("Niente da guardare: i \(model.analysis.taps.count) programmi trovati sono a posto."))
            }
            ForEach(taps) { tap in
                GuardianRow(note: tap.note, caption: tapCaption(tap))
            }
            nothing(L("Limite: si vedono solo i programmi che usano il sistema normale di macOS per leggere i tasti. Per i permessi concessi alle app guarda anche la schermata «Privacy»."))
                .font(.caption)
        }
    }

    private func tapCaption(_ tap: GuardianTap) -> String {
        var parts = [tap.keyboard ? L("Legge la tastiera") : L("Solo mouse o eventi di sistema"),
                     tap.active ? L("può anche modificare ciò che scrivi") : L("solo ascolto")]
        if !tap.enabled { parts.append(L("spento in questo momento")) }
        let signature = tap.signature?.shortLabel ?? L("non leggibile")
        parts.append(L("Firma: \(signature)"))
        if !tap.permissions.isEmpty { parts.append(L("Permessi: \(tap.permissions.joined(separator: ", "))")) }
        return parts.joined(separator: " · ")
    }

    // MARK: Certificati

    private var certificatesList: some View {
        let certificates = model.visible(model.analysis.certificates) { $0.level }
        return List {
            nothing(L("I certificati dicono al Mac di quali siti fidarsi. Qui ci sono solo quelli aggiunti dopo, a mano o da un programma: quelli di fabbrica di Apple non compaiono."))
                .font(.caption)
            if certificates.isEmpty {
                nothing(model.analysis.certificates.isEmpty ? L("Nessun certificato aggiunto: il Mac si fida solo di quelli di fabbrica.")
                                                            : L("Niente da guardare tra i \(model.analysis.certificates.count) certificati trovati."))
            }
            ForEach(certificates) { certificate in
                GuardianRow(note: certificate.note, caption: certificateCaption(certificate))
            }
            if !model.analysis.certificates.isEmpty {
                Button("Apri Accesso Portachiavi") {
                    // La posizione dell'app cambia secondo la versione di macOS.
                    let places = ["/System/Library/CoreServices/Applications/Keychain Access.app",
                                  "/System/Applications/Utilities/Keychain Access.app"]
                    if let found = places.first(where: { FileManager.default.fileExists(atPath: $0) }) {
                        NSWorkspace.shared.open(URL(fileURLWithPath: found))
                    }
                }
            }
        }
    }

    private func certificateCaption(_ certificate: GuardianCertificate) -> String {
        var parts = [L("Vale per: \(certificate.domain)")]
        if let expires = certificate.expires {
            let day = expires.formatted(date: .abbreviated, time: .omitted)
            parts.append(expires < Date() ? L("Scaduto il \(day)") : L("Scade il \(day)"))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Rete

    private var networkList: some View {
        let notes = model.visible(model.analysis.network.notes) { $0.level }
        return List {
            nothing(L("Tre modi con cui qualcuno può deviare la tua navigazione: un proxy (il traffico passa da un altro computer), i server dei nomi (traducono i nomi dei siti in indirizzi) e il file «hosts» (assegna a mano un indirizzo a un sito)."))
                .font(.caption)
            if notes.isEmpty {
                nothing(L("Niente da guardare: proxy, server dei nomi e file hosts sono a posto."))
            }
            ForEach(notes) { note in
                GuardianRow(note: note)
            }
        }
    }

    // MARK: Processi

    private var processesList: some View {
        let processes = model.visible(model.analysis.processes) { $0.level }
        let apps = model.visible(model.analysis.apps) { $0.level }
        return List {
            Section("Programmi in esecuzione adesso") {
                if processes.isEmpty {
                    nothing(model.analysis.processes.isEmpty ? L("Nessun programma letto.")
                                                             : L("Niente da guardare: i \(model.analysis.processes.count) programmi in esecuzione sono firmati e stanno al loro posto."))
                }
                ForEach(processes) { process in
                    GuardianRow(note: process.note, caption: processCaption(process))
                }
            }
            Section("App senza quarantena e non autenticate da Apple") {
                nothing(L("Quando scarichi un'app, macOS le mette un contrassegno («quarantena») e la controlla alla prima apertura. Qui ci sono le app nelle cartelle Applicazioni e Download che non hanno il contrassegno e che Apple non ha autenticato."))
                    .font(.caption)
                if apps.isEmpty {
                    nothing(L("Nessuna app da segnalare."))
                }
                ForEach(apps) { app in
                    GuardianRow(note: app.note, caption: L("Firma: \(app.signature.shortLabel)") + (app.origin.map { " · " + L("Scaricata da: \($0)") } ?? ""))
                }
            }
        }
    }

    private func processCaption(_ process: GuardianProcess) -> String {
        let count = process.pids.count == 1 ? L("1 processo") : L("\(process.pids.count) processi")
        let signature = process.signature?.shortLabel ?? (process.deleted ? L("file sparito") : "macOS")
        return "\(count) · " + L("Firma: \(signature)")
    }
}
