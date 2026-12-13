import SwiftUI
import AppKit
import UtilityCore

@MainActor
final class DevToolsModel: ObservableObject {
    @Published var items: [DevItem] = []
    @Published var selected: Set<String> = []
    @Published var space: DevSpace?
    @Published var scanning = false
    @Published var removing = false
    @Published var status = ""
    @Published var message: String?
    @Published var lastOperationID: String?
    @Published var scanned = false
    /// Comandi che OmniTools non esegue: li lancia l'utente nel Terminale.
    @Published var terminalCommands: [String] = []
    @Published var terminalError: String?

    var selectedItems: [DevItem] { items.filter { selected.contains($0.id) } }
    var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.bytes } }
    var reversibleBytes: Int64 { selectedItems.filter(\.reversible).reduce(0) { $0 + $1.bytes } }
    var terminalBytes: Int64 { selectedItems.filter { $0.terminalCommand != nil }.reduce(0) { $0 + $1.bytes } }
    var irreversibleBytes: Int64 { selectedBytes - reversibleBytes - terminalBytes }

    func groupItems(_ g: DevItem.Group) -> [DevItem] { items.filter { $0.group == g } }

    func scan() {
        scanning = true
        message = nil
        let box = WeakRef(self)
        Task {
            async let found = Self.find { msg in Task { @MainActor in box.value?.status = msg } }
            async let disk = Self.readSpace()
            items = await found
            space = await disk
            // Preselezionati solo i proposti (mai i modelli di intelligenza artificiale).
            selected = Set(items.filter(\.suggested).map(\.id))
            scanning = false
            scanned = true
        }
    }

    nonisolated static func find(progress: @escaping @Sendable (String) -> Void) async -> [DevItem] {
        DevTools.scan(progress: progress, isCancelled: { Task.isCancelled })
    }

    nonisolated static func readSpace() async -> DevSpace { DevTools.space() }

    /// Motivo per non procedere adesso (programmi aperti che usano questi file).
    func blocker() -> String? {
        let groups = Set(selectedItems.map(\.group))
        if groups.contains(.android) || groups.contains(.androidImages), DevTools.emulatorRunning() {
            return L("Un emulatore Android è acceso: chiudilo prima.")
        }
        if groups.contains(.projects) || groups.contains(.android) || groups.contains(.androidImages)
            || groups.contains(.androidSDK),
           !NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.android.studio").isEmpty {
            return L("Android Studio è aperto: chiudilo prima (una build in corso si interromperebbe).")
        }
        if groups.contains(.projects) || groups.contains(.deviceSupport) || groups.contains(.xcode),
           !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dt.Xcode").isEmpty {
            return L("Xcode è aperto: chiudilo prima.")
        }
        return nil
    }

    func remove(policy: SafetyPolicy) {
        let chosen = selectedItems
        terminalCommands = []
        terminalError = nil
        removing = true
        status = L("Tolgo \(chosen.count) elementi…")
        let before = space?.free ?? 0
        Task {
            let r = await Self.run(chosen, policy: policy)
            let after = await Self.readSpace()
            lastOperationID = r.trash.operationID
            var parts: [String] = []
            if r.commandItems > 0 {
                let commandSize = Bytes.format(r.commandBytes)
                parts.append(L("Tolti \(r.commandItems) elementi con i comandi ufficiali (\(commandSize), si riscaricano)."))
            }
            if !r.trash.moved.isEmpty {
                let trashSize = Bytes.format(r.trash.bytes)
                parts.append(L("\(r.trash.moved.count) elementi nel Cestino (\(trashSize)): si liberano quando lo svuoti."))
            }
            if !r.trash.skipped.isEmpty {
                parts.append(L("Saltati \(r.trash.skipped.count): ") + r.trash.skipped.prefix(3).map { "\($0.url.lastPathComponent) (\($0.reason))" }.joined(separator: "; ") + ".")
            }
            if !r.failures.isEmpty { parts.append(L("Non riusciti: ") + r.failures.prefix(3).joined(separator: "; ")) }
            if !r.terminalCommands.isEmpty {
                parts.append(r.terminalCommands.count == 1 ? L("Resta 1 comando da eseguire nel Terminale.")
                             : L("Restano \(r.terminalCommands.count) comandi da eseguire nel Terminale."))
            }
            terminalCommands = r.terminalCommands
            let freed = after.free - before
            if freed > 0 {
                let freedSize = Bytes.format(freed)
                parts.append(L("Spazio liberato subito: \(freedSize)."))
            }
            let summary = parts.joined(separator: " ")
            space = after
            removing = false
            scan()
            // La nuova analisi azzera il messaggio: il riepilogo si rimette dopo, così resta visibile.
            message = summary
        }
    }

    nonisolated static func run(_ items: [DevItem], policy: SafetyPolicy) async -> DevTools.Result {
        DevTools.remove(items, policy: policy)
    }

    func restoreLast() {
        guard let id = lastOperationID else { return }
        message = Restore.run(id)
        lastOperationID = nil
        scan()
    }

    /// Il testo AppleScript che fa eseguire i comandi al Terminale (con «\» e «"» protetti).
    static func terminalScript(_ commands: [String]) -> String {
        // Niente a capo o caratteri di controllo: ogni comando resta su una riga.
        let clean = commands.map { command in
            String(String.UnicodeScalarView(command.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }))
        }
        .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let joined = clean.joined(separator: " && ")
        let escaped = joined.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "tell application \"Terminal\"\nactivate\ndo script \"\(escaped)\"\nend tell"
    }

    /// Apre il Terminale e gli fa eseguire i comandi rimasti: girano con i permessi del Terminale,
    /// non con quelli di OmniTools.
    func openInTerminal() {
        let commands = terminalCommands
        guard !commands.isEmpty else { return }
        var error: NSDictionary?
        let script = NSAppleScript(source: Self.terminalScript(commands))
        script?.executeAndReturnError(&error)
        if script == nil || error != nil {
            // Es. permesso di Automazione negato: il comando si può comunque copiare e incollare.
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(commands.joined(separator: " && "), forType: .string)
            terminalError = L("Non è stato possibile aprire il Terminale (Impostazioni di Sistema › Privacy e sicurezza › Automazione). Il comando è stato copiato: incollalo tu nel Terminale.")
        } else {
            terminalError = nil
            terminalCommands = []
            message = (message.map { $0 + " " } ?? "") + L("Comando inviato al Terminale: al termine premi «Analizza di nuovo».")
        }
    }
}

