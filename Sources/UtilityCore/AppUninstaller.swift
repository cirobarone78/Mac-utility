#if os(macOS)
import Foundation
import CoreServices
import Security

/// Un'app installata, con quanto serve per disinstallarla e per controllarne gli aggiornamenti.
public struct InstalledApp: Identifiable, Hashable, Sendable {
    public let url: URL
    public let name: String
    public let bundleID: String
    public let version: String
    public let build: String
    /// Indirizzo da cui l'app controlla gli aggiornamenti da sola (Sparkle), se c'è.
    public let feedURL: URL?
    /// Installata dal Mac App Store.
    public let fromAppStore: Bool
    public var bytes: Int64 = 0
    public var lastUsed: Date?
    public var id: URL { url }
    public var isApple: Bool { bundleID.hasPrefix("com.apple.") }
}

/// Un file o una cartella che un'app lascia sul disco.
public struct Leftover: Identifiable, Hashable, Sendable {
    public let url: URL
    public let bytes: Int64
    /// Dove si trova, detto in parole ("Preferenze", "Cache"…).
    public let place: String
    /// Perché pensiamo che appartenga all'app.
    public let reason: String
    /// Da controllare: trovato per nome, condiviso con altre app dello stesso sviluppatore…
    public let risky: Bool
    /// Fuori dalla home: il Finder chiederà la password.
    public let needsAdmin: Bool
    public let modified: Date?
    /// Solo un'informazione (estensione di sistema, ricevuta di installazione): non si può spuntare né spostare da qui.
    public var infoOnly: Bool = false
    public var id: URL { url }
}

/// Gli avanzi di un'app già cancellata, raggruppati per identificativo.
public struct OrphanGroup: Identifiable, Hashable, Sendable {
    public let bundleID: String
    public let items: [Leftover]
    public var bytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
    public var lastModified: Date? { items.compactMap(\.modified).max() }
    public var id: String { bundleID }

    public init(bundleID: String, items: [Leftover]) {
        self.bundleID = bundleID
        self.items = items
    }
}

public enum AppUninstaller {
    public static let selfBundleID = "app.omnitools.mac"

    // MARK: - App installate

