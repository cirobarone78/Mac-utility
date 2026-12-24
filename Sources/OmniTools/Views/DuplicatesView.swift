import SwiftUI
import AppKit
import UtilityCore

@MainActor
final class DuplicatesModel: ObservableObject {
    @Published var root = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
    @Published var groups: [DuplicateGroup] = []
    @Published var selected: Set<URL> = []
    @Published var scanning = false
    @Published var status = ""
    @Published var lastOperationID: String?
    private var task: Task<Void, Never>?

    var selectedBytes: Int64 {
        groups.flatMap(\.files).filter { selected.contains($0.url) }.reduce(0) { $0 + $1.bytes }
    }

    func scan(policy: SafetyPolicy) {
        task?.cancel()
        scanning = true
        groups = []
        selected = []
        let scanRoot = self.root
        task = Task {
            let box = WeakRef(self)
            let found = await Self.find(under: scanRoot, policy: policy) { msg in
                Task { @MainActor in box.value?.status = msg }
            }
            if Task.isCancelled { return }
            groups = found
            // Proposta: tenere il più vecchio, selezionare le copie.
            selected = Set(found.flatMap { $0.files.dropFirst().map(\.url) })
            scanning = false
            status = found.isEmpty ? L("Nessun duplicato trovato.") : ""
        }
    }

    nonisolated static func find(under root: URL, policy: SafetyPolicy,
                                 progress: @escaping @Sendable (String) -> Void) async -> [DuplicateGroup] {
        DuplicateFinder().find(under: root, policy: policy, progress: progress,
                               isCancelled: { Task.isCancelled })
    }

    func restoreLast() {
        guard let id = lastOperationID else { return }
        status = Restore.run(id) ?? L("Già ripristinato.")
        lastOperationID = nil
        groups = []
    }

    func cancel() {
        task?.cancel()
        scanning = false
    }

    /// Non permette di selezionare tutte le copie di un gruppo: almeno una resta.
    func toggle(_ file: DiskItem, in group: DuplicateGroup) {
        if selected.contains(file.url) {
            selected.remove(file.url)
        } else if group.files.filter({ !selected.contains($0.url) }).count > 1 {
            selected.insert(file.url)
        }
    }

    func trash(policy: SafetyPolicy) {
        scanning = true
        status = L("Ricontrollo che le copie siano ancora identiche…")
        let plan = groups.compactMap { g -> (DiskItem, [DiskItem])? in
            // Almeno una copia resta sempre: quella non selezionata (la prima, se lo fossero tutte).
            let keep = g.files.first { !selected.contains($0.url) } ?? g.files[0]
            let remove = g.files.filter { selected.contains($0.url) && $0.url != keep.url }
            return remove.isEmpty ? nil : (keep, remove)
        }
        Task {
            let report = await Self.verifyAndTrash(plan, policy: policy)
            finishTrash(report.0, changed: report.1)
            scanning = false
        }
    }

    /// Prima di cestinare ricalcola l'impronta: si toglie solo ciò che è ancora identico alla copia tenuta.
    nonisolated static func verifyAndTrash(_ plan: [(DiskItem, [DiskItem])], policy: SafetyPolicy)
        async -> (SafeRemover.Report, Int) {
        var items: [DiskItem] = []
        var changed = 0
        for (keep, remove) in plan {
            let ok = DuplicateFinder.verify(keep: keep, remove: remove)
            changed += remove.count - ok.count
            items += ok
        }
        return (SafeRemover(policy: policy).moveToTrash(items, kind: "Duplicati"), changed)
    }

    private func finishTrash(_ report: SafeRemover.Report, changed: Int) {
        lastOperationID = report.operationID
        status = L("Spostati nel Cestino \(report.moved.count) file (\(Bytes.format(report.bytes))).")
            + (changed > 0 ? L(" \(changed) lasciati dove sono: non sono più identici alla copia tenuta.") : "")
        let moved = Set(report.moved)
        groups = groups.compactMap { g in
            let rest = g.files.filter { !moved.contains($0.url) }
            return rest.count > 1 ? DuplicateGroup(bytesEach: g.bytesEach, files: rest) : nil
        }
        selected.subtract(moved)
    }
}

