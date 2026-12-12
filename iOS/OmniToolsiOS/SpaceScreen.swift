import SwiftUI
import Photos
import UIKit

/// Cosa occupa spazio nella libreria di Foto: foto e video salvati da WhatsApp, video grandi, screenshot.
/// I file dentro WhatsApp non sono raggiungibili da nessuna app: qui ci sono quelli finiti nel rullino.
@MainActor
final class SpaceModel: ObservableObject {
    enum Category: String, CaseIterable, Identifiable {
        case whatsapp = "WhatsApp", videos = "Video grandi", screenshots = "Screenshot"
        var id: String { rawValue }
        /// Nome mostrato nel selettore (tradotto; il rawValue resta l'identificativo).
        var title: String {
            switch self {
            case .whatsapp: "WhatsApp"
            case .videos: L("Video grandi")
            case .screenshots: L("Screenshot")
            }
        }
        var icon: String {
            switch self {
            case .whatsapp: "bubble.left.and.bubble.right"
            case .videos: "video"
            case .screenshots: "camera.viewfinder"
            }
        }
    }

    struct Item: Identifiable, Hashable {
        let id: String
        let bytes: Int64
        let date: Date?
        let isVideo: Bool
        let duration: TimeInterval
    }

    @Published var category: Category = .whatsapp
    @Published var items: [Item] = []
    @Published var selected: Set<String> = []
    @Published var loading = false
    @Published var message: String?
    @Published var noWhatsAppAlbum = false
    private var assets: [String: PHAsset] = [:]

    var selectedBytes: Int64 { items.filter { selected.contains($0.id) }.reduce(0) { $0 + $1.bytes } }
    var totalBytes: Int64 { items.reduce(0) { $0 + $1.bytes } }

    func load() {
        loading = true
        message = nil
        selected = []
        let category = category
        Task {
            let (found, map, noAlbum) = await Self.fetch(category)
            guard category == self.category else { return }
            items = found
            assets = map
            noWhatsAppAlbum = noAlbum
            loading = false
        }
    }

    nonisolated static func fetch(_ category: Category) async -> ([Item], [String: PHAsset], Bool) {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        var result: PHFetchResult<PHAsset>?
        var noAlbum = false
        switch category {
        case .whatsapp:
            let albums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
            var album: PHAssetCollection?
            albums.enumerateObjects { c, _, stop in
                if c.localizedTitle?.localizedCaseInsensitiveContains("whatsapp") == true { album = c; stop.pointee = true }
            }
            if let album { result = PHAsset.fetchAssets(in: album, options: options) } else { noAlbum = true }
        case .videos:
            result = PHAsset.fetchAssets(with: .video, options: options)
        case .screenshots:
            options.predicate = NSPredicate(format: "(mediaSubtypes & %d) != 0", PHAssetMediaSubtype.photoScreenshot.rawValue)
            result = PHAsset.fetchAssets(with: .image, options: options)
        }
        var items: [Item] = []
        var map: [String: PHAsset] = [:]
        result?.enumerateObjects { asset, _, _ in
            let bytes = Self.size(of: asset)
            if category == .videos, bytes < 50_000_000 { return }
            map[asset.localIdentifier] = asset
            items.append(Item(id: asset.localIdentifier, bytes: bytes, date: asset.creationDate,
                              isVideo: asset.mediaType == .video, duration: asset.duration))
        }
        if category == .videos { items.sort { $0.bytes > $1.bytes } }
        return (items, map, noAlbum)
    }

    /// Dimensione dell'originale. PhotoKit non la espone in modo ufficiale: si legge «fileSize» solo
    /// se la risorsa la offre davvero (senza controllo, un iOS futuro che la togliesse farebbe chiudere l'app).
    /// Altrimenti si stima da risoluzione e durata, così l'elenco resta ordinabile.
    nonisolated static func size(of asset: PHAsset) -> Int64 {
        let key = NSSelectorFromString("fileSize")
        let exact = PHAssetResource.assetResources(for: asset).reduce(Int64(0)) { sum, r in
            guard r.responds(to: key) else { return sum }
            return sum + ((r.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0)
        }
        return exact > 0 ? exact : estimatedSize(of: asset)
    }

    /// Stima prudente: video HEVC ~ 0,12 bit per pixel per fotogramma a 30 fps; foto HEIC ~ 0,25 byte per pixel.
    nonisolated static func estimatedSize(of asset: PHAsset) -> Int64 {
        let pixels = Double(asset.pixelWidth * asset.pixelHeight)
        guard pixels > 0 else { return 0 }
        if asset.mediaType == .video {
            return Int64(pixels * 30 * 0.12 / 8 * max(asset.duration, 1))
        }
        return Int64(pixels * 0.25)
    }

    func selectAll() { selected = Set(items.map(\.id)) }

    func delete() {
        let chosen = selected.compactMap { assets[$0] }
        guard !chosen.isEmpty else { return }
        let freed = selectedBytes
        Task {
            do {
                // iOS mostra la sua conferma; le foto restano 30 giorni in «Eliminati di recente».
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.deleteAssets(chosen as NSArray)
                }
                message = L("Eliminati \(chosen.count) elementi (\(ByteCountFormatter.string(fromByteCount: freed, countStyle: .file))). Restano 30 giorni in Foto › Eliminati di recente: svuotalo per liberare lo spazio subito.")
                load()
            } catch {
                message = L("Nessun elemento eliminato.")
            }
        }
    }
}

