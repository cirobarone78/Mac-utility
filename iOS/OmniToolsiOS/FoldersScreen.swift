import SwiftUI
import QuickLookThumbnailing
import UniformTypeIdentifiers
import UtilityCore

@MainActor
final class FoldersModel: ObservableObject {
    @Published var folder: URL?
    @Published var scanning = false
    @Published var status = ""
    @Published var result: PhotoScanResult?
    @Published var groups: [PhotoGroup] = []
    @Published var moves: [PhotoMove] = []
    @Published var selected: Set<URL> = []
    @Published var message: String?
    @Published var lastOperationID: String?
    private var task: Task<Void, Never>?
    /// Spostamento nel Cestino, riordino o ripristino in corso (uno alla volta).
    private var working = false

    /// Una cartella scelta dall'app File: va "aperta" per poterci lavorare.
    func choose(_ url: URL) {
        folder?.stopAccessingSecurityScopedResource()
        guard url.startAccessingSecurityScopedResource() else {
            message = L("iOS non ha concesso l'accesso a questa cartella.")
            return
        }
        folder = url
        result = nil
        groups = []
        moves = []
        analyze()
    }

    func analyze() {
        guard let folder else { return }
        task?.cancel()
        scanning = true
        message = nil
        let box = WeakRef(self)
        task = Task {
            let (r, g) = await Self.run(folder) { text in Task { @MainActor in box.value?.status = text } }
            if Task.isCancelled { return }
            result = r
            groups = g
            selected = Set(g.filter { $0.kind == .exact }.flatMap { $0.items.dropFirst().map(\.url) })
            moves = PhotoSorter.plan(r.items, root: folder)
            scanning = false
        }
    }

    /// Lettura in parallelo con la memoria delle impronte (come sul Mac): le foto già viste non si riaprono.
    nonisolated static func run(_ folder: URL, progress: @escaping @Sendable (String) -> Void) async -> (PhotoScanResult, [PhotoGroup]) {
        let policy = SafetyPolicy(neverTouchPaths: [], neverTouchNames: [".git"], allowedPaths: [])
        let (r, cache) = await PhotoScanner(includeAllFiles: true).scan(folder, policy: policy, cache: PhotoHashCache.load(),
                                                                         progress: { done, total in
            progress(total > 0 ? L("Analizzate \(done.formatted()) foto su \(total.formatted())") : L("\(done) foto trovate…"))
        }, isCancelled: { Task.isCancelled })
        // Si salva anche se interrotta: le impronte già calcolate valgono per la prossima analisi.
        cache?.save()
        progress(L("Confronto le foto…"))
        return (r, PhotoScanner.groups(r.items, isCancelled: { Task.isCancelled }))
    }

    func toggle(_ item: PhotoItem, in group: PhotoGroup) {
        if selected.contains(item.url) {
            selected.remove(item.url)
        } else if group.items.filter({ !selected.contains($0.url) }).count > 1 {
            selected.insert(item.url)
        }
    }

    func trash() {
        guard !working else { return }
        let items = groups.flatMap(\.items).filter { selected.contains($0.url) }
            .map { DiskItem(url: $0.url, bytes: $0.bytes, isDirectory: false) }
        guard !items.isEmpty else { return }
        working = true
        // Gli spostamenti avvengono fuori dal thread principale; lo stato si aggiorna qui.
        Task {
            let r = await Self.moveToTrash(items)
            lastOperationID = r.operationID
            message = L("\(r.moved.count) file in «Eliminati di recente» dell'app File.")
                + (r.skipped.isEmpty ? "" : L(" Non spostati: \(r.skipped.count) (\(r.skipped[0].reason))."))
            let moved = Set(r.moved)
            groups = groups.compactMap { g in
                let rest = g.items.filter { !moved.contains($0.url) }
                return rest.count > 1 ? PhotoGroup(kind: g.kind, items: rest) : nil
            }
            selected.subtract(moved)
            working = false
        }
    }

    nonisolated static func moveToTrash(_ items: [DiskItem]) async -> SafeRemover.Report {
        let policy = SafetyPolicy(neverTouchPaths: [], neverTouchNames: [], allowedPaths: [])
        return SafeRemover(policy: policy).moveToTrash(items, kind: "Doppioni foto")
    }

    func sortByDate() {
        guard let folder, !working else { return }
        let planned = moves
        working = true
        Task {
            let r = await Self.applySort(planned, root: folder)
            lastOperationID = r.operationID
            message = L("\(r.moved) foto spostate in cartelle per anno e mese.")
            moves = []
            working = false
        }
    }

    nonisolated static func applySort(_ moves: [PhotoMove], root: URL) async -> OrganizeResult {
        let policy = SafetyPolicy(neverTouchPaths: [], neverTouchNames: [], allowedPaths: [])
        return PhotoSorter.apply(moves, root: root, policy: policy)
    }