struct DevToolsView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject private var model = ModelStore.shared.devtools
    @State private var confirming = false
    @State private var blocked: String?

    var body: some View {
        ModulePage(.devtools,
                   subtitle: L("Simulatori, emulatori, SDK, versioni di Node, Python e Rust, Docker, modelli AI e cartelle di build: dove va lo spazio di chi sviluppa app.")) {
            Button(model.scanned ? L("Analizza di nuovo") : L("Analizza")) { model.scan() }
                .buttonStyle(.borderedProminent).disabled(model.scanning || model.removing)
            if !model.selected.isEmpty {
                Button("Togli \(model.selected.count) elementi (\(Bytes.format(model.selectedBytes)))") {
                    if let b = model.blocker() { blocked = b } else { confirming = true }
                }
                .disabled(model.scanning || model.removing)
            }
            Spacer()
        } content: {
          VStack(alignment: .leading, spacing: 0) {
            if let s = model.space { spaceBar(s) }

            if let m = model.message {
                HStack(alignment: .top) {
                    Text(m).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if model.lastOperationID != nil { Button("Ripristina ciò che è nel Cestino") { model.restoreLast() } }
                }
                .padding(10).background(Brand.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 20).padding(.bottom, 8)
            }

            if !model.terminalCommands.isEmpty {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Il comando viene eseguito dal Terminale, non da OmniTools").font(.callout.bold())
                        Text(model.terminalCommands.joined(separator: "\n")).font(.caption.monospaced())
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        if let e = model.terminalError {
                            Text(e).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer()
                    Button("Apri nel Terminale") { model.openInTerminal() }
                }
                .padding(10).background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 20).padding(.bottom, 8)
            }

            if model.scanning || model.removing {
                ProgressView(model.status.isEmpty ? L("Analisi in corso…") : model.status)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !model.scanned {
                EmptyStateCard(symbol: Module.devtools.icon, color: .dsTeal,
                               title: Text("Premi «Analizza»"),
                               detail: Text("Richiede qualche minuto. Non tocca nulla finché non confermi."),
                               highlights: [
                                   EmptyStateHighlight("hammer", title: Text("Cosa controlla"),
                                                       text: Text("Simulatori, SDK, versioni di Node, Python e Rust, Docker, modelli AI e cartelle di build.")),
                                   EmptyStateHighlight("externaldrive", title: Text("Come funziona"),
                                                       text: Text("Ogni voce mostra quanto spazio libera: scegli tu cosa togliere.")),
                                   EmptyStateHighlight("clock", title: Text("Quanto dura"),
                                                       text: Text("Qualche minuto, dipende da quanto materiale c'è."))
                               ]) {
                    Button("Analizza") { model.scan() }
                        .buttonStyle(.borderedProminent).disabled(model.scanning || model.removing)
                }
            } else if model.items.isEmpty {
                EmptyStateCard(symbol: "checkmark.circle", color: .dsTeal, title: Text("Niente da togliere"))
            } else {
                List {
                    ForEach(DevItem.Group.allCases, id: \.self) { g in
                        let list = model.groupItems(g)
                        if !list.isEmpty { section(g, list) }
                    }
                }
            }
          }
        }
        .confirmationDialog("Togliere \(model.selected.count) elementi (\(Bytes.format(model.selectedBytes)))?",
                            isPresented: $confirming, titleVisibility: .visible) {
            Button("Togli", role: .destructive) { model.remove(policy: state.policy) }
        } message: {
            Text(confirmText())
        }
        .alert("Prima chiudi un programma", isPresented: Binding(get: { blocked != nil }, set: { if !$0 { blocked = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(blocked ?? "")
        }
    }

    private func confirmText() -> String {
        var lines: [String] = []
        let viaTerminal = model.selectedItems.filter { $0.terminalCommand != nil }
        let irreversible = model.selectedItems.filter { !$0.reversible && $0.terminalCommand == nil }
        let reversible = model.selectedItems.filter(\.reversible)
        if !irreversible.isEmpty {
            let size = Bytes.format(model.irreversibleBytes)
            lines.append(L("Con i comandi ufficiali, NON ripristinabili ma si riscaricano o si ricreano (\(size)):"))
            lines += irreversible.prefix(20).map { "• \($0.group.title): \($0.title) (\(Bytes.format($0.bytes)))" }
            if irreversible.count > 20 { lines.append(L("…e altri \(irreversible.count - 20)")) }
        }
        if !reversible.isEmpty {
            let size = Bytes.format(model.reversibleBytes)
            lines.append((lines.isEmpty ? "" : "\n") + L("Nel Cestino, ripristinabili (\(size)):"))
            lines += reversible.prefix(20).map { "• \($0.group.title): \($0.title) (\(Bytes.format($0.bytes)))" }
            if reversible.count > 20 { lines.append(L("…e altri \(reversible.count - 20)")) }
        }
        if !viaTerminal.isEmpty {
            let size = Bytes.format(model.terminalBytes)
            lines.append((lines.isEmpty ? "" : "\n") + L("Da eseguire nel Terminale (OmniTools prepara il comando, non lo esegue; stima \(size)):"))
            lines += viaTerminal.prefix(10).map { "• \($0.title): \($0.terminalCommand ?? "")" }
            if viaTerminal.count > 10 { lines.append(L("…e altri \(viaTerminal.count - 10)")) }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Spazio

    private func spaceBar(_ s: DevSpace) -> some View {
        HStack(spacing: 24) {
            tile(L("Libero adesso"), Bytes.format(s.free), "internaldrive")
            tile(L("Nel Cestino"), Bytes.format(s.trash), "trash")
            if s.localSnapshots > 0 { tile(L("Istantanee locali"), "\(s.localSnapshots)", "clock.arrow.circlepath") }
            if s.trash > 1_000_000_000 {
                Button("Apri il Cestino") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: NSHomeDirectory() + "/.Trash"))
                }
                .help("Lo spazio dei file nel Cestino torna libero solo quando lo svuoti.")
            }
            Spacer()
        }
        .padding(.horizontal, 20).padding(.bottom, 10)
    }

    private func tile(_ title: String, _ value: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: icon).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.bold().monospacedDigit())
        }
    }

    // MARK: - Elenco

    private func section(_ g: DevItem.Group, _ list: [DevItem]) -> some View {
        let total = list.reduce(0) { $0 + $1.bytes }
        return Section {
            Text(g.explanation).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(list) { item in row(item) }
        } header: {
            HStack {
                Toggle(isOn: Binding(
                    get: { list.allSatisfy { model.selected.contains($0.id) } },
                    set: { on in
                        let ids = list.map(\.id)
                        if on { model.selected.formUnion(ids) } else { model.selected.subtract(ids) }
                    })) {
                    Text(g.title).font(.callout.bold())
                }
                Spacer()
                Text(Bytes.format(total)).font(.caption.monospacedDigit())
            }
        }
    }

    /// Spunta (selezione invariata) + riga standard: nome, modo di rimozione accanto al nome,
    /// cosa è e quando è stato usato, spazio a destra; percorso dietro il chevron se va nel Cestino.
    private func row(_ item: DevItem) -> some View {
        HStack(alignment: .top, spacing: DS.s2) {
            Toggle("", isOn: Binding(get: { model.selected.contains(item.id) },
                                     set: { if $0 { model.selected.insert(item.id) } else { model.selected.remove(item.id) } }))
                .labelsHidden()
                .padding(.top, DS.s2 + 8)
            ResultRow(title: item.title,
                      badges: badges(item),
                      reason: item.detail + " · " + usage(item.lastUsed),
                      metric: Bytes.format(item.bytes),
                      path: trashPath(item),
                      fallbackSymbol: "hammer",
                      accent: .dsTeal,
                      askAI: {
                          ExplainCenter.shared.ask(item.title, context: "Strumento di sviluppo sul Mac (\(item.group.rawValue)). \(item.detail). Occupa \(Bytes.format(item.bytes)).")
                      })
        }
    }

    /// Le etichette di prima: come si toglie (Cestino, Terminale, riscaricabile) e perché non è proposto.
    private func badges(_ item: DevItem) -> [(text: String, color: Color)] {
        var out: [(text: String, color: Color)] = []
        if item.reversible {
            out.append((text: L("Cestino · ripristinabile"), color: Brand.accent))
        } else if item.terminalCommand != nil {
            out.append((text: L("si esegue nel Terminale"), color: Color.blue))
        } else {
            out.append((text: L("si riscarica · non ripristinabile"), color: Color.orange))
        }
        if let k = item.keepReason { out.append((text: k, color: Color.secondary)) }
        return out
    }

    /// Il primo file che andrebbe nel Cestino (come il vecchio «Mostra nel Finder»); nil per comandi e Terminale.
    private func trashPath(_ item: DevItem) -> String? {
        if case .trash(let urls) = item.removal, let first = urls.first { return first.path }
        return nil
    }

    private func usage(_ d: Date?) -> String {
        guard let d else { return L("ultimo uso sconosciuto") }
        let days = Int(Date().timeIntervalSince(d) / 86_400)
        switch days {
        case ..<1: return L("usato oggi")
        case 1: return L("usato ieri")
        case ..<60: return L("usato \(days) giorni fa")
        default: return L("non usato da \(days / 30) mesi")
        }
    }
}
