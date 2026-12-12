#if os(macOS)
import Foundation

/// Un aggiornamento disponibile (o da verificare) per un'app o un pacchetto.
public struct AppUpdate: Identifiable, Hashable, Sendable {
    public enum Source: String, Sendable {
        case appStore = "App Store"
        case sparkle = "Aggiornamento dell'app"
        case homebrew = "Homebrew"
        case macOS = "macOS"
        /// App che non dice da dove si aggiorna: la versione più recente viene dal catalogo pubblico di Homebrew.
        case catalog = "Catalogo Homebrew"

        /// Il nome della fonte nella lingua del sistema (il rawValue resta l'identificatore italiano).
        public var title: String {
            switch self {
            case .appStore: "App Store"
            case .sparkle: L("Aggiornamento dell'app")
            case .homebrew: "Homebrew"
            case .macOS: "macOS"
            case .catalog: L("Catalogo Homebrew")
            }
        }
    }
    public let name: String
    public let installed: String
    public let available: String
    public let source: Source
    /// App sul disco (per aprirla), se c'è.
    public let appURL: URL?
    /// Pagina dell'App Store, se c'è.
    public let storeURL: URL?
    /// Comando da incollare nel Terminale (Homebrew).
    public let command: String?
    /// Da dove scaricare la versione nuova per aggiornare l'app da qui (solo catalogo Homebrew).
    public var download: AppDownload? = nil
    public var id: String { source.rawValue + "|" + name }
}

public struct UpdateReport: Sendable {
    public var updates: [AppUpdate] = []
    /// App che non dicono da dove si aggiornano: vanno controllate a mano.
    public var unknown: [InstalledApp] = []
    /// App il cui controllo non è riuscito (rete, indirizzo non sicuro…).
    public var failed: [String] = []
    public var checked = 0

    public init() {}
}

public enum UpdateChecker {
    // MARK: - App

    /// Il paese dell'App Store da interrogare: quello impostato sul Mac, altrimenti l'Italia.
    static var storeCountry: String {
        Locale.current.region?.identifier.lowercased() ?? "it"
    }

    /// Controlla App Store e aggiornamenti delle app (Sparkle). Le app di Apple si aggiornano con macOS.
    /// Per le app che non dicono da dove si aggiornano (Chrome, Microsoft, Adobe…) si guarda il
    /// catalogo pubblico di Homebrew, che conosce l'ultima versione di migliaia di app.
    public static func check(apps: [InstalledApp], country: String? = nil,
                             progress: @escaping @Sendable (String) -> Void = { _ in }) async -> UpdateReport {
        var report = UpdateReport()
        let store = country ?? storeCountry
        let candidates = apps.filter { !$0.isApple && $0.bundleID != AppUninstaller.selfBundleID }
        // A gruppi di 8 richieste per volta.
        var index = 0
        while index < candidates.count {
            let batch = Array(candidates[index..<min(index + 8, candidates.count)])
            index += batch.count
            let results = await withTaskGroup(of: (InstalledApp, Outcome).self) { group in
                for app in batch {
                    group.addTask { (app, await Self.outcome(for: app, country: store)) }
                }
                var all: [(InstalledApp, Outcome)] = []
                for await r in group { all.append(r) }
                return all
            }
            for (app, result) in results {
                switch result {
                case .unknown: report.unknown.append(app)
                case .update(let u): report.updates.append(u)
                case .upToDate: break
                case .failed: report.failed.append(app.name)
                }
            }
            report.checked = index
            progress(L("Controllate \(index) app su \(candidates.count)…"))
        }

        // Le app rimaste «sconosciute»: si cercano nel catalogo di Homebrew.
        if !report.unknown.isEmpty {
            progress(L("Controllo il catalogo delle app…"))
            if let casks = try? await BrewCatalog.shared.casks() {
                let byApp = casksByAppName(casks)
                var stillUnknown: [InstalledApp] = []
                for app in report.unknown {
                    switch catalogOutcome(for: app, casks: byApp[app.url.lastPathComponent] ?? []) {
                    case .update(let u): report.updates.append(u)
                    case .upToDate: break
                    case .unknown, .failed: stillUnknown.append(app)
                    }
                }
                report.unknown = stillUnknown
            }
        }

        report.updates.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        report.unknown.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        report.failed.sort()
        return report
    }

    enum Outcome: Sendable {
        case update(AppUpdate), upToDate, unknown, failed
    }

