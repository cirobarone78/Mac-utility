import Foundation
import CoreGraphics

// «Mappa dello spazio»: una sola scansione costruisce un albero che resta in memoria,
// così si entra e si esce dalle cartelle senza rileggere il disco.

/// Tipo prevalente di un file o di una cartella (serve per i colori della mappa).
public enum SpaceKind: Int, CaseIterable, Sendable {
    case documents, images, video, audio, archives, apps, development, system, other

    public var title: String {
        switch self {
        case .documents: L("Documenti")
        case .images: L("Immagini")
        case .video: L("Video")
        case .audio: L("Audio")
        case .archives: L("Archivi")
        case .apps: L("App")
        case .development: L("Sviluppo")
        case .system: L("Sistema")
        case .other: L("Altro")
        }
    }

    static let table: [SpaceKind: [String]] = [
        .documents: ["pdf", "doc", "docx", "pages", "rtf", "txt", "md", "odt", "xls", "xlsx", "numbers", "csv",
                     "ods", "tsv", "ppt", "pptx", "key", "odp", "epub", "mobi", "azw", "azw3"],
        .images: ["jpg", "jpeg", "png", "heic", "heif", "gif", "tif", "tiff", "bmp", "webp", "svg", "raw", "cr2",
                  "cr3", "nef", "arw", "dng", "psd", "ai", "icns"],
        .video: ["mp4", "mov", "m4v", "avi", "mkv", "webm", "wmv", "mpg", "mpeg", "mts"],
        .audio: ["mp3", "m4a", "m4b", "wav", "aac", "flac", "aiff", "aif", "ogg", "opus", "caf"],
        .archives: ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst", "dmg", "iso", "pkg", "mpkg",
                    "sparsebundle", "sparseimage"],
        .apps: ["app", "ipa", "apk", "aab", "exe", "msi"],
        .development: ["swift", "js", "ts", "jsx", "tsx", "py", "php", "html", "css", "json", "xml", "sh", "java",
                       "kt", "c", "h", "m", "mm", "cpp", "hpp", "cs", "go", "rs", "rb", "sql", "yml", "yaml",
                       "toml", "o", "a", "class", "jar", "pyc", "wasm", "map", "lock", "gradle"],
        .system: ["dylib", "so", "kext", "plist", "log", "db", "sqlite", "sqlite3", "cache", "car", "nib", "strings"],
    ]

    static let byExtension: [String: SpaceKind] = {
        var out: [String: SpaceKind] = [:]
        for (kind, list) in table { for ext in list { out[ext] = kind } }
        return out
    }()

    /// Tipo ricavato dall'estensione (senza punto, maiuscole o minuscole).
    public static func of(pathExtension ext: String) -> SpaceKind {
        byExtension[ext.lowercased()] ?? .other
    }

    public static func of(_ url: URL) -> SpaceKind {
        of(pathExtension: url.pathExtension)
    }
}

/// Età di un elemento, dalla data dell'ultima modifica (colori «per età»).
public enum SpaceAge: Int, CaseIterable, Sendable {
    case month, halfYear, year, twoYears, older, unknown

    public var title: String {
        switch self {
        case .month: L("Ultimo mese")
        case .halfYear: L("Ultimi 6 mesi")
        case .year: L("Ultimo anno")
        case .twoYears: L("Ultimi 2 anni")
        case .older: L("Più vecchi")
        case .unknown: L("Data ignota")
        }
    }

    public static func of(_ date: Date?, now: Date = Date()) -> SpaceAge {
        guard let date else { return .unknown }
        let days = now.timeIntervalSince(date) / 86_400
        if days < 31 { return .month }
        if days < 183 { return .halfYear }
        if days < 366 { return .year }
        if days < 731 { return .twoYears }
        return .older
    }
}

/// Un nodo dell'albero: una cartella, un file grande, oppure una voce di riepilogo.
public struct SpaceNode: Identifiable, Sendable {
    public enum Role: Sendable {
        /// Cartella vera.
        case folder
        /// File vero (di solito almeno 1 MB).
        case file
        /// Somma dei file piccoli di una cartella.
        case smallFiles
        /// Spazio usato dal disco che la scansione non ha potuto attribuire.
        case unattributed
        /// Settori troppo sottili per essere disegnati, riuniti (esiste solo nei disegni).
        case group
    }

