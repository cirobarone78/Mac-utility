#if os(macOS)
import Foundation
import Security

/// Un elemento degli strumenti di sviluppo che si può togliere (simulatore, sistema iOS, emulatore…).
public struct DevItem: Identifiable, Hashable, Sendable {
    public enum Group: String, CaseIterable, Sendable {
        case simulators = "Simulatori iOS"
        case runtimes = "Sistemi per i simulatori"
        case deviceSupport = "Supporto dispositivi di Xcode"
        case xcode = "Xcode: anteprime e dispositivi di prova"
        case android = "Emulatori Android"
        case androidImages = "Immagini di sistema Android"
        case androidSDK = "SDK Android: versioni vecchie"
        case projects = "Progetti: cartelle che si ricostruiscono"
        case caches = "Cache degli strumenti"
        case languages = "Versioni di Node, Python e Rust"
        case docker = "Docker"
        case models = "Modelli di intelligenza artificiale"

        /// Il nome del gruppo nella lingua del sistema (il rawValue resta l'identificatore italiano).
        public var title: String {
            switch self {
            case .simulators: L("Simulatori iOS")
            case .runtimes: L("Sistemi per i simulatori")
            case .deviceSupport: L("Supporto dispositivi di Xcode")
            case .xcode: L("Xcode: anteprime e dispositivi di prova")
            case .android: L("Emulatori Android")
            case .androidImages: L("Immagini di sistema Android")
            case .androidSDK: L("SDK Android: versioni vecchie")
            case .projects: L("Progetti: cartelle che si ricostruiscono")
            case .caches: L("Cache degli strumenti")
            case .languages: L("Versioni di Node, Python e Rust")
            case .docker: L("Docker")
            case .models: L("Modelli di intelligenza artificiale")
            }
        }

        public var explanation: String {
            switch self {
            case .simulators: L("iPhone e iPad finti creati da Xcode. Togliendoli si perdono solo le app di prova installate dentro; si ricreano da Xcode › Window › Devices and Simulators.")
            case .runtimes: L("Le versioni di iOS e watchOS che fanno funzionare i simulatori. Si riscaricano da Xcode › Settings › Components.")
            case .deviceSupport: L("File copiati da Xcode ogni volta che colleghi un iPhone con una nuova versione di iOS. Si ricreano collegando di nuovo il telefono.")
            case .xcode: L("Simulatori che non funzionano più, anteprime di SwiftUI e dispositivi creati per i test automatici. Xcode li ricrea da solo quando servono.")
            case .android: L("Telefoni e tablet Android finti di Android Studio. Si ricreano da Device Manager.")
            case .androidImages: L("Le versioni di Android usate dagli emulatori. Si riscaricano da Android Studio › SDK Manager.")
            case .androidSDK: L("Versioni vecchie degli strumenti di Android (NDK, build-tools, piattaforme). Restano le più recenti; le altre si riscaricano da Android Studio › SDK Manager se un progetto le chiede.")
            case .projects: L("node_modules, Pods, build, dist, target, .venv, vendor e simili: si ricreano con npm install, pod install, pip install o la prossima build. I sorgenti e la storia git non si toccano.")
            case .caches: L("Pacchetti già scaricati dagli strumenti: si riscaricano quando servono.")
            case .languages: L("Versioni di Node (nvm), Python (pyenv) e Rust (rustup) installate una accanto all'altra. Nessuna è proposta: togli solo quelle che sai di non usare. Vanno nel Cestino e si reinstallano con nvm install, pyenv install o rustup toolchain install.")
            case .docker: L("Immagini, contenitori fermi e cache di Docker. La pulizia la fa Docker stesso con un comando nel Terminale: non è ripristinabile, ma tutto si riscarica o si ricostruisce.")
            case .models: L("Modelli scaricati per l'intelligenza artificiale sul Mac. Si riscaricano, ma possono essere molto grandi: togli solo quelli che non usi.")
            }
        }
    }

    public enum Removal: Hashable, Sendable {
        /// Nel Cestino: si recupera con «Ripristina».
        case trash([URL])
        /// Comandi ufficiali (il primo può fallire senza problemi, es. spegnere un simulatore già spento).
        case commands([[String]])
        /// Comando che esegue l'utente nel suo Terminale: così non eredita i permessi di OmniTools
        /// (es. Homebrew, che è uno script modificabile senza password).
        case terminal(String)
    }

    public let id: String
    public let group: Group
    public let title: String
    public let detail: String
    public let bytes: Int64
    public let lastUsed: Date?
    /// Proposto (preselezionato). Mai per i modelli di intelligenza artificiale.
    public let suggested: Bool
    /// Perché non è proposto (es. «il simulatore iPhone usato per ultimo»).
    public let keepReason: String?
    public let removal: Removal

    public var reversible: Bool {
        if case .trash = removal { return true }
        return false
    }

    /// Il comando da far eseguire al Terminale, se l'elemento si toglie così.
    public var terminalCommand: String? {
        if case .terminal(let command) = removal { return command }
        return nil
    }
}

public struct DevSpace: Sendable {
    /// Spazio davvero libero (senza contare quello «eliminabile» da macOS).
    public var free: Int64 = 0
    public var total: Int64 = 0
    public var trash: Int64 = 0
    public var localSnapshots = 0
}

public enum DevTools {
    static let xcrun = "/usr/bin/xcrun"

    // MARK: - Analisi

    public static func scan(home: String = NSHomeDirectory(), progress: (String) -> Void = { _ in },
                            isCancelled: () -> Bool = { false }) -> [DevItem] {
        var out: [DevItem] = []
        progress(L("Simulatori…"))
        let sims = simulators(home: home)
        out += sims
        let keptRuntimes = Set(sims.filter { !$0.suggested }.compactMap { runtimeOf($0) })
        progress(L("Sistemi per i simulatori…"))
        out += runtimes(keeping: keptRuntimes)
        if isCancelled() { return out }
        progress(L("Supporto dispositivi…"))
        out += deviceSupport(home: home)
        progress(L("Anteprime e dispositivi di prova di Xcode…"))
        out += xcodeExtras(home: home)
        progress(L("Emulatori Android…"))
        out += android(home: home)
        progress(L("SDK Android…"))
        out += androidSDK(home: home)
        if isCancelled() { return out }
        progress(L("Cache degli strumenti…"))
        out += caches(home: home)
        out += gradleWrappers(home: home)
        progress(L("Versioni di Node, Python e Rust…"))
        out += languageVersions(home: home)
        progress(L("Docker…"))
        out += docker(home: home)
        progress(L("Modelli di intelligenza artificiale…"))
        out += models(home: home)
        if isCancelled() { return out }
        progress(L("Cartelle di build nei progetti…"))
        out += projectArtifacts(home: home, isCancelled: isCancelled)
        return out
    }