    func restoreLast() {
        guard let id = lastOperationID, !working else { return }
        working = true
        Task {
            let text = await Self.restore(operationID: id)
            working = false
            guard let text else { return }
            message = text
            lastOperationID = nil
            analyze()
        }
    }

    /// nil = operazione non trovata o già ripristinata.
    nonisolated static func restore(operationID id: String) async -> String? {
        guard let record = OperationLog.list().first(where: { $0.id == id }), !record.restored else { return nil }
        return OperationLog.restore(record).message
    }
}

struct FoldersScreen: View {
    @StateObject private var model = FoldersModel()
    @State private var picking = false
    @State private var confirmTrash = false
    @State private var confirmSort = false

    var body: some View {
        NavigationStack {
            Group {
                if model.folder == nil {
                    WelcomePage(icon: "folder", title: L("Doppioni in una cartella"),
                                text: L("Scegli una cartella di iCloud Drive o dell'iPhone dall'app File: OmniTools trova le foto doppie o simili e può riordinarle per anno e mese."),
                                actionTitle: L("Scegli una cartella"), actionIcon: "folder.badge.plus", points: [
                                    .init(icon: "doc.on.doc", title: L("Doppioni"),
                                          text: L("Trova le copie della stessa foto, anche con nomi diversi."), color: Theme.accent),
                                    .init(icon: "calendar", title: L("Riordino per data"),
                                          text: L("Mette le foto in cartelle per anno e mese."), color: WelcomePage.blue),
                                    .init(icon: "arrow.uturn.backward.circle", title: L("Si torna indietro"),
                                          text: L("L'ultima operazione si annulla con «Ripristina»."), color: WelcomePage.purple)
                                ]) { picking = true }
                } else if model.scanning {
                    ProgressView(model.status.isEmpty ? L("Analisi…") : model.status)
                } else {
                    content
                }
            }
            .navigationTitle(model.folder?.lastPathComponent ?? L("Cartelle"))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cambia", systemImage: "folder.badge.plus") { picking = true }
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { model.choose(url) }
            }
            .confirmationDialog("Spostare \(model.selected.count) file in «Eliminati di recente»?",
                                isPresented: $confirmTrash, titleVisibility: .visible) {
                Button("Elimina", role: .destructive) { model.trash() }
            } message: {
                Text("In iCloud Drive spariscono da tutti i dispositivi; restano recuperabili per 30 giorni dall'app File.")
            }
            .confirmationDialog("Riordinare \(model.moves.count) foto per anno e mese?",
                                isPresented: $confirmSort, titleVisibility: .visible) {
                Button("Riordina") { model.sortByDate() }
            }
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            List {
                Section {
                    if let r = model.result {
                        Text("\(r.items.count) file · \(model.groups.count) gruppi di doppioni")
                            .font(.footnote)
                        if !r.notDownloaded.isEmpty {
                            Text("\(r.notDownloaded.count) foto sono solo in iCloud e non sono state analizzate.")
                                .font(.footnote).foregroundStyle(.orange)
                        }
                    }
                    if let m = model.message {
                        Text(m).font(.footnote).foregroundStyle(.secondary)
                        if model.lastOperationID != nil {
                            Button("Ripristina") { model.restoreLast() }
                        }
                    }
                    if !model.moves.isEmpty {
                        Button("Riordina \(model.moves.count) foto per anno e mese") { confirmSort = true }
                    }
                }
                ForEach(model.groups) { group in
                    Section {
                        TileWrap {
                            ForEach(group.items) { item in
                                FileThumb(item: item, isBest: item.id == group.items.first?.id,
                                          isSelected: model.selected.contains(item.url))
                                    .onTapGesture { model.toggle(item, in: group) }
                            }
                        }
                    } header: {
                        HStack {
                            Badge(text: group.kind == .exact ? L("identiche") : L("simili"),
                                  color: group.kind == .exact ? Theme.accent : .orange)
                            Text("\(group.items.count) foto")
                        }
                    }
                }
            }
            .brandBackground()
            if !model.selected.isEmpty {
                Button(role: .destructive) { confirmTrash = true } label: {
                    Label("Elimina \(model.selected.count)", systemImage: "trash").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                // Su iPad il pulsante non si allunga per tutto lo schermo: resta al centro.
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
                .padding()
                .background(.bar)
            }
        }
    }
}

private struct FileThumb: View {
    let item: PhotoItem
    let isBest: Bool
    let isSelected: Bool
    @State private var image: UIImage?

    var body: some View {
        SelectableTile(image: image, isBest: isBest, isSelected: isSelected,
                       caption: item.url.lastPathComponent)
            .task(id: item.url) {
                let request = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: 110, height: 110),
                                                           scale: 2, representationTypes: .thumbnail)
                image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).uiImage
            }
    }
}
