import SwiftUI
import UtilityCore

@MainActor
final class SpaceModel: ObservableObject {
    enum Mode: String, CaseIterable {
        case folders = "Cartelle", largeFiles = "File grandi"

        /// Nome mostrato nel selettore (tradotto; il rawValue resta l'identificativo).
        var title: String {
            switch self {
            case .folders: L("Cartelle")
            case .largeFiles: L("File grandi")
            }
        }
    }

    @Published var path: [URL] = [URL(fileURLWithPath: NSHomeDirectory())]
    @Published var items: [DiskItem] = []
    @Published var mode: Mode = .folders
    /// File grandi: dimensione minima in MB e «non modificati da» (mesi, 0 = qualsiasi).
    @Published var minMB = 200
    @Published var olderThanMonths = 0
    @Published var loading = false
    @Published var message: String?
    @Published var lastOperationID: String?
    private var task: Task<Void, Never>?

    func trash(_ item: DiskItem, policy: SafetyPolicy) {
        Task {
            let r = await Trash.move([item], policy: policy, kind: "Analisi spazio")
            lastOperationID = r.operationID
            let reason = r.skipped.first?.reason ?? L("errore sconosciuto")
            message = r.moved.isEmpty
                ? L("Non spostato: \(reason).")
                : L("«\(item.url.lastPathComponent)» è nel Cestino (\(Bytes.format(r.bytes))).")
            load()
        }
    }

    func restoreLast() {
        guard let id = lastOperationID else { return }
        message = Restore.run(id)
        lastOperationID = nil
        load()
    }

    var current: URL { path.last! }

    func load() {
        task?.cancel()
        loading = true
        items = []
        let root = current, scanMode = self.mode
        let minBytes = Int64(minMB) * 1_000_000
        let olderThan = olderThanMonths > 0
            ? Calendar.current.date(byAdding: .month, value: -olderThanMonths, to: Date()) : nil
        task = Task {
            let result = await Self.measure(root, mode: scanMode, minBytes: minBytes, olderThan: olderThan)
            if Task.isCancelled { return }
            items = result
            loading = false
        }
    }

    /// Gira fuori dal thread principale; si interrompe se l'utente cambia cartella.
    nonisolated static func measure(_ root: URL, mode: Mode, minBytes: Int64, olderThan: Date?) async -> [DiskItem] {
        let scanner = DiskScanner()
        return mode == .folders
            ? scanner.children(of: root, isCancelled: { Task.isCancelled })
            : scanner.largeFiles(under: root, minBytes: minBytes, limit: 300, olderThan: olderThan,
                                 isCancelled: { Task.isCancelled })
    }

    func open(_ item: DiskItem) {
        guard item.isDirectory else { return }
        path.append(item.url)
        load()
    }

    func goBack(to index: Int) {
        path = Array(path.prefix(index + 1))
        load()
    }
}