struct DuplicatesView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject private var model = ModelStore.shared.duplicates
    @State private var confirming = false

    var body: some View {
        ModulePage(.duplicates, subtitle: L("File identici byte per byte (oltre 1 MB). Una copia resta sempre.")) {
            Text(Finder.short(model.root)).lineLimit(1).truncationMode(.middle)
            Button("Cambia…") { if let u = Finder.chooseFolder(start: model.root) { model.root = u } }
            Spacer()
            if model.scanning {
                Button("Interrompi") { model.cancel() }
            } else {
                Button("Cerca duplicati") { model.scan(policy: state.policy) }
            }
        } content: {
          VStack(alignment: .leading, spacing: 0) {
            if model.scanning {
                ProgressView(model.status.isEmpty ? L("Ricerca in corso…") : model.status)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.groups.isEmpty {
                EmptyStateCard(symbol: Module.duplicates.icon, color: .dsTeal,
                               title: Text("Nessun risultato"),
                               detail: Text(model.status.isEmpty ? L("Scegli una cartella e premi «Cerca duplicati».") : model.status),
                               highlights: [
                                   EmptyStateHighlight("doc.on.doc", title: Text("Cosa controlla"),
                                                       text: Text("File identici byte per byte sopra 1 MB, ovunque nella cartella scelta.")),
                                   EmptyStateHighlight("shield", title: Text("Niente si perde"),
                                                       text: Text("Una copia resta sempre: le altre vanno nel Cestino e si recuperano con «Ripristina».")),
                                   EmptyStateHighlight("folder", title: Text("Come funziona"),
                                                       text: Text("Scegli la cartella con «Cambia…», poi premi «Cerca duplicati»."))
                               ],
                               tip: Text("Parti da Documenti o Download: è lì che le copie si accumulano.")) {
                    if !model.scanning {
                        Button("Cerca duplicati") { model.scan(policy: state.policy) }
                            .buttonStyle(.borderedProminent)
                    }
                    if model.lastOperationID != nil {
                        Button("Ripristina le copie eliminate") { model.restoreLast() }
                    }
                }
            } else {
                let selectedBytes = model.selectedBytes
                StatStrip(stats: [
                    StatBox(L("Gruppi di copie"), model.groups.count.formatted(), icon: "doc.on.doc"),
                    StatBox(L("Si può liberare"), Bytes.format(model.groups.reduce(Int64(0)) { $0 + $1.wasted }),
                            icon: "internaldrive"),
                    StatBox(L("Selezionato"), Bytes.format(selectedBytes), icon: "checklist", color: .dsTeal)
                ], accent: .dsTeal)
                .padding(.horizontal, DS.s5).padding(.bottom, DS.s2)
                List {
                    ForEach(model.groups) { g in
                        Section {
                            ForEach(g.files) { f in copyRow(f, in: g) }
                        } header: {
                            HStack(spacing: DS.s2) {
                                Image(systemName: "doc.on.doc").foregroundStyle(Color.dsTeal)
                                    .accessibilityHidden(true)
                                Text("\(g.files.count) copie da \(Bytes.format(g.bytesEach)) – recuperabili \(Bytes.format(g.wasted))")
                                    .font(.callout.weight(.semibold))
                            }
                        }
                    }
                }
                // Barra delle azioni fissa sotto l'elenco, come in Pulizia.
                Divider()
                HStack(spacing: DS.s3) {
                    Text(model.status).font(.callout).foregroundStyle(.secondary)
                    if model.lastOperationID != nil {
                        Button("Ripristina") { model.restoreLast() }
                    }
                    Spacer()
                    Text("Selezionati: \(Bytes.format(selectedBytes))").monospacedDigit()
                    Button("Sposta nel Cestino…") { confirming = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.selected.isEmpty)
                }
                .padding(.horizontal, DS.s5).padding(.vertical, DS.s3)
                .background(.bar)
            }
          }
        }
        .confirmationDialog("Spostare nel Cestino \(model.selected.count) copie?", isPresented: $confirming) {
            Button("Sposta nel Cestino (\(Bytes.format(model.selectedBytes)))", role: .destructive) {
                model.trash(policy: state.policy)
            }
        }
    }

    /// Una copia: spunta = va nel Cestino (selezione e regola «una copia resta sempre» invariate, in `toggle`).
    /// Nome in evidenza, etichetta che dice cosa succede alla copia, cartella in .callout.
    /// Niente icone di NSWorkspace: i gruppi possono avere migliaia di righe.
    private func copyRow(_ f: DiskItem, in g: DuplicateGroup) -> some View {
        let trashed = model.selected.contains(f.url)
        return HStack(spacing: DS.s2) {
            Toggle(isOn: Binding(get: { model.selected.contains(f.url) },
                                 set: { _ in model.toggle(f, in: g) })) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: DS.s2) {
                        Text(f.url.lastPathComponent).font(.body.weight(.medium))
                            .lineLimit(1).truncationMode(.middle)
                        Badge(text: trashed ? L("Va nel Cestino") : L("Si tiene"),
                              color: trashed ? Color.dsOrange : Color.dsGreen)
                    }
                    Text(Finder.short(f.url.deletingLastPathComponent())).font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: DS.s2)
            Button { Finder.reveal(f.url) } label: { Image(systemName: "folder") }
                .buttonStyle(.borderless).foregroundStyle(.secondary)
                .help(L("Mostra nel Finder"))
                .accessibilityLabel(Text("Mostra nel Finder"))
        }
        .padding(.vertical, 2)
        .help(Finder.short(f.url))
        .contextMenu {
            Button("Mostra nel Finder") { Finder.reveal(f.url) }
            Button("Copia il percorso") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(f.url.path, forType: .string)
            }
        }
    }
}
