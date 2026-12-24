import SwiftUI
import Photos
import UtilityCore

@MainActor
final class LibraryModel: ObservableObject {
    @Published var authorized = PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized
    /// iOS mostra la richiesta una volta sola: dopo un rifiuto si passa da Impostazioni.
    @Published var canAsk = PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined

    /// Il permesso può essere stato dato nella sezione Spazio.
    func refreshAccess() {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        authorized = status == .authorized
        canAsk = status == .notDetermined
    }
    @Published var scanning = false
    @Published var progress: Double = 0
    @Published var photos: [LibraryPhoto] = []
    @Published var groups: [LibraryGroup] = []
    @Published var selected: Set<String> = []
    @Published var similarity: Double = 6
    @Published var message: String?
    @Published var scanned = false
    /// Foto presenti nella libreria ma senza un'immagine sul dispositivo: non sono state confrontate.
    @Published var unread = 0
    private var task: Task<Void, Never>?

    func requestAccess() async {
        authorized = await PhotoLibraryScanner.requestAccess()
        refreshAccess()
    }

    func analyze() {
        task?.cancel()
        scanning = true
        progress = 0
        message = nil
        let threshold = Int(similarity)
        let box = WeakRef(self)
        task = Task {
            let (found, grouped) = await Self.run(similarity: threshold) { done, total in
                Task { @MainActor in box.value?.progress = total > 0 ? Double(done) / Double(total) : 0 }
            }
            if Task.isCancelled { return }
            photos = found
            unread = max(0, PHAsset.fetchAssets(with: .image, options: nil).count - found.count)
            groups = grouped
            selected = Set(grouped.filter { $0.kind == .exact }.flatMap { $0.photos.dropFirst().map(\.id) })
            scanning = false
            scanned = true
        }
    }

    nonisolated static func run(similarity: Int,
                                progress: @escaping @Sendable (Int, Int) -> Void) async -> ([LibraryPhoto], [LibraryGroup]) {
        let (photos, cache) = await PhotoLibraryScanner.scan(cache: PhotoHashCache.load(), progress: progress,
                                                             isCancelled: { Task.isCancelled })
        // Si salva anche se interrotta: le impronte già calcolate valgono per la prossima analisi.
        cache?.save()
        return (photos, PhotoLibraryScanner.groups(photos, similarity: similarity, isCancelled: { Task.isCancelled }))
    }

    func cancel() { task?.cancel(); scanning = false }

    func regroup() {
        guard !photos.isEmpty else { return }
        groups = PhotoLibraryScanner.groups(photos, similarity: Int(similarity))
        selected = selected.intersection(Set(groups.flatMap { $0.photos.map(\.id) }))
    }

    func toggle(_ photo: LibraryPhoto, in group: LibraryGroup) {
        if selected.contains(photo.id) {
            selected.remove(photo.id)
        } else if group.photos.filter({ !selected.contains($0.id) }).count > 1 {
            selected.insert(photo.id)   // una foto per gruppo resta sempre
        }
    }

    func selectSimilar() {
        selected.formUnion(groups.filter { $0.kind == .similar }.flatMap { $0.photos.dropFirst().map(\.id) })
    }

    func addToAlbum() async {
        let ids = Array(selected)
        do {
            try await PhotoLibraryScanner.addToReviewAlbum(ids)
            message = L("\(ids.count) foto nell'album «\(PhotoLibraryScanner.reviewAlbumName)». Nessuna eliminata: controllale in Foto.")
        } catch {
            message = L("Non riesco a creare l'album: \(error.localizedDescription)")
        }
    }

    func delete() async {
        let ids = Array(selected)
        do {
            try await PhotoLibraryScanner.delete(ids)
            message = L("\(ids.count) foto in «Eliminati di recente» (recuperabili per 30 giorni).")
            let gone = Set(ids)
            photos.removeAll { gone.contains($0.id) }
            groups = groups.compactMap { g in
                let rest = g.photos.filter { !gone.contains($0.id) }
                return rest.count > 1 ? LibraryGroup(kind: g.kind, photos: rest) : nil
            }
            selected = []
        } catch {
            message = L("Nessuna foto eliminata.")
        }
    }
}

