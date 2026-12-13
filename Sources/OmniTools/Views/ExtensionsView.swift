import SwiftUI
import AppKit
import UtilityCore

/// Intestazione delle schermate nuove (stesso aspetto di ModuleHeader, ma con titolo e icona espliciti).
struct Wave2Header: View {
    let title: String
    let icon: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 14) {
            IconBadge(symbol: icon, color: Brand.accent, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title2.bold())
                Text(subtitle).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding([.horizontal, .top], 20)
        .padding(.bottom, 8)
    }
}

@MainActor
final class ExtensionsModel: ObservableObject {
    static let shared = ExtensionsModel()

    @Published var items: [ExtensionItem] = []
    @Published var scanning = false
    @Published var scanned = false
    @Published var busy = false
    @Published var status = ""
    @Published var message: String?
    @Published var lastOperationID: String?

    func items(of kind: ExtensionItem.Kind) -> [ExtensionItem] { items.filter { $0.kind == kind } }

    /// - Parameter keepMessage: true dopo un'azione, per lasciare visibile il suo esito.
    func scan(keepMessage: Bool = false) {
        scanning = true
        if !keepMessage { message = nil }
        let box = WeakRef(self)
        Task {
            items = await Self.find { msg in Task { @MainActor in box.value?.status = msg } }
            scanning = false
            scanned = true
        }
    }

    nonisolated static func find(progress: @escaping @Sendable (String) -> Void) async -> [ExtensionItem] {
        Extensions.scan(progress: progress, isCancelled: { Task.isCancelled })
    }

    /// Disattiva o riattiva un'estensione di un'app (reversibile: non cancella nulla).
    func setEnabled(_ enable: Bool, _ item: ExtensionItem) {
        guard let id = item.pluginKitID else { return }
        busy = true
        let name = item.name
        Task {
            let result = await Self.toggle(enable, id: id, name: name)
            message = result.message
            busy = false
            scan(keepMessage: true)
        }
    }

    nonisolated static func toggle(_ enable: Bool, id: String, name: String) async -> Extensions.ActionResult {
        Extensions.setEnabled(enable, id: id, name: name)
    }

    /// Sposta nel Cestino un plugin che sta in una cartella dell'utente (ripristinabile).
    func trash(_ item: ExtensionItem, policy: SafetyPolicy) {
        guard let url = item.trashURL else { return }
        busy = true
        let name = item.name
        Task {
            let bytes = await Self.size(url)
            let report = await Trash.move([DiskItem(url: url, bytes: bytes, isDirectory: true)],
                                          policy: policy, kind: "Estensioni")
            lastOperationID = report.operationID
            if let skipped = report.skipped.first {
                message = L("«\(name)» non è stato spostato: \(skipped.reason).")
            } else {
                message = L("«\(name)» è nel Cestino (\(Bytes.format(report.bytes))). Se qualcosa smette di funzionare, premi «Ripristina».")
            }
            busy = false
            scan(keepMessage: true)
        }
    }

    nonisolated static func size(_ url: URL) async -> Int64 { DiskScanner().size(of: url) }

    func restoreLast() {
        guard let id = lastOperationID else { return }
        message = Restore.run(id)
        lastOperationID = nil
        scan(keepMessage: true)
    }

    /// Apre il browser e copia l'indirizzo della sua pagina delle estensioni (da fuori non si può aprire).
    func openBrowser(bundleID: String, address: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(address, forType: .string)
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
            message = L("Indirizzo copiato: nel browser incollalo nella barra degli indirizzi (⌘V) e premi Invio.")
        } else {
            message = L("Non trovo il browser tra le applicazioni. L'indirizzo «\(address)» è stato copiato: aprilo tu e incollalo nella barra degli indirizzi.")
        }
    }
}

