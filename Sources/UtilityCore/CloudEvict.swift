#if os(macOS)
import Foundation
import CoreServices

/// Un file di iCloud Drive che occupa spazio sul Mac (è scaricato) ed è già al sicuro su iCloud.
public struct CloudDownload: Identifiable, Hashable, Sendable {
    public let url: URL
    public let bytes: Int64
    /// L'ultima volta che il file è stato aperto, modificato o aggiunto (la data più recente tra quelle note).
    public let lastUsed: Date?
    public var id: URL { url }

    public init(url: URL, bytes: Int64, lastUsed: Date?) {
        self.url = url
        self.bytes = bytes
        self.lastUsed = lastUsed
    }
}

/// Lo spazio occupato sul Mac da un altro servizio cloud (Google Drive, OneDrive, Dropbox…).
public struct OtherCloudSpace: Identifiable, Hashable, Sendable {
    public let name: String
    public let url: URL
    public let downloadedBytes: Int64
    public let downloadedFiles: Int
    public var id: URL { url }
}

public struct CloudSpaceReport: Sendable {
    /// false se sul Mac non c'è iCloud Drive.
    public var iCloudFound = false
    /// Tutto ciò che iCloud tiene scaricato sul Mac.
    public var downloadedBytes: Int64 = 0
    public var downloadedFiles = 0
    /// I file scaricati, già caricati su iCloud e non usati da N mesi, dal più grande.
    public var candidates: [CloudDownload] = []
    public var others: [OtherCloudSpace] = []

    public init() {}

    /// Quanto si libera togliendo il download di tutti i file proposti.
    public var freeableBytes: Int64 { candidates.reduce(0) { $0 + $1.bytes } }
}

/// «Libera spazio dai cloud»: toglie dal Mac la copia scaricata dei file di iCloud Drive.
/// Il file NON viene cancellato: resta su iCloud (con la nuvoletta nel Finder) e si riscarica aprendolo.
public enum CloudEvict {
    /// Segno di macOS per «solo online»: del file o della cartella sul Mac c'è solo il nome (SF_DATALESS).
    static let datalessFlag: UInt32 = 0x4000_0000

    /// true se l'elemento è «solo online». Entrare in una cartella così la farebbe scaricare: non si fa mai.
    static func isDataless(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return UInt32(st.st_flags) & datalessFlag != 0
    }

    /// La data prima della quale un file è «non usato da N mesi».
    static func cutoff(months: Int, now: Date = Date()) -> Date {
        Calendar.current.date(byAdding: .month, value: -max(0, months), to: now) ?? now
    }

    /// La data d'uso più recente tra quelle note (apertura, modifica, aggiunta); nil se non se ne conosce nessuna.
    static func lastUse(_ dates: [Date?]) -> Date? {
        dates.compactMap { $0 }.max()
    }

    /// true se il file non è stato usato da almeno `months` mesi. Senza nessuna data nota non si propone mai.
    static func isStale(lastUsed: Date?, months: Int, now: Date = Date()) -> Bool {
        guard let lastUsed else { return false }
        return lastUsed < cutoff(months: months, now: now)
    }

