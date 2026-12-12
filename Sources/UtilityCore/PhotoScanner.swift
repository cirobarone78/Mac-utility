import Foundation
import ImageIO
import CoreGraphics

/// Una foto (o un video) trovata su disco.
public struct PhotoItem: Identifiable, Hashable, Sendable {
    public let url: URL
    public let bytes: Int64
    /// Pixel totali (larghezza × altezza); 0 se non noti.
    public let pixels: Int
    public let width: Int
    public let height: Int
    /// Data di scatto (EXIF) se c'è, altrimenti la data di creazione del file.
    public let date: Date?
    public let hasCaptureDate: Bool
    /// Impronta visiva (dHash a 64 bit); nil per video o immagini illeggibili.
    public let visualHash: UInt64?
    public let isVideo: Bool
    public var id: URL { url }
    /// Foto o video (gli altri file servono solo per i doppioni identici).
    public var isMedia: Bool {
        let ext = url.pathExtension.lowercased()
        return PhotoScanner.imageExtensions.contains(ext) || PhotoScanner.videoExtensions.contains(ext)
    }
}

public struct PhotoGroup: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable { case exact, similar }
    public let id = UUID()
    public let kind: Kind
    /// Ordinate dalla migliore: la prima è quella proposta da tenere.
    public let items: [PhotoItem]
    public var wasted: Int64 { items.dropFirst().reduce(0) { $0 + $1.bytes } }

    public init(kind: Kind, items: [PhotoItem]) {
        self.kind = kind
        self.items = items
    }
}

public struct PhotoScanResult: Sendable {
    public var items: [PhotoItem] = []
    /// File presenti solo nel cloud (non scaricati sul Mac): non analizzati.
    public var notDownloaded: [URL] = []
    public var notDownloadedBytes: Int64 = 0
    /// Immagini la cui impronta era già nota (non riaperte).
    public var fromCache = 0
}

/// Un file trovato dall'enumerazione, non ancora aperto.
struct FileCandidate: Sendable {
    let url: URL
    let bytes: Int64
    let created: Date?
    let modified: Date?
    let isVideo: Bool
    let isImage: Bool
}

/// Un blocco di file già letti (o presi dalla cache), con la sua posizione nell'elenco.
struct HashedBlock: Sendable {
    let index: Int
    let items: [PhotoItem]
    let entries: [String: PhotoHashCache.Entry]
    let fromCache: Int
}