    /// Numero assegnato a fine scansione (unico nell'albero). Negativo per i gruppi dei disegni.
    public var id: Int
    public var name: String
    /// Per le voci di riepilogo è la cartella che le contiene.
    public var url: URL
    public var role: Role
    /// Spazio occupato davvero sul disco.
    public var bytes: Int64
    public var fileCount: Int
    /// Dal più pesante.
    public var children: [SpaceNode]
    /// Modifica più recente tra i file contenuti.
    public var modified: Date?
    public var kind: SpaceKind
    /// Cartella che sta solo nel cloud (non è stata letta, per non farla scaricare).
    public var cloudOnly: Bool
    /// File che stanno solo nel cloud (contati 0) e quanto peserebbero se scaricati.
    public var cloudFiles: Int
    public var cloudBytes: Int64

    public init(id: Int = 0, name: String, url: URL, role: Role, bytes: Int64 = 0, fileCount: Int = 0,
                children: [SpaceNode] = [], modified: Date? = nil, kind: SpaceKind = .other,
                cloudOnly: Bool = false, cloudFiles: Int = 0, cloudBytes: Int64 = 0) {
        self.id = id
        self.name = name
        self.url = url
        self.role = role
        self.bytes = bytes
        self.fileCount = fileCount
        self.children = children
        self.modified = modified
        self.kind = kind
        self.cloudOnly = cloudOnly
        self.cloudFiles = cloudFiles
        self.cloudBytes = cloudBytes
    }

    /// true per file e cartelle veri (le voci di riepilogo non si possono aprire né cestinare).
    public var isRealItem: Bool { role == .folder || role == .file }

    mutating func assignIDs(_ next: inout Int) {
        id = next
        next += 1
        for i in children.indices { children[i].assignIDs(&next) }
    }

    /// Lo stesso albero senza i nodi indicati, con le dimensioni ricalcolate fino in cima.
    /// Serve dopo uno spostamento nel Cestino, per non riscandire.
    public func removing(_ ids: Set<Int>) -> SpaceNode {
        guard !ids.isEmpty else { return self }
        return pruned(ids).node
    }

    private func pruned(_ ids: Set<Int>) -> (node: SpaceNode, changed: Bool) {
        guard !children.isEmpty else { return (self, false) }
        var changed = false
        var kept: [SpaceNode] = []
        kept.reserveCapacity(children.count)
        for child in children {
            if ids.contains(child.id) {
                changed = true
                continue
            }
            let result = child.pruned(ids)
            if result.changed { changed = true }
            kept.append(result.node)
        }
        guard changed else { return (self, false) }
        var copy = self
        copy.children = kept.sorted { $0.bytes > $1.bytes }
        copy.bytes = kept.reduce(Int64(0)) { $0 + $1.bytes }
        copy.fileCount = kept.reduce(0) { $0 + $1.fileCount }
        copy.cloudFiles = kept.reduce(0) { $0 + $1.cloudFiles }
        copy.cloudBytes = kept.reduce(Int64(0)) { $0 + $1.cloudBytes }
        return (copy, true)
    }
}

/// Il risultato di una scansione.
public struct SpaceTree: Sendable {
    public var root: SpaceNode
    public let scannedAt: Date
    /// true se la scansione è partita da «/».
    public let wholeDisk: Bool
    /// Capienza e spazio usato del volume (nil se non si riesce a leggerli).
    public let volumeTotal: Int64?
    public let volumeUsed: Int64?
    /// Spazio usato che non corrisponde a file letti (solo con «tutto il disco»).
    public let unattributed: Int64
    /// Cartelle che non si sono potute aprire (permessi).
    public let unreadableFolders: Int
    /// true se la scansione è stata interrotta: l'albero è incompleto.
    public let cancelled: Bool
}

/// Avanzamento di una scansione, leggibile da un altro thread mentre gira.
public final class SpaceScanProgress: @unchecked Sendable {
    public struct Snapshot: Sendable {
        public var files = 0
        public var bytes: Int64 = 0
        public var folder = ""
        public var unreadable = 0

        public init() {}
    }

    private let lock = NSLock()
    private var state = Snapshot()

    public init() {}

    public var snapshot: Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    func add(files: Int, bytes: Int64, folder: String) {
        lock.lock()
        state.files += files
        state.bytes += bytes
        state.folder = folder
        lock.unlock()
    }

    func addUnreadable() {
        lock.lock()
        state.unreadable += 1
        lock.unlock()
    }
}

