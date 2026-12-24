import SwiftUI
import UtilityCore

@MainActor
final class OrganizeModel: ObservableObject {
    @Published var folder = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
    @Published var strategy: FolderOrganizer.Strategy = .topic
    @Published var plan: OrganizePlan?
    /// File da NON spostare (deselezionati dall'utente).
    @Published var excluded: Set<URL> = []
    /// File inutili da mandare nel Cestino.
    @Published var toRemove: Set<URL> = []
    @Published var working = false
    @Published var message: String?
    @Published var canUndo = FolderOrganizer.latestRecordFolder() != nil

    var movingCount: Int {
        plan?.groups.reduce(0) { $0 + $1.files.filter { !excluded.contains($0.url) }.count } ?? 0
    }

    var newFolderCount: Int {
        plan?.groups.filter { g in g.files.contains { !excluded.contains($0.url) } }.count ?? 0
    }

    var removeBytes: Int64 {
        plan?.removals.filter { toRemove.contains($0.id) }.reduce(0) { $0 + $1.item.bytes } ?? 0
    }

    func analyze(policy: SafetyPolicy) {
        working = true
        message = nil
        let target = self.folder, chosen = self.strategy
        Task {
            let plan = await Self.makePlan(chosen, folder: target, policy: policy)
            self.plan = plan
            excluded = []
            toRemove = Set(plan.removals.filter { $0.risk == .safe }.map(\.id))
            working = false
            if plan.groups.isEmpty && plan.removals.isEmpty {
                message = L("Nessun file sfuso da riordinare in questa cartella.")
            }
        }
    }

    nonisolated static func makePlan(_ strategy: FolderOrganizer.Strategy, folder: URL,
                                     policy: SafetyPolicy) async -> OrganizePlan {
        FolderOrganizer(strategy: strategy).plan(folder: folder, policy: policy)
    }

    func apply(policy: SafetyPolicy) {
        guard var plan else { return }
        plan.groups = plan.groups.map { g in
            var g = g
            g.files = g.files.filter { !excluded.contains($0.url) }
            return g
        }
        let removals = plan.removals.filter { toRemove.contains($0.id) }.map(\.item)
        let r = FolderOrganizer.apply(plan, removals: removals, policy: policy)
        let problems = r.errors.prefix(3).joined(separator: "; ")
        message = L("Fatto: \(r.moved) file spostati in \(r.createdFolders) nuove cartelle")
            + (r.trashed > 0 ? L(", \(r.trashed) file nel Cestino (\(Bytes.format(r.trashedBytes)))") : "")
            + "." + (r.errors.isEmpty ? "" : L(" Problemi: \(problems)"))
        self.plan = nil
        canUndo = true
    }

    func undo() {
        guard let r = FolderOrganizer.undoLast() else { return }
        message = L("Riordino annullato. ") + r.message
        canUndo = FolderOrganizer.latestRecordFolder() != nil
        plan = nil
    }
}

