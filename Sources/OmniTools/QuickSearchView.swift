import SwiftUI
import AppKit
import UtilityCore

/// Apertura della ricerca rapida: dal menu Vista (⌘K) o dal pulsante in cima alla barra laterale.
@MainActor
final class QuickSearchCenter: ObservableObject {
    static let shared = QuickSearchCenter()
    @Published var isShown = false

    func open() {
        isShown = true
        // Finestra chiusa (resta solo l'icona nella barra dei menu): si riapre, poi compare il pannello.
        let hasWindow = NSApp.windows.contains {
            $0.identifier?.rawValue.contains("main") == true && ($0.isVisible || $0.isMiniaturized)
        }
        if !hasWindow { NotificationCenter.default.post(name: NotificationRouter.openMainWindow, object: nil) }
    }
}

struct QuickSearchCommands: Commands {
    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Button(L("Ricerca rapida…")) { QuickSearchCenter.shared.open() }
                .keyboardShortcut("k", modifiers: .command)
        }
    }
}

/// Il pulsante in cima alla barra laterale: fa scoprire la ricerca a chi non usa le scorciatoie.
struct QuickSearchButton: View {
    var body: some View {
        Button { QuickSearchCenter.shared.open() } label: {
            HStack(spacing: DS.s2) {
                Image(systemName: "magnifyingglass")
                Text(L("Cerca"))
                Spacer()
                Text(verbatim: "⌘K").font(.caption).foregroundStyle(.tertiary)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(L("Ricerca rapida")))
    }
}

/// Dove porta un risultato.
private enum QuickTarget: Hashable {
    case module(Module)
    case settings

    static let all: [QuickTarget] = Module.allCases.map { .module($0) } + [.settings]

    var id: String {
        switch self {
        case .module(let m): m.rawValue
        case .settings: "settings"
        }
    }
    var title: String {
        switch self {
        case .module(let m): m.title
        case .settings: L("Impostazioni")
        }
    }
    var blurb: String {
        switch self {
        case .module(let m): m.blurb
        case .settings: L("Le preferenze di OmniTools.")
        }
    }
    var icon: String {
        switch self {
        case .module(let m): m.icon
        case .settings: "gearshape"
        }
    }
    @MainActor var group: SidebarGroup? {
        if case .module(let m) = self { return m.group.map { SidebarGroup($0) } }
        return nil
    }
}

struct QuickSearchSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var openSettings
    @State private var query = ""
    @State private var highlighted = 0
    @FocusState private var focused: Bool

    private struct Row: Identifiable {
        let id: String
        let target: QuickTarget
        let headline: String
        let detail: String
    }

    private static let entries: [QuickSearch.Entry] = QuickTarget.all.map { t in
        assert(QuickSearchCatalog.phrases[t.id] != nil, "Mancano le parole di ricerca per \(t.id)")
        return QuickSearch.Entry(id: t.id, title: t.title, blurb: t.blurb,
                                 phrases: QuickSearchCatalog.phrases[t.id] ?? [])
    }

    /// Prima di scrivere: i problemi più comuni, già pronti da scegliere.
    private static let common: [Row] = {
        let list: [(String, Module)] = [
            (L("Il Mac è lento"), .freeMemory),
            (L("Il disco è pieno"), .smartCare),
            (L("Il Mac scalda o fa rumore"), .thermal),
            (L("Internet va piano"), .network),
            (L("Ho ricevuto un messaggio sospetto"), .phishing),
            (L("Voglio recuperare un file tolto da OmniTools"), .history),
        ]
        return list.map { Row(id: "p-" + $0.1.rawValue, target: .module($0.1), headline: $0.0, detail: $0.1.title) }
    }()

    private var isBlank: Bool { query.trimmingCharacters(in: .whitespaces).isEmpty }

    private var rows: [Row] {
        if isBlank { return Self.common }
        return QuickSearch.search(query, in: Self.entries).compactMap { id in
            QuickTarget.all.first { $0.id == id }.map { Row(id: id, target: $0, headline: $0.title, detail: $0.blurb) }
        }
    }

    var body: some View {
        let rows = self.rows
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DS.s3) {
                Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(Brand.accent)
                    .accessibilityHidden(true)
                TextField(L("Cosa vuoi fare? Es. «il Mac è lento»"), text: $query)
                    .textFieldStyle(.plain)
                    .font(.title2)
                    .focused($focused)
                    .onSubmit { openHighlighted() }
                    .onKeyPress(.downArrow) { move(1) }
                    .onKeyPress(.upArrow) { move(-1) }
                Button(L("Chiudi")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(DS.s4)
            Divider()
            if rows.isEmpty {
                VStack(spacing: DS.s2) {
                    Image(systemName: "questionmark.circle").font(.largeTitle).foregroundStyle(.secondary)
                    Text(L("Nessuna schermata trovata")).font(.headline)
                    Text(L("Prova con una parola sola, per esempio «foto» o «batteria»."))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text(isBlank ? L("Problemi comuni") : L("Risultati"))
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, DS.s5).padding(.top, DS.s3)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: DS.s1) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                rowButton(row, selected: index == highlighted)
                            }
                        }
                        .padding(DS.s2)
                    }
                    .onChange(of: highlighted) { _, new in
                        if rows.indices.contains(new) { proxy.scrollTo(rows[new].id) }
                    }
                }
            }
        }
        .frame(width: 600, height: 460)
        .onAppear { focused = true }
        .onChange(of: query) { highlighted = 0 }
    }

    private func rowButton(_ row: Row, selected: Bool) -> some View {
        let color = row.target.group?.color ?? Color.dsSlate
        return Button { open(row.target) } label: {
            HStack(spacing: DS.s3) {
                IconBadge(symbol: row.target.icon, color: color, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.headline).font(.headline)
                    Text(row.detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if let group = row.target.group {
                    Text(group.title).font(.caption).foregroundStyle(color)
                }
                Image(systemName: "return").foregroundStyle(.secondary).opacity(selected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, DS.s3).padding(.vertical, DS.s2)
            .background(selected ? color.opacity(0.16) : Color.clear,
                        in: RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func move(_ step: Int) -> KeyPress.Result {
        let count = rows.count
        guard count > 0 else { return .ignored }
        highlighted = min(max(0, highlighted + step), count - 1)
        return .handled
    }

    private func openHighlighted() {
        let rows = self.rows
        if rows.indices.contains(highlighted) { open(rows[highlighted].target) }
    }

    private func open(_ target: QuickTarget) {
        dismiss()
        switch target {
        case .module(let m): AppState.shared.selection = m
        case .settings: openSettings()
        }
    }
}