/// Legge le foto di una cartella (anche iCloud Drive o Google Drive), trova doppioni e simili.
public struct PhotoScanner: Sendable {
    public static let imageExtensions: Set<String> = ["jpg", "jpeg", "heic", "heif", "png", "tif", "tiff",
                                                      "gif", "webp", "bmp", "dng", "cr2", "cr3", "nef", "arw", "raf", "orf"]
    public static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "avi", "3gp"]

    /// Se false, i file non scaricati vengono saltati (leggerli li scaricherebbe dal cloud).
    public var includeNotDownloaded = false
    public var includeVideos = true
    /// Anche documenti, PDF, archivi… (solo copie identiche, confrontate per contenuto).
    public var includeAllFiles = false

    public init(includeNotDownloaded: Bool = false, includeVideos: Bool = true, includeAllFiles: Bool = false) {
        self.includeNotDownloaded = includeNotDownloaded
        self.includeVideos = includeVideos
        self.includeAllFiles = includeAllFiles
    }

    // MARK: - Lettura

    /// Prima fase: elenca i file senza aprirli (veloce, dà il totale per l'avanzamento).
    func collectFiles(_ root: URL, policy: SafetyPolicy, isCancelled: () -> Bool)
        -> (media: [FileCandidate], other: [PhotoItem], notDownloaded: [URL], notDownloadedBytes: Int64) {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .fileAllocatedSizeKey,
                                      .totalFileAllocatedSizeKey, .creationDateKey, .contentModificationDateKey,
                                      .ubiquitousItemDownloadingStatusKey, .isUbiquitousItemKey]
        var media: [FileCandidate] = []
        var other: [PhotoItem] = []
        var notDownloaded: [URL] = []
        var notDownloadedBytes: Int64 = 0
        let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                               options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                               errorHandler: { _, _ in true })
        while let url = e?.nextObject() as? URL {
            if isCancelled() { break }
            let ext = url.pathExtension.lowercased()
            let isVideo = Self.videoExtensions.contains(ext)
            let isImage = Self.imageExtensions.contains(ext)
            guard isImage || (includeVideos && isVideo) || (includeAllFiles && !isVideo),
                  let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true,
                  !policy.isProtected(url) else { continue }
            let size = Int64(v.fileSize ?? 0)

            if !Self.isLocal(v, size: size) && !includeNotDownloaded {
                notDownloaded.append(url)
                notDownloadedBytes += size
                continue
            }
            if isImage || isVideo {
                media.append(FileCandidate(url: url, bytes: size, created: v.creationDate,
                                           modified: v.contentModificationDate, isVideo: isVideo, isImage: isImage))
            } else {
                other.append(PhotoItem(url: url, bytes: size, pixels: 0, width: 0, height: 0, date: v.creationDate,
                                       hasCaptureDate: false, visualHash: nil, isVideo: false))
            }
        }
        return (media, other, notDownloaded, notDownloadedBytes)
    }

    /// Lettura su un solo thread e senza cache (usata dai test e come riferimento).
    public func scan(_ root: URL, policy: SafetyPolicy,
                     progress: (Int) -> Void = { _ in },
                     isCancelled: () -> Bool = { false }) -> PhotoScanResult {
        let files = collectFiles(root, policy: policy, isCancelled: isCancelled)
        var result = PhotoScanResult()
        result.notDownloaded = files.notDownloaded
        result.notDownloadedBytes = files.notDownloadedBytes
        result.items.reserveCapacity(files.media.count + files.other.count)
        for f in files.media {
            if isCancelled() { break }
            result.items.append(Self.read(f.url, bytes: f.bytes, created: f.created, isVideo: f.isVideo))
            if result.items.count % 100 == 0 { progress(result.items.count) }
        }
        result.items.append(contentsOf: files.other)
        return result
    }

    /// Lettura in parallelo con la cache delle impronte: le foto già note non si riaprono.
    /// Restituisce anche la cache aggiornata (nil se non ne è stata data una), da salvare con `save()`.
    public func scan(_ root: URL, policy: SafetyPolicy, cache: PhotoHashCache?,
                     progress: @escaping @Sendable (Int, Int) -> Void,
                     isCancelled: @escaping @Sendable () -> Bool) async -> (PhotoScanResult, PhotoHashCache?) {
        let files = collectFiles(root, policy: policy, isCancelled: isCancelled)
        var result = PhotoScanResult()
        result.notDownloaded = files.notDownloaded
        result.notDownloadedBytes = files.notDownloadedBytes
        let media = files.media
        let total = media.count
        progress(0, total)

        let known = cache?.entries ?? [:]
        let now = Date()
        let blockSize = 64
        let ranges: [Range<Int>] = stride(from: 0, to: total, by: blockSize).map { $0..<min($0 + blockSize, total) }
        let width = max(1, min(ProcessInfo.processInfo.activeProcessorCount, 8))

        // Blocchi in parallelo, mai più di `width` insieme.
        let parts: [HashedBlock] = await withTaskGroup(of: HashedBlock.self) { group in
            var out: [HashedBlock] = []
            out.reserveCapacity(ranges.count)
            var next = 0
            var done = 0
            while next < ranges.count && next < width {
                let index = next
                let block = Array(media[ranges[index]])
                group.addTask { Self.hashBlock(index: index, files: block, known: known, now: now, isCancelled: isCancelled) }
                next += 1
            }
            while let part = await group.next() {
                out.append(part)
                done += part.items.count
                progress(done, total)
                if next < ranges.count && !isCancelled() {
                    let index = next
                    let block = Array(media[ranges[index]])
                    group.addTask { Self.hashBlock(index: index, files: block, known: known, now: now, isCancelled: isCancelled) }
                    next += 1
                }
            }
            return out
        }

        // Stesso ordine dell'enumerazione, qualunque sia l'ordine in cui i blocchi sono finiti.
        var fresh: [String: PhotoHashCache.Entry] = [:]
        result.items.reserveCapacity(total + files.other.count)
        for part in parts.sorted(by: { $0.index < $1.index }) {
            result.items.append(contentsOf: part.items)
            result.fromCache += part.fromCache
            fresh.merge(part.entries) { _, new in new }
        }
        result.items.append(contentsOf: files.other)

        var updated = cache
        updated?.merge(fresh)
        return (result, updated)
    }

    /// Legge un blocco di file: dalla cache se l'impronta è nota, altrimenti aprendo l'immagine.
    /// I video non si aprono e non vanno in cache.
    static func hashBlock(index: Int, files: [FileCandidate], known: [String: PhotoHashCache.Entry],
                          now: Date, isCancelled: () -> Bool) -> HashedBlock {
        if isCancelled() { return HashedBlock(index: index, items: [], entries: [:], fromCache: 0) }
        var items: [PhotoItem] = []
        items.reserveCapacity(files.count)
        var entries: [String: PhotoHashCache.Entry] = [:]
        var hits = 0
        for f in files {
            guard f.isImage && !f.isVideo else {
                items.append(read(f.url, bytes: f.bytes, created: f.created, isVideo: f.isVideo))
                continue
            }
            let key = PhotoHashCache.key(path: f.url.path, size: f.bytes, modified: f.modified)
            if var entry = known[key] {
                items.append(PhotoItem(url: f.url, bytes: f.bytes, pixels: entry.width * entry.height,
                                       width: entry.width, height: entry.height,
                                       date: entry.date ?? f.created, hasCaptureDate: entry.hasCaptureDate,
                                       visualHash: entry.hash, isVideo: false))
                entry.used = now
                entries[key] = entry
                hits += 1
            } else {
                let item = read(f.url, bytes: f.bytes, created: f.created, isVideo: false)
                items.append(item)
                entries[key] = PhotoHashCache.Entry(hash: item.visualHash, width: item.width, height: item.height,
                                                    date: item.hasCaptureDate ? item.date : nil,
                                                    hasCaptureDate: item.hasCaptureDate, used: now)
            }
        }
        return HashedBlock(index: index, items: items, entries: entries, fromCache: hits)
    }

    /// Un file "segnaposto" del cloud non occupa spazio sul disco finché non viene scaricato.
    static func isLocal(_ v: URLResourceValues, size: Int64) -> Bool {
        if let status = v.ubiquitousItemDownloadingStatus {
            return status == .current || status == .downloaded
        }
        let allocated = v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? Int(size)
        return !(size > 0 && allocated == 0)
    }

    static func read(_ url: URL, bytes: Int64, created: Date?, isVideo: Bool) -> PhotoItem {
        guard !isVideo, let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return PhotoItem(url: url, bytes: bytes, pixels: 0, width: 0, height: 0, date: created,
                             hasCaptureDate: false, visualHash: nil, isVideo: isVideo)
        }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        let h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let capture = captureDate(props)
        return PhotoItem(url: url, bytes: bytes, pixels: w * h, width: w, height: h,
                         date: capture ?? created, hasCaptureDate: capture != nil,
                         visualHash: dHash(src), isVideo: false)
    }

    static func captureDate(_ props: [CFString: Any]) -> Date? {
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let raw = exif?[kCGImagePropertyExifDateTimeOriginal] as? String
            ?? exif?[kCGImagePropertyExifDateTimeDigitized] as? String
            ?? tiff?[kCGImagePropertyTIFFDateTime] as? String
        guard let raw else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return f.date(from: raw)
    }

    /// Impronta visiva "difference hash": miniatura 9×8 in grigi, 1 bit per ogni confronto tra pixel vicini.
    /// Due foto uguali ma ridimensionate o ricompresse hanno impronte quasi identiche.
    static func dHash(_ src: CGImageSource) -> UInt64? {
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return dHash(thumb)
    }

    public static func dHash(_ thumb: CGImage) -> UInt64? {
        var pixels = [UInt8](repeating: 0, count: 9 * 8)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: 9, height: 8, bitsPerComponent: 8,
                                      bytesPerRow: 9, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(thumb, in: CGRect(x: 0, y: 0, width: 9, height: 8))
            return true
        }
        guard drawn else { return nil }
        return dHash(gray9x8: pixels)
    }

    /// Impronta da una miniatura 9×8 in grigi già pronta (72 byte, riga per riga).
    /// Un bit a 1 quando un pixel è più chiaro di quello alla sua destra; la prima riga dà i bit più alti.
    /// Un buffer della misura sbagliata dà 0 (impronta "uniforme", esclusa dai confronti).
    public static func dHash(gray9x8 pixels: [UInt8]) -> UInt64 {
        guard pixels.count == 9 * 8 else { return 0 }
        var hash: UInt64 = 0
        for row in 0..<8 {
            for col in 0..<8 {
                hash <<= 1
                if pixels[row * 9 + col] > pixels[row * 9 + col + 1] { hash |= 1 }
            }
        }
        return hash
    }

    // MARK: - Doppioni

    /// - Parameter similarity: differenza massima tra impronte (0 = identiche, 10 = abbastanza simili).
    public static func groups(_ items: [PhotoItem], similarity: Int = 6,
                              isCancelled: () -> Bool = { false }) -> [PhotoGroup] {
        var groups: [PhotoGroup] = []
        var used = Set<URL>()

        // 1. Copie identiche: stessa dimensione, poi stessa impronta di tre campioni (inizio, metà, fine),
        // infine stessa impronta SHA-256 dell'intero file. Il file intero si legge solo se i campioni coincidono.
        var pending: [[PhotoItem]] = []
        for sameSize in Dictionary(grouping: items, by: \.bytes).values where sameSize.count > 1 {
            if isCancelled() { return groups }
            let size = sameSize[0].bytes
            // File vuoti: niente campioni da leggere, passano direttamente al confronto completo (come prima).
            if size == 0 { pending.append(sameSize); continue }
            for partial in Dictionary(grouping: sameSize, by: { DuplicateFinder.sampleHash($0.url, size: size) })
            where partial.key != nil && partial.value.count > 1 {
                pending.append(partial.value)
            }
        }
        if isCancelled() { return groups }
        let digests = fullHashes(pending.flatMap { $0.map(\.url) })
        var offset = 0
        for bucket in pending {
            let keyed = bucket.indices.map { (digests[offset + $0], bucket[$0]) }
            offset += bucket.count
            for same in Dictionary(grouping: keyed, by: { $0.0 })
            where same.key != nil && same.value.count > 1 {
                let copies = same.value.map { $0.1 }
                groups.append(PhotoGroup(kind: .exact, items: copies.sorted(by: better)))
                used.formUnion(copies.map(\.url))
            }
        }

        // 2. Foto simili: impronte visive vicine (copie ridimensionate, ricompresse, raffiche).
        // Esclusi: immagini quasi uniformi (pagine bianche, schermate nere), la cui impronta
        // è sempre simile anche quando il contenuto è diverso.
        let candidates = items.filter {
            guard !used.contains($0.url), let h = $0.visualHash else { return false }
            return isInformative(h)
        }
        let clusters = cluster(hashes: candidates.map { $0.visualHash! },
                               ratios: candidates.map { $0.height > 0 ? Double($0.width) / Double($0.height) : 0 },
                               similarity: similarity, isCancelled: isCancelled)
        for c in clusters {
            groups.append(PhotoGroup(kind: .similar, items: c.map { candidates[$0] }.sorted(by: better)))
        }
        return groups.sorted { $0.wasted > $1.wasted }
    }

    /// SHA-256 completo di più file in parallelo; nil per i file illeggibili. Stesso ordine degli URL.
    static func fullHashes(_ urls: [URL]) -> [String?] {
        guard !urls.isEmpty else { return [] }
        let results = LockedList<(Int, String?)>()
        DispatchQueue.concurrentPerform(iterations: urls.count) { i in
            results.append([(i, DuplicateFinder.hash(urls[i], limit: nil))])
        }
        var out = [String?](repeating: nil, count: urls.count)
        for (i, digest) in results.take() { out[i] = digest }
        return out
    }

    /// Chiave delle voci interscambiabili: stessa impronta e stesse proporzioni (bit per bit).
    private struct HashKey: Hashable {
        let hash: UInt64
        let ratio: UInt64
    }

    /// Raggruppa gli elementi con impronte vicine e stesse proporzioni (una foto verticale
    /// e una orizzontale non sono "la stessa"). Restituisce gli indici di ogni gruppo.
    ///
    /// Le voci con impronta e proporzioni identiche si confrontano una volta sola (sono comunque
    /// nello stesso gruppo); i confronti tra le altre si fanno in parallelo. I gruppi sono gli stessi
    /// del confronto di tutte le coppie: l'unione non dipende dall'ordine in cui si trovano i legami.
    public static func cluster(hashes: [UInt64], ratios: [Double], similarity: Int,
                               isCancelled: () -> Bool = { false }) -> [[Int]] {
        let n = min(hashes.count, ratios.count)
        // Con soglia negativa nessuna coppia è vicina, nemmeno due impronte uguali.
        guard n > 1, similarity >= 0 else { return [] }

        // 1. Voci identiche: un rappresentante per chiave. Le proporzioni NaN non sono uguali a nulla:
        // restano da sole come nel confronto a coppie.
        var members: [[Int]] = []
        var repHashes: [UInt64] = []
        var repRatios: [Double] = []
        var seen: [HashKey: Int] = [:]
        for i in 0..<n {
            if !ratios[i].isNaN {
                let key = HashKey(hash: hashes[i], ratio: ratios[i].bitPattern)
                if let r = seen[key] { members[r].append(i); continue }
                seen[key] = members.count
            }
            members.append([i])
            repHashes.append(hashes[i])
            repRatios.append(ratios[i])
        }

        // 2. Confronti tra i rappresentanti, a fasce di righe: ogni riga in parallelo raccoglie i suoi legami.
        // L'interruzione si controlla sul thread chiamante tra una fascia e l'altra.
        let m = members.count
        var sets = UnionFind(count: m)
        let band = 512
        var start = 0
        while start < m {
            if isCancelled() { return [] }
            let end = min(start + band, m)
            let edges = LockedList<(Int, Int)>()
            let h = repHashes, r = repRatios, base = start
            DispatchQueue.concurrentPerform(iterations: end - start) { k in
                let i = base + k
                var found: [(Int, Int)] = []
                let hi = h[i], ri = r[i]
                var j = i + 1
                while j < m {
                    if (hi ^ h[j]).nonzeroBitCount <= similarity && abs(ri - r[j]) < 0.03 { found.append((i, j)) }
                    j += 1
                }
                if !found.isEmpty { edges.append(found) }
            }
            for (a, b) in edges.take() { sets.union(a, b) }
            start = end
        }

        // 3. Ogni insieme di rappresentanti diventa l'insieme dei loro membri.
        var byRoot: [Int: [Int]] = [:]
        for rep in 0..<m { byRoot[sets.find(rep), default: []].append(contentsOf: members[rep]) }
        return byRoot.values.filter { $0.count > 1 }.map { $0.sorted() }.sorted { $0[0] < $1[0] }
    }

    /// Esclude immagini quasi uniformi (pagine bianche, schermate nere): la loro impronta
    /// assomiglia a tutte le altre uniformi anche quando il contenuto è diverso.
    public static func isInformative(_ hash: UInt64) -> Bool { (6...58).contains(hash.nonzeroBitCount) }

    /// Quale tenere: più pixel, poi file più grande, poi con data di scatto, poi nome senza "copia"/"(1)".
    static func better(_ a: PhotoItem, _ b: PhotoItem) -> Bool {
        if a.pixels != b.pixels { return a.pixels > b.pixels }
        if a.bytes != b.bytes { return a.bytes > b.bytes }
        if a.hasCaptureDate != b.hasCaptureDate { return a.hasCaptureDate }
        return FolderOrganizer.copyScore(a.url) < FolderOrganizer.copyScore(b.url)
    }
}

