import Foundation
import Photos
import CoreGraphics
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// Una foto della libreria di Foto (iCloud Foto), vista tramite PhotoKit.
public struct LibraryPhoto: Identifiable, Hashable, Sendable {
    public let id: String            // localIdentifier di PhotoKit
    public let width: Int
    public let height: Int
    public let date: Date?
    public let isFavorite: Bool
    public let isScreenshot: Bool
    public let isEdited: Bool
    public let hash: UInt64
    public var pixels: Int { width * height }
}

public struct LibraryGroup: Identifiable, Hashable, Sendable {
    public let id = UUID()
    /// .exact = stessa foto (stesse dimensioni, stesso istante, impronta quasi uguale); .similar = simili.
    public let kind: PhotoGroup.Kind
    /// La prima è quella proposta da tenere.
    public let photos: [LibraryPhoto]

    public init(kind: PhotoGroup.Kind, photos: [LibraryPhoto]) {
        self.kind = kind
        self.photos = photos
    }
}

public enum PhotoLibraryError: LocalizedError {
    case denied
    public var errorDescription: String? {
        L("OmniTools non ha accesso a Foto. Concedilo in Impostazioni di Sistema › Privacy e sicurezza › Foto › OmniTools (accesso completo).")
    }
}

/// Lettura della libreria di Foto e operazioni sicure (album da controllare, «Eliminati di recente»).
public enum PhotoLibraryScanner {
    public static func requestAccess() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return status == .authorized
    }

    /// Dati di una foto letti una volta sola dall'elenco di Foto.
    struct AssetInfo: Sendable {
        let index: Int
        let id: String
        let width: Int
        let height: Int
        let created: Date?
        let modified: Date?
        let isFavorite: Bool
        let isScreenshot: Bool
        let isEdited: Bool
    }

    /// Risultato di un blocco di foto: (posizione nell'elenco, foto) e nuove voci di cache.
    struct LibraryBlock: Sendable {
        /// Foto del blocco esaminate (anche quelle saltate), per l'avanzamento.
        let count: Int
        let photos: [(Int, LibraryPhoto)]
        let entries: [String: PhotoHashCache.Entry]
    }

    /// L'elenco di Foto si legge da più thread solo in lettura (PhotoKit lo consente).
    final class AssetList: @unchecked Sendable {
        let assets: PHFetchResult<PHAsset>
        init(_ assets: PHFetchResult<PHAsset>) { self.assets = assets }
    }

    /// Contenitore per la miniatura consegnata da PhotoKit (la richiesta è sincrona).
    final class ImageHolder: @unchecked Sendable {
        var image: CGImage?
    }

    /// Legge tutte le foto (non i video) e ne calcola l'impronta dalle miniature locali:
    /// non scarica gli originali da iCloud. Le foto con impronta già nota (stesso identificatore
    /// e stessa data di modifica) non vengono richieste di nuovo. Restituisce anche la cache
    /// aggiornata (nil se non ne è stata data una), da salvare con `save()`.
    public static func scan(cache: PhotoHashCache?,
                            progress: @escaping @Sendable (Int, Int) -> Void,
                            isCancelled: @escaping @Sendable () -> Bool) async -> ([LibraryPhoto], PhotoHashCache?) {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let assets = PHAsset.fetchAssets(with: .image, options: options)
        let total = assets.count

        // Elenco dei metadati su un solo thread.
        var infos: [AssetInfo] = []
        infos.reserveCapacity(total)
        for i in 0..<total {
            if i % 1000 == 0 && isCancelled() { return ([], cache) }
            let a = assets.object(at: i)
            infos.append(AssetInfo(index: i, id: a.localIdentifier, width: a.pixelWidth, height: a.pixelHeight,
                                   created: a.creationDate, modified: a.modificationDate, isFavorite: a.isFavorite,
                                   isScreenshot: a.mediaSubtypes.contains(.photoScreenshot),
                                   isEdited: a.hasAdjustments))
        }
        progress(0, total)

        let list = AssetList(assets)
        let known = cache?.entries ?? [:]
        let now = Date()
        let blockSize = 64
        let blocks: [[AssetInfo]] = stride(from: 0, to: total, by: blockSize).map {
            Array(infos[$0..<min($0 + blockSize, total)])
        }
        let width = max(1, min(ProcessInfo.processInfo.activeProcessorCount, 6))

        let parts: [LibraryBlock] = await withTaskGroup(of: LibraryBlock.self) { group in
            var out: [LibraryBlock] = []
            out.reserveCapacity(blocks.count)
            var next = 0
            var done = 0
            while next < blocks.count && next < width {
                let block = blocks[next]
                group.addTask { PhotoLibraryScanner.hashBlock(block, list: list, known: known, now: now, isCancelled: isCancelled) }
                next += 1
            }
            while let part = await group.next() {
                out.append(part)
                done += part.count
                progress(min(done, total), total)
                if next < blocks.count && !isCancelled() {
                    let block = blocks[next]
                    group.addTask { PhotoLibraryScanner.hashBlock(block, list: list, known: known, now: now, isCancelled: isCancelled) }
                    next += 1
                }
            }
            return out
        }

        var all: [(Int, LibraryPhoto)] = []
        all.reserveCapacity(total)
        var fresh: [String: PhotoHashCache.Entry] = [:]
        for part in parts {
            all.append(contentsOf: part.photos)
            fresh.merge(part.entries) { _, new in new }
        }
        if !isCancelled() { progress(total, total) }
        var updated = cache
        updated?.merge(fresh)
        // Stesso ordine di Foto (dalla più vecchia), qualunque sia l'ordine in cui i blocchi sono finiti.
        return (all.sorted { $0.0 < $1.0 }.map { $0.1 }, updated)
    }

    /// Impronte di un blocco di foto: dalla cache se note, altrimenti dalla miniatura locale.
    /// Le foto senza miniatura locale si saltano e non vanno in cache (alla prossima analisi si riprova).
    static func hashBlock(_ block: [AssetInfo], list: AssetList, known: [String: PhotoHashCache.Entry],
                          now: Date, isCancelled: () -> Bool) -> LibraryBlock {
        if isCancelled() { return LibraryBlock(count: 0, photos: [], entries: [:]) }
        let manager = PHImageManager.default()
        let request = PHImageRequestOptions()
        request.isSynchronous = true
        request.deliveryMode = .fastFormat
        request.resizeMode = .fast
        request.isNetworkAccessAllowed = false
        // Ripiego per le foto appena arrivate, che non hanno ancora la miniatura veloce: si ricava
        // dal file, se è sul dispositivo (sempre senza scaricare da iCloud).
        let fallback = PHImageRequestOptions()
        fallback.isSynchronous = true
        fallback.deliveryMode = .highQualityFormat
        fallback.resizeMode = .fast
        fallback.isNetworkAccessAllowed = false

        var photos: [(Int, LibraryPhoto)] = []
        photos.reserveCapacity(block.count)
        var entries: [String: PhotoHashCache.Entry] = [:]
        for info in block {
            let key = PhotoHashCache.key(assetID: info.id, modified: info.modified)
            let hash: UInt64
            if var entry = known[key], let h = entry.hash {
                hash = h
                entry.used = now
                entries[key] = entry
            } else {
                let holder = ImageHolder()
                for options in [request, fallback] where holder.image == nil {
                    manager.requestImage(for: list.assets.object(at: info.index), targetSize: CGSize(width: 64, height: 64),
                                         contentMode: .aspectFit, options: options) { image, _ in
                        #if canImport(AppKit)
                        holder.image = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                        #else
                        holder.image = image?.cgImage
                        #endif
                    }
                }
                guard let cg = holder.image, let h = PhotoScanner.dHash(cg) else { continue }
                hash = h
                entries[key] = PhotoHashCache.Entry(hash: h, width: info.width, height: info.height,
                                                    date: info.created, hasCaptureDate: info.created != nil,
                                                    used: now)
            }
            photos.append((info.index, LibraryPhoto(id: info.id, width: info.width, height: info.height,
                                                    date: info.created, isFavorite: info.isFavorite,
                                                    isScreenshot: info.isScreenshot, isEdited: info.isEdited,
                                                    hash: hash)))
        }
        return LibraryBlock(count: block.count, photos: photos, entries: entries)
    }

    public static func groups(_ photos: [LibraryPhoto], similarity: Int,
                              isCancelled: () -> Bool = { false }) -> [LibraryGroup] {
        let candidates = photos.filter { PhotoScanner.isInformative($0.hash) && $0.height > 0 }
        let clusters = PhotoScanner.cluster(hashes: candidates.map(\.hash),
                                            ratios: candidates.map { Double($0.width) / Double($0.height) },
                                            similarity: similarity, isCancelled: isCancelled)
        return clusters.map { idx in
            let items = idx.map { candidates[$0] }.sorted(by: better)
            return LibraryGroup(kind: isSamePhoto(items) ? .exact : .similar, photos: items)
        }
        .sorted { $0.photos.count > $1.photos.count }
    }

    /// Stesse dimensioni, scattate nello stesso secondo e impronta quasi uguale: è la stessa foto importata più volte.
    static func isSamePhoto(_ items: [LibraryPhoto]) -> Bool {
        guard let first = items.first, let d0 = first.date else { return false }
        return items.allSatisfy {
            $0.width == first.width && $0.height == first.height
                && ($0.hash ^ first.hash).nonzeroBitCount <= 2
                && $0.date.map { abs($0.timeIntervalSince(d0)) < 1 } == true
        }
    }

    /// Quale tenere: preferita, poi più pixel, poi con modifiche, poi non screenshot, poi la più vecchia (l'originale).
    static func better(_ a: LibraryPhoto, _ b: LibraryPhoto) -> Bool {
        if a.isFavorite != b.isFavorite { return a.isFavorite }
        if a.pixels != b.pixels { return a.pixels > b.pixels }
        if a.isEdited != b.isEdited { return a.isEdited }
        if a.isScreenshot != b.isScreenshot { return !a.isScreenshot }
        return (a.date ?? .distantFuture) < (b.date ?? .distantFuture)
    }

    // MARK: - Azioni

    public static let reviewAlbumName = "OmniTools – da controllare"

    /// Aggiunge le foto a un album da controllare in Foto (nessuna foto viene eliminata).
    public static func addToReviewAlbum(_ ids: [String]) async throws {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        let albums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
        var existing: PHAssetCollection?
        albums.enumerateObjects { c, _, stop in
            if c.localizedTitle == reviewAlbumName { existing = c; stop.pointee = true }
        }
        let album = existing
        try await PHPhotoLibrary.shared().performChanges {
            let request = album.flatMap { PHAssetCollectionChangeRequest(for: $0) }
                ?? PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: reviewAlbumName)
            request.addAssets(assets)
        }
    }

    /// Elimina le foto: macOS chiede conferma e le sposta in «Eliminati di recente» (30 giorni).
    public static func delete(_ ids: [String]) async throws {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(assets)
        }
    }
}