/// Costruisce l'albero dello spazio occupato. Non segue i collegamenti simbolici e non esce dal volume.
public enum SpaceScanner {
    public struct Options: Sendable {
        /// I file sotto questa soglia non diventano nodi: si sommano in «File piccoli».
        public var minNodeBytes: Int64 = 1_000_000
        /// Se true anche le cartelle sotto la soglia finiscono nel riepilogo
        /// (consigliato con «tutto il disco», dove le cartelle sono centinaia di migliaia).
        public var foldSmallFolders = false
        /// Quante cartelle di primo livello si leggono insieme.
        public var maxConcurrent = 4
        public var home: String = NSHomeDirectory()

        public init() {}
    }

    /// Cartelle in cui non si entra mai: altri volumi, dispositivi, memoria virtuale.
    public static let skippedPaths: Set<String> = [
        "/System/Volumes", "/Volumes", "/dev", "/private/var/vm", "/.vol", "/.nofollow", "/.resolve",
    ]

    /// Il volume dei dati: con «/» si parte dal volume di sistema (sola lettura), ma /Users,
    /// /Applications, /Library… stanno su questo, che il sistema mostra come un tutt'uno.
    static let dataVolume = URL(fileURLWithPath: "/System/Volumes/Data")

    public static func scan(root: URL, options: Options = Options(),
                            progress: SpaceScanProgress? = nil) async -> SpaceTree {
        let root = root.standardizedFileURL
        let whole = root.path == "/"
        var volumes: [NSObject] = []
        if let id = volumeID(root) { volumes.append(id) }
        if whole, let id = volumeID(dataVolume) { volumes.append(id) }
        let context = SpaceScanContext(options: options, progress: progress, volumes: volumes)

        var name = root.lastPathComponent
        if whole {
            name = (try? root.resourceValues(forKeys: [.volumeNameKey]))?.volumeName ?? L("Disco")
        }
        let start = PendingFolder(url: root, name: name, forced: nil,
                                  fallback: context.rootFallback(root.path), ownDate: nil)
        let first = context.read(start)
        let subfolders = first.pending
        let limit = max(1, options.maxConcurrent)

        // Le cartelle di primo livello in parallelo, mai più di `limit` insieme.
        let scanned: [ScannedFolder] = await withTaskGroup(of: ScannedFolder.self) { group in
            var out: [ScannedFolder] = []
            out.reserveCapacity(subfolders.count)
            var iterator = subfolders.makeIterator()
            var started = 0
            while started < limit, let next = iterator.next() {
                group.addTask { context.scanFolder(next) }
                started += 1
            }
            while let done = await group.next() {
                out.append(done)
                if let next = iterator.next() {
                    group.addTask { context.scanFolder(next) }
                }
            }
            return out
        }

        var accumulator = first.accumulator
        for folder in scanned { accumulator.absorb(folder, options: options) }
        var rootNode = accumulator.build().node
        let cancelled = Task.isCancelled

        let usage = volumeUsage(of: whole && FileManager.default.fileExists(atPath: dataVolume.path) ? dataVolume : root)
        var unattributed: Int64 = 0
        if whole, !cancelled, let usage {
            unattributed = max(0, usage.used - rootNode.bytes)
            if unattributed > 0 {
                rootNode.children.append(SpaceNode(name: L("Sistema, istantanee e spazio non leggibile"), url: root,
                                                   role: .unattributed, bytes: unattributed, kind: .system))
                rootNode.children.sort { $0.bytes > $1.bytes }
                rootNode.bytes += unattributed
            }
        }

        var nextID = 1
        rootNode.assignIDs(&nextID)
        return SpaceTree(root: rootNode, scannedAt: Date(), wholeDisk: whole,
                         volumeTotal: usage?.total, volumeUsed: usage?.used, unattributed: unattributed,
                         unreadableFolders: progress?.snapshot.unreadable ?? context.unreadable,
                         cancelled: cancelled)
    }

    /// Capienza e spazio usato del volume che contiene `url`.
    /// Lo spazio libero è quello «per usi importanti» (comprende ciò che il sistema può liberare da solo).
    public static func volumeUsage(of url: URL) -> (total: Int64, used: Int64)? {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
                                         .volumeAvailableCapacityKey]
        guard let values = try? url.resourceValues(forKeys: keys),
              let capacity = values.volumeTotalCapacity else { return nil }
        let total = Int64(capacity)
        var free: Int64 = values.volumeAvailableCapacityForImportantUsage ?? 0
        if free <= 0 { free = Int64(values.volumeAvailableCapacity ?? 0) }
        return (total: total, used: max(0, total - free))
    }

    static func volumeID(_ url: URL) -> NSObject? {
        (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
    }
}