    public static func space(home: String = NSHomeDirectory()) -> DevSpace {
        var s = DevSpace()
        // Stessa misura del Finder e del resto di OmniTools: lo spazio «disponibile» comprende
        // quello che macOS libera da solo quando serve (cache eliminabili).
        if let v = try? URL(fileURLWithPath: home).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                                                            .volumeAvailableCapacityKey,
                                                                            .volumeTotalCapacityKey]) {
            s.free = v.volumeAvailableCapacityForImportantUsage ?? Int64(v.volumeAvailableCapacity ?? 0)
            s.total = Int64(v.volumeTotalCapacity ?? 0)
        }
        s.trash = DiskScanner().size(of: URL(fileURLWithPath: home + "/.Trash"))
        s.localSnapshots = Shell.run("/usr/bin/tmutil", ["listlocalsnapshots", "/"]).output
            .split(separator: "\n").filter { $0.contains("com.apple") }.count
        return s
    }

    // MARK: Simulatori

    static func runtimeOf(_ item: DevItem) -> String? {
        item.id.hasPrefix("sim:") ? String(item.id.split(separator: "|").last ?? "") : nil
    }

    static func runtimeLabel(_ id: String) -> String {
        guard let r = id.range(of: #"SimRuntime\.([A-Za-z]+)-([\d-]+)"#, options: .regularExpression) else { return id }
        let parts = id[r].replacingOccurrences(of: "SimRuntime.", with: "").split(separator: "-", maxSplits: 1)
        return parts.count == 2 ? "\(parts[0]) \(parts[1].replacingOccurrences(of: "-", with: "."))" : id
    }

    static func iso(_ s: Any?) -> Date? {
        guard let s = s as? String else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    static func simulators(home: String) -> [DevItem] {
        let r = Shell.run(xcrun, ["simctl", "list", "devices", "--json"])
        guard r.ok, let json = try? JSONSerialization.jsonObject(with: Data(r.output.utf8)) as? [String: Any],
              let devices = json["devices"] as? [String: [[String: Any]]] else { return [] }
        struct Sim { let udid, name, runtime, state: String; let last: Date?; let bytes: Int64 }
        let scanner = DiskScanner()
        var sims: [Sim] = []
        for (runtime, list) in devices {
            for d in list {
                guard let udid = d["udid"] as? String else { continue }
                let folder = URL(fileURLWithPath: home + "/Library/Developer/CoreSimulator/Devices/" + udid)
                let bytes = (d["dataPathSize"] as? NSNumber)?.int64Value ?? scanner.size(of: folder)
                sims.append(Sim(udid: udid, name: d["name"] as? String ?? "?", runtime: runtime,
                                state: d["state"] as? String ?? "", last: iso(d["lastBootedAt"]), bytes: bytes))
            }
        }
        // «com.apple.CoreSimulator.SimRuntime.iOS-27-2» → «27.2»
        func version(_ s: Sim) -> String {
            String(s.runtime.split(separator: ".").last ?? "").split(separator: "-").dropFirst().joined(separator: ".")
        }
        let ios = sims.filter { $0.runtime.contains(".iOS-") }
        let newest = ios.map(version).max { Versions.isNewer($1, than: $0) }
        let onNewest = ios.filter { version($0) == newest }
        func mostRecent(_ kind: String) -> Sim? {
            let pool = onNewest.filter { $0.name.contains(kind) }.isEmpty ? ios.filter { $0.name.contains(kind) }
                : onNewest.filter { $0.name.contains(kind) }
            return pool.max { ($0.last ?? .distantPast, $0.bytes) < ($1.last ?? .distantPast, $1.bytes) }
        }
        var keep: [String: String] = [:]
        if let p = mostRecent("iPhone") { keep[p.udid] = L("l'iPhone usato per ultimo") }
        if let p = mostRecent("iPad") { keep[p.udid] = L("l'iPad usato per ultimo") }
        for s in sims where s.state == "Booted" { keep[s.udid] = L("acceso in questo momento") }

        return sims.map { s in
            let label = runtimeLabel(s.runtime)
            return DevItem(id: "sim:\(s.udid)|\(s.runtime)", group: .simulators, title: s.name,
                    detail: L("\(label) · si ricrea da Xcode; si perdono le app di prova installate"),
                    bytes: s.bytes, lastUsed: s.last, suggested: keep[s.udid] == nil, keepReason: keep[s.udid],
                    removal: .commands([[xcrun, "simctl", "shutdown", s.udid], [xcrun, "simctl", "delete", s.udid]]))
        }
        .sorted { $0.bytes > $1.bytes }
    }

    // MARK: Sistemi per i simulatori

    static func runtimes(keeping used: Set<String>) -> [DevItem] {
        let r = Shell.run(xcrun, ["simctl", "runtime", "list", "-j"])
        guard r.ok, let json = try? JSONSerialization.jsonObject(with: Data(r.output.utf8)) as? [String: [String: Any]]
        else { return [] }
        struct RT { let id, platform, version, build, runtimeID: String; let bytes: Int64; let last: Date? }
        let list: [RT] = json.values.compactMap { d in
            guard let id = d["identifier"] as? String else { return nil }
            let plat = ((d["platformIdentifier"] as? String ?? "") + (d["runtimeIdentifier"] as? String ?? "")).lowercased()
            let platform = plat.contains("watch") ? "watchOS" : plat.contains("tv") ? "tvOS"
                : (plat.contains("xr") || plat.contains("vision")) ? "visionOS" : "iOS"
            return RT(id: id, platform: platform, version: d["version"] as? String ?? "?",
                      build: d["build"] as? String ?? "", runtimeID: d["runtimeIdentifier"] as? String ?? "",
                      bytes: (d["sizeBytes"] as? NSNumber)?.int64Value ?? 0, last: iso(d["lastUsedAt"]))
        }
        var keep: [String: String] = [:]
        for platform in Set(list.map(\.platform)) {
            let group = list.filter { $0.platform == platform }
            if let best = group.max(by: { a, b in
                a.version != b.version ? Versions.isNewer(b.version, than: a.version)
                    : (a.last ?? .distantPast) < (b.last ?? .distantPast)
            }) { keep[best.id] = L("la versione più recente di \(platform)") }
        }
        // Il sistema dei simulatori che restano (uno per tipo).
        for runtimeID in used {
            let same = list.filter { $0.runtimeID == runtimeID }
            if !same.isEmpty, !same.contains(where: { keep[$0.id] != nil }),
               let best = same.max(by: { ($0.last ?? .distantPast) < ($1.last ?? .distantPast) }) {
                keep[best.id] = L("serve ai simulatori che restano")
            }
        }
        return list.map { rt in
            DevItem(id: "rt:\(rt.id)", group: .runtimes, title: "\(rt.platform) \(rt.version)",
                    detail: L("versione \(rt.build) · si riscarica da Xcode › Settings › Components"),
                    bytes: rt.bytes, lastUsed: rt.last,
                    suggested: keep[rt.id] == nil && rt.platform == "iOS", keepReason: keep[rt.id]
                        ?? (rt.platform == "iOS" ? nil : L("togli solo se non sviluppi per \(rt.platform)")),
                    removal: .commands([[xcrun, "simctl", "runtime", "delete", rt.id]]))
        }
        .sorted { $0.bytes > $1.bytes }
    }

    // MARK: Supporto dispositivi

    static func deviceSupport(home: String) -> [DevItem] {
        var out: [DevItem] = []
        let scanner = DiskScanner()
        for platform in ["iOS", "watchOS", "tvOS", "visionOS"] {
            let base = URL(fileURLWithPath: home + "/Library/Developer/Xcode/\(platform) DeviceSupport")
            let items = scanner.children(of: base).filter(\.isDirectory)
            guard !items.isEmpty else { continue }
            // I nomi sono tipo «iPhone16,2 27.2 (24B8117)»: conta la versione, non il modello.
            func ver(_ i: DiskItem) -> String {
                let name = i.url.lastPathComponent
                guard let r = name.range(of: #"\d+(\.\d+)+(?=\s*\()"#, options: .regularExpression) else { return "0" }
                return String(name[r])
            }
            let newest = items.max { a, b in
                ver(a) != ver(b) ? Versions.isNewer(ver(b), than: ver(a))
                    : (a.modified ?? .distantPast) < (b.modified ?? .distantPast)
            }
            for i in items {
                let isNewest = i.url == newest?.url
                out.append(DevItem(id: "ds:\(i.url.path)", group: .deviceSupport,
                                   title: "\(platform) \(ver(i))", detail: i.url.lastPathComponent,
                                   bytes: i.bytes, lastUsed: i.modified, suggested: !isNewest,
                                   keepReason: isNewest ? L("la versione più recente (quella del tuo dispositivo)") : nil,
                                   removal: .trash([i.url])))
            }
        }
        return out.sorted { $0.bytes > $1.bytes }
    }

    // MARK: Android

    public static func emulatorRunning() -> Bool {
        !Shell.run("/usr/bin/pgrep", ["-f", "qemu-system"]).output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func android(home: String) -> [DevItem] {
        let fm = FileManager.default
        let avdDir = URL(fileURLWithPath: home + "/.android/avd")
        let sdk = URL(fileURLWithPath: home + "/Library/Android/sdk")
        let scanner = DiskScanner()
        struct AVD { let name: String; let dir, ini: URL; let bytes: Int64; let used: Date?; let image: String; let phone: Bool }
        var avds: [AVD] = []
        for url in (try? fm.contentsOfDirectory(at: avdDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where url.pathExtension == "avd" {
            let name = url.deletingPathExtension().lastPathComponent
            var cfg: [String: String] = [:]
            if let text = try? String(contentsOf: url.appendingPathComponent("config.ini"), encoding: .utf8) {
                for line in text.split(separator: "\n") {
                    let kv = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                    if kv.count == 2 { cfg[kv[0]] = kv[1] }
                }
            }
            let used = ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                .compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.max()
            let kind = (name + " " + (cfg["hw.device.name"] ?? "")).lowercased()
            let phone = !["tablet", "wear", "tv", "fold", "auto"].contains { kind.contains($0) }
            avds.append(AVD(name: name, dir: url, ini: avdDir.appendingPathComponent(name + ".ini"),
                            bytes: scanner.size(of: url), used: used,
                            image: (cfg["image.sysdir.1"] ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/")),
                            phone: phone))
        }
        let pool = avds.filter(\.phone).isEmpty ? avds : avds.filter(\.phone)
        let keep = pool.max { ($0.used ?? .distantPast) < ($1.used ?? .distantPast) }
        var out: [DevItem] = avds.map { a in
            let kept = a.name == keep?.name
            return DevItem(id: "avd:\(a.name)", group: .android, title: a.name.replacingOccurrences(of: "_", with: " "),
                           detail: a.image.isEmpty ? L("emulatore Android") : a.image,
                           bytes: a.bytes, lastUsed: a.used, suggested: !kept,
                           keepReason: kept ? L("l'emulatore usato per ultimo") : nil,
                           removal: .trash([a.dir] + (fm.fileExists(atPath: a.ini.path) ? [a.ini] : [])))
        }

        // Immagini di sistema: proposte solo se nessun emulatore le usa.
        let usedImages = Dictionary(grouping: avds.filter { !$0.image.isEmpty }, by: { $0.image })
        let root = sdk.appendingPathComponent("system-images")
        for api in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            for tag in (try? fm.contentsOfDirectory(at: api, includingPropertiesForKeys: nil)) ?? [] {
                for abi in (try? fm.contentsOfDirectory(at: tag, includingPropertiesForKeys: nil)) ?? [] {
                    guard (try? abi.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
                    let rel = "system-images/\(api.lastPathComponent)/\(tag.lastPathComponent)/\(abi.lastPathComponent)"
                    let users = usedImages[rel]?.map(\.name) ?? []
                    let abiName = abi.lastPathComponent
                    let userList = users.joined(separator: ", ")
                    out.append(DevItem(id: "img:\(rel)", group: .androidImages,
                                       title: "\(api.lastPathComponent) · \(tag.lastPathComponent)",
                                       detail: users.isEmpty ? L("\(abiName) · nessun emulatore la usa") : abiName,
                                       bytes: scanner.size(of: abi), lastUsed: nil, suggested: users.isEmpty,
                                       keepReason: users.isEmpty ? nil : L("usata da \(userList)"),
                                       removal: .trash([abi])))
                }
            }
        }
        return out.sorted { $0.bytes > $1.bytes }
    }

    // MARK: Cache degli strumenti

    public static var brewPath: String? {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Il comando proposto per la pulizia di Homebrew (lo esegue l'utente nel Terminale).
    static let brewCleanupCommand = "brew cleanup --prune=all"

    /// La cartella di Homebrew: /opt/homebrew (Mac con chip Apple) o /usr/local (Intel), se contiene «Cellar».
    public static func brewPrefix(candidates: [String] = ["/opt/homebrew", "/usr/local"]) -> String? {
        candidates.first { candidate in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: candidate + "/Cellar", isDirectory: &isDir) && isDir.boolValue
        }
    }

    /// Le sottocartelle visibili di una cartella (i collegamenti simbolici non contano).
    static func subfolders(of url: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        let list = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys)) ?? []
        return list.filter { item in
            guard !item.lastPathComponent.hasPrefix("."),
                  let v = try? item.resourceValues(forKeys: Set(keys)) else { return false }
            return v.isDirectory == true && v.isSymbolicLink != true
        }
    }

    /// Le versioni vecchie dei pacchetti di Homebrew: in <prefix>/Cellar/<nome>/ tutte tranne la più recente.
    static func brewOldVersions(prefix: String) -> [URL] {
        var out: [URL] = []
        for formula in subfolders(of: URL(fileURLWithPath: prefix + "/Cellar")) {
            let versions = subfolders(of: formula)
            guard versions.count > 1,
                  let newest = versions.max(by: { Versions.isNewer($1.lastPathComponent, than: $0.lastPathComponent) })
            else { continue }
            out += versions.filter { $0 != newest }
        }
        return out
    }

    /// Quanto libererebbe più o meno una pulizia di Homebrew: versioni vecchie + file scaricati.
    static func brewCleanupEstimate(prefix: String, home: String) -> Int64 {
        let scanner = DiskScanner()
        let old = brewOldVersions(prefix: prefix).reduce(Int64(0)) { $0 + scanner.size(of: $1) }
        return old + scanner.size(of: URL(fileURLWithPath: home + "/Library/Caches/Homebrew"))
    }

    // MARK: Programmi non di sistema: firma e Terminale

    /// true se il programma ha una firma valida di uno sviluppatore identificato (non «ad-hoc»).
    /// I programmi in cartelle scrivibili dall'utente potrebbero essere stati sostituiti: quelli che
    /// non passano questo controllo non vengono mai eseguiti da OmniTools.
    static func isTrustedBinary(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return false }
        let strict = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        guard SecStaticCodeCheckValidity(code, strict, nil) == errSecSuccess else { return false }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return false }
        guard let team = dict[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty else { return false }
        // 0x2 = firma «ad-hoc» (fatta sul posto, senza certificato).
        let flags = (dict[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        return flags & 0x2 == 0
    }

    /// Programmi di macOS (cartelle protette dal sistema): si eseguono senza altri controlli.
    static func isSystemBinary(_ path: String) -> Bool {
        ["/usr/bin/", "/bin/", "/usr/sbin/", "/sbin/", "/usr/libexec/", "/System/"].contains { path.hasPrefix($0) }
            && !path.contains("/../")
    }

    /// true se il testo può stare in un comando senza virgolette (lettere, numeri e pochi segni).
    static func isShellSafe(_ s: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._/:@+-")
        return !s.isEmpty && !s.hasPrefix("-") && s.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    /// Un comando pronto per il Terminale: il nome del programma senza cartella e gli argomenti tra apici.
    static func terminalCommand(_ command: [String]) -> String {
        guard let exe = command.first else { return "" }
        let name = URL(fileURLWithPath: exe).lastPathComponent
        let args = command.dropFirst().map { arg in
            isShellSafe(arg) ? arg : "'" + arg.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        return ([name] + args).joined(separator: " ")
    }

    static func caches(home: String) -> [DevItem] {
        var out: [DevItem] = []
        let scanner = DiskScanner()
        let npx = URL(fileURLWithPath: home + "/.npm/_npx")
        let npxSize = scanner.size(of: npx)
        if npxSize > 50_000_000 {
            out.append(DevItem(id: "npx", group: .caches, title: L("npx – pacchetti usati una volta"),
                               detail: L("~/.npm/_npx · npx li riscarica se servono di nuovo"),
                               bytes: npxSize, lastUsed: nil, suggested: true, keepReason: nil, removal: .trash([npx])))
        }
        // Homebrew: lo spazio si stima leggendo il disco, senza eseguire «brew» (è uno script che
        // chiunque può modificare: eseguito da qui avrebbe l'Accesso completo al disco di OmniTools).
        if let prefix = brewPrefix() {
            let bytes = brewCleanupEstimate(prefix: prefix, home: home)
            if bytes > 50_000_000 {
                out.append(DevItem(id: "brew", group: .caches, title: L("Homebrew – versioni vecchie e download"),
                                   detail: L("«\(brewCleanupCommand)» nel Terminale · stima: tiene la versione più recente di ogni pacchetto"),
                                   bytes: bytes, lastUsed: nil, suggested: true, keepReason: nil,
                                   removal: .terminal(brewCleanupCommand)))
            }
        }
        return out
    }

    // MARK: Xcode: anteprime e dispositivi di prova

    /// I simulatori che Xcode segnala come non più utilizzabili (manca il loro sistema).
    /// Restituisce quanti sono e quanto occupano, leggendo l'elenco di «simctl list devices --json».
    static func unavailableSimulators(_ devices: [String: [[String: Any]]]) -> (count: Int, bytes: Int64) {
        var count = 0
        var bytes: Int64 = 0
        for list in devices.values {
            for d in list {
                let flagged = (d["isAvailable"] as? Bool) == false
                    || ((d["availability"] as? String)?.contains("unavailable") ?? false)
                guard flagged else { continue }
                count += 1
                bytes += (d["dataPathSize"] as? NSNumber)?.int64Value ?? 0
            }
        }
        return (count, bytes)
    }

    static func xcodeExtras(home: String) -> [DevItem] {
        var out: [DevItem] = []
        let fm = FileManager.default
        let scanner = DiskScanner()

        let r = Shell.run(xcrun, ["simctl", "list", "devices", "--json"])
        if r.ok, let json = try? JSONSerialization.jsonObject(with: Data(r.output.utf8)) as? [String: Any],
           let devices = json["devices"] as? [String: [[String: Any]]] {
            let stale = unavailableSimulators(devices)
            if stale.count > 0 {
                out.append(DevItem(id: "xc:unavailable", group: .xcode,
                                   title: L("Simulatori non più utilizzabili (\(stale.count))"),
                                   detail: L("«xcrun simctl delete unavailable» · manca il loro sistema, quindi non si avviano più · sono gli stessi già elencati tra i simulatori: questa voce li toglie tutti insieme"),
                                   bytes: stale.bytes, lastUsed: nil, suggested: false, keepReason: nil,
                                   removal: .commands([[xcrun, "simctl", "delete", "unavailable"]])))
            }
        }

        let previews = URL(fileURLWithPath: home + "/Library/Developer/Xcode/UserData/Previews")
        if fm.fileExists(atPath: previews.path) {
            let bytes = scanner.size(of: previews)
            if bytes > 20_000_000 {
                out.append(DevItem(id: "xc:previews", group: .xcode, title: L("Anteprime di Xcode"),
                                   detail: L("«xcrun simctl --set previews delete all» · i simulatori usati dalle anteprime di SwiftUI: Xcode li ricrea alla prossima anteprima"),
                                   bytes: bytes, lastUsed: nil, suggested: true, keepReason: nil,
                                   removal: .commands([[xcrun, "simctl", "--set", "previews", "delete", "all"]])))
            }
        }

        let testDevices = URL(fileURLWithPath: home + "/Library/Developer/XCTestDevices")
        if fm.fileExists(atPath: testDevices.path) {
            let bytes = scanner.size(of: testDevices)
            if bytes > 20_000_000 {
                out.append(DevItem(id: "xc:testdevices", group: .xcode, title: L("Dispositivi dei test automatici"),
                                   detail: L("~/Library/Developer/XCTestDevices · copie dei simulatori create durante i test: Xcode le ricrea al prossimo test"),
                                   bytes: bytes, lastUsed: nil, suggested: true, keepReason: nil,
                                   removal: .trash([testDevices])))
            }
        }

        // Cache del collegamento con iPhone e iPad (CoreDevice): solo se esiste.
        for relative in ["/Library/Caches/com.apple.dt.CoreDevice", "/Library/Developer/CoreDevice/Cache"] {
            let cache = URL(fileURLWithPath: home + relative)
            guard fm.fileExists(atPath: cache.path) else { continue }
            let bytes = scanner.size(of: cache)
            guard bytes > 20_000_000 else { continue }
            out.append(DevItem(id: "xc:coredevice:\(relative)", group: .xcode, title: L("Cache del collegamento ai dispositivi"),
                               detail: L("~\(relative) · file temporanei di Xcode per iPhone e iPad collegati: si ricreano collegando di nuovo il dispositivo"),
                               bytes: bytes, lastUsed: nil, suggested: false, keepReason: nil,
                               removal: .trash([cache])))
        }
        return out
    }

    // MARK: Versioni da tenere

    /// I nomi con le versioni più recenti (al massimo `count`). I nomi senza numeri non vengono mai scelti.
    static func newestVersions(_ names: [String], count: Int) -> [String] {
        let numbered = names.filter { !Versions.parts($0).isEmpty }
        let sorted = numbered.sorted { a, b in
            Versions.isNewer(a, than: b) || (!Versions.isNewer(b, than: a) && a > b)
        }
        return Array(sorted.prefix(max(0, count)))
    }

    /// Divide le versioni in «da tenere» (le più recenti e quelle senza numero, che non si sanno
    /// confrontare) e «vecchie» (proponibili).
    static func splitVersions(_ names: [String], keep count: Int) -> (keep: Set<String>, old: [String]) {
        var keep = Set(newestVersions(names, count: count))
        keep.formUnion(names.filter { Versions.parts($0).isEmpty })
        return (keep, names.filter { !keep.contains($0) })
    }

    // MARK: SDK Android

    static func androidSDK(home: String) -> [DevItem] {
        let sdk = URL(fileURLWithPath: home + "/Library/Android/sdk")
        let scanner = DiskScanner()
        var out: [DevItem] = []
        let parts: [(folder: String, label: String, keep: Int, kept: String)] = [
            ("ndk", "NDK", 1, L("la versione più recente")),
            ("build-tools", "Build-tools", 2, L("una delle 2 versioni più recenti")),
            ("platforms", L("Piattaforma"), 2, L("una delle 2 versioni più recenti")),
        ]
        for part in parts {
            let folders = subfolders(of: sdk.appendingPathComponent(part.folder))
            guard folders.count > part.keep else { continue }
            let split = splitVersions(folders.map(\.lastPathComponent), keep: part.keep)
            for folder in folders {
                let name = folder.lastPathComponent
                let kept = split.keep.contains(name)
                let numbered = !Versions.parts(name).isEmpty
                let modified = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                out.append(DevItem(id: "sdk:\(part.folder)/\(name)", group: .androidSDK,
                                   title: "\(part.label) \(name)",
                                   detail: L("~/Library/Android/sdk/\(part.folder)/\(name) · si riscarica da Android Studio › SDK Manager"),
                                   bytes: scanner.size(of: folder), lastUsed: modified, suggested: !kept,
                                   keepReason: kept ? (numbered ? part.kept : L("versione non riconosciuta: decidi tu")) : nil,
                                   removal: .trash([folder])))
            }
        }
        return out.sorted { $0.bytes > $1.bytes }
    }

    // MARK: Gradle

    /// «gradle-8.5-bin» → «8.5»; nil se il nome non è una distribuzione di Gradle.
    static func gradleVersion(_ name: String) -> String? {
        guard name.hasPrefix("gradle-") else { return nil }
        let rest = String(name.dropFirst("gradle-".count))
        guard let r = rest.range(of: #"^\d+(\.\d+)*"#, options: .regularExpression) else { return nil }
        return String(rest[r])
    }

    /// Le distribuzioni di Gradle da tenere: per ogni versione principale (7, 8, 9…) la più recente
    /// (sia «bin» sia «all»). I nomi non riconosciuti si tengono sempre.
    static func gradleDistsToKeep(_ names: [String]) -> Set<String> {
        var newestByMajor: [Int: String] = [:]
        for name in names {
            guard let version = gradleVersion(name), let major = Versions.parts(version).first else { continue }
            if let current = newestByMajor[major] {
                if Versions.isNewer(version, than: current) { newestByMajor[major] = version }
            } else {
                newestByMajor[major] = version
            }
        }
        // Stessa versione scritta in due modi («8.5» e «8.5.0»): si confrontano i numeri.
        func same(_ a: String, _ b: String) -> Bool { !Versions.isNewer(a, than: b) && !Versions.isNewer(b, than: a) }
        return Set(names.filter { name in
            guard let version = gradleVersion(name), let major = Versions.parts(version).first,
                  let newest = newestByMajor[major] else { return true }
            return same(version, newest)
        })
    }

    static func gradleWrappers(home: String) -> [DevItem] {
        let dists = subfolders(of: URL(fileURLWithPath: home + "/.gradle/wrapper/dists"))
        guard dists.count > 1 else { return [] }
        let keep = gradleDistsToKeep(dists.map(\.lastPathComponent))
        let scanner = DiskScanner()
        var out: [DevItem] = []
        for dist in dists {
            let name = dist.lastPathComponent
            let kept = keep.contains(name)
            let major = gradleVersion(name).flatMap { Versions.parts($0).first }
            let modified = (try? dist.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            out.append(DevItem(id: "gradle:\(name)", group: .caches, title: "Gradle – \(name)",
                               detail: L("~/.gradle/wrapper/dists/\(name) · si riscarica da solo se un progetto la chiede"),
                               bytes: scanner.size(of: dist), lastUsed: modified, suggested: !kept,
                               keepReason: kept ? (major.map { L("la più recente della serie \($0)") } ?? L("versione non riconosciuta: decidi tu")) : nil,
                               removal: .trash([dist])))
        }
        return out.sorted { $0.bytes > $1.bytes }
    }

    // MARK: Versioni di Node, Python e Rust

    /// La versione di Node indicata dall'alias «default» di nvm («20», «v20.11.0», «lts/iron», «node»…).
    /// `aliases` sono gli altri alias letti dal disco (nome → contenuto), usati per seguire i rimandi.
    static func nvmDefaultVersion(alias: String, versions: [String], aliases: [String: String] = [:]) -> String? {
        var wanted = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        // Un alias può rimandare a un altro («lts/*» → «lts/iron» → «v20.11.0»).
        for _ in 0..<5 {
            guard let next = aliases[wanted]?.trimmingCharacters(in: .whitespacesAndNewlines), !next.isEmpty else { break }
            wanted = next
        }
        guard !wanted.isEmpty else { return nil }
        if wanted == "node" || wanted == "stable" || wanted == "current" {
            return newestVersions(versions, count: 1).first
        }
        let want = Versions.parts(wanted)
        guard !want.isEmpty, wanted.first == "v" || wanted.first?.isNumber == true else { return nil }
        // «20» vale per la più recente delle 20.x.y installate.
        let matching = versions.filter { Array(Versions.parts($0).prefix(want.count)) == want }
        return newestVersions(matching, count: 1).first
    }

    /// Le versioni di Node da tenere con il motivo: quella predefinita di nvm e la più recente.
    static func nvmKeep(versions: [String], defaultAlias: String?, aliases: [String: String] = [:]) -> [String: String] {
        var keep: [String: String] = [:]
        if let newest = newestVersions(versions, count: 1).first { keep[newest] = L("la versione più recente") }
        if let alias = defaultAlias, let chosen = nvmDefaultVersion(alias: alias, versions: versions, aliases: aliases) {
            keep[chosen] = L("la versione predefinita di nvm")
        }
        return keep
    }

    /// «default_toolchain = "stable-aarch64-apple-darwin"» in ~/.rustup/settings.toml.
    static func rustupDefaultToolchain(settings: String) -> String? {
        for line in settings.split(separator: "\n") {
            let kv = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard kv.count == 2, kv[0] == "default_toolchain" else { continue }
            let value = kv[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            return value.isEmpty ? nil : value
        }
        return nil
    }

    static func languageVersions(home: String) -> [DevItem] {
        let fm = FileManager.default
        let scanner = DiskScanner()
        var out: [DevItem] = []
        func text(_ path: String) -> String? {
            guard let data = fm.contents(atPath: path), data.count < 100_000 else { return nil }
            return String(decoding: data, as: UTF8.self)
        }
        func modified(_ url: URL) -> Date? {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }

        // Node con nvm.
        let nodes = subfolders(of: URL(fileURLWithPath: home + "/.nvm/versions/node"))
        if !nodes.isEmpty {
            var aliases: [String: String] = [:]
            let aliasDir = home + "/.nvm/alias"
            for name in (try? fm.contentsOfDirectory(atPath: aliasDir)) ?? [] where name != "default" && name != "lts" {
                if let value = text(aliasDir + "/" + name) { aliases[name] = value }
            }
            for name in (try? fm.contentsOfDirectory(atPath: aliasDir + "/lts")) ?? [] {
                if let value = text(aliasDir + "/lts/" + name) { aliases["lts/" + name] = value }
            }
            let keep = nvmKeep(versions: nodes.map(\.lastPathComponent), defaultAlias: text(aliasDir + "/default"), aliases: aliases)
            for node in nodes {
                let name = node.lastPathComponent
                out.append(DevItem(id: "nvm:\(name)", group: .languages, title: "Node \(name)",
                                   detail: L("nvm · ~/.nvm/versions/node/\(name) · si reinstalla con «nvm install \(name)» (i pacchetti globali di questa versione vanno reinstallati)"),
                                   bytes: scanner.size(of: node), lastUsed: modified(node), suggested: false,
                                   keepReason: keep[name], removal: .trash([node])))
            }
        }

        // Python con pyenv.
        let pythons = subfolders(of: URL(fileURLWithPath: home + "/.pyenv/versions"))
        if !pythons.isEmpty {
            let global = Set((text(home + "/.pyenv/version") ?? "").split(whereSeparator: { $0.isWhitespace }).map(String.init))
            for python in pythons {
                let name = python.lastPathComponent
                out.append(DevItem(id: "pyenv:\(name)", group: .languages, title: "Python \(name)",
                                   detail: L("pyenv · ~/.pyenv/versions/\(name) · si reinstalla con «pyenv install \(name)» (i pacchetti installati con pip vanno reinstallati)"),
                                   bytes: scanner.size(of: python), lastUsed: modified(python), suggested: false,
                                   keepReason: global.contains(name) ? L("la versione predefinita di pyenv") : nil,
                                   removal: .trash([python])))
            }
        }

        // Rust con rustup.
        let toolchains = subfolders(of: URL(fileURLWithPath: home + "/.rustup/toolchains"))
        if !toolchains.isEmpty {
            let chosen = text(home + "/.rustup/settings.toml").flatMap { rustupDefaultToolchain(settings: $0) }
            for toolchain in toolchains {
                let name = toolchain.lastPathComponent
                // «stable» nel file corrisponde alla cartella «stable-aarch64-apple-darwin».
                let isDefault = chosen.map { name == $0 || name.hasPrefix($0 + "-") } ?? false
                out.append(DevItem(id: "rustup:\(name)", group: .languages, title: "Rust \(name)",
                                   detail: L("rustup · ~/.rustup/toolchains/\(name) · si reinstalla con «rustup toolchain install»"),
                                   bytes: scanner.size(of: toolchain), lastUsed: modified(toolchain), suggested: false,
                                   keepReason: isDefault ? L("la versione predefinita di rustup") : nil,
                                   removal: .trash([toolchain])))
            }
        }
        return out.sorted { $0.bytes > $1.bytes }
    }

    // MARK: Docker

    /// Il comando proposto per la pulizia di Docker (lo esegue l'utente nel Terminale, dove Docker chiede conferma).
    static let dockerPruneCommand = "docker system prune -a"

    /// true se sul Mac c'è Docker (il programma a riga di comando o l'app).
    static func dockerInstalled(candidates: [String] = ["/usr/local/bin/docker", "/opt/homebrew/bin/docker",
                                                        "/Applications/Docker.app"]) -> Bool {
        candidates.contains { FileManager.default.fileExists(atPath: $0) }
    }

    static func docker(home: String) -> [DevItem] {
        guard dockerInstalled() else { return [] }
        // Il disco virtuale di Docker: conta lo spazio davvero occupato, non la dimensione massima.
        let raw = URL(fileURLWithPath: home + "/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw")
        let bytes = DiskScanner().size(of: raw)
        let modified = (try? raw.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let size = Bytes.format(bytes)
        let space = bytes > 0 ? L("il disco di Docker occupa \(size): la pulizia ne libera solo una parte")
            : L("spazio occupato non misurabile")
        return [DevItem(id: "docker:prune", group: .docker, title: L("Docker – immagini, contenitori fermi e cache"),
                        detail: L("«\(dockerPruneCommand)» nel Terminale, con Docker acceso · \(space) · non ripristinabile, si riscarica"),
                        bytes: bytes, lastUsed: modified, suggested: false, keepReason: nil,
                        removal: .terminal(dockerPruneCommand))]
    }

    // MARK: Modelli di intelligenza artificiale

    static var ollamaPath: String? {
        ["/usr/local/bin/ollama", "/opt/homebrew/bin/ollama", "/Applications/Ollama.app/Contents/Resources/ollama"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Un modello di Ollama trovato leggendo il disco.
    struct OllamaModel: Equatable, Sendable {
        let name: String
        let bytes: Int64
        let modified: Date?
    }

    /// I modelli di Ollama letti dal disco, senza eseguire «ollama»:
    /// ~/.ollama/models/manifests/registry.ollama.ai/<namespace>/<modello>/<tag>.
    /// La dimensione è la somma dei file citati nel manifest (cartella «blobs», nomi «sha256-<hash>»).
    static func ollamaModelsOnDisk(home: String) -> [OllamaModel] {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: home + "/.ollama/models")
        let blobs = root.appendingPathComponent("blobs")
        let registry = root.appendingPathComponent("manifests/registry.ollama.ai")
        var out: [OllamaModel] = []
        for namespace in subfolders(of: registry) {
            for model in subfolders(of: namespace) {
                let tags = (try? fm.contentsOfDirectory(at: model, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
                for tag in tags where !tag.lastPathComponent.hasPrefix(".") {
                    guard let data = try? Data(contentsOf: tag),
                          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                    var digests: [String] = []
                    for layer in (json["layers"] as? [[String: Any]]) ?? [] {
                        if let d = layer["digest"] as? String { digests.append(d) }
                    }
                    if let d = (json["config"] as? [String: Any])?["digest"] as? String { digests.append(d) }
                    var bytes: Int64 = 0
                    for digest in Set(digests) {
                        // «sha256:abc…» nel manifest → file «sha256-abc…». Solo nomi semplici: mai percorsi.
                        let file = digest.replacingOccurrences(of: ":", with: "-")
                        guard isShellSafe(file), !file.contains("/") else { continue }
                        let attrs = try? fm.attributesOfItem(atPath: blobs.appendingPathComponent(file).path)
                        bytes += (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                    }
                    let ns = namespace.lastPathComponent
                    let short = model.lastPathComponent + ":" + tag.lastPathComponent
                    let name = ns == "library" ? short : ns + "/" + short
                    // Il nome finisce in un comando per il Terminale: si accettano solo nomi senza segni strani.
                    guard isShellSafe(name) else { continue }
                    let modified = (try? tag.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    out.append(OllamaModel(name: name, bytes: bytes, modified: modified))
                }
            }
        }
        return out.sorted { $0.bytes > $1.bytes }
    }

    static func models(home: String) -> [DevItem] {
        var out: [DevItem] = []
        if let found = ollamaPath {
            // Si esegue sempre il file vero (non il collegamento) e solo se la firma è di uno sviluppatore
            // identificato: «ollama» sta in cartelle che un altro programma può modificare.
            let ollama = URL(fileURLWithPath: found).resolvingSymlinksInPath().path
            var listed = false
            if isTrustedBinary(ollama) {
                let r = Shell.run(ollama, ["list"], timeout: 30)
                if r.ok {
                    listed = true
                    for line in r.output.split(separator: "\n").dropFirst() {
                        // NOME  ID  DIMENSIONE  MODIFICATO
                        let cols = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
                        guard cols.count >= 4, let size = Double(cols[2]) else { continue }
                        let unit = cols[3]
                        let bytes = Int64(size * (unit.hasPrefix("G") ? 1e9 : unit.hasPrefix("M") ? 1e6 : 1e3))
                        let when = cols.dropFirst(4).joined(separator: " ")
                        let modelName = cols[0]
                        out.append(DevItem(id: "ollama:\(cols[0])", group: .models, title: cols[0],
                                           detail: L("Ollama · scaricato \(when) · si riscarica con «ollama pull \(modelName)»"),
                                           bytes: bytes, lastUsed: nil, suggested: false, keepReason: nil,
                                           removal: .commands([[ollama, "rm", cols[0]]])))
                    }
                }
            }
            if !listed {
                // Firma non verificabile (o Ollama non risponde): si legge il disco e la rimozione
                // la fa l'utente dal Terminale.
                // Il nome è già filtrato da ollamaModelsOnDisk; il comando si compone comunque con
                // le virgolette giuste, così nessun segno della shell passa così com'è.
                for m in ollamaModelsOnDisk(home: home) where isShellSafe(m.name) {
                    out.append(DevItem(id: "ollama:\(m.name)", group: .models, title: m.name,
                                       detail: L("Ollama · si toglie con «ollama rm \(m.name)» nel Terminale · si riscarica con «ollama pull \(m.name)»"),
                                       bytes: m.bytes, lastUsed: m.modified, suggested: false, keepReason: nil,
                                       removal: .terminal(terminalCommand(["ollama", "rm", m.name]))))
                }
            }
        }
        // Modelli di Hugging Face (usati da programmi di trascrizione e voce).
        let hub = URL(fileURLWithPath: home + "/.cache/huggingface/hub")
        let scanner = DiskScanner()
        for dir in (try? FileManager.default.contentsOfDirectory(at: hub, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where dir.lastPathComponent.hasPrefix("models--") {
            let name = dir.lastPathComponent.dropFirst("models--".count).replacingOccurrences(of: "--", with: "/")
            let used = try? dir.appendingPathComponent("refs").resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            out.append(DevItem(id: "hf:\(dir.path)", group: .models, title: name,
                               detail: L("Hugging Face · si riscarica la prossima volta che un programma lo usa"),
                               bytes: scanner.size(of: dir), lastUsed: used, suggested: false, keepReason: nil,
                               removal: .trash([dir])))
        }
        return out.sorted { $0.bytes > $1.bytes }
    }

    // MARK: Cartelle di build nei progetti

    /// Cartella → file che deve stare accanto perché sia davvero una cartella che si ricostruisce.
    static let artifacts: [String: [String]] = [
        "node_modules": ["package.json"],
        "Pods": ["Podfile"],
        ".build": ["Package.swift"],
        "build": ["build.gradle", "build.gradle.kts", "pubspec.yaml"],
        ".gradle": ["settings.gradle", "settings.gradle.kts", "build.gradle", "build.gradle.kts"],
        "DerivedData": [],
        // Web (JavaScript): sempre accanto a package.json.
        "dist": ["package.json"],
        ".next": ["package.json"],
        ".nuxt": ["package.json"],
        ".turbo": ["package.json"],
        ".parcel-cache": ["package.json"],
        ".angular": ["package.json"],
        ".svelte-kit": ["package.json"],
        ".expo": ["package.json", "app.json"],
        // Rust e Java (Maven).
        "target": ["Cargo.toml", "pom.xml"],
        // Python.
        ".venv": ["requirements.txt", "pyproject.toml"],
        "venv": ["requirements.txt", "pyproject.toml"],
        // Flutter / Dart.
        ".dart_tool": ["pubspec.yaml"],
        // PHP (Composer).
        "vendor": ["composer.json"],
    ]

    static let rebuildHint: [String: String] = [
        "node_modules": L("si ricrea con npm install"),
        "Pods": L("si ricrea con pod install"),
        ".build": L("si ricrea alla prossima build"),
        "build": L("si ricrea alla prossima build"),
        ".gradle": L("si ricrea alla prossima build Android"),
        "DerivedData": L("si ricrea alla prossima build"),
        "dist": L("si ricrea con npm run build"),
        ".next": L("si ricrea alla prossima build di Next.js"),
        ".nuxt": L("si ricrea alla prossima build di Nuxt"),
        ".turbo": L("cache di Turborepo: si ricrea alla prossima build"),
        ".parcel-cache": L("cache di Parcel: si ricrea alla prossima build"),
        ".angular": L("cache di Angular: si ricrea alla prossima build"),
        ".svelte-kit": L("si ricrea alla prossima build di SvelteKit"),
        ".expo": L("cache di Expo: si ricrea al prossimo avvio"),
        "target": L("si ricrea alla prossima build (cargo build o mvn package)"),
        ".venv": L("si ricrea con python -m venv e pip install"),
        "venv": L("si ricrea con python -m venv e pip install"),
        ".dart_tool": L("si ricrea con flutter pub get"),
        "vendor": L("si ricrea con composer install"),
    ]

    static func projectArtifacts(home: String, idleDays: Int = 60, isCancelled: () -> Bool) -> [DevItem] {
        let fm = FileManager.default
        let skipTop: Set<String> = ["Library", "Pictures", "Music", "Movies", "Applications", "Public"]
        let roots = ((try? fm.contentsOfDirectory(at: URL(fileURLWithPath: home), includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") && !skipTop.contains($0.lastPathComponent)
                && (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
        let scanner = DiskScanner()
        var out: [DevItem] = []
        let now = Date()

        func visit(_ dir: URL, depth: Int) {
            if depth > 7 || isCancelled() { return }
            guard let kids = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey]) else { return }
            let names = Set(kids.map(\.lastPathComponent))
            for kid in kids {
                guard let v = try? kid.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
                      v.isDirectory == true, v.isPackage != true else { continue }
                let name = kid.lastPathComponent
                if let markers = artifacts[name], markers.isEmpty || markers.contains(where: names.contains) {
                    let bytes = scanner.size(of: kid)
                    guard bytes > 20_000_000 else { continue }
                    let last = lastActivity(of: dir, skipping: Set(artifacts.keys))
                    let idle = last.map { Int(now.timeIntervalSince($0) / 86_400) }
                    let project = dir.lastPathComponent
                    out.append(DevItem(id: "art:\(kid.path)", group: .projects,
                                       title: "\(project) › \(name)",
                                       detail: shortPath(kid, home: home) + " · " + (rebuildHint[name] ?? ""),
                                       bytes: bytes, lastUsed: last,
                                       suggested: (idle ?? 0) >= idleDays,
                                       keepReason: (idle ?? 0) >= idleDays ? nil : L("progetto usato negli ultimi \(idleDays) giorni"),
                                       removal: .trash([kid])))
                    continue
                }
                // Non si scende in repository, cartelle nascoste e cartelle di dipendenze.
                if name.hasPrefix(".") || name == "node_modules" { continue }
                visit(kid, depth: depth + 1)
            }
        }
        for root in roots { visit(root, depth: 0) }
        return out.sorted { $0.bytes > $1.bytes }
    }

    /// L'ultima modifica nel progetto, guardando i suoi file e la storia git (non gli artefatti).
    static func lastActivity(of project: URL, skipping: Set<String>) -> Date? {
        let fm = FileManager.default
        var dates: [Date] = []
        for kid in (try? fm.contentsOfDirectory(at: project, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where !skipping.contains(kid.lastPathComponent) {
            if let d = try? kid.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate { dates.append(d) }
        }
        // Risalendo: il primo .git trovato dice quando si è lavorato al progetto l'ultima volta.
        var dir = project
        for _ in 0..<4 {
            for f in [".git/index", ".git/HEAD", ".git/logs/HEAD"] {
                if let d = try? dir.appendingPathComponent(f).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                    dates.append(d)
                }
            }
            dir = dir.deletingLastPathComponent()
        }
        return dates.max()
    }

    static func shortPath(_ url: URL, home: String) -> String {
        url.path.hasPrefix(home) ? "~" + url.path.dropFirst(home.count) : url.path
    }

    // MARK: - Rimozione

    public struct Result: Sendable {
        public var trash = SafeRemover.Report()
        /// Byte tolti con comandi ufficiali (non ripristinabili).
        public var commandBytes: Int64 = 0
        public var commandItems = 0
        public var failures: [String] = []
        /// Comandi che OmniTools non esegue: li lancia l'utente nel Terminale.
        public var terminalCommands: [String] = []
    }

    /// Toglie gli elementi scelti: quelli «nel Cestino» passano da SafeRemover (ripristinabili),
    /// gli altri con i comandi ufficiali (si riscaricano). Tutto finisce nel registro.
    public static func remove(_ items: [DevItem], policy: SafetyPolicy) -> Result {
        var result = Result()
        var trashItems: [DiskItem] = []
        for item in items {
            switch item.removal {
            case .trash(let urls):
                let share = urls.isEmpty ? 0 : item.bytes / Int64(urls.count)
                trashItems += urls.map { DiskItem(url: $0, bytes: share, isDirectory: true) }
            case .commands(let commands):
                var ok = true
                // I programmi non di sistema si eseguono solo con una firma valida, controllata di nuovo
                // adesso: tra l'analisi e la rimozione il file potrebbe essere cambiato.
                if commands.compactMap(\.first).contains(where: { !isSystemBinary($0) && !isTrustedBinary($0) }) {
                    result.terminalCommands += commands.map { terminalCommand($0) }.filter { !$0.isEmpty }
                    continue
                }
                for (index, command) in commands.enumerated() {
                    guard let exe = command.first else { continue }
                    let r = Shell.run(exe, Array(command.dropFirst()))
                    // Il primo comando di una serie può fallire (es. simulatore già spento).
                    if !r.ok && (index == commands.count - 1) {
                        ok = false
                        result.failures.append("\(item.title): " + r.output.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
                    }
                }
                if ok {
                    result.commandBytes += item.bytes
                    result.commandItems += 1
                    Journal.append(lines: ["COMANDO\t\(item.group.rawValue): \(item.title)\t\(Bytes.format(item.bytes))\tnon ripristinabile, si riscarica"])
                }
            case .terminal(let command):
                // Non si esegue nulla da qui: il comando viene solo riportato a chi chiama.
                if !result.terminalCommands.contains(command) { result.terminalCommands.append(command) }
            }
        }
        if !trashItems.isEmpty {
            // Sono cartelle già riconosciute come ricostruibili: dentro possono esserci .git di dipendenze
            // (es. .build/checkouts) o chiavi di esempio, che non vanno confusi con i progetti dell'utente.
            result.trash = SafeRemover(policy: policy).moveToTrash(trashItems, kind: L("Strumenti di sviluppo"),
                                                                    checkContent: false)
        }
        return result
    }
}
#endif