// MARK: - Riordino per anno e mese

public struct PhotoMove: Identifiable, Hashable, Sendable {
    public let item: PhotoItem
    /// Percorso relativo della cartella di destinazione, es. "2023/2023-07".
    public let folder: String
    public var id: URL { item.url }
}

public enum PhotoSorter {
    static let monthNames = ["01 gennaio", "02 febbraio", "03 marzo", "04 aprile", "05 maggio", "06 giugno",
                             "07 luglio", "08 agosto", "09 settembre", "10 ottobre", "11 novembre", "12 dicembre"]

    /// Cartella "AAAA/MM mese" di ogni foto; salta quelle già al posto giusto.
    public static func plan(_ items: [PhotoItem], root: URL) -> [PhotoMove] {
        let cal = Calendar(identifier: .gregorian)
        // Si riordinano solo foto e video: i documenti restano dove sono.
        return items.filter(\.isMedia).compactMap { item in
            let folder: String
            if let d = item.date {
                let y = cal.component(.year, from: d), m = cal.component(.month, from: d)
                folder = "\(y)/\(monthNames[m - 1])"
            } else {
                folder = "Senza data"
            }
            let dest = root.appendingPathComponent(folder, isDirectory: true).standardizedFileURL.path
            if item.url.deletingLastPathComponent().standardizedFileURL.path == dest { return nil }
            return PhotoMove(item: item, folder: folder)
        }
    }