/// Una cartella ancora da leggere, con il tipo ereditato da chi la contiene.
struct PendingFolder: Sendable {
    let url: URL
    let name: String
    /// Tipo imposto a tutto il contenuto (dentro un'app è tutto «App»).
    let forced: SpaceKind?
    /// Tipo usato quando l'estensione non dice nulla (dentro /System è «Sistema»).
    let fallback: SpaceKind
    let ownDate: Date?
}

/// Una cartella letta: il nodo e quanti byte ha per ogni tipo (serve a chi la contiene).
struct ScannedFolder: Sendable {
    let node: SpaceNode
    let tally: [Int64]
}

/// Raccoglie i totali di una cartella mentre la si legge.
struct FolderAccumulator: Sendable {
    let folder: PendingFolder
    var children: [SpaceNode] = []
    var bytes: Int64 = 0
    var files = 0
    var cloudFiles = 0
    var cloudBytes: Int64 = 0
    var modified: Date?
    var tally = [Int64](repeating: 0, count: SpaceKind.allCases.count)

    // I file piccoli (e, se richiesto, le cartelle piccole) riuniti in una voce sola.
    var smallBytes: Int64 = 0
    var smallFiles = 0
    var smallFolders = 0
    var smallCloudFiles = 0
    var smallCloudBytes: Int64 = 0
    var smallModified: Date?
    var smallTally = [Int64](repeating: 0, count: SpaceKind.allCases.count)

    init(folder: PendingFolder) { self.folder = folder }

    static func later(_ a: Date?, _ b: Date?) -> Date? {
        guard let a else { return b }
        guard let b else { return a }
        return a > b ? a : b
    }

    static func dominant(_ tally: [Int64]) -> SpaceKind? {
        var best = 0
        for i in tally.indices where tally[i] > tally[best] { best = i }
        return tally[best] > 0 ? SpaceKind(rawValue: best) : nil
    }

    mutating func addFile(url: URL, name: String, bytes size: Int64, logicalBytes: Int64, cloud: Bool,
                          kind: SpaceKind, modified date: Date?, options: SpaceScanner.Options) {
        files += 1
        bytes += size
        tally[kind.rawValue] += size
        modified = Self.later(modified, date)
        if cloud {
            cloudFiles += 1
            cloudBytes += logicalBytes
        }
        if size >= options.minNodeBytes {
            children.append(SpaceNode(name: name, url: url, role: .file, bytes: size, fileCount: 1,
                                      modified: date, kind: kind,
                                      cloudFiles: cloud ? 1 : 0, cloudBytes: cloud ? logicalBytes : 0))
        } else {
            smallFiles += 1
            smallBytes += size
            smallTally[kind.rawValue] += size
            smallModified = Self.later(smallModified, date)
            if cloud {
                smallCloudFiles += 1
                smallCloudBytes += logicalBytes
            }
        }
    }

    mutating func absorb(_ scanned: ScannedFolder, options: SpaceScanner.Options) {
        let node = scanned.node
        bytes += node.bytes
        files += node.fileCount
        cloudFiles += node.cloudFiles
        cloudBytes += node.cloudBytes
        modified = Self.later(modified, node.modified)
        for i in tally.indices { tally[i] += scanned.tally[i] }
        if options.foldSmallFolders, node.bytes < options.minNodeBytes {
            smallFolders += 1
            smallFiles += node.fileCount
            smallBytes += node.bytes
            smallCloudFiles += node.cloudFiles
            smallCloudBytes += node.cloudBytes
            smallModified = Self.later(smallModified, node.modified)
            for i in smallTally.indices { smallTally[i] += scanned.tally[i] }
        } else {
            children.append(node)
        }
    }

    func build() -> ScannedFolder {
        let base = folder.forced ?? folder.fallback
        var kids = children
        if smallFiles > 0 || smallFolders > 0 {
            kids.append(SpaceNode(name: smallFolders > 0 ? L("File e cartelle piccoli") : L("File piccoli"),
                                  url: folder.url, role: .smallFiles, bytes: smallBytes, fileCount: smallFiles,
                                  modified: smallModified, kind: Self.dominant(smallTally) ?? base,
                                  cloudFiles: smallCloudFiles, cloudBytes: smallCloudBytes))
        }
        kids.sort { $0.bytes > $1.bytes }
        let node = SpaceNode(name: folder.name, url: folder.url, role: .folder, bytes: bytes, fileCount: files,
                             children: kids, modified: modified ?? folder.ownDate,
                             kind: Self.dominant(tally) ?? base,
                             cloudFiles: cloudFiles, cloudBytes: cloudBytes)
        return ScannedFolder(node: node, tally: tally)
    }
}