struct SpaceScreen: View {
    @StateObject private var model = SpaceModel()
    @State private var authorized = [PHAuthorizationStatus.authorized, .limited].contains(PHPhotoLibrary.authorizationStatus(for: .readWrite))

    var body: some View {
        NavigationStack {
            Group {
                if !authorized {
                    ContentUnavailableView {
                        Label("Serve l'accesso a Foto", systemImage: "photo")
                    } actions: {
                        Button("Consenti") {
                            Task {
                                let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                                authorized = [PHAuthorizationStatus.authorized, .limited].contains(status)
                                if authorized { model.load() }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    list
                }
            }
            .navigationTitle("Spazio")
            .toolbar {
                if !model.items.isEmpty {
                    Button(model.selected.count == model.items.count ? L("Nessuno") : L("Tutti")) {
                        if model.selected.count == model.items.count { model.selected = [] } else { model.selectAll() }
                    }
                }
            }
        }
        .onAppear { if authorized && model.items.isEmpty { model.load() } }
    }

    private var list: some View {
        List {
            Section {
                Picker("Cosa", selection: $model.category) {
                    ForEach(SpaceModel.Category.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
                }
                .pickerStyle(.segmented)
                .onChange(of: model.category) { _, _ in model.load() }
                if model.loading {
                    ProgressView("Calcolo le dimensioni…")
                } else {
                    Text("\(model.items.count) elementi · \(ByteCountFormatter.string(fromByteCount: model.totalBytes, countStyle: .file))")
                        .foregroundStyle(.secondary)
                }
            } footer: {
                footer
            }
            if !model.selected.isEmpty {
                Section {
                    Button(role: .destructive) { model.delete() } label: {
                        Label("Elimina \(model.selected.count) (\(ByteCountFormatter.string(fromByteCount: model.selectedBytes, countStyle: .file)))",
                              systemImage: "trash")
                    }
                }
            }
            if let m = model.message {
                Section { Text(m).font(.callout) }
            }
            Section {
                ForEach(model.items) { item in
                    Button { toggle(item) } label: { row(item) }.buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder private var footer: some View {
        switch model.category {
        case .whatsapp:
            if model.noWhatsAppAlbum {
                Text("Non c'è l'album «WhatsApp» in Foto: WhatsApp non salva nel rullino. I file restano dentro WhatsApp: liberali da WhatsApp › Impostazioni › Spazio e dati › Gestisci spazio.")
            } else {
                Text("Foto e video che WhatsApp ha salvato nel rullino: restano comunque nelle chat. Per non farli tornare: WhatsApp › Impostazioni › Chat › «Salva nel rullino» spento.")
            }
        case .videos:
            Text("Video più grandi di 50 MB, dal più pesante. Prima di eliminare, se vuoi tenerli, copiali sul Mac con OmniTools › iPhone e iPad.")
        case .screenshots:
            Text("Gli screenshot si accumulano in fretta e quasi mai servono a lungo.")
        }
    }

    private func toggle(_ item: SpaceModel.Item) {
        if model.selected.contains(item.id) { model.selected.remove(item.id) } else { model.selected.insert(item.id) }
    }

    private func row(_ item: SpaceModel.Item) -> some View {
        HStack(spacing: 12) {
            Thumbnail(id: item.id).frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file)).bold()
                HStack(spacing: 6) {
                    if let d = item.date { Text(d, format: .dateTime.day().month().year()) }
                    if item.isVideo { Text(Duration.seconds(item.duration).formatted(.time(pattern: .minuteSecond))) }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: model.selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
                .font(.title3).foregroundStyle(model.selected.contains(item.id) ? Color.red : .secondary)
        }
        .contentShape(Rectangle())
    }
}

/// Miniatura di un elemento della libreria.
private struct Thumbnail: View {
    let id: String
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFill() } else { Rectangle().fill(.quaternary) }
        }
        .task(id: id) {
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return }
            let options = PHImageRequestOptions()
            options.deliveryMode = .opportunistic
            options.isNetworkAccessAllowed = false
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 112, height: 112),
                                                  contentMode: .aspectFill, options: options) { img, _ in
                if let img { Task { @MainActor in image = img } }
            }
        }
    }
}