struct ExtensionsView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject private var model = ExtensionsModel.shared
    @State private var toTrash: ExtensionItem?
    @State private var browserHelp: ExtensionItem?
    @State private var filter = ""

    /// Colore del gruppo (Applicazioni): lo stesso della testata.
    private var accent: Color { Module.extensions.group.map { SidebarGroup($0).color } ?? Brand.accent }

    var body: some View {
        ModulePage(.extensions,
                   subtitle: L("I pezzi che altre app hanno aggiunto a Safari, ai browser, al Finder e al sistema: chi li ha messi, se sono attivi, come spegnerli.")) {
            Button(model.scanned ? L("Aggiorna l'elenco") : L("Cerca le estensioni")) { model.scan() }
                .buttonStyle(.borderedProminent).disabled(model.scanning || model.busy)
            TextField("Filtra per nome o app", text: $filter)
                .textFieldStyle(.roundedBorder).frame(maxWidth: 260)
            Spacer()
            if model.scanned { Text("\(model.items.count) trovate").font(.caption).foregroundStyle(.secondary) }
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                if let m = model.message {
                    HStack(alignment: .top) {
                        Text(m).font(.callout).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if model.lastOperationID != nil { Button("Ripristina") { model.restoreLast() } }
                    }
                    .padding(DS.s3)
                    .background(accent.opacity(0.1), in: RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous))
                    .padding(.horizontal, 20).padding(.bottom, 8)
                }

                content
            }
        }
        .onAppear { if !model.scanned && !model.scanning { model.scan() } }
        .confirmationDialog("Spostare nel Cestino?", isPresented: Binding(get: { toTrash != nil }, set: { if !$0 { toTrash = nil } }),
                            titleVisibility: .visible, presenting: toTrash) { item in
            Button("Sposta nel Cestino", role: .destructive) { model.trash(item, policy: state.policy) }
        } message: { item in
            Text("«\(item.name)» (\(item.type)) va nel Cestino. Non viene cancellato: si recupera con «Ripristina» o dal Cestino del Finder.")
        }
        .alert("Si gestisce dal browser", isPresented: Binding(get: { browserHelp != nil }, set: { if !$0 { browserHelp = nil } }),
               presenting: browserHelp) { item in
            if let info = browserInfo(item) {
                Button("Apri \(info.name) e copia l'indirizzo") { model.openBrowser(bundleID: info.bundleID, address: info.address) }
            }
            Button("Chiudi", role: .cancel) {}
        } message: { item in
            Text(browserText(item))
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.scanning && model.items.isEmpty {
            ProgressView(model.status.isEmpty ? L("Cerco le estensioni…") : model.status)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !model.scanned {
            EmptyStateCard(symbol: "puzzlepiece.extension", color: accent,
                           title: Text("Premi «Cerca le estensioni»"),
                           detail: Text("Richiede pochi secondi. Non cambia nulla finché non scegli tu."),
                           highlights: [
                               EmptyStateHighlight("puzzlepiece.extension", title: Text("Cosa controlla"),
                                                   text: Text("I pezzi aggiunti da altre app a Safari, ai browser, al Finder e al sistema, con il nome di chi li ha installati.")),
                               EmptyStateHighlight("hand.raised", title: Text("Decidi tu"),
                                                   text: Text("Non spegne e non toglie nulla finché non scegli tu.")),
                               EmptyStateHighlight("clock", title: Text("Quanto dura"),
                                                   text: Text("Pochi secondi. Poi puoi filtrare l'elenco per nome o per app."))
                           ]) {
                Button("Cerca le estensioni") { model.scan() }
                    .buttonStyle(.borderedProminent).disabled(model.scanning || model.busy)
            }
        } else if model.items.isEmpty {
            EmptyStateCard(symbol: "checkmark.circle", color: .dsGreen,
                           title: Text("Nessuna estensione di terze parti"))
        } else {
            // Nessuna selezione multipla qui: le sezioni diventano riquadri (come Controllo sicurezza).
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DS.s3) {
                    ForEach(ExtensionItem.Kind.allCases, id: \.self) { kind in
                        let list = filtered(model.items(of: kind))
                        if !list.isEmpty { section(kind, list) }
                    }
                }
                .padding(.horizontal, 20).padding(.bottom, 20)
            }
        }
    }

    private func filtered(_ list: [ExtensionItem]) -> [ExtensionItem] {
        let query = filter.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return list }
        return list.filter { $0.name.lowercased().contains(query) || $0.container.lowercased().contains(query) }
    }

    /// Riquadro di una categoria: la spiegazione una volta sola in testa, poi le estensioni.
    private func section(_ kind: ExtensionItem.Kind, _ list: [ExtensionItem]) -> some View {
        ResultSectionCard(icon: kindIcon(kind), title: "\(kindTitle(kind)) (\(list.count))", accent: accent) {
            Text(kind.explanation).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, DS.s2)
            ForEach(list) { item in
                Divider().padding(.leading, 44)
                row(item)
            }
        }
    }

    /// Riga di un'estensione: nome con stato e tipo accanto, contenitore e firma sotto,
    /// percorso e suggerimento dietro «Mostra i dettagli», azione propria sempre visibile.
    private func row(_ item: ExtensionItem) -> some View {
        var badges: [(text: String, color: Color)] = [(text: statusLabel(item.status), color: statusColor(item.status)),
                                                      (text: item.type, color: .secondary)]
        // La firma debole era scritta in arancione: ora è una chip arancione accanto al nome.
        if weakSignature(item) { badges.append((text: item.signature, color: .dsOrange)) }
        var details: [String] = []
        if case .info(let hint) = item.action { details.append(hint) }
        return ResultRow(title: item.name,
                         badges: badges,
                         reason: L("Dentro: \(item.container) · Firma: \(item.signature)"),
                         path: item.path,
                         details: details,
                         fallbackSymbol: kindIcon(item.kind),
                         accent: weakSignature(item) ? .dsOrange : accent) {
            actionButton(item)
                .buttonStyle(.bordered)
                .foregroundStyle(.primary)
        }
    }

    @ViewBuilder
    private func actionButton(_ item: ExtensionItem) -> some View {
        switch item.action {
        case .pluginKit:
            if item.status == .inactive {
                Button("Riattiva") { model.setEnabled(true, item) }.disabled(model.busy)
            } else {
                Button("Disattiva") { model.setEnabled(false, item) }.disabled(model.busy)
                    .help("Non cancella nulla: l'estensione resta nell'app e torna con «Riattiva».")
            }
        case .browser:
            Button("Come si toglie…") { browserHelp = item }
        case .trash:
            Button("Sposta nel Cestino") { toTrash = item }.disabled(model.busy)
        case .info:
            // «Mostra nel Finder» è già tra le azioni della riga (cartella) quando c'è un percorso.
            EmptyView()
        }
    }

    /// Simbolo della categoria (solo decorativo, accanto al titolo della sezione).
    private func kindIcon(_ kind: ExtensionItem.Kind) -> String {
        switch kind {
        case .safari: "safari"
        case .browser: "globe"
        case .system: "gearshape.2"
        case .app: "square.grid.2x2"
        case .quickLook: "eye"
        case .spotlight: "magnifyingglass"
        case .prefPane: "slider.horizontal.3"
        case .audio: "waveform"
        }
    }

    /// Nome della categoria a schermo (il rawValue resta l'identificativo italiano).
    private func kindTitle(_ kind: ExtensionItem.Kind) -> String {
        switch kind {
        case .safari: L("Estensioni di Safari")
        case .browser: L("Estensioni degli altri browser")
        case .system: L("Estensioni di sistema")
        case .app: L("Estensioni delle app (Finder, condivisione, widget)")
        case .quickLook: L("Plugin di Anteprima rapida (QuickLook)")
        case .spotlight: L("Plugin di Spotlight")
        case .prefPane: L("Pannelli delle preferenze")
        case .audio: L("Plugin audio")
        }
    }

    /// Stato a schermo (il rawValue resta l'identificativo italiano).
    private func statusLabel(_ status: ExtensionItem.Status) -> String {
        switch status {
        case .active: L("attiva")
        case .inactive: L("disattivata")
        case .automatic: L("decide macOS")
        case .unknown: L("stato non leggibile")
        }
    }

    private func statusColor(_ status: ExtensionItem.Status) -> Color {
        switch status {
        case .active: return .dsGreen
        case .inactive: return .secondary
        case .automatic: return .dsBlue
        case .unknown: return .secondary
        }
    }

    /// true se la firma non dice chi ha fatto l'estensione.
    private func weakSignature(_ item: ExtensionItem) -> Bool {
        // La firma arriva già tradotta da UtilityCore: si confronta sia con l'italiano sia con la traduzione.
        // Le tre voci inglesi qui devono coincidere con quelle della tabella di UtilityCore (SecurityAudit.shortLabel).
        ["non firmato", "ad-hoc", "senza sviluppatore", L("non firmato"), L("ad-hoc"), L("senza sviluppatore")]
            .contains { item.signature.contains($0) }
    }

    private func browserInfo(_ item: ExtensionItem) -> (name: String, bundleID: String, address: String)? {
        if case .browser(let name, let bundleID, let address) = item.action {
            return (name, bundleID, address)
        }
        return nil
    }

    private func browserText(_ item: ExtensionItem) -> String {
        guard let info = browserInfo(item) else { return "" }
        return L("Le estensioni di \(info.name) si spengono e si tolgono solo da dentro \(info.name): nessun altro programma può farlo, per sicurezza.") + "\n\n"
            + L("1. Apri \(info.name).") + "\n"
            + L("2. Nella barra degli indirizzi scrivi «\(info.address)» e premi Invio (questa pagina non si può aprire da fuori).") + "\n"
            + L("3. Cerca «\(item.name)»: spegni l'interruttore per disattivarla, oppure premi «Rimuovi».")
    }
}
