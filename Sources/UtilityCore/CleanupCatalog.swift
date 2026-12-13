import Foundation

/// Una categoria di file che di solito si può eliminare (cache, log, residui di sviluppo).
public struct CleanupCategory: Identifiable, Hashable, Sendable {
    public enum Risk: String, Sendable {
        /// Si ricrea da solo: selezionato in automatico.
        case safe
        /// Da guardare prima: mai selezionato in automatico.
        case review
    }

    public let id: String
    public let name: String
    public let detail: String
    /// Cartelle di cui si propone il CONTENUTO (mai la cartella stessa).
    public let folders: [String]
    public let risk: Risk
    public let forDevelopers: Bool
    /// Se impostato, propone solo le voci non modificate da almeno N giorni.
    public let olderThanDays: Int?

    public init(id: String, name: String, detail: String, folders: [String], risk: Risk,
                forDevelopers: Bool = false, olderThanDays: Int? = nil) {
        self.id = id; self.name = name; self.detail = detail; self.folders = folders
        self.risk = risk; self.forDevelopers = forDevelopers; self.olderThanDays = olderThanDays
    }
}

public struct CleanupFinding: Identifiable, Hashable, Sendable {
    public let category: CleanupCategory
    public let item: DiskItem
    /// Spiegazione della voce e rischio specifico.
    public let info: CacheInfo
    public var id: URL { item.url }

    /// Il rischio più prudente tra quello della categoria e quello della voce.
    public var risk: CleanupCategory.Risk {
        category.risk == .review || info.risk == .review ? .review : .safe
    }
}

