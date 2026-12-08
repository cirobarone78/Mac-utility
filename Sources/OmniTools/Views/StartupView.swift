import SwiftUI
import UtilityCore

/// Quello che si calcola in secondo piano per ogni elemento: lo script eseguito (se c'è) e la firma.
private struct StartupDetail: Sendable {
    let target: String?
    let signature: CodeSignature?
}

private enum StartupInspector {
    static func inspect(_ items: [StartupItem]) -> [URL: StartupDetail] {
        var out: [URL: StartupDetail] = [:]
        for item in items {
            out[item.id] = StartupDetail(target: item.target, signature: SecurityAudit.startupSignature(of: item))
        }
        return out
    }
}

struct StartupView: View {
    @State private var items: [StartupItem] = []
    @State private var selection = Set<StartupItem.ID>()
    @State private var details: [URL: StartupDetail] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ModuleHeader(module: .startup, subtitle: "Programmi che partono da soli. Per ora solo consultazione.")
            Table(items, selection: $selection) {
                TableColumn("Nome") { Text($0.label).lineLimit(1) }
                TableColumn("Programma") { i in
                    Text(details[i.id]?.target ?? i.program ?? "–").lineLimit(1).truncationMode(.middle)
                        .help(i.commandLine(limit: 400))
                }
                TableColumn("Tipo") { Text($0.scope.rawValue) }.width(140)
                TableColumn("Firma") { i in
                    Text(signatureLabel(i)).lineLimit(1).foregroundStyle(signatureColor(i))
                }
                .width(170)
                TableColumn("Stato") { i in
                    Text(i.disabled ? "Disattivato" : i.runAtLoad ? "All'avvio" : "Su richiesta")
                        .foregroundStyle(i.disabled ? .secondary : .primary)
                }
                .width(100)
            }
            .contextMenu(forSelectionType: StartupItem.ID.self) { ids in
                if let id = ids.first, let item = items.first(where: { $0.id == id }) {
                    Button("Chiedi all'AI cos'è", systemImage: "sparkles") { ask(item) }
                    Button("Mostra nel Finder") { Finder.reveal(id) }
                }
            }
            if let item = selected {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.label).font(.callout.bold()).lineLimit(1)
                    Text("Comando: " + item.commandLine(limit: 200))
                        .font(.caption.monospaced()).lineLimit(3).textSelection(.enabled)
                    if let target = details[item.id]?.target {
                        Text("Script eseguito: " + target)
                            .font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                    }
                    Text(stateText(item)).font(.caption).foregroundStyle(.secondary)
                    Text("Firma: " + signatureLabel(item)).font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16).padding(.top, 10)
            }
            Text("Gli elementi di accesso delle app si gestiscono anche da Impostazioni di Sistema › Generali › Elementi login.")
                .font(.callout).foregroundStyle(.secondary).padding(16)
        }
        .task { await load() }
    }

    private var selected: StartupItem? {
        guard selection.count == 1, let id = selection.first else { return nil }
        return items.first { $0.id == id }
    }

    /// Elenco e firme si leggono in secondo piano: controllare una firma può richiedere qualche secondo.
    @MainActor
    private func load() async {
        let list = await Task.detached { StartupItems.list() }.value
        items = list
        let found = await Task.detached { StartupInspector.inspect(list) }.value
        details = found
    }

    /// Stato reale: quello che dice macOS (launchctl), non solo il file.
    private func stateText(_ item: StartupItem) -> String {
        var text = "Stato reale: " + (item.disabled ? "disattivato" : item.runAtLoad ? "attivo, parte all'avvio" : "attivo, parte su richiesta")
        if item.disabled != item.plistDisabled {
            text += item.disabled ? " (lo ha disattivato macOS; nel file risulta attivo)"
                                  : " (lo ha riattivato macOS; nel file risulta disattivato)"
        }
        return text + "."
    }

    private func signatureLabel(_ item: StartupItem) -> String {
        guard let detail = details[item.id] else { return "…" }
        guard let signature = detail.signature else { return "–" }
        if item.isInterpreter && detail.target == nil { return "comandi senza script" }
        if detail.target != nil && signature.kind == .unsigned { return "script (non firmato)" }
        return signature.shortLabel
    }

    private func signatureColor(_ item: StartupItem) -> Color {
        guard let detail = details[item.id], let signature = detail.signature else { return .secondary }
        if item.isInterpreter && (detail.target == nil || signature.kind == .unsigned) { return .orange }
        switch signature.kind {
        case .apple, .developer: return .primary
        case .noDeveloper, .unsigned: return .red
        }
    }

    /// All'AI vanno prima i fatti calcolati qui (firma, proprietario, cartella), poi i dati scritti
    /// nell'elemento, che chi l'ha creato può aver scelto apposta per ingannare.
    @MainActor
    private func ask(_ item: StartupItem) {
        let finding = SecurityAudit.startupFinding(for: item, signature: details[item.id]?.signature)
        ExplainCenter.shared.ask(SecurityAudit.sanitizeForAI(item.label, limit: 120),
                                 context: SecurityAudit.aiContext(for: finding))
    }
}