    static func outcome(for app: InstalledApp, country: String) async -> Outcome {
        do {
            if app.fromAppStore {
                return try await appStore(app, country: country).map(Outcome.update) ?? .upToDate
            }
            if let feed = app.feedURL {
                return try await sparkle(app, feed: feed).map(Outcome.update) ?? .upToDate
            }
            return .unknown
        } catch {
            return .failed
        }
    }

    /// La scheda dell'app nello store di un paese, se c'è.
    static func storeLookup(bundleID: String, country: String) async throws -> [String: Any]? {
        var c = URLComponents(string: "https://itunes.apple.com/lookup")!
        c.queryItems = [.init(name: "bundleId", value: bundleID), .init(name: "country", value: country),
                        .init(name: "entity", value: "macSoftware")]
        guard let url = c.url else { return nil }
        let (data, _) = try await URLSession.shared.data(from: url)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return macRecord(in: (json["results"] as? [[String: Any]]) ?? [], bundleID: bundleID)
    }

    /// La scheda dell'app per Mac. Molte app condividono l'identificativo con quella per iPhone e iPad
    /// (acquisto unico): la ricerca può restituire la scheda iOS, con numeri di versione diversi
    /// (Canva 4.x su iPhone contro 1.x su Mac). Si accetta solo la scheda «mac-software».
    static func macRecord(in results: [[String: Any]], bundleID: String) -> [String: Any]? {
        results.first { r in
            (r["kind"] as? String) == "mac-software"
                && ((r["bundleId"] as? String)?.caseInsensitiveCompare(bundleID) == .orderedSame)
        }
    }

    static func appStore(_ app: InstalledApp, country: String) async throws -> AppUpdate? {
        var found = try await storeLookup(bundleID: app.bundleID, country: country)
        // Non tutte le app sono in vendita in ogni paese: si riprova con lo store degli Stati Uniti.
        if found == nil, country != "us" {
            found = try await storeLookup(bundleID: app.bundleID, country: "us")
        }
        guard let first = found, let version = first["version"] as? String else { return nil }
        guard Versions.isNewer(version, than: app.version) else { return nil }
        // Una versione che chiede un macOS più recente non si può installare: l'App Store non la propone.
        if let minimum = first["minimumOsVersion"] as? String, Versions.isNewer(minimum, than: systemVersion) { return nil }
        let store = (first["trackViewUrl"] as? String)
            .flatMap { URL(string: $0.replacingOccurrences(of: "https://", with: "macappstore://")) }
        return AppUpdate(name: app.name, installed: app.version, available: version, source: .appStore,
                         appURL: app.url, storeURL: store, command: nil)
    }

    /// Dimensione massima accettata per un elenco di versioni (appcast).
    static let appcastLimit = 5_000_000

    /// L'indirizzo https di un feed: quelli http vengono provati in https, gli altri si rifiutano.
    static func secureFeedURL(_ feed: URL) -> URL? {
        switch feed.scheme?.lowercased() {
        case "https":
            return feed
        case "http":
            guard var c = URLComponents(url: feed, resolvingAgainstBaseURL: false) else { return nil }
            c.scheme = "https"
            if c.port == 80 { c.port = nil }
            return c.url
        default:
            return nil
        }
    }

    /// Scarica al massimo `limit` byte, solo da indirizzi https (anche dopo eventuali reindirizzamenti).
    static func download(_ request: URLRequest, limit: Int) async throws -> Data {
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard response.url?.scheme?.lowercased() == "https" else {
            throw URLError(.appTransportSecurityRequiresSecureConnection)
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        if response.expectedContentLength > Int64(limit) { throw URLError(.dataLengthExceedsMaximum) }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > limit { throw URLError(.dataLengthExceedsMaximum) }
        }
        return data
    }

    /// La versione di macOS in uso, es. «14.5.0».
    static var systemVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    /// Le versioni che questo Mac può installare (si scartano quelle che chiedono un macOS più recente).
    static func installable(_ items: [AppcastParser.Item], on system: String) -> [AppcastParser.Item] {
        items.filter { item in
            guard let minimum = item.minimumSystemVersion, !minimum.isEmpty else { return true }
            return !Versions.isNewer(minimum, than: system)
        }
    }