public enum CleanupCatalog {
    /// Le cartelle Caches dentro i contenitori delle app isolate (oltre 20 MB).
    static func sandboxCaches(in containers: URL, scanner: DiskScanner, isCancelled: () -> Bool) -> [DiskItem] {
        let fm = FileManager.default
        var out: [DiskItem] = []
        for c in (try? fm.contentsOfDirectory(at: containers, includingPropertiesForKeys: nil)) ?? [] {
            if isCancelled() { break }
            let caches = c.appendingPathComponent("Data/Library/Caches")
            guard fm.fileExists(atPath: caches.path) else { continue }
            let bytes = scanner.size(of: caches)
            guard bytes > 20_000_000 else { continue }
            let mod = (try? caches.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            out.append(DiskItem(url: caches, bytes: bytes, isDirectory: true, modified: mod))
        }
        return out.sorted { $0.bytes > $1.bytes }
    }

    /// .dmg e .pkg in Download il cui nome corrisponde a un'app installata (es. «Zoom.pkg», «Spotify-1.2.dmg»).
    static func installedInstallers(in downloads: URL, scanner: DiskScanner) -> [DiskItem] {
        let fm = FileManager.default
        func norm(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        var apps = Set<String>()
        for dir in ["/Applications", NSHomeDirectory() + "/Applications"] {
            for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where name.hasSuffix(".app") {
                let n = norm(String(name.dropLast(4)))
                if n.count >= 4 { apps.insert(n) }
            }
        }
        return scanner.children(of: downloads).filter { item in
            let ext = item.url.pathExtension.lowercased()
            guard ext == "dmg" || ext == "pkg" else { return false }
            let n = norm(item.url.deletingPathExtension().lastPathComponent)
            return apps.contains { n.hasPrefix($0) }
        }
    }

    public static let standard: [CleanupCategory] = [
        CleanupCategory(id: "user-caches", name: L("Cache delle app"),
                        detail: L("File temporanei che le app ricreano quando servono."),
                        folders: ["~/Library/Caches"], risk: .safe),
        CleanupCategory(id: "user-logs", name: L("Log"),
                        detail: L("Registri di funzionamento delle app."),
                        folders: ["~/Library/Logs"], risk: .safe),
        CleanupCategory(id: "installed-installers", name: L("Installatori di app già installate"),
                        detail: L("File .dmg e .pkg in Download di app che risultano già installate. L'app resta: si toglie solo il pacchetto d'installazione."),
                        folders: ["~/Downloads"], risk: .review),
        CleanupCategory(id: "mail-downloads", name: L("Allegati aperti da Mail"),
                        detail: L("Copie degli allegati che hai aperto da Mail. Gli originali restano nei messaggi."),
                        folders: ["~/Library/Containers/com.apple.mail/Data/Library/Mail Downloads"], risk: .safe),
        CleanupCategory(id: "ios-updates", name: L("Aggiornamenti di iOS scaricati"),
                        detail: L("File di aggiornamento (.ipsw) scaricati dal Mac per iPhone e iPad. Si riscaricano se servono."),
                        folders: ["~/Library/iTunes/iPhone Software Updates", "~/Library/iTunes/iPad Software Updates"],
                        risk: .safe),
        CleanupCategory(id: "ios-backups", name: L("Backup di iPhone e iPad sul Mac"),
                        detail: L("Copie complete di iPhone e iPad fatte sul Mac. Tienile se non hai un backup su iCloud: sono l'unica copia di quei dati."),
                        folders: ["~/Library/Application Support/MobileSync/Backup"], risk: .review),
        CleanupCategory(id: "sandbox-caches", name: L("Cache delle app dell'App Store"),
                        detail: L("Cache delle app «isolate» (App Store, molte app di Apple). Le app le ricreano."),
                        folders: ["~/Library/Containers"], risk: .review),
        CleanupCategory(id: "old-downloads", name: L("Download vecchi"),
                        detail: L("Elementi in Download non toccati da oltre 90 giorni. Controllali uno per uno."),
                        folders: ["~/Downloads"], risk: .review, olderThanDays: 90),
        CleanupCategory(id: "xcode-derived", name: "Xcode – DerivedData",
                        detail: L("Compilazioni intermedie: Xcode le rifà alla prossima compilazione."),
                        folders: ["~/Library/Developer/Xcode/DerivedData"], risk: .safe, forDevelopers: true),
        CleanupCategory(id: "xcode-devicesupport", name: L("Xcode – supporto dispositivi"),
                        detail: L("Simboli di debug delle versioni iOS collegate in passato. La versione più recente non viene mai proposta."),
                        folders: ["~/Library/Developer/Xcode/iOS DeviceSupport"], risk: .review,
                        forDevelopers: true),
        CleanupCategory(id: "xcode-archives", name: L("Xcode – archivi"),
                        detail: L("Build caricate sugli store. Servono per leggere i crash: l'archivio più recente di ogni app non viene mai proposto."),
                        folders: ["~/Library/Developer/Xcode/Archives"], risk: .review, forDevelopers: true),
        CleanupCategory(id: "xcode-apps", name: L("Xcode – versioni vecchie dell'app"),
                        detail: L("Copie di Xcode oltre a quella in uso. La versione in uso e la più recente non vengono mai proposte."),
                        folders: ["/Applications"], risk: .review, forDevelopers: true),
        CleanupCategory(id: "simulator-caches", name: L("Simulatori – cache"),
                        detail: L("Cache dei simulatori iOS."),
                        folders: ["~/Library/Developer/CoreSimulator/Caches"], risk: .safe, forDevelopers: true),
        CleanupCategory(id: "gradle", name: "Gradle (Android)",
                        detail: L("Dipendenze scaricate: si riscaricano alla prossima build Android. Chiudi prima Android Studio: una build in corso si interromperebbe."),
                        folders: ["~/.gradle/caches"], risk: .review, forDevelopers: true),
        CleanupCategory(id: "npm", name: L("Cache di npm"),
                        detail: L("Pacchetti JavaScript già scaricati."),
                        folders: ["~/.npm/_cacache"], risk: .safe, forDevelopers: true),
    ]

    /// Elenca cosa si potrebbe eliminare, rispettando le regole di sicurezza.
    public static func scan(_ categories: [CleanupCategory] = standard,
                            policy: SafetyPolicy,
                            home: String = NSHomeDirectory(),
                            now: Date = Date(),
                            appName: (String) -> String? = { _ in nil },
                            isCancelled: () -> Bool = { false }) -> [CleanupFinding] {
        let scanner = DiskScanner()
        var out: [CleanupFinding] = []
        for cat in categories {
            for folder in cat.folders {
                let root = URL(fileURLWithPath: SafetyPolicy.expand(folder, home: home), isDirectory: true)
                let items: [DiskItem]
                switch cat.id {
                case "xcode-apps": items = XcodeVersions.oldXcodeApps(in: root)
                case "xcode-archives": items = XcodeVersions.oldArchives(in: root)
                case "xcode-devicesupport": items = XcodeVersions.dropNewestVersion(scanner.children(of: root, isCancelled: isCancelled))
                case "sandbox-caches": items = sandboxCaches(in: root, scanner: scanner, isCancelled: isCancelled)
                case "installed-installers": items = installedInstallers(in: root, scanner: scanner)
                default: items = scanner.children(of: root, isCancelled: isCancelled)
                }
                for item in items {
                    if isCancelled() { return out }
                    if item.bytes == 0 || policy.isProtected(item.url, home: home) { continue }
                    if let days = cat.olderThanDays {
                        // Conta quando il file è arrivato nella cartella (un file estratto da uno zip
                        // conserva la data originale e sembrerebbe vecchio anche se scaricato ieri).
                        let added = (try? item.url.resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate
                        let dates = [item.modified, added].compactMap { $0 }
                        guard let newest = dates.max(),
                              now.timeIntervalSince(newest) > Double(days) * 86_400 else { continue }
                    }
                    let info = CacheKnowledge.info(for: item, category: cat, appName: appName)
                    if info.neverPropose { continue }
                    out.append(CleanupFinding(category: cat, item: item, info: info))
                }
            }
        }
        return out
    }
}

/// Protezioni per gli strumenti di Xcode: la versione in uso e la più recente non si propongono mai.
public enum XcodeVersions {
    /// "17.4.1" → [17, 4, 1]; nil se il nome non contiene una versione.
    static func version(in text: String) -> [Int]? {
        guard let r = text.range(of: #"\d+\.\d+(\.\d+)?"#, options: .regularExpression) else { return nil }
        return text[r].split(separator: ".").compactMap { Int($0) }
    }

    static func isNewer(_ a: [Int], than b: [Int]) -> Bool {
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// Supporto dispositivi: toglie dall'elenco la versione più recente di iOS (o la più recente per data).
    static func dropNewestVersion(_ items: [DiskItem]) -> [DiskItem] {
        guard items.count > 1 else { return [] }
        let newest = items.max { a, b in
            switch (version(in: a.url.lastPathComponent), version(in: b.url.lastPathComponent)) {
            case let (va?, vb?): return isNewer(vb, than: va)
            default: return (a.modified ?? .distantPast) < (b.modified ?? .distantPast)
            }
        }
        return items.filter { $0.url != newest?.url }
    }

    /// Le copie di Xcode in /Applications, esclusa quella in uso (xcode-select) e la più recente.
    static func oldXcodeApps(in root: URL) -> [DiskItem] {
        let fm = FileManager.default
        let apps = ((try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("Xcode") && $0.pathExtension == "app" }
        guard apps.count > 1 else { return [] }
        let active = (try? fm.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link"))
            .map { URL(fileURLWithPath: $0).deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path }
            ?? "/Applications/Xcode.app"
        func appVersion(_ url: URL) -> [Int] {
            let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
            return version(in: info?["CFBundleShortVersionString"] as? String ?? "") ?? [0]
        }
        let newest = apps.max { isNewer(appVersion($1), than: appVersion($0)) }
        let scanner = DiskScanner()
        return apps.filter { $0.standardizedFileURL.path != active && $0 != newest }.map {
            let v = (try? $0.resourceValues(forKeys: [.contentAccessDateKey]))?.contentAccessDate
            return DiskItem(url: $0, bytes: scanner.size(of: $0), isDirectory: true, modified: v)
        }
    }

    /// Archivi di Xcode (.xcarchive): per ogni app si tiene sempre il più recente.
    static func oldArchives(in root: URL) -> [DiskItem] {
        let fm = FileManager.default
        var all: [(item: DiskItem, app: String, date: Date)] = []
        let scanner = DiskScanner()
        for day in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            for archive in (try? fm.contentsOfDirectory(at: day, includingPropertiesForKeys: nil)) ?? []
            where archive.pathExtension == "xcarchive" {
                let info = NSDictionary(contentsOf: archive.appendingPathComponent("Info.plist"))
                let app = info?["Name"] as? String ?? archive.deletingPathExtension().lastPathComponent
                let date = info?["CreationDate"] as? Date
                    ?? (try? archive.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
                all.append((DiskItem(url: archive, bytes: scanner.size(of: archive), isDirectory: true, modified: date), app, date))
            }
        }
        var out: [DiskItem] = []
        for (_, archives) in Dictionary(grouping: all, by: { $0.app }) {
            out += archives.sorted { $0.date > $1.date }.dropFirst().map { $0.item }
        }
        return out
    }
}