struct OrganizeView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject private var model = ModelStore.shared.organize
    @State private var confirming = false

    var body: some View {
        ModulePage(.organize,
                   subtitle: L("Raccoglie i file sfusi in sottocartelle. Prima vedi tutto, poi decidi.")) {
            Image(systemName: "folder").foregroundStyle(Brand.accent)
            Text(Finder.short(model.folder)).lineLimit(1).truncationMode(.middle)
            Button("Cambia…") {
                if let u = Finder.chooseFolder(start: model.folder) {
                    model.folder = u
                    model.plan = nil
                }
            }
            Spacer()
            Picker("", selection: $model.strategy) {
                ForEach(FolderOrganizer.Strategy.allCases, id: \.self) { Text(strategyTitle($0)) }
            }
            .pickerStyle(.segmented).frame(width: 320)
            Button("Analizza") { model.analyze(policy: state.policy) }
                .buttonStyle(.borderedProminent)
                .disabled(model.working)
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                if model.working {
                    ProgressView("Analisi della cartella…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let plan = model.plan, !(plan.groups.isEmpty && plan.removals.isEmpty) {
                    preview(plan)
                    footer
                } else {
                    EmptyStateCard(symbol: Module.organize.icon, color: .dsBlue,
                                   title: Text("Scegli una cartella e premi «Analizza»"),
                                   detail: Text(model.message ?? L("Per argomento: i file che condividono una parola nel nome finiscono insieme (fatture, screenshot, un progetto…). Gli altri vanno per tipo.")),
                                   highlights: [
                                       EmptyStateHighlight("folder", title: Text("Come funziona"),
                                                           text: Text("Raccoglie i file sfusi in sottocartelle, per argomento o per tipo.")),
                                       EmptyStateHighlight("eye", title: Text("Decidi tu"),
                                                           text: Text("Prima vedi l'intero piano di riordino, cartella per cartella. Nulla si sposta senza conferma.")),
                                       EmptyStateHighlight("arrow.uturn.backward", title: Text("Si può annullare"),
                                                           text: Text("«Annulla l'ultimo riordino» rimette ogni file dov'era."))
                                   ]) {
                        Button("Analizza") { model.analyze(policy: state.policy) }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.working)
                        if model.canUndo {
                            Button("Annulla l'ultimo riordino") { model.undo() }
                        }
                    }
                }
            }
        }
        .onChange(of: model.strategy) { if model.plan != nil { model.analyze(policy: state.policy) } }
        .confirmationDialog("Applicare il riordino?", isPresented: $confirming) {
            Button("Applica") { model.apply(policy: state.policy) }
        } message: {
            Text(L("Creerò fino a \(model.newFolderCount) cartelle e sposterò \(model.movingCount) file.")
                 + (model.toRemove.isEmpty ? "" : L(" \(model.toRemove.count) file andranno nel Cestino (\(Bytes.format(model.removeBytes))).")))
                + Text(" Potrai annullare dal pulsante «Annulla l'ultimo riordino».")
        }
    }

    private func preview(_ plan: OrganizePlan) -> some View {
        List {
            if !plan.removals.isEmpty {
                Section {
                    ForEach(plan.removals) { s in
                        Toggle(isOn: setBinding($model.toRemove, s.id)) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(s.item.url.lastPathComponent).font(.callout.weight(.medium))
                                        .lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Text(Bytes.format(s.item.bytes)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                                }
                                Text(s.reason).font(.callout)
                                    .foregroundStyle(s.risk == .review ? .orange : .secondary)
                            }
                        }
                        .contextMenu { Button("Mostra nel Finder") { Finder.reveal(s.item.url) } }
                    }
                } header: {
                    HStack(spacing: DS.s2) {
                        Label("Probabilmente inutili → Cestino", systemImage: "trash")
                        if plan.removals.contains(where: { $0.risk == .review }) {
                            Badge(text: L("da controllare"), color: .dsOrange)
                        }
                    }
                } footer: {
                    Text("Quelli in arancione non sono selezionati: controllali prima.")
                }
            }

            ForEach(Array(plan.groups.indices), id: \.self) { i in
                Section {
                    ForEach(plan.groups[i].files) { f in
                        Toggle(isOn: excludeBinding(f.url)) {
                            HStack(spacing: DS.s2) {
                                ResultIcon(path: f.url.path, fallbackSymbol: icon(for: f.url), color: .dsBlue, size: 26)
                                Text(f.url.lastPathComponent).font(.callout.weight(.medium))
                                    .lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(Bytes.format(f.bytes)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                        .contextMenu { Button("Mostra nel Finder") { Finder.reveal(f.url) } }
                    }
                } header: {
                    HStack(spacing: DS.s2) {
                        IconBadge(symbol: "folder.fill", color: .dsBlue, size: 26, style: .soft)
                        TextField("Nome cartella", text: groupName(i))
                            .textFieldStyle(.plain).font(.headline)
                            .frame(maxWidth: 280)
                        Text("\(plan.groups[i].files.count) file · \(plan.groups[i].reason)")
                            .font(.callout).foregroundStyle(.secondary)
                        Spacer()
                    }
                }
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Text(L("\(model.movingCount) file in \(model.newFolderCount) cartelle")
                     + (model.toRemove.isEmpty ? "" : L(" · \(model.toRemove.count) nel Cestino")))
                    .monospacedDigit()
                Spacer()
                Button("Rinuncia") { model.plan = nil }
                Button("Applica…") { confirming = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.movingCount == 0 && model.toRemove.isEmpty)
            }
            .padding(.horizontal, DS.s5).padding(.vertical, DS.s4)
            .background(.bar)
        }
    }

    /// Nome del criterio a schermo (il rawValue resta l'identificativo italiano).
    private func strategyTitle(_ s: FolderOrganizer.Strategy) -> String {
        switch s {
        case .topic: L("Per argomento")
        case .kind: L("Per tipo")
        case .month: L("Per mese")
        }
    }

    // MARK: - Collegamenti

    private func groupName(_ i: Int) -> Binding<String> {
        Binding(get: { model.plan?.groups[safe: i]?.name ?? "" },
                set: { new in model.plan?.groups[i].name = new })
    }

    /// Spuntato = il file verrà spostato.
    private func excludeBinding(_ url: URL) -> Binding<Bool> {
        Binding(get: { !model.excluded.contains(url) },
                set: { on in if on { model.excluded.remove(url) } else { model.excluded.insert(url) } })
    }

    private func setBinding(_ set: Binding<Set<URL>>, _ url: URL) -> Binding<Bool> {
        Binding(get: { set.wrappedValue.contains(url) },
                set: { on in if on { set.wrappedValue.insert(url) } else { set.wrappedValue.remove(url) } })
    }

    private func icon(for url: URL) -> String {
        switch FileKind.of(url) {
        case .pdf: "doc.richtext"
        case .images: "photo"
        case .video: "film"
        case .audio: "music.note"
        case .documents: "doc.text"
        case .spreadsheets: "tablecells"
        case .presentations: "rectangle.on.rectangle"
        case .ebooks: "book"
        case .archives: "archivebox"
        case .installers: "shippingbox"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .other: "doc"
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