/// Ciò che serve a tutta la scansione; condiviso tra le cartelle lette in parallelo.
final class SpaceScanContext: @unchecked Sendable {
    let options: SpaceScanner.Options
    let progress: SpaceScanProgress?
    /// Volumi ammessi: quello di partenza (più quello dei dati se si parte da «/»).
    let volumes: [NSObject]
    /// Cartelle il cui contenuto, se l'estensione non dice nulla, ha un tipo noto.
    let fallbackPaths: [String: SpaceKind]

    private let lock = NSLock()
    /// File con più nomi (collegamenti fisici) già contati.
    private var links = Set<NSObject>()
    private var unreadableCount = 0

    static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey,
        .contentModificationDateKey, .linkCountKey, .volumeIdentifierKey,
    ]
    static let keySet = Set(keys)

    /// Cartelle che contengono solo materiale di sviluppo, qualunque estensione abbiano i file.
    static let developmentFolders: Set<String> = [
        "node_modules", ".git", "DerivedData", ".build", "Pods", ".gradle", ".venv", "venv", "__pycache__",
        ".npm", ".cargo", ".rustup", ".cocoapods", "CoreSimulator",
    ]

    init(options: SpaceScanner.Options, progress: SpaceScanProgress?, volumes: [NSObject]) {
        self.options = options
        self.progress = progress
        self.volumes = volumes
        var paths: [String: SpaceKind] = [
            "/System": .system, "/Library": .system, "/usr": .system, "/bin": .system, "/sbin": .system,
            "/private": .system, "/cores": .system, "/opt": .development, "/Applications": .apps,
        ]
        paths[options.home + "/Library"] = .system
        fallbackPaths = paths
    }

    var unreadable: Int {
        lock.lock()
        defer { lock.unlock() }
        return unreadableCount
    }

    /// true la prima volta che si incontra questo file; false per gli altri suoi nomi.
    func firstSight(_ identifier: NSObject) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return links.insert(identifier).inserted
    }

    func sameVolume(_ identifier: NSObject?) -> Bool {
        guard let identifier, !volumes.isEmpty else { return true }
        return volumes.contains { $0.isEqual(identifier) }
    }

    func rootFallback(_ path: String) -> SpaceKind {
        for (prefix, kind) in fallbackPaths where path == prefix || path.hasPrefix(prefix + "/") {
            return kind
        }
        return .other
    }

    /// SF_DATALESS (0x40000000): il contenuto non è sul disco, leggerlo lo scaricherebbe.
    static func isDataless(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_flags & 0x4000_0000) != 0
    }

    /// Una cartella con tutto ciò che contiene (ricorsiva, sullo stesso thread).
    func scanFolder(_ folder: PendingFolder) -> ScannedFolder {
        let result = read(folder)
        var accumulator = result.accumulator
        for sub in result.pending {
            accumulator.absorb(scanFolder(sub), options: options)
        }
        return accumulator.build()
    }

    /// Legge un solo livello: i file vengono contati subito, le sottocartelle restano da leggere.
    func read(_ folder: PendingFolder) -> (accumulator: FolderAccumulator, pending: [PendingFolder]) {
        // Senza questo gli oggetti temporanei di Foundation resterebbero in memoria fino a fine scansione.
        autoreleasepool { readLevel(folder) }
    }

    private func readLevel(_ folder: PendingFolder) -> (accumulator: FolderAccumulator, pending: [PendingFolder]) {
        var accumulator = FolderAccumulator(folder: folder)
        var pending: [PendingFolder] = []
        if Task.isCancelled { return (accumulator, pending) }

        let list: [URL]
        do {
            list = try FileManager.default.contentsOfDirectory(at: folder.url,
                                                               includingPropertiesForKeys: Self.keys, options: [])
        } catch {
            lock.lock()
            unreadableCount += 1
            lock.unlock()
            progress?.addUnreadable()
            return (accumulator, pending)
        }

        for child in list {
            if Task.isCancelled { break }
            guard let values = try? child.resourceValues(forKeys: Self.keySet) else { continue }
            if values.isSymbolicLink == true { continue }
            let name = child.lastPathComponent

            if values.isDirectory == true {
                let path = child.path
                if SpaceScanner.skippedPaths.contains(path) { continue }
                // Un altro volume montato qui dentro: non si attraversa.
                if !sameVolume(values.volumeIdentifier as? NSObject) { continue }
                if Self.isDataless(path) {
                    // Cartella solo nel cloud: elencarla la farebbe scaricare.
                    accumulator.children.append(SpaceNode(name: name, url: child, role: .folder,
                                                          modified: values.contentModificationDate,
                                                          kind: folder.forced ?? folder.fallback, cloudOnly: true))
                    continue
                }
                pending.append(inherit(url: child, name: name, path: path,
                                       date: values.contentModificationDate, from: folder))
                continue
            }

            var size = DiskScanner.allocatedSize(values)
            let logical = Int64(values.fileSize ?? 0)
            var cloud = false
            // Occupa meno di quanto è lungo: può essere compresso oppure solo nel cloud.
            if logical > 0, size < logical {
                if Self.isDataless(child.path) {
                    cloud = true
                } else if size == 0,
                          let status = (try? child.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?
                            .ubiquitousItemDownloadingStatus,
                          status != .current {
                    cloud = true
                }
            }
            if cloud {
                size = 0
            } else if let count = values.linkCount, count > 1,
                      let identifier = (try? child.resourceValues(forKeys: [.fileResourceIdentifierKey]))?
                        .fileResourceIdentifier as? NSObject,
                      !firstSight(identifier) {
                // Collegamento fisico a un file già contato: lo spazio è lo stesso.
                size = 0
            }

            var kind = folder.fallback
            if let forced = folder.forced {
                kind = forced
            } else {
                let fromExtension = SpaceKind.of(child)
                if fromExtension != .other { kind = fromExtension }
            }
            accumulator.addFile(url: child, name: name, bytes: size, logicalBytes: logical, cloud: cloud,
                                kind: kind, modified: values.contentModificationDate, options: options)
        }
        progress?.add(files: accumulator.files, bytes: accumulator.bytes, folder: folder.url.path)
        return (accumulator, pending)
    }

    private func inherit(url: URL, name: String, path: String, date: Date?, from parent: PendingFolder) -> PendingFolder {
        var forced = parent.forced
        var fallback = parent.fallback
        if forced == nil {
            if name.lowercased().hasSuffix(".app") {
                forced = .apps
            } else if Self.developmentFolders.contains(name) {
                forced = .development
            } else if let known = fallbackPaths[path] {
                fallback = known
            }
        }
        return PendingFolder(url: url, name: name, forced: forced, fallback: fallback, ownDate: date)
    }
}