    static func sparkle(_ app: InstalledApp, feed: URL) async throws -> AppUpdate? {
        // Solo connessioni cifrate: un elenco letto in chiaro potrebbe essere stato alterato per strada.
        guard let url = secureFeedURL(feed) else { throw URLError(.appTransportSecurityRequiresSecureConnection) }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("OmniTools", forHTTPHeaderField: "User-Agent")
        let data = try await download(request, limit: appcastLimit)
        let items = installable(AppcastParser.parse(data), on: systemVersion)
        guard let newest = sparkleUpdate(items, version: app.version, build: app.build) else { return nil }
        return AppUpdate(name: app.name, installed: app.version,
                         available: newest.shortVersion ?? newest.version, source: .sparkle,
                         appURL: app.url, storeURL: nil, command: nil)
    }

    /// La versione dell'elenco più recente di quella installata, se c'è. Come fa Sparkle stesso,
    /// conta il numero di build (sparkle:version contro CFBundleVersion): la versione «per le persone»
    /// ha formati diversi da un'app all'altra («5.0.1» contro «5.0.1 (123)») e dava falsi aggiornamenti.
    static func sparkleUpdate(_ items: [AppcastParser.Item], version: String, build: String) -> AppcastParser.Item? {
        guard let newest = items.max(by: { isNewer($1, than: $0) }) else { return nil }
        if !build.isEmpty, !Versions.parts(newest.version).isEmpty, !Versions.parts(build).isEmpty {
            // Stessa build già installata, o l'app ne ha una più recente: aggiornata.
            if newest.version == build || !Versions.isNewer(newest.version, than: build) { return nil }
            // Build più alta ma stessa versione dichiarata: alcune app numerano le build in modo diverso
            // tra l'elenco e l'app; se anche la versione «per le persone» coincide, non si segnala.
            if let short = newest.shortVersion, !version.isEmpty, !Versions.isNewer(short, than: version),
               Versions.parts(short) == Versions.parts(version) { return nil }
            return newest
        }
        if let short = newest.shortVersion, !version.isEmpty {
            return Versions.isNewer(short, than: version) ? newest : nil
        }
        return Versions.isNewer(newest.version, than: version) ? newest : nil
    }

    static func isNewer(_ a: AppcastParser.Item, than b: AppcastParser.Item) -> Bool {
        if let x = a.shortVersion, let y = b.shortVersion, x != y { return Versions.isNewer(x, than: y) }
        return Versions.isNewer(a.version, than: b.version)
    }

    // MARK: - Catalogo di Homebrew (letto dal sito, senza eseguire «brew»)

    /// Un'app del catalogo («cask»).
    struct BrewCask: Sendable, Equatable {
        let token: String
        let version: String
        /// L'app si aggiorna da sola: la versione annotata da Homebrew può essere rimasta indietro.
        let autoUpdates: Bool
        /// I nomi delle app che installa, es. «Google Chrome.app».
        let apps: [String]
        /// Indirizzo e impronta del file da scaricare (per questo tipo di processore).
        var url: String? = nil
        var sha256: String? = nil
    }