struct SpaceView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject private var model = ModelStore.shared.space
    @State private var confirm: DiskItem?

    var body: some View {
        ModulePage(.space, subtitle: L("Scopri cosa occupa il disco. Doppio clic per entrare in una cartella."), layout: .full) {
            breadcrumbs
            Spacer()
            Picker("", selection: $model.mode) {
                ForEach(SpaceModel.Mode.allCases, id: \.self) { Text($0.title) }
            }
            .pickerStyle(.segmented).frame(width: 220)
            Button("Scegli cartella…") {
                if let url = Finder.chooseFolder(start: model.current) {
                    model.path = [url]
                    model.load()
                }
            }
        } content: {
            // Un solo contenitore: il riquadro greedy di ModulePage va al blocco intero, non a ogni figlio.
            VStack(alignment: .leading, spacing: 0) {
                if model.mode == .largeFiles {
                    HStack {
                        Picker("Almeno", selection: $model.minMB) {
                            ForEach([50, 100, 200, 500, 1000], id: \.self) { Text($0 >= 1000 ? "1 GB" : "\($0) MB").tag($0) }
                        }
                        .frame(width: 160)
                        Picker("Non modificati da", selection: $model.olderThanMonths) {
                            Text("qualsiasi data").tag(0)
                            Text("6 mesi").tag(6)
                            Text("1 anno").tag(12)
                            Text("2 anni").tag(24)
                        }
                        .frame(width: 260)
                        Button("Cerca") { model.load() }
                        Spacer()
                    }
                    .padding(.horizontal, 20).padding(.bottom, 8)
                }

                if let m = model.message {
                    HStack(spacing: DS.s2) {
                        Image(systemName: "info.circle.fill").foregroundStyle(Color.dsBlue)
                            .accessibilityHidden(true)
                        Text(m).font(.callout)
                        Spacer()
                        if model.lastOperationID != nil { Button("Ripristina") { model.restoreLast() } }
                    }
                    .padding(DS.s3)
                    .background(Color.dsBlue.opacity(0.12), in: RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous)
                        .strokeBorder(Color.dsBlue.opacity(0.15)))
                    .padding(.horizontal, DS.s5).padding(.bottom, DS.s2)
                }

                if model.loading {
                    ProgressView("Misuro \(Finder.short(model.current))…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.items.isEmpty {
                    emptyState
                } else {
                    let maxBytes = max(1, model.items.first?.bytes ?? 1)
                    List(model.items) { item in
                        HStack(spacing: DS.s3) {
                            IconBadge(symbol: item.isDirectory ? "folder.fill" : "doc",
                                      color: item.isDirectory ? Color.dsBlue : Color.dsSlate, size: 32, style: .soft)
                            VStack(alignment: .leading, spacing: DS.s1) {
                                Text(model.mode == .folders ? item.url.lastPathComponent : Finder.short(item.url))
                                    .lineLimit(1).truncationMode(.middle)
                                SizeBar(fraction: Double(item.bytes) / Double(maxBytes), tint: .dsBlue)
                            }
                            Text(Bytes.format(item.bytes)).font(.callout.weight(.medium)).monospacedDigit()
                                .frame(width: 90, alignment: .trailing)
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { model.open(item) }
                        .contextMenu {
                            Button("Chiedi all'AI cos'è", systemImage: "sparkles") {
                                let personal = AIPrivacy.isPersonal(item.url)
                                ExplainCenter.shared.ask(AIPrivacy.safeName(item.url, isDirectory: item.isDirectory),
                                                         context: "\(item.isDirectory ? "Cartella" : "File") su un Mac, \(Bytes.format(item.bytes)). Percorso: \(AIPrivacy.safePath(item.url))."
                                                            + (personal ? " " + AIPrivacy.personalNote : ""),
                                                         shownAs: item.url.lastPathComponent)
                            }
                            Button("Mostra nel Finder") { Finder.reveal(item.url) }
                            Button("Sposta nel Cestino…", role: .destructive) { confirm = item }
                                .disabled(state.policy.isProtected(item.url))
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
        }
        .onAppear { if model.items.isEmpty { model.load() } }
        .onChange(of: model.mode) { model.load() }
        .confirmationDialog("Spostare nel Cestino?", isPresented: Binding(
            get: { confirm != nil }, set: { if !$0 { confirm = nil } }), presenting: confirm) { item in
            Button("Sposta nel Cestino (\(Bytes.format(item.bytes)))", role: .destructive) {
                model.trash(item, policy: state.policy)
            }
        } message: { item in
            Text("\(Finder.short(item.url))\nPotrai recuperarlo dal Cestino.")
        }
    }

    /// Cosa mostrare quando l'analisi non trova niente, con il motivo più probabile.
    private var emptyState: some View {
        let folder = Finder.short(model.current)
        switch model.mode {
        case .largeFiles:
            let threshold = model.minMB >= 1000 ? "1 GB" : "\(model.minMB) MB"
            let age: String
            switch model.olderThanMonths {
            case 0: age = ""
            case 12: age = L(" e non modificato da 1 anno")
            case 24: age = L(" e non modificato da 2 anni")
            default: age = L(" e non modificato da \(model.olderThanMonths) mesi")
            }
            let hint = model.olderThanMonths > 0
                ? L("Prova ad abbassare la soglia o a scegliere «qualsiasi data».")
                : L("Prova ad abbassare la soglia.")
            return EmptyStateCard(symbol: "doc.text.magnifyingglass", color: .dsBlue,
                                  title: Text("Nessun file grande"),
                                  detail: Text("Nessun file sopra \(threshold)\(age) in \(folder) con questi criteri. \(hint)"))
        case .folders:
            return EmptyStateCard(symbol: "folder", color: .dsBlue,
                                  title: Text("Cartella vuota"),
                                  detail: Text("In \(folder) non c'è niente da misurare, oppure macOS non permette a OmniTools di leggerla (serve l'Accesso completo al disco)."))
        }
    }

    private var breadcrumbs: some View {
        HStack(spacing: 4) {
            ForEach(Array(model.path.enumerated()), id: \.offset) { i, url in
                if i > 0 { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
                else { Image(systemName: "folder").font(.caption).foregroundStyle(Color.dsBlue).accessibilityHidden(true) }
                Button(i == 0 ? Finder.short(url) : url.lastPathComponent) { model.goBack(to: i) }
                    .buttonStyle(.link)
            }
        }
        .lineLimit(1)
    }
}