// MARK: - Disegni

/// Un settore del grafico ad anelli.
public struct SunburstSegment: Identifiable, Sendable {
    /// Posizione nell'elenco dei settori.
    public let id: Int
    public let node: SpaceNode
    /// 1 = anello più interno.
    public let depth: Int
    /// Angoli in radianti da 0 a 2π, in senso orario partendo dall'alto.
    public let start: Double
    public let end: Double
    /// Posizione del settore che lo contiene (nil per il primo anello).
    public let parent: Int?
}

/// Un riquadro della mappa.
public struct TreemapCell: Identifiable, Sendable {
    /// Posizione nell'elenco dei riquadri.
    public let id: Int
    public let node: SpaceNode
    public let rect: CGRect
    /// 1 = figli diretti della cartella mostrata.
    public let depth: Int
    public let parent: Int?
    /// true se dentro sono disegnati i suoi figli (il riquadro fa da cornice).
    public let isContainer: Bool
}

/// Geometria dei due disegni: calcoli puri, senza interfaccia, quindi verificabili con i test.
public enum SpaceLayout {
    /// Divide l'intervallo `start...end` in parti proporzionali ai valori.
    /// - Parameter total: se indicato, le parti sono rapportate a questo totale (può restare uno spazio vuoto in fondo).
    public static func angles(for values: [Double], from start: Double = 0, to end: Double = 2 * Double.pi,
                              total: Double? = nil) -> [(start: Double, end: Double)] {
        let sum = total ?? values.reduce(0) { $0 + max(0, $1) }
        guard sum > 0 else { return values.map { _ in (start: start, end: start) } }
        let span = end - start
        var cursor = start
        var out: [(start: Double, end: Double)] = []
        out.reserveCapacity(values.count)
        for value in values {
            let width = span * max(0, value) / sum
            out.append((start: cursor, end: cursor + width))
            cursor += width
        }
        return out
    }