    /// I file tra `items` non usati da almeno `months` mesi e grandi almeno `minBytes`, dal più grande.
    static func staleItems(_ items: [CloudDownload], months: Int, minBytes: Int64 = 0, now: Date = Date()) -> [CloudDownload] {
        items.filter { $0.bytes >= minBytes && isStale(lastUsed: $0.lastUsed, months: months, now: now) }
            .sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.url.path < $1.url.path }
    }

    /// «Ultima apertura» secondo Spotlight (kMDItemLastUsedDate), se la conosce.
    static func spotlightLastUsed(_ url: URL) -> Date? {
        guard let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    static let walkKeys: [URLResourceKey] = [
        .isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .isRegularFileKey,
        .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey,
        .contentAccessDateKey, .contentModificationDateKey, .creationDateKey, .addedToDirectoryDateKey,
        .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsUploadedKey,
        .ubiquitousItemIsUploadingKey, .ubiquitousItemHasUnresolvedConflictsKey,
    ]

    /// Visita i file sotto `root` senza mai entrare nelle cartelle «solo online» (non devono scaricarsi)
    /// né nei collegamenti. I pacchetti (es. un documento di Pages) contano come un solo elemento.
    static func walk(_ root: URL, depth: Int = 0, isCancelled: () -> Bool, visit: (URL, URLResourceValues) -> Void) {
        if depth > 40 || isCancelled() || isDataless(root.path) { return }
        guard let kids = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: walkKeys,
                                                                      options: []) else { return }
        for kid in kids {
            if isCancelled() { return }
            guard let v = try? kid.resourceValues(forKeys: Set(walkKeys)), v.isSymbolicLink != true else { continue }
            if v.isDirectory == true && v.isPackage != true {
                walk(kid, depth: depth + 1, isCancelled: isCancelled, visit: visit)
            } else {
                visit(kid, v)
            }
        }
    }

    /// Lo spazio davvero occupato sul disco da un file o da un pacchetto.
    static func allocated(_ url: URL, _ v: URLResourceValues) -> Int64 {
        if v.isDirectory == true { return isDataless(url.path) ? 0 : DiskScanner().size(of: url) }
        return DiskScanner.allocatedSize(v)
    }

    // MARK: - Analisi

    /// - Parameters:
    ///   - months: i file non usati da almeno questi mesi vengono proposti.
    ///   - minBytes: i file più piccoli contano nel totale ma non vengono elencati.
    ///   - policy: i file protetti dalle regole (es. i dati delle app dentro iCloud) non vengono mai proposti.
    public static func scan(home: String = NSHomeDirectory(), months: Int = 6, minBytes: Int64 = 1_000_000,
                            policy: SafetyPolicy = .default, now: Date = Date(),
                            progress: (String) -> Void = { _ in },
                            isCancelled: () -> Bool = { false }) -> CloudSpaceReport {
        var report = CloudSpaceReport()
        let fm = FileManager.default
        let mobile = URL(fileURLWithPath: home + "/Library/Mobile Documents")
        report.iCloudFound = fm.fileExists(atPath: mobile.appendingPathComponent("com~apple~CloudDocs").path)
        let limit = cutoff(months: months, now: now)

        if fm.fileExists(atPath: mobile.path) {
            progress("iCloud Drive…")
            var downloaded: [CloudDownload] = []
            walk(mobile, isCancelled: isCancelled) { url, v in
                // Solo ciò che è davvero scaricato: i file «solo online» non occupano spazio.
                guard v.isUbiquitousItem == true, v.ubiquitousItemDownloadingStatus == .current else { return }
                let bytes = allocated(url, v)
                guard bytes > 0 else { return }
                report.downloadedBytes += bytes
                report.downloadedFiles += 1
                // Proponibile solo se è già tutto su iCloud, senza conflitti e non protetto dalle regole.
                guard bytes >= minBytes, v.ubiquitousItemIsUploaded == true, v.ubiquitousItemIsUploading != true,
                      v.ubiquitousItemHasUnresolvedConflicts != true else { return }
                var last = lastUse([v.contentAccessDate, v.contentModificationDate, v.creationDate, v.addedToDirectoryDate])
                // Già recente: inutile chiedere altro. Altrimenti si sente anche Spotlight.
                if let known = last, known >= limit { return }
                last = lastUse([last, spotlightLastUsed(url)])
                guard isStale(lastUsed: last, months: months, now: now), !policy.isProtected(url, home: home) else { return }
                downloaded.append(CloudDownload(url: url, bytes: bytes, lastUsed: last))
            }
            report.candidates = staleItems(downloaded, months: months, minBytes: minBytes, now: now)
        }
        if isCancelled() { return report }

        // Google Drive, OneDrive, Dropbox…: solo il conto dello spazio scaricato.
        let storage = URL(fileURLWithPath: home + "/Library/CloudStorage")
        let providers = (try? fm.contentsOfDirectory(at: storage, includingPropertiesForKeys: nil,
                                                     options: [.skipsHiddenFiles])) ?? []
        for provider in providers.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            if isCancelled() { break }
            let name = providerName(provider.lastPathComponent)
            progress(name + "…")
            var bytes: Int64 = 0
            var files = 0
            walk(provider, isCancelled: isCancelled) { url, v in
                let size = allocated(url, v)
                if size > 0 {
                    bytes += size
                    files += 1
                }
            }
            report.others.append(OtherCloudSpace(name: name, url: provider, downloadedBytes: bytes, downloadedFiles: files))
        }
        return report
    }

    /// «GoogleDrive-nome@esempio.it» → «Google Drive (nome@esempio.it)».
    static func providerName(_ folder: String) -> String {
        let known = ["GoogleDrive": "Google Drive", "OneDrive": "OneDrive", "Dropbox": "Dropbox", "Box": "Box",
                     "pCloud": "pCloud", "ProtonDrive": "Proton Drive"]
        let parts = folder.split(separator: "-", maxSplits: 1).map(String.init)
        guard !parts.isEmpty else { return folder }
        let service = known[parts[0]] ?? parts[0]
        return parts.count == 2 ? "\(service) (\(parts[1]))" : service
    }

    // MARK: - Rimozione del download

    public struct Result: Sendable {
        public var evicted: [URL] = []
        public var bytes: Int64 = 0
        public var skipped: [(url: URL, reason: String)] = []
        public init() {}
    }

    /// Toglie dal Mac la copia scaricata dei file scelti. È un'eccezione dichiarata alla regola del Cestino:
    /// non c'è nulla da ripristinare perché il file resta su iCloud e si riscarica aprendolo.
    /// Ogni file viene ricontrollato adesso: se nel frattempo è stato modificato e non è ancora
    /// arrivato su iCloud, non si tocca.
    public static func evict(_ items: [CloudDownload], policy: SafetyPolicy, home: String = NSHomeDirectory()) -> Result {
        var result = Result()
        var lines: [String] = []
        let root = home + "/Library/Mobile Documents/"
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
                                         .ubiquitousItemIsUploadedKey, .ubiquitousItemIsUploadingKey,
                                         .ubiquitousItemHasUnresolvedConflictsKey]
        for item in items {
            // Un nuovo URL: così i valori non sono quelli ricordati dall'analisi.
            let url = URL(fileURLWithPath: item.url.path)
            func skip(_ reason: String) {
                result.skipped.append((url: item.url, reason: reason))
                lines.append("SALTATO\t\(item.url.path)\t\(reason)")
            }
            guard url.standardizedFileURL.path.hasPrefix(root) else { skip(L("non è in iCloud Drive")); continue }
            if policy.isProtected(url, home: home) { skip(L("protetto dalle regole")); continue }
            guard let v = try? url.resourceValues(forKeys: keys), v.isUbiquitousItem == true else {
                skip(L("non c'è più o non è più su iCloud")); continue
            }
            guard v.ubiquitousItemIsUploaded == true, v.ubiquitousItemIsUploading != true else {
                skip(L("non è ancora stato caricato del tutto su iCloud")); continue
            }
            if v.ubiquitousItemHasUnresolvedConflicts == true { skip(L("ha versioni in conflitto da risolvere")); continue }
            guard v.ubiquitousItemDownloadingStatus == .current else { skip(L("non è più scaricato sul Mac")); continue }
            do {
                try FileManager.default.evictUbiquitousItem(at: url)
                result.evicted.append(item.url)
                result.bytes += item.bytes
                lines.append("ICLOUD\t\(item.url.path)\t\(Bytes.format(item.bytes))\tdownload rimosso: il file resta su iCloud, si riscarica aprendolo")
            } catch {
                skip(error.localizedDescription)
            }
        }
        Journal.append(lines: lines)
        return result
    }
}
#endif