    /// Nome del pacchetto → versione più recente (con la revisione, es. «3.12.4_1»).
    static func parseFormulae(_ data: Data) -> [String: String] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [:] }
        var out: [String: String] = [:]
        for item in list {
            guard let name = item["name"] as? String,
                  let stable = (item["versions"] as? [String: Any])?["stable"] as? String, !stable.isEmpty
            else { continue }
            let revision = (item["revision"] as? NSNumber)?.intValue ?? 0
            out[name] = revision > 0 ? "\(stable)_\(revision)" : stable
        }
        return out
    }

    static func parseCasks(_ data: Data) -> [BrewCask] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { item -> BrewCask? in
            guard let token = item["token"] as? String, let version = item["version"] as? String else { return nil }
            var apps: [String] = []
            for artifact in (item["artifacts"] as? [[String: Any]]) ?? [] {
                // «app» è un elenco di nomi; a volte segue {"target": "Nuovo nome.app"}.
                for entry in (artifact["app"] as? [Any]) ?? [] {
                    if let name = entry as? String {
                        apps.append((name as NSString).lastPathComponent)
                    } else if let target = (entry as? [String: Any])?["target"] as? String {
                        apps.append((target as NSString).lastPathComponent)
                    }
                }
            }
            var url = item["url"] as? String
            var sha = item["sha256"] as? String
            // Il catalogo descrive la versione per Apple Silicon; per i Mac Intel ci sono le «variazioni».
            if !isAppleSilicon, let variations = item["variations"] as? [String: Any],
               let intel = variations.first(where: { $0.key.hasPrefix("x86_64") })?.value as? [String: Any] {
                if let u = intel["url"] as? String { url = u; sha = intel["sha256"] as? String ?? sha }
            }
            return BrewCask(token: token, version: version,
                            autoUpdates: (item["auto_updates"] as? Bool) ?? false, apps: apps,
                            url: url, sha256: sha)
        }
    }

    static var isAppleSilicon: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    /// Il download di un cask per aggiornare l'app che si chiama `appName`, se il catalogo lo indica.
    static func download(for cask: BrewCask, appName: String) -> AppDownload? {
        guard let raw = cask.url, let url = URL(string: raw), url.scheme?.lowercased() == "https" else { return nil }
        let sha = (cask.sha256?.count == 64) ? cask.sha256 : nil   // «no_check»: nessuna impronta pubblicata
        return AppDownload(url: url, sha256: sha, appName: appName)
    }

    /// La parte della versione di un cask che corrisponde a quella dell'app («125.0.1,4567» → «125.0.1»).
    static func caskVersion(_ version: String) -> String {
        String(version.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
    }

    /// true se la versione `catalog` di un cask è più recente di quella `installed`.
    /// Conta prima la parte prima della virgola; a parità, quella dopo (di solito il numero di build).
    static func caskIsNewer(_ catalog: String, than installed: String) -> Bool {
        guard catalog != "latest", installed != "latest" else { return false }
        let a = caskVersion(catalog), b = caskVersion(installed)
        if Versions.isNewer(a, than: b) { return true }
        if Versions.isNewer(b, than: a) { return false }
        return Versions.isNewer(String(catalog.dropFirst(a.count)), than: String(installed.dropFirst(b.count)))
    }

    /// Nome dell'app («Google Chrome.app») → cask che la installano.
    static func casksByAppName(_ casks: [BrewCask]) -> [String: [BrewCask]] {
        var out: [String: [BrewCask]] = [:]
        for cask in casks {
            for name in Set(cask.apps) { out[name, default: []].append(cask) }
        }
        return out
    }

    /// true se la versione del catalogo è davvero più recente dell'app sul disco. Molti cataloghi
    /// scrivono versione e build insieme («6.1.0.35886») mentre l'app le tiene separate («6.1.0» e
    /// build «35886»): si confronta anche con la build e con le due unite, per non segnalare un'app
    /// appena aggiornata.
    static func isNewerThanInstalled(_ catalog: String, version: String, build: String) -> Bool {
        guard Versions.isNewer(catalog, than: version) else { return false }
        let c = Versions.parts(catalog), v = Versions.parts(version), b = Versions.parts(build)
        // Il catalogo ripete la versione dell'app e aggiunge la build in coda: si confronta la coda
        // con la build dell'app (che a volte contiene già la versione, a volte no).
        guard !v.isEmpty, !b.isEmpty, c.count > v.count, Array(c.prefix(v.count)) == v else { return true }
        let tail = Array(c.dropFirst(v.count))
        let have = Array(b.suffix(tail.count))
        guard have.count == tail.count else { return true }
        return tail.lexicographicallyPrecedes(have) == false && tail != have
    }

    /// Confronta un'app installata con i cask che portano lo stesso nome.
    /// Se più cask installano un'app con quel nome (es. versione normale e «a lungo supporto»),
    /// vale la più piccola tra le versioni più recenti di quella installata: è l'aggiornamento certo.
    static func catalogOutcome(for app: InstalledApp, casks: [BrewCask]) -> Outcome {
        let versions = casks.map { caskVersion($0.version) }.filter { !$0.isEmpty && $0 != "latest" }
        guard !versions.isEmpty, !app.version.isEmpty else { return .unknown }
        if versions.contains(app.version) || (!app.build.isEmpty && versions.contains(app.build)) { return .upToDate }
        let newer = versions.filter { isNewerThanInstalled($0, version: app.version, build: app.build) }
        guard let next = newer.min(by: { Versions.isNewer($1, than: $0) }) else { return .upToDate }
        var update = AppUpdate(name: app.name, installed: app.version, available: next, source: .catalog,
                               appURL: app.url, storeURL: nil, command: nil)
        if let cask = casks.first(where: { caskVersion($0.version) == next }) {
            update.download = download(for: cask, appName: app.url.lastPathComponent)
        }
        return .update(update)
    }

    // MARK: - Homebrew

    public static var brewPath: String? {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// La cartella di Homebrew, se è installato (/opt/homebrew o /usr/local con dentro «Cellar»).
    public static var brewPrefix: String? { DevTools.brewPrefix() }

    /// Le versioni installate lette dal disco: <cartella>/<nome>/<versione>.
    static func installedVersions(in folder: String) -> [String: [String]] {
        var out: [String: [String]] = [:]
        for item in DevTools.subfolders(of: URL(fileURLWithPath: folder)) {
            let versions = DevTools.subfolders(of: item).map(\.lastPathComponent)
            if !versions.isEmpty { out[item.lastPathComponent] = versions }
        }
        return out
    }

    /// La più recente tra le versioni date.
    static func newest(_ versions: [String], isNewer: (String, String) -> Bool = { Versions.isNewer($0, than: $1) }) -> String? {
        versions.max { isNewer($1, $0) }
    }

    /// Pacchetti (non app) installati più vecchi del catalogo.
    static func outdatedFormulae(installed: [String: [String]], catalog: [String: String],
                                 pinned: Set<String> = []) -> [AppUpdate] {
        var out: [AppUpdate] = []
        for (name, versions) in installed where !pinned.contains(name) {
            // Le versioni «HEAD» sono compilate dai sorgenti: non hanno un numero da confrontare.
            let numbered = versions.filter { !$0.hasPrefix("HEAD") }
            guard let current = catalog[name], let have = newest(numbered),
                  Versions.isNewer(current, than: have) else { continue }
            out.append(AppUpdate(name: name, installed: have, available: current, source: .homebrew,
                                 appURL: nil, storeURL: nil, command: "brew upgrade " + name))
        }
        return out
    }

    /// App installate con Homebrew più vecchie del catalogo. `appVersion` dà la versione dell'app
    /// davvero sul disco (per quelle che si aggiornano da sole, più affidabile dell'annotazione di Homebrew).
    static func outdatedCasks(installed: [String: [String]], catalog: [BrewCask],
                              appVersion: (String) -> (version: String, build: String)? = { _ in nil }) -> [AppUpdate] {
        let byToken = Dictionary(catalog.map { ($0.token, $0) }, uniquingKeysWith: { first, _ in first })
        var out: [AppUpdate] = []
        for (token, versions) in installed {
            guard let cask = byToken[token], let have = newest(versions, isNewer: caskIsNewer),
                  caskIsNewer(cask.version, than: have) else { continue }
            // L'app sul disco vale più della cartella di Homebrew: se è stata aggiornata da sola o dal
            // suo sito, la cartella resta con il numero vecchio ma l'app è già alla versione nuova.
            if let onDisk = cask.apps.compactMap(appVersion).first,
               !isNewerThanInstalled(caskVersion(cask.version), version: onDisk.version, build: onDisk.build) { continue }
            out.append(AppUpdate(name: token, installed: have, available: cask.version, source: .homebrew,
                                 appURL: nil, storeURL: nil, command: "brew upgrade --cask " + token))
        }
        return out
    }

    /// La versione di un'app installata, cercata per nome in /Applications e ~/Applications.
    static func installedAppVersion(named name: String, home: String = NSHomeDirectory()) -> (version: String, build: String)? {
        for folder in ["/Applications", home + "/Applications"] {
            let url = URL(fileURLWithPath: folder).appendingPathComponent(name)
            if let app = AppUninstaller.app(at: url), !app.version.isEmpty { return (app.version, app.build) }
        }
        return nil
    }

    /// Pacchetti di Homebrew più vecchi dell'ultima versione pubblicata. Non esegue «brew»: legge le
    /// versioni installate dal disco e le confronta con il catalogo scaricato da formulae.brew.sh.
    public static func homebrew(prefix: String? = nil) async -> [AppUpdate] {
        guard let prefix = prefix ?? DevTools.brewPrefix() else { return [] }
        var out: [AppUpdate] = []
        let formulae = installedVersions(in: prefix + "/Cellar")
        if !formulae.isEmpty, let catalog = try? await BrewCatalog.shared.formulae() {
            // I pacchetti «bloccati» dall'utente (brew pin) non vanno proposti.
            let pinnedFolder = URL(fileURLWithPath: prefix + "/var/homebrew/pinned")
            let pinned = Set(((try? FileManager.default.contentsOfDirectory(at: pinnedFolder, includingPropertiesForKeys: nil)) ?? [])
                .map(\.lastPathComponent))
            out += outdatedFormulae(installed: formulae, catalog: catalog, pinned: pinned)
        }
        let casks = installedVersions(in: prefix + "/Caskroom")
        if !casks.isEmpty, let catalog = try? await BrewCatalog.shared.casks() {
            out += outdatedCasks(installed: casks, catalog: catalog) { installedAppVersion(named: $0) }
        }
        return out.sorted { $0.name < $1.name }
    }

    // MARK: - macOS

    /// Aggiornamenti di sistema (può richiedere un minuto).
    public static func macOS() -> [AppUpdate] {
        let r = Shell.run("/usr/sbin/softwareupdate", ["--list"], timeout: 300)
        return parseSoftwareUpdate(r.output)
    }

    static func parseSoftwareUpdate(_ text: String) -> [AppUpdate] {
        text.split(separator: "\n").compactMap { line -> AppUpdate? in
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("Title:") else { return nil }
            var fields: [String: String] = [:]
            for part in t.split(separator: ",") {
                let kv = part.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if kv.count == 2 { fields[kv[0]] = kv[1] }
            }
            guard let title = fields["Title"] else { return nil }
            return AppUpdate(name: title, installed: "", available: fields["Version"] ?? "", source: .macOS,
                             appURL: nil, storeURL: nil, command: nil)
        }
    }
}

/// Il catalogo pubblico di Homebrew (formulae.brew.sh), scaricato al massimo una volta ogni ora.
actor BrewCatalog {
    static let shared = BrewCatalog()

    private var formulaeCache: (date: Date, value: [String: String])?
    private var casksCache: (date: Date, value: [UpdateChecker.BrewCask])?
    private let lifetime: TimeInterval = 3600

    private func fetch(_ address: String) async throws -> Data {
        guard let url = URL(string: address) else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.setValue("OmniTools", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard response.url?.scheme?.lowercased() == "https",
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    func formulae() async throws -> [String: String] {
        if let c = formulaeCache, Date().timeIntervalSince(c.date) < lifetime { return c.value }
        let data = try await fetch("https://formulae.brew.sh/api/formula.json")
        let value = UpdateChecker.parseFormulae(data)
        guard !value.isEmpty else { throw URLError(.cannotParseResponse) }
        formulaeCache = (Date(), value)
        return value
    }

    func casks() async throws -> [UpdateChecker.BrewCask] {
        if let c = casksCache, Date().timeIntervalSince(c.date) < lifetime { return c.value }
        let data = try await fetch("https://formulae.brew.sh/api/cask.json")
        let value = UpdateChecker.parseCasks(data)
        guard !value.isEmpty else { throw URLError(.cannotParseResponse) }
        casksCache = (Date(), value)
        return value
    }
}

/// Legge il «appcast» con cui le app Sparkle annunciano le nuove versioni.
public enum AppcastParser {
    public struct Item: Sendable, Equatable {
        public var version: String
        public var shortVersion: String?
        /// La versione minima di macOS richiesta, se dichiarata.
        public var minimumSystemVersion: String?

        public init(version: String, shortVersion: String? = nil, minimumSystemVersion: String? = nil) {
            self.version = version
            self.shortVersion = shortVersion
            self.minimumSystemVersion = minimumSystemVersion
        }
    }

    public static func parse(_ data: Data) -> [Item] {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        parser.parse()
        return delegate.items.filter { !$0.version.isEmpty || $0.shortVersion != nil }
            .map { Item(version: $0.version.isEmpty ? ($0.shortVersion ?? "") : $0.version,
                        shortVersion: $0.shortVersion, minimumSystemVersion: $0.minimumSystemVersion) }
    }

    final class Delegate: NSObject, XMLParserDelegate {
        var items: [Item] = []
        private var current: Item?
        private var beta = false
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            text = ""
            switch name {
            case "item":
                current = Item(version: "", shortVersion: nil)
                beta = false
            case "enclosure":
                if let v = attributes["sparkle:version"], current?.version.isEmpty == true { current?.version = v }
                if let s = attributes["sparkle:shortVersionString"], current?.shortVersion == nil { current?.shortVersion = s }
                if let m = attributes["sparkle:minimumSystemVersion"], current?.minimumSystemVersion == nil {
                    current?.minimumSystemVersion = m
                }
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "sparkle:version": if !value.isEmpty { current?.version = value }
            case "sparkle:shortVersionString": if !value.isEmpty { current?.shortVersion = value }
            case "sparkle:minimumSystemVersion": if !value.isEmpty { current?.minimumSystemVersion = value }
            case "sparkle:channel": if !value.isEmpty { beta = true }   // canali beta/anteprima: si ignorano
            case "item":
                if let c = current, !beta { items.append(c) }
                current = nil
            default: break
            }
            text = ""
        }
    }
}
#endif