    /// I settori di `root` fino a `levels` anelli. I figli sotto `minAngle` si riuniscono in un settore «altri».
    public static func sunburst(_ root: SpaceNode, levels: Int = 5, minAngle: Double = 0.012) -> [SunburstSegment] {
        var out: [SunburstSegment] = []
        guard root.bytes > 0, levels > 0 else { return out }

        func place(_ node: SpaceNode, depth: Int, start: Double, end: Double, parent: Int?) {
            guard depth <= levels, node.bytes > 0, !node.children.isEmpty else { return }
            let parts = angles(for: node.children.map { Double($0.bytes) }, from: start, to: end,
                               total: Double(node.bytes))
            var restBytes: Int64 = 0
            var restFiles = 0
            var restCount = 0
            var cursor = start
            for (child, part) in zip(node.children, parts) {
                let width = part.end - part.start
                if width < minAngle {
                    restBytes += child.bytes
                    restFiles += child.fileCount
                    restCount += 1
                    continue
                }
                let index = out.count
                out.append(SunburstSegment(id: index, node: child, depth: depth,
                                           start: cursor, end: cursor + width, parent: parent))
                if child.role == .folder {
                    place(child, depth: depth + 1, start: cursor, end: cursor + width, parent: index)
                }
                cursor += width
            }
            guard restCount > 0, restBytes > 0 else { return }
            let width = (end - start) * Double(restBytes) / Double(node.bytes)
            guard width >= minAngle / 4 else { return }
            let index = out.count
            let group = SpaceNode(id: -(index + 1), name: L("Altri \(restCount) elementi"), url: node.url,
                                  role: .group, bytes: restBytes, fileCount: restFiles, kind: .other)
            out.append(SunburstSegment(id: index, node: group, depth: depth,
                                       start: cursor, end: cursor + width, parent: parent))
        }

        place(root, depth: 1, start: 0, end: 2 * Double.pi, parent: nil)
        return out
    }

    /// Angolo di un punto rispetto al centro: 0 in alto, crescente in senso orario, sempre tra 0 e 2π.
    /// `dy` cresce verso il basso, come sullo schermo.
    public static func angle(dx: Double, dy: Double) -> Double {
        var a = atan2(dy, dx) + Double.pi / 2
        if a < 0 { a += 2 * Double.pi }
        if a >= 2 * Double.pi { a -= 2 * Double.pi }
        return a
    }

    /// In quale anello cade un raggio: 0 = centro, 1…levels = anelli, nil = fuori dal disegno.
    public static func ring(radius: Double, hole: Double, outer: Double, levels: Int) -> Int? {
        guard levels > 0, outer > hole, radius >= 0 else { return nil }
        if radius < hole { return 0 }
        if radius >= outer { return nil }
        let thickness = (outer - hole) / Double(levels)
        return min(levels, Int((radius - hole) / thickness) + 1)
    }

    /// Raggio interno ed esterno di un anello (1 = il più interno).
    public static func ringBounds(_ ring: Int, hole: Double, outer: Double, levels: Int) -> (inner: Double, outer: Double) {
        let thickness = (outer - hole) / Double(max(1, levels))
        return (inner: hole + thickness * Double(ring - 1), outer: hole + thickness * Double(ring))
    }

    /// Il settore sotto il puntatore (dati anello e angolo), se c'è.
    public static func hit(_ segments: [SunburstSegment], ring: Int, angle: Double) -> SunburstSegment? {
        segments.first { $0.depth == ring && angle >= $0.start && angle < $0.end }
    }