    /// Esegue gli spostamenti e li registra in Cronologia (ripristinabili).
    public static func apply(_ moves: [PhotoMove], root: URL, policy: SafetyPolicy,
                             recordsFolder: URL = OperationLog.folder,
                             isCancelled: () -> Bool = { false }) -> OrganizeResult {
        let fm = FileManager.default
        var result = OrganizeResult()
        var done: [OperationRecord.Move] = []
        var created: [String] = []

        for move in moves where !policy.isProtected(move.item.url) {
            if isCancelled() { break }
            var dir = root
            for part in move.folder.split(separator: "/") {
                dir = dir.appendingPathComponent(String(part), isDirectory: true)
                if !fm.fileExists(atPath: dir.path) {
                    do {
                        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
                        created.append(dir.path)
                        result.createdFolders += 1
                    } catch {
                        result.errors.append("\(move.folder): \(error.localizedDescription)")
                    }
                }
            }
            let dest = FolderOrganizer.uniqueDestination(for: move.item.url.lastPathComponent, in: dir)
            do {
                try fm.moveItem(at: move.item.url, to: dest)
                done.append(.init(from: move.item.url.path, to: dest.path))
                result.moved += 1
            } catch {
                result.errors.append("\(move.item.url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        let record = OperationRecord(kind: "Riordino foto",
                                     summary: L("\(root.lastPathComponent): \(result.moved) foto in cartelle per anno e mese"),
                                     moves: done, createdFolders: created)
        OperationLog.save(record, in: recordsFolder)
        if !done.isEmpty { result.operationID = record.id }
        return result
    }
}

// MARK: - Insiemi disgiunti

/// Insiemi disgiunti con compressione di cammino.
public struct UnionFind {
    private var parent: [Int]

    public init(count: Int) {
        parent = Array(0..<max(0, count))
    }

    public mutating func find(_ i: Int) -> Int {
        var i = i
        while parent[i] != i {
            parent[i] = parent[parent[i]]
            i = parent[i]
        }
        return i
    }

    public mutating func union(_ a: Int, _ b: Int) {
        let ra = find(a), rb = find(b)
        if ra != rb { parent[rb] = ra }
    }

    /// Gli insiemi con almeno `minSize` elementi: indici in ordine crescente, insiemi ordinati per primo indice.
    public mutating func components(minSize: Int) -> [[Int]] {
        var byRoot: [Int: [Int]] = [:]
        for i in 0..<parent.count { byRoot[find(i), default: []].append(i) }
        return byRoot.values.filter { $0.count >= minSize }.sorted { $0[0] < $1[0] }
    }
}

/// Elenco a cui più thread aggiungono elementi (protetto da un lucchetto).
final class LockedList<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []

    func append(_ new: [T]) {
        lock.lock()
        items.append(contentsOf: new)
        lock.unlock()
    }

    /// Restituisce tutto e svuota l'elenco.
    func take() -> [T] {
        lock.lock()
        defer { lock.unlock() }
        let all = items
        items = []
        return all
    }
}