    public static func appFolders(home: String = NSHomeDirectory()) -> [URL] {
        [URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: home + "/Applications")]
    }

    /// Le app dentro una cartella, anche annidate fino a `depth` livelli di sottocartelle
    /// (es. «Adobe…/Photoshop.app», «Setapp/Strumenti/App.app»). Non si entra nelle app.
    static func appBundles(in folder: URL, depth: Int = 2, top: Bool = true) -> [URL] {
        let fm = FileManager.default
        var out: [URL] = []
        for url in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? [] {
            if url.pathExtension == "app" {
                out.append(url)
            } else if depth > 0, !url.lastPathComponent.hasPrefix("."),
                      !(top && url.lastPathComponent == "Utilities"),
                      (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                out += appBundles(in: url, depth: depth - 1, top: false)
            }
        }
        return out
    }

    /// Le app in /Applications e ~/Applications (anche dentro sottocartelle, fino a 2 livelli).
    public static func installedApps(home: String = NSHomeDirectory(), withSizes: Bool = true,
                                     isCancelled: () -> Bool = { false }) -> [InstalledApp] {
        var bundles: [URL] = []
        for folder in appFolders(home: home) {
            bundles += appBundles(in: folder)
        }
        let scanner = DiskScanner()
        var apps: [InstalledApp] = []
        for url in bundles {
            if isCancelled() { break }
            guard var app = app(at: url) else { continue }
            if withSizes { app.bytes = scanner.size(of: url) }
            app.lastUsed = lastUsed(url)
            apps.append(app)
        }
        return apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public static func app(at url: URL) -> InstalledApp? {
        guard let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
              let bid = info["CFBundleIdentifier"] as? String, !bid.isEmpty else { return nil }
        let feed = (info["SUFeedURL"] as? String).flatMap { URL(string: $0.trimmingCharacters(in: .whitespaces)) }
        let mas = FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/_MASReceipt/receipt").path)
        // Il nome come appare nel Finder.
        return InstalledApp(url: url, name: url.deletingPathExtension().lastPathComponent,
                            bundleID: bid,
                            version: (info["CFBundleShortVersionString"] as? String) ?? (info["CFBundleVersion"] as? String) ?? "",
                            build: (info["CFBundleVersion"] as? String) ?? "",
                            feedURL: feed, fromAppStore: mas)
    }

    /// Ultimo utilizzo secondo Spotlight.
    static func lastUsed(_ url: URL) -> Date? {
        guard let item = MDItemCreateWithURL(nil, url as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    /// Cosa dice la firma dell'app: sviluppatore (Team ID) e identificativo firmato.
    static func signature(_ url: URL) -> (team: String?, identifier: String?) {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return (nil, nil) }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return (nil, nil) }
        return (dict[kSecCodeInfoTeamIdentifier as String] as? String,
                dict[kSecCodeInfoIdentifier as String] as? String)
    }

    /// Identificativo dello sviluppatore (Team ID) dalla firma dell'app.
    static func teamID(_ url: URL) -> String? {
        signature(url).team
    }

    /// true se il percorso è dentro un Cestino (della home o di un disco esterno).
    static func isInTrash(_ url: URL) -> Bool {
        let path = url.path
        return path.contains("/.Trash/") || path.contains("/.Trashes/")
    }

    /// Altre copie installate (non nel Cestino) di un'app con questo identificativo.
    static func otherInstalledCopies(bundleID: String, excluding url: URL) -> [URL] {
        guard let urls = LSCopyApplicationURLsForBundleIdentifier(bundleID as CFString, nil)?.takeRetainedValue() as? [URL]
        else { return [] }
        let mine = url.standardizedFileURL.path
        return urls.filter { other in
            let path = other.standardizedFileURL.path
            return path != mine && !path.hasPrefix(mine + "/") && !isInTrash(other)
                && FileManager.default.fileExists(atPath: path)
        }
    }

    // MARK: - App appena cestinate

    /// Le app messe nel Cestino negli ultimi `days` giorni (per proporre di togliere anche i loro avanzi).
    /// Si saltano le app di Apple, OmniTools e quelle di cui esiste ancora una copia installata
    /// (es. la versione vecchia cestinata dopo un aggiornamento: i suoi dati servono a quella nuova).
    public static func recentlyTrashedApps(home: String = NSHomeDirectory(), days: Int = 2,
                                           now: Date = Date()) -> [InstalledApp] {
        let trash = URL(fileURLWithPath: home + "/.Trash")
        let keys: [URLResourceKey] = [.contentModificationDateKey, .addedToDirectoryDateKey]
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        var out: [InstalledApp] = []
        for url in (try? FileManager.default.contentsOfDirectory(at: trash, includingPropertiesForKeys: keys)) ?? []
        where url.pathExtension == "app" {
            let v = try? url.resourceValues(forKeys: Set(keys))
            let dates = [v?.contentModificationDate, v?.addedToDirectoryDate].compactMap { $0 }
            guard let latest = dates.max(), latest >= cutoff else { continue }
            guard let found = app(at: url), !found.isApple, found.bundleID != selfBundleID,
                  otherInstalledCopies(bundleID: found.bundleID, excluding: url).isEmpty else { continue }
            out.append(found)
        }
        return out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: - Avanzi di un'app

    /// Cartelle della Libreria dove le app lasciano file, con il nome da mostrare.
    static func places(home: String) -> [(dir: String, label: String, byName: Bool)] {
        let lib = home + "/Library"
        return [
            (lib + "/Application Support", L("Dati dell'app"), true),
            (lib + "/Caches", L("Cache"), true),
            (lib + "/Preferences", L("Preferenze"), false),
            (lib + "/Preferences/ByHost", L("Preferenze"), false),
            (lib + "/Saved Application State", L("Stato delle finestre"), false),
            (lib + "/Logs", L("Log"), true),
            (lib + "/HTTPStorages", L("Dati web"), false),
            (lib + "/WebKit", L("Dati web"), false),
            (lib + "/Cookies", L("Cookie"), false),
            (lib + "/Containers", L("Contenitore"), false),
            (lib + "/Application Scripts", L("Script"), false),
            (lib + "/LaunchAgents", L("Avvio automatico"), false),
            ("/Library/Application Support", L("Dati dell'app (tutti gli utenti)"), true),
            ("/Library/Caches", L("Cache (tutti gli utenti)"), false),
            ("/Library/Preferences", L("Preferenze (tutti gli utenti)"), false),
            ("/Library/LaunchAgents", L("Avvio automatico (tutti gli utenti)"), false),
            ("/Library/LaunchDaemons", L("Servizio di sistema"), false),
            ("/Library/PrivilegedHelperTools", L("Aiutante con privilegi"), false),
            (lib + "/PreferencePanes", L("Pannello delle Impostazioni"), true),
            ("/Library/PreferencePanes", L("Pannello delle Impostazioni (tutti gli utenti)"), true),
            (lib + "/QuickLook", L("Anteprima rapida"), true),
            ("/Library/QuickLook", L("Anteprima rapida (tutti gli utenti)"), true),
            (lib + "/Services", L("Servizi"), true),
        ]
    }

    /// Il nome senza l'ultima estensione («Flash Player.prefPane» → «Flash Player»).
    static func baseName(_ name: String) -> String {
        (name as NSString).deletingPathExtension
    }

    /// true se l'identificativo è abbastanza preciso da cercare avanzi con il suo nome:
    /// almeno tre parti («com.sviluppatore.App»). Con «com.google» o «com.microsoft» si
    /// prenderebbero i file di tutte le app di quel produttore.
    /// Identificativo abbastanza preciso per cercare avanzi: almeno tre parti (es. «com.google.Chrome»,
    /// «company.thebrowser.Browser»). «com.google» da solo prenderebbe file di tutte le app di Google.
    static func isSpecificBundleID(_ id: String) -> Bool {
        let parts = id.split(separator: ".")
        return looksLikeBundleID(id)
            || (parts.count >= 3 && !id.contains(" ") && parts.allSatisfy { !$0.isEmpty })
    }

    /// Il nome senza le estensioni tipiche (".plist", ".savedState"…).
    static func stem(_ name: String) -> String {
        for ext in [".plist", ".savedState", ".binarycookies"] where name.hasSuffix(ext) {
            return String(name.dropLast(ext.count))
        }
        return name
    }

    /// true se il nome è l'identificativo dell'app o di un suo componente ("com.x.App.helper").
    static func matches(_ name: String, bundleID: String) -> Bool {
        let s = stem(name).lowercased(), b = bundleID.lowercased()
        return s == b || s.hasPrefix(b + ".")
    }

    /// Tutto ciò che l'app ha lasciato fuori dal suo pacchetto.
    /// Funziona anche per un'app già nel Cestino (si cercano solo gli avanzi).
    public static func leftovers(of app: InstalledApp, home: String = NSHomeDirectory(),
                                 policy: SafetyPolicy = .default) -> [Leftover] {
        let fm = FileManager.default
        let scanner = DiskScanner()
        let appName = app.name.lowercased()
        let bid = app.bundleID.lowercased()
        var out: [Leftover] = []
        var seen = Set<String>()

        // Quanto ci si può fidare dell'identificativo dichiarato dall'app.
        let byID = isSpecificBundleID(app.bundleID)
        let signed = signature(app.url)
        var doubt: String?
        if !otherInstalledCopies(bundleID: app.bundleID, excluding: app.url).isEmpty {
            doubt = L("un'altra copia dell'app è ancora installata e usa gli stessi file")
        } else if signed.identifier?.lowercased() != bid {
            doubt = signed.identifier == nil
                ? L("l'app non ha una firma che confermi il suo identificativo")
                : L("l'identificativo dichiarato è diverso da quello della firma")
        }

        func add(_ url: URL, place: String, reason: String, risky: Bool, infoOnly: Bool = false) {
            let path = url.standardizedFileURL.path
            guard !seen.contains(path), !policy.isProtected(url) else { return }
            seen.insert(path)
            let mod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            out.append(Leftover(url: url, bytes: scanner.size(of: url), place: place, reason: reason,
                                risky: risky, needsAdmin: !path.hasPrefix(home + "/"), modified: mod,
                                infoOnly: infoOnly))
        }

        /// Un nome più lungo dell'identificativo («com.x.App.beta») può essere un'altra app installata.
        var otherAppVerdict: [String: Bool] = [:]
        func belongsToAnotherApp(_ name: String) -> Bool {
            let s = stem(name)
            guard s.lowercased() != bid else { return false }
            if let v = otherAppVerdict[s] { return v }
            // Si provano il nome intero e le sue versioni più corte, fino all'identificativo dell'app.
            var parts = s.split(separator: ".").map(String.init)
            let minimum = bid.split(separator: ".").count
            var found = false
            while parts.count > minimum && !found {
                found = !otherInstalledCopies(bundleID: parts.joined(separator: "."), excluding: app.url).isEmpty
                parts.removeLast()
            }
            otherAppVerdict[s] = found
            return found
        }

        let idReason = doubt.map { L("porta l'identificativo dell'app (da controllare: \($0))") }
            ?? L("porta l'identificativo dell'app")
        // Se l'app è nel Cestino, gli elementi di avvio puntano ancora a dove stava prima.
        var appPaths = [app.url.path]
        if isInTrash(app.url) {
            appPaths += appFolders(home: home).map { $0.appendingPathComponent(app.url.lastPathComponent).path }
        }

        for (dir, label, byName) in places(home: home) {
            for url in (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)) ?? [] {
                let name = url.lastPathComponent
                if byID && matches(name, bundleID: app.bundleID) {
                    if belongsToAnotherApp(name) { continue }
                    add(url, place: label, reason: idReason, risky: doubt != nil)
                } else if byName && appName.count >= 4
                            && (name.lowercased() == appName || baseName(name).lowercased() == appName) {
                    add(url, place: label, reason: L("ha lo stesso nome dell'app"), risky: true)
                } else if url.pathExtension == "plist", dir.hasSuffix("LaunchAgents") || dir.hasSuffix("LaunchDaemons"),
                          appPaths.contains(where: { launchItem(url, startsUnder: $0) }) {
                    add(url, place: label, reason: L("avvia un programma che sta dentro l'app"), risky: doubt != nil)
                }
            }
        }

        // Cartella del produttore con dentro una cartella che ha il nome dell'app
        // (es. «Application Support/Google/Chrome»): si propone solo quella dell'app.
        if appName.count >= 4 {
            for (dir, label) in [(home + "/Library/Application Support", L("Dati dell'app (cartella del produttore)")),
                                 ("/Library/Application Support", L("Dati dell'app (cartella del produttore, tutti gli utenti)"))] {
                for vendor in (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: [.isDirectoryKey])) ?? [] {
                    guard (try? vendor.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                          vendor.pathExtension.isEmpty, !vendor.lastPathComponent.hasPrefix("."),
                          !vendor.lastPathComponent.lowercased().hasPrefix("com.apple.") else { continue }
                    for inner in (try? fm.contentsOfDirectory(at: vendor, includingPropertiesForKeys: nil)) ?? []
                    where inner.lastPathComponent.lowercased() == appName {
                        add(inner, place: label,
                            reason: L("ha lo stesso nome dell'app, dentro la cartella «\(vendor.lastPathComponent)»"), risky: true)
                    }
                }
            }
        }

        // Contenitori di gruppo: condivisi tra le app dello stesso sviluppatore.
        let group = URL(fileURLWithPath: home + "/Library/Group Containers")
        let team = signed.team
        for url in (try? fm.contentsOfDirectory(at: group, includingPropertiesForKeys: nil)) ?? [] {
            let name = url.lastPathComponent.lowercased()
            // Il nome è l'identificativo, eventualmente con un prefisso («group.», Team ID) o un suffisso.
            if byID && (name == bid || name.hasSuffix("." + bid) || name.hasPrefix(bid + ".")) {
                add(url, place: L("Contenitore di gruppo"), reason: idReason, risky: doubt != nil)
            } else if let team, !team.isEmpty, name.hasPrefix(team.lowercased() + ".") {
                add(url, place: L("Contenitore di gruppo"),
                    reason: L("dello stesso sviluppatore: può servire anche alle sue altre app"), risky: true)
            }
        }

        // Estensioni di sistema del produttore: solo segnalate (toglierle richiede la password e un riavvio).
        let vendorPrefix: String? = byID ? bid.split(separator: ".").prefix(2).joined(separator: ".") + "." : nil
        for url in (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: "/Library/Extensions"), includingPropertiesForKeys: nil)) ?? []
        where url.pathExtension == "kext" {
            let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")) as? [String: Any]
            let kextID = ((info?["CFBundleIdentifier"] as? String) ?? "").lowercased()
            let sameVendor = vendorPrefix.map { kextID.hasPrefix($0) } ?? false
            let sameTeam: Bool
            if let team, !team.isEmpty { sameTeam = teamID(url) == team } else { sameTeam = false }
            guard sameVendor || sameTeam, !kextID.hasPrefix("com.apple.") else { continue }
            add(url, place: L("Estensione di sistema"),
                reason: L("dello stesso produttore: può servire ad altre sue app. Toglierla chiederà la password: fallo dal Finder solo se sei sicuro"),
                risky: true, infoOnly: true)
        }

        // Ricevute dei pacchetti di installazione (.pkg): solo come informazione.
        if byID {
            for receipt in packageReceipts(bundleID: app.bundleID) {
                let url = URL(fileURLWithPath: "/var/db/receipts/" + receipt.id + ".plist")
                let path = url.path
                guard !seen.contains(path) else { continue }
                seen.insert(path)
                out.append(Leftover(url: url, bytes: 0, place: L("Ricevuta di installazione"),
                                    reason: L("il pacchetto «\(receipt.id)» ha installato \(receipt.files) file: solo un'informazione, qui non si tocca nulla"),
                                    risky: true, needsAdmin: true, modified: nil, infoOnly: true))
            }
        }
        return out.sorted { $0.bytes > $1.bytes }
    }

    /// I pacchetti di installazione registrati da macOS che portano l'identificativo dell'app,
    /// con quanti file dichiarano di aver installato.
    static func packageReceipts(bundleID: String, limit: Int = 8) -> [(id: String, files: Int)] {
        let all = Shell.run("/usr/sbin/pkgutil", ["--pkgs"], timeout: 20)
        guard all.ok else { return [] }
        var out: [(id: String, files: Int)] = []
        for id in receiptIDs(in: all.output, bundleID: bundleID).prefix(limit) {
            let files = Shell.run("/usr/sbin/pkgutil", ["--files", id], timeout: 20).output
                .split(separator: "\n").count
            out.append((id: id, files: files))
        }
        return out
    }

    /// Dall'elenco di «pkgutil --pkgs», i pacchetti dell'app («com.x.App» e «com.x.App.qualcosa»).
    static func receiptIDs(in list: String, bundleID: String) -> [String] {
        let b = bundleID.lowercased()
        return list.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { line in
                let low = line.lowercased()
                // Solo nomi semplici: finiscono tra gli argomenti di un comando.
                return (low == b || low.hasPrefix(b + ".")) && !line.hasPrefix("-") && !line.contains("/")
            }
    }

    /// Un elemento di avvio che lancia un programma dentro il pacchetto dell'app.
    static func launchItem(_ plist: URL, belongsTo app: InstalledApp) -> Bool {
        launchItem(plist, startsUnder: app.url.path)
    }

    static func launchItem(_ plist: URL, startsUnder appPath: String) -> Bool {
        guard let dict = NSDictionary(contentsOf: plist) as? [String: Any] else { return false }
        let program = (dict["Program"] as? String) ?? (dict["ProgramArguments"] as? [String])?.first ?? ""
        return !program.isEmpty && program.hasPrefix(appPath + "/")
    }

    // MARK: - Avanzi di app già cancellate

    static let reverseDNSRoots: Set<String> = [
        "com", "org", "net", "io", "de", "it", "app", "co", "us", "me",
        "dev", "uk", "fr", "ch", "nl", "jp", "info", "tv", "ru", "se",
        "ai", "eu", "xyz", "sh", "so", "gg", "cc", "ca", "fm", "im",
        "tech", "cloud", "studio", "ly", "to", "be", "at", "es", "pl", "cz",
        "br", "au", "in", "cn", "kr", "edu", "gov", "biz", "pro", "no",
        "dk", "fi", "pt", "ie", "gr", "hu", "ro", "ua", "tr", "il",
        "nz", "za", "mx", "ar", "sg", "hk", "tw", "ee", "li", "lu",
        "si", "sk", "lt", "lv", "rs", "hr", "bg", "vn", "th",
    ]

    /// Ha la forma di un identificativo d'app ("com.sviluppatore.App").
    static func looksLikeBundleID(_ s: String) -> Bool {
        let parts = s.split(separator: ".")
        return parts.count >= 3 && reverseDNSRoots.contains(parts[0].lowercased())
            && !s.contains(" ") && parts.allSatisfy { !$0.isEmpty }
    }

    /// true se un'app (o un suo componente) con quell'identificativo è ancora installata.
    static func isInstalled(_ id: String, known: Set<String>) -> Bool {
        let low = id.lowercased()
        if known.contains(where: { low == $0 || low.hasPrefix($0 + ".") || $0.hasPrefix(low + ".") }) { return true }
        if let urls = LSCopyApplicationURLsForBundleIdentifier(id as CFString, nil)?.takeRetainedValue() as? [URL],
           !urls.isEmpty { return true }
        return false
    }

    /// Avanzi nella Libreria di app che non sono più installate. Si ignorano gli elementi di Apple
    /// e quelli modificati negli ultimi `quietDays` giorni (qualcosa li sta ancora usando).
    public static func orphans(apps: [InstalledApp], home: String = NSHomeDirectory(),
                               policy: SafetyPolicy = .default, quietDays: Int = 30,
                               isCancelled: () -> Bool = { false }) -> [OrphanGroup] {
        let fm = FileManager.default
        let scanner = DiskScanner()
        let lib = home + "/Library"
        let dirs: [(String, String)] = [
            (lib + "/Application Support", L("Dati dell'app")), (lib + "/Caches", L("Cache")),
            (lib + "/Preferences", L("Preferenze")), (lib + "/Saved Application State", L("Stato delle finestre")),
            (lib + "/Logs", L("Log")), (lib + "/HTTPStorages", L("Dati web")), (lib + "/WebKit", L("Dati web")),
            (lib + "/Containers", L("Contenitore")), (lib + "/Application Scripts", L("Script")),
            (lib + "/LaunchAgents", L("Avvio automatico")),
        ]
        // Le app installate ovunque (anche quelle di sistema) contano come «ancora presenti».
        var known = Set(apps.map { $0.bundleID.lowercased() })
        for folder in ["/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities"] {
            for url in (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil)) ?? [] {
                if let a = app(at: url) { known.insert(a.bundleID.lowercased()) }
            }
        }
        let cutoff = Date().addingTimeInterval(-Double(quietDays) * 86_400)
        var groups: [String: [Leftover]] = [:]
        var verdict: [String: Bool] = [:]

        for (dir, label) in dirs {
            if isCancelled() { break }
            for url in (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)) ?? [] {
                var id = stem(url.lastPathComponent)
                if dir.hasSuffix("LaunchAgents"),
                   let plistLabel = (NSDictionary(contentsOf: url) as? [String: Any])?["Label"] as? String {
                    id = plistLabel
                }
                guard looksLikeBundleID(id), !id.lowercased().hasPrefix("com.apple."),
                      id.lowercased() != selfBundleID, !policy.isProtected(url) else { continue }
                if CacheKnowledge.isNeverPropose(id) { continue }
                let installed: Bool
                if let v = verdict[id.lowercased()] { installed = v } else {
                    installed = isInstalled(id, known: known)
                    verdict[id.lowercased()] = installed
                }
                if installed { continue }
                let mod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let mod, mod > cutoff { continue }
                groups[groupKey(id), default: []].append(
                    Leftover(url: url, bytes: scanner.size(of: url), place: label,
                             reason: L("nessuna app installata usa «\(id)»"), risky: true,
                             needsAdmin: false, modified: mod))
            }
        }
        return groups.map { OrphanGroup(bundleID: $0.key, items: $0.value.sorted { $0.bytes > $1.bytes }) }
            .sorted { $0.bytes > $1.bytes }
    }

    /// Raggruppa i componenti sotto l'app ("com.x.App.helper" → "com.x.App").
    static func groupKey(_ id: String) -> String {
        id.split(separator: ".").prefix(3).joined(separator: ".")
    }
}
#endif