struct LibraryScreen: View {
    @StateObject private var model = LibraryModel()
    @State private var confirmDelete = false
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            Group {
                if !model.authorized {
                    welcome(text: L("OmniTools guarda le miniature delle tue foto per trovare doppioni e foto simili. Niente lascia il telefono e nulla viene eliminato senza conferma."),
                            note: model.canAsk ? nil : L("Consenti l'accesso completo: Impostazioni › Privacy e sicurezza › Foto › OmniTools."),
                            action: model.canAsk ? L("Consenti l'accesso a Foto") : L("Apri Impostazioni"),
                            icon: model.canAsk ? "photo.badge.checkmark" : "gear") {
                        if model.canAsk { Task { await model.requestAccess() } } else { WelcomePage.openSettings() }
                    }
                } else if model.scanning {
                    VStack(spacing: 16) {
                        ProgressView(value: model.progress)
                        Text("Leggo le foto… \(progressPercent)").foregroundStyle(.secondary)
                        Button("Interrompi") { model.cancel() }
                    }
                    .frame(maxWidth: 480)   // barra di avanzamento leggibile anche su iPad
                    .padding(40)
                } else if !model.scanned {
                    welcome(text: L("Cerco le foto salvate più volte e quelle molto simili. Scegli tu cosa togliere."),
                            note: L("Con migliaia di foto servono alcuni minuti. Tieni l'app aperta durante l'analisi."),
                            action: L("Analizza le foto"), icon: "sparkles") { model.analyze() }
                } else {
                    results
                }
            }
            .navigationTitle("Foto")
            .onAppear {
                model.refreshAccess()
                if model.authorized, !model.scanned, !model.scanning, TestOption.isOn("omniAnalizza") { model.analyze() }
            }
            .toolbar {
                if model.scanned && !model.scanning {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button("Analizza di nuovo", systemImage: "arrow.clockwise") { model.analyze() }
                            Button("Somiglianza…", systemImage: "slider.horizontal.3") { showSettings = true }
                            Button("Seleziona anche le simili", systemImage: "checkmark.circle") { model.selectSimilar() }
                            Button("Deseleziona tutto", systemImage: "circle") { model.selected = [] }
                        } label: { Image(systemName: "ellipsis.circle") }
                    }
                }
            }
            .sheet(isPresented: $showSettings) { similaritySheet }
            .confirmationDialog("Eliminare \(model.selected.count) foto?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Elimina", role: .destructive) { Task { await model.delete() } }
            } message: {
                Text("Spariranno da tutti i dispositivi con iCloud Foto e resteranno in «Eliminati di recente» per 30 giorni.")
            }
        }
    }

    private func welcome(text: String, note: String?, action: String, icon: String, run: @escaping () -> Void) -> some View {
        WelcomePage(icon: "photo.stack", title: L("Doppioni nelle foto"), text: text, note: note,
                    actionTitle: action, actionIcon: icon, points: [
                        .init(icon: "square.on.square", title: L("La stessa foto, più volte"),
                              text: L("Copie identiche salvate dalle chat o importate due volte."), color: Theme.accent),
                        .init(icon: "square.stack.3d.down.right", title: L("Foto molto simili"),
                              text: L("Raffiche e versioni ridimensionate, da confrontare fianco a fianco."), color: WelcomePage.blue),
                        .init(icon: "arrow.uturn.backward.circle", title: L("Sempre recuperabili"),
                              text: L("Le foto eliminate restano 30 giorni in «Eliminati di recente»."), color: WelcomePage.purple)
                    ], action: run)
    }

    /// «42%» come String: nelle frasi tradotte il «%» non può stare accanto a un argomento (brief §0.4).
    private var progressPercent: String { "\(Int(model.progress * 100))%" }

    private var results: some View {
        VStack(spacing: 0) {
            List {
                Section {
                    let exact = model.groups.filter { $0.kind == .exact }.count
                    Text("\(model.photos.count) foto · \(exact) gruppi della stessa foto · \(model.groups.count - exact) di foto simili")
                        .font(.footnote)
                    if model.unread > 0 {
                        Label("Foto non confrontate: \(model.unread). Sono solo su iCloud o non ancora pronte: riprova più tardi.", systemImage: "icloud")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if let m = model.message { Text(m).font(.footnote).foregroundStyle(.secondary) }
                }
                if model.groups.isEmpty {
                    Section {
                        EmptyCard(icon: "checkmark.seal", title: L("Nessun doppione"),
                                  text: L("Prova ad alzare la somiglianza dal menu in alto: trovi anche le foto solo simili."))
                    }
                    Section { StorageCard() }
                }
                ForEach(model.groups) { group in
                    Section {
                        TileWrap {
                            ForEach(group.photos) { photo in
                                LibraryThumb(photo: photo, isBest: photo.id == group.photos.first?.id,
                                             isSelected: model.selected.contains(photo.id))
                                    .onTapGesture { model.toggle(photo, in: group) }
                            }
                        }
                    } header: {
                        HStack {
                            Badge(text: group.kind == .exact ? L("stessa foto") : L("simili"),
                                  color: group.kind == .exact ? Theme.accent : .orange)
                            Text("\(group.photos.count) foto")
                        }
                    }
                }
            }
            .brandBackground()
            if !model.selected.isEmpty {
                HStack(spacing: 10) {
                    Button { Task { await model.addToAlbum() } } label: {
                        Label("Album", systemImage: "rectangle.stack.badge.plus").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Label("Elimina \(model.selected.count)", systemImage: "trash").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .controlSize(.large)
                // Su iPad i pulsanti non si allungano per tutto lo schermo: restano al centro.
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
                .padding()
                .background(.bar)
            }
        }
    }

    private var similaritySheet: some View {
        NavigationStack {
            Form {
                Section {
                    Slider(value: $model.similarity, in: 0...12, step: 1)
                    Text(model.similarity <= 3 ? L("Solo foto quasi identiche") : model.similarity <= 7 ? L("Foto molto simili") : L("Anche foto solo simili: controlla bene"))
                        .foregroundStyle(.secondary)
                } footer: {
                    Text("Più alta è, più foto finiscono nello stesso gruppo. I gruppi si ricalcolano senza rileggere le foto.")
                }
            }
            .navigationTitle("Somiglianza")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fine") { model.regroup(); showSettings = false }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

private struct LibraryThumb: View {
    let photo: LibraryPhoto
    let isBest: Bool
    let isSelected: Bool
    @State private var image: UIImage?

    var body: some View {
        SelectableTile(image: image, isBest: isBest, isSelected: isSelected,
                       caption: photo.isFavorite ? L("preferita") : (photo.date?.formatted(date: .abbreviated, time: .omitted) ?? ""))
            .task(id: photo.id) { image = await Self.load(photo.id) }
    }

    static func load(_ id: String) async -> UIImage? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        let options = PHImageRequestOptions()
        // Con .highQualityFormat la risposta arriva una sola volta (immagine o nil, anche in caso
        // di errore o annullamento): la continuazione riprende sempre, ed esattamente una volta.
        // Con .opportunistic poteva arrivare solo l'anteprima sgranata e l'attesa restare aperta.
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        return await withCheckedContinuation { continuation in
            var resumed = false
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 220, height: 220),
                                                  contentMode: .aspectFill, options: options) { image, _ in
                guard !resumed else { return }
                resumed = true
                continuation.resume(returning: image)
            }
        }
    }
}