    /// Mappa a riquadri «squarified» (Bruls, Huizing, van Wijk): riquadri con area proporzionale
    /// ai valori e il più possibile vicini al quadrato. Il risultato ha lo stesso ordine dei valori;
    /// i valori nulli o negativi ricevono un riquadro vuoto.
    public static func squarify(_ values: [Double], in rect: CGRect) -> [CGRect] {
        var out = [CGRect](repeating: CGRect.zero, count: values.count)
        let total = values.reduce(0) { $0 + max(0, $1) }
        var x = Double(rect.minX), y = Double(rect.minY)
        var w = Double(rect.width), h = Double(rect.height)
        guard total > 0, w > 0, h > 0 else { return out }
        let scale = w * h / total
        let order = values.indices.filter { values[$0] > 0 }.sorted { values[$0] > values[$1] }

        var i = 0
        while i < order.count {
            let side = min(w, h)
            if side <= 0 { break }
            // Si aggiungono elementi alla fila finché le proporzioni peggiori non peggiorano.
            var end = i
            var sum = 0.0
            var largest = 0.0
            var smallest = Double.infinity
            var best = Double.infinity
            while end < order.count {
                let area = values[order[end]] * scale
                let newSum = sum + area
                let newLargest = max(largest, area)
                let newSmallest = min(smallest, area)
                let worst = max(side * side * newLargest / (newSum * newSum),
                                newSum * newSum / (side * side * newSmallest))
                if end > i, worst > best { break }
                best = worst
                sum = newSum
                largest = newLargest
                smallest = newSmallest
                end += 1
            }

            let isLast = end == order.count
            if w >= h {
                // Colonna a sinistra, alta quanto lo spazio rimasto.
                let thickness = isLast ? w : min(w, sum / h)
                var cy = y
                for k in i..<end {
                    let length = h * (values[order[k]] * scale) / sum
                    out[order[k]] = CGRect(x: x, y: cy, width: thickness, height: length)
                    cy += length
                }
                x += thickness
                w = max(0, w - thickness)
            } else {
                // Riga in alto, larga quanto lo spazio rimasto.
                let thickness = isLast ? h : min(h, sum / w)
                var cx = x
                for k in i..<end {
                    let length = w * (values[order[k]] * scale) / sum
                    out[order[k]] = CGRect(x: cx, y: y, width: length, height: thickness)
                    cx += length
                }
                y += thickness
                h = max(0, h - thickness)
            }
            i = end
        }
        return out
    }

    /// I riquadri dei figli di `root`, e dentro i più grandi quelli dei loro figli, fino a `maxDepth` livelli.
    /// - Parameters:
    ///   - minSide: sotto questo lato un riquadro non viene suddiviso.
    ///   - header: striscia lasciata in alto nelle cornici di primo livello per il nome (0 = nessuna).
    ///   - maxCells: tetto ai riquadri, per non rallentare il disegno.
    public static func treemap(_ root: SpaceNode, in rect: CGRect, maxDepth: Int = 3, minSide: Double = 28,
                               header: Double = 0, maxCells: Int = 6000) -> [TreemapCell] {
        var out: [TreemapCell] = []
        guard root.bytes > 0, rect.width > 0, rect.height > 0, maxDepth > 0 else { return out }

        func place(_ node: SpaceNode, in area: CGRect, depth: Int, parent: Int?) {
            let kids = node.children.filter { $0.bytes > 0 }
            guard !kids.isEmpty else { return }
            let rects = squarify(kids.map { Double($0.bytes) }, in: area)
            for (child, r) in zip(kids, rects) {
                if out.count >= maxCells { return }
                // Meno di un punto: non si vedrebbe.
                if r.width < 1 || r.height < 1 { continue }
                let side = Double(min(r.width, r.height))
                let divisible = child.role == .folder && depth < maxDepth && side >= minSide
                    && child.children.contains { $0.bytes > 0 }
                let index = out.count
                out.append(TreemapCell(id: index, node: child, rect: r, depth: depth, parent: parent,
                                       isContainer: divisible))
                guard divisible else { continue }
                var inner = r.insetBy(dx: 2, dy: 2)
                if depth == 1, headerFits(r, header: header) {
                    inner = CGRect(x: inner.minX, y: inner.minY + CGFloat(header),
                                   width: inner.width, height: inner.height - CGFloat(header))
                }
                if inner.width >= 4, inner.height >= 4 {
                    place(child, in: inner, depth: depth + 1, parent: index)
                }
            }
        }

        place(root, in: rect, depth: 1, parent: nil)
        return out
    }

    /// true se in una cornice di primo livello c'è posto per la striscia con il nome.
    public static func headerFits(_ rect: CGRect, header: Double) -> Bool {
        header > 0 && Double(rect.height) >= header * 4 && Double(rect.width) >= 60
    }

    /// Il riquadro più interno che contiene il punto.
    public static func hit(_ cells: [TreemapCell], at point: CGPoint) -> TreemapCell? {
        // I figli vengono dopo chi li contiene: l'ultimo che contiene il punto è il più interno.
        cells.last { $0.rect.contains(point) }
    }
}
