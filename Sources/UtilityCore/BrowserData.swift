#if os(macOS)
import Foundation
import SQLite3

/// Un sito con la cronologia e i cookie che un browser conserva.
public struct BrowserSite: Identifiable, Hashable, Sendable {
    public let site: String
    public var visits: Int
    public var cookies: Int
    public var lastVisit: Date?
    public var id: String { site }
}

/// I dati di un browser (tutti i profili insieme).
public struct BrowserData: Identifiable, Sendable {
    public struct Profile: Sendable {
        public let name: String
        public let history: URL?
        public let cookies: URL?
    }
    public enum Engine: Sendable { case chromium, safari }

    public let name: String
    public let bundleID: String
    public let engine: Engine
    public let profiles: [Profile]
    public var sites: [BrowserSite] = []
    /// Il browser c'è ma i suoi file non sono leggibili (Safari: serve Accesso completo al disco).
    public var unreadable = false
    public var id: String { bundleID }
    /// Safari tiene i cookie in un formato suo: si gestiscono da Safari stesso.
    public var supportsCookies: Bool { engine == .chromium }
}

public enum BrowserCleaner {
    static let chromium: [(name: String, bundleID: String, dir: String)] = [
        ("Google Chrome", "com.google.Chrome", "Google/Chrome"),
        ("Brave", "com.brave.Browser", "BraveSoftware/Brave-Browser"),
        ("Microsoft Edge", "com.microsoft.edgemac", "Microsoft Edge"),
        ("Vivaldi", "com.vivaldi.Vivaldi", "Vivaldi"),
        ("Arc", "company.thebrowser.Browser", "Arc/User Data"),
        ("Chromium", "org.chromium.Chromium", "Chromium"),
    ]

    // MARK: - Lettura

    public static func browsers(home: String = NSHomeDirectory()) -> [BrowserData] {
        let fm = FileManager.default
        var out: [BrowserData] = []
        let safariHistory = URL(fileURLWithPath: home + "/Library/Safari/History.db")
        if fm.fileExists(atPath: home + "/Library/Safari") {
            out.append(BrowserData(name: "Safari", bundleID: "com.apple.Safari", engine: .safari,
                                   profiles: [.init(name: "Safari", history: safariHistory, cookies: nil)]))
        }
        for b in chromium {
            let root = URL(fileURLWithPath: home + "/Library/Application Support/" + b.dir)
            let dirs = ((try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent == "Default" || $0.lastPathComponent.hasPrefix("Profile ") }
            let profiles: [BrowserData.Profile] = dirs.compactMap { dir in
                let history = dir.appendingPathComponent("History")
                let cookies = [dir.appendingPathComponent("Network/Cookies"), dir.appendingPathComponent("Cookies")]
                    .first { fm.fileExists(atPath: $0.path) }
                guard fm.fileExists(atPath: history.path) || cookies != nil else { return nil }
                return .init(name: dir.lastPathComponent,
                             history: fm.fileExists(atPath: history.path) ? history : nil, cookies: cookies)
            }
            if !profiles.isEmpty {
                out.append(BrowserData(name: b.name, bundleID: b.bundleID, engine: .chromium, profiles: profiles))
            }
        }
        return out
    }

    // MARK: - Il browser è aperto?

    /// Cartella dei file di lavoro temporanei: ~/Library/Application Support/OmniTools/tmp
    static var temporaryFolder: URL {
        SafetyPolicy.defaultFileURL.deletingLastPathComponent().appendingPathComponent("tmp", isDirectory: true)
    }

    /// Svuota la cartella temporanea. Da chiamare all'avvio: se l'app si era chiusa a metà di una
    /// pulizia, lì potevano restare copie dei database dei browser.
    public static func cleanTemporaryFolder() {
        let fm = FileManager.default
        let folder = temporaryFolder
        for item in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            try? fm.removeItem(at: item)
        }
    }

    /// true se il browser risulta aperto, guardando i suoi stessi segnali (non solo l'elenco delle app):
    /// i browser Chromium tengono un collegamento «SingletonLock» nella loro cartella dati finché sono aperti;
    /// per Safari si cerca il processo.
    public static func isOpen(_ browser: BrowserData) -> Bool {
        switch browser.engine {
        case .safari:
            return Shell.run("/usr/bin/pgrep", ["-x", "Safari"]).ok
        case .chromium:
            var folders: Set<String> = []
            for p in browser.profiles {
                // History sta in <dati>/<profilo>/History; i cookie anche in <dati>/<profilo>/Network/Cookies.
                if let h = p.history {
                    folders.insert(h.deletingLastPathComponent().deletingLastPathComponent().path)
                }
                if let c = p.cookies {
                    var dir = c.deletingLastPathComponent()
                    if dir.lastPathComponent == "Network" { dir = dir.deletingLastPathComponent() }
                    folders.insert(dir.deletingLastPathComponent().path)
                }
            }
            return folders.contains { lockIsActive($0 + "/SingletonLock") }
        }
    }

    /// Il nome del browser aperto a cui appartiene uno di questi file, o nil: serve prima di un ripristino.
    static func openBrowser(owning paths: [String], home: String = NSHomeDirectory()) -> String? {
        func owns(_ root: String) -> Bool { paths.contains { $0.hasPrefix(root + "/") } }
        if owns(home + "/Library/Safari"), Shell.run("/usr/bin/pgrep", ["-x", "Safari"]).ok { return "Safari" }
        for b in chromium {
            let root = home + "/Library/Application Support/" + b.dir
            if owns(root), lockIsActive(root + "/SingletonLock") { return b.name }
        }
        return nil
    }

    /// Il collegamento «SingletonLock» punta a «nomecomputer-numeroprocesso». Se quel processo non
    /// esiste più (browser chiuso male) il blocco è vecchio e non conta.
    static func lockIsActive(_ path: String) -> Bool {
        let fm = FileManager.default
        // attributesOfItem non segue i collegamenti: funziona anche se puntano a qualcosa che non esiste.
        guard (try? fm.attributesOfItem(atPath: path)) != nil else { return false }
        guard let target = try? fm.destinationOfSymbolicLink(atPath: path),
              let last = target.split(separator: "-").last, let pid = Int32(last), pid > 0 else {
            return true   // c'è ma non si capisce: per prudenza il browser è considerato aperto
        }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM   // il processo esiste ma è di un altro utente
    }

    /// Legge i siti di ogni browser (solo lettura, anche col browser aperto).
    public static func scan(home: String = NSHomeDirectory()) -> [BrowserData] {
        browsers(home: home).map { found in
            var b = found
            let open = isOpen(found)
            var sites: [String: BrowserSite] = [:]
            var readAny = false
            for p in b.profiles {
                if let h = p.history, let rows = readHistory(h, engine: b.engine, browserOpen: open) {
                    readAny = true
                    for (url, visits, last) in rows {
                        guard let s = site(ofURL: url) else { continue }
                        var e = sites[s] ?? BrowserSite(site: s, visits: 0, cookies: 0, lastVisit: nil)
                        e.visits += visits
                        if let last, last > (e.lastVisit ?? .distantPast) { e.lastVisit = last }
                        sites[s] = e
                    }
                }
                if let c = p.cookies, let hosts = readCookieHosts(c, browserOpen: open) {
                    readAny = true
                    for host in hosts {
                        let s = site(ofHost: host)
                        var e = sites[s] ?? BrowserSite(site: s, visits: 0, cookies: 0, lastVisit: nil)
                        e.cookies += 1
                        sites[s] = e
                    }
                }
            }
            b.unreadable = !readAny
            b.sites = sites.values.sorted { ($0.lastVisit ?? .distantPast) > ($1.lastVisit ?? .distantPast) }
            return b
        }
    }

    /// Apre in sola lettura. `immutable` dice a SQLite che nessuno sta scrivendo il file: serve per
    /// leggere mentre il browser è aperto, ma salta le ultime modifiche ancora nel file «-wal».
    /// A browser chiuso si apre senza, così si legge anche quello.
    static func openReadOnly(_ url: URL, immutable: Bool = true) -> OpaquePointer? {
        var db: OpaquePointer?
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "?#")
        let uri = "file:" + (url.path.addingPercentEncoding(withAllowedCharacters: allowed) ?? url.path)
            + (immutable ? "?mode=ro&immutable=1" : "?mode=ro")
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        return db
    }

    static func readHistory(_ url: URL, engine: BrowserData.Engine, browserOpen: Bool = true) -> [(String, Int, Date?)]? {
        // A browser chiuso prima la lettura completa; se non riesce, quella «immutable» di sempre.
        if !browserOpen, let rows = readHistory(url, engine: engine, immutable: false) { return rows }
        return readHistory(url, engine: engine, immutable: true)
    }

    static func readHistory(_ url: URL, engine: BrowserData.Engine, immutable: Bool) -> [(String, Int, Date?)]? {
        guard let db = openReadOnly(url, immutable: immutable) else { return nil }
        defer { sqlite3_close(db) }
        let sql = engine == .safari
            ? "SELECT i.url, i.visit_count, MAX(v.visit_time) FROM history_items i LEFT JOIN history_visits v ON v.history_item = i.id GROUP BY i.id"
            : "SELECT url, visit_count, last_visit_time FROM urls"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        var out: [(String, Int, Date?)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let u = sqlite3_column_text(stmt, 0) else { continue }
            let t = sqlite3_column_double(stmt, 2)
            let date: Date? = t <= 0 ? nil : engine == .safari
                ? Date(timeIntervalSinceReferenceDate: t)
                : Date(timeIntervalSince1970: t / 1_000_000 - 11_644_473_600)   // microsecondi dal 1601
            out.append((String(cString: u), Int(sqlite3_column_int(stmt, 1)), date))
        }
        return out
    }

    static func readCookieHosts(_ url: URL, browserOpen: Bool = true) -> [String]? {
        if !browserOpen, let hosts = readCookieHosts(url, immutable: false) { return hosts }
        return readCookieHosts(url, immutable: true)
    }

    static func readCookieHosts(_ url: URL, immutable: Bool) -> [String]? {
        guard let db = openReadOnly(url, immutable: immutable) else { return nil }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT host_key FROM cookies", -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        var out: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let h = sqlite3_column_text(stmt, 0) { out.append(String(cString: h)) }
        }
        return out
    }

    // MARK: - Sito di appartenenza

    static let secondLevel: Set<String> = ["co.uk", "org.uk", "ac.uk", "gov.uk", "com.au", "net.au", "org.au",
                                           "co.jp", "co.nz", "com.br", "co.in", "com.cn", "com.tr", "com.mx",
                                           "co.za", "gov.it", "edu.au", "com.ar", "com.sg", "com.hk"]

    /// "mail.google.com" → "google.com"; "www.bbc.co.uk" → "bbc.co.uk".
    public static func site(ofHost host: String) -> String {
        var h = host.lowercased()
        while h.hasPrefix(".") { h.removeFirst() }
        let labels = h.split(separator: ".")
        if labels.count <= 2 || labels.allSatisfy({ $0.allSatisfy(\.isNumber) }) { return h }
        let last2 = labels.suffix(2).joined(separator: ".")
        return secondLevel.contains(last2) ? labels.suffix(3).joined(separator: ".") : last2
    }

    static func site(ofURL s: String) -> String? {
        guard let url = URL(string: s), let host = url.host, !host.isEmpty,
              url.scheme == "http" || url.scheme == "https" else { return nil }
        return site(ofHost: host)
    }

    // MARK: - Pulizia

    public struct CleanResult: Sendable {
        public var historyRows = 0
        public var cookieRows = 0
        public var operationID: String?
        public var errors: [String] = []
    }

    /// Cancella cronologia e/o cookie dei siti scelti. Il browser deve essere chiuso.
    /// Ogni database viene prima messo nel Cestino così com'era: «Ripristina» lo rimette a posto.
    /// I database protetti dalle regole di sicurezza (`policy`) non si toccano: vengono saltati e segnalati.
    public static func clean(_ browser: BrowserData, sites: Set<String>, history: Bool, cookies: Bool,
                             policy: SafetyPolicy = SafetyPolicy.load(),
                             logFolder: URL = OperationLog.folder) -> CleanResult {
        var r = CleanResult()
        // Controllo fatto anche qui, non solo dalla finestra: a browser aperto i suoi dati non si toccano.
        if isOpen(browser) {
            r.errors.append(L("\(browser.name) è aperto: chiudilo e riprova. Non ho modificato niente."))
            return r
        }
        var moves: [OperationRecord.Move] = []
        for p in browser.profiles {
            if history, let h = p.history {
                if isProtected(h, policy: policy) {
                    r.errors.append(L("\(browser.name) – cronologia (\(p.name)): protetto dalle regole"))
                } else {
                    let (n, m, err) = rewrite(h) { db in deleteHistory(db, engine: browser.engine, sites: sites) }
                    r.historyRows += n
                    moves += m
                    if let err { r.errors.append(L("\(browser.name) – cronologia: \(err)")) }
                }
            }
            if cookies, browser.supportsCookies, let c = p.cookies {
                if isProtected(c, policy: policy) {
                    r.errors.append(L("\(browser.name) – cookie (\(p.name)): protetto dalle regole"))
                } else {
                    let (n, m, err) = rewrite(c) { db in deleteCookies(db, sites: sites) }
                    r.cookieRows += n
                    moves += m
                    if let err { r.errors.append(L("\(browser.name) – cookie: \(err)")) }
                }
            }
        }
        if !moves.isEmpty {
            let name = browser.name
            let count = sites.count
            let summary: String
            switch (history, cookies && browser.supportsCookies) {
            case (true, true): summary = L("\(name): cronologia e cookie di \(count) siti")
            case (true, false): summary = L("\(name): cronologia di \(count) siti")
            case (false, true): summary = L("\(name): cookie di \(count) siti")
            case (false, false): summary = L("\(name): dati di \(count) siti")
            }
            let record = OperationRecord(kind: "Privacy", summary: summary, moves: moves)
            OperationLog.save(record, in: logFolder)
            r.operationID = record.id
        }
        Journal.append(lines: ["PRIVACY\t\(browser.name)\t\(sites.count) siti\tcronologia \(r.historyRows)\tcookie \(r.cookieRows)"])
        return r
    }

    static let sidecars = ["-wal", "-shm", "-journal"]

    /// true se il database (o uno dei suoi file di appoggio) è protetto dalle regole di sicurezza.
    static func isProtected(_ url: URL, policy: SafetyPolicy) -> Bool {
        ([url] + sidecars.map { URL(fileURLWithPath: url.path + $0) }).contains { policy.isProtected($0) }
    }

    /// Lavora su una copia del database; se tutto va bene, l'originale va nel Cestino e la copia prende il suo posto.
    /// Se qualcosa va storto a metà, gli originali già nel Cestino vengono rimessi al loro posto; quelli che
    /// non si riesce a rimettere tornano comunque nell'elenco delle mosse, così «Ripristina» può riprovare.
    static func rewrite(_ url: URL, _ body: (OpaquePointer) -> Int) -> (Int, [OperationRecord.Move], String?) {
        let fm = FileManager.default
        let work = temporaryFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: work) }
        let originals = [url] + sidecars.map { URL(fileURLWithPath: url.path + $0) }.filter { fm.fileExists(atPath: $0.path) }
        let copy = work.appendingPathComponent(url.lastPathComponent)
        do {
            // Cartella leggibile solo dall'utente: contiene copie di cronologia e cookie.
            try fm.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            for f in originals { try fm.copyItem(at: f, to: work.appendingPathComponent(f.lastPathComponent)) }
        } catch {
            return (0, [], error.localizedDescription)
        }

        var db: OpaquePointer?
        guard sqlite3_open_v2(copy.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            return (0, [], L("impossibile aprire il database"))
        }
        sqlite3_exec(db, "BEGIN", nil, nil, nil)
        let n = body(db)
        let committed = sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK
        // Riporta tutto nel file principale, così non servono i file di appoggio.
        sqlite3_exec(db, "PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil)
        sqlite3_close(db)
        guard committed else { return (0, [], L("modifica non riuscita")) }
        guard n > 0 else { return (0, [], nil) }

        // Da qui si toccano i file veri: ogni mossa fatta viene annotata subito.
        var moves: [OperationRecord.Move] = []
        do {
            for f in originals {
                var inTrash: NSURL?
                try fm.trashItem(at: f, resultingItemURL: &inTrash)
                if let dest = inTrash?.path { moves.append(.init(from: f.path, to: dest, replace: true)) }
            }
            try fm.moveItem(at: copy, to: url)
            return (n, moves, nil)
        } catch {
            // A metà: la versione ripulita non è al suo posto. Si rimettono gli originali dal Cestino.
            let left = putBack(moves)
            let detail = left.isEmpty
                ? L("ho rimesso i file originali al loro posto, niente è cambiato")
                : L("\(left.count) file originali sono rimasti nel Cestino: premi «Ripristina» per rimetterli")
            return (0, left, "\(error.localizedDescription) (\(detail))")
        }
    }

    /// Rimette al loro posto i file finiti nel Cestino. Restituisce le mosse che non è riuscito ad annullare.
    static func putBack(_ moves: [OperationRecord.Move]) -> [OperationRecord.Move] {
        let fm = FileManager.default
        var left: [OperationRecord.Move] = []
        for m in moves.reversed() {
            guard fm.fileExists(atPath: m.to) else { continue }            // non è più nel Cestino: niente da fare
            guard !fm.fileExists(atPath: m.from) else { left.append(m); continue }
            do {
                try fm.moveItem(atPath: m.to, toPath: m.from)
            } catch let error where FinderBridge.isPermissionError(error) {
                if (try? FinderBridge.moveBack(from: m.to, to: m.from)) == nil { left.append(m) }
            } catch {
                left.append(m)
            }
        }
        return left.reversed()
    }

    /// Esegue una DELETE per ogni id (con un parametro).
    static func deleteEach(_ db: OpaquePointer, _ sql: String, ids: [Int64]) -> Int {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(stmt) }
        var n = 0
        for id in ids {
            sqlite3_reset(stmt)
            sqlite3_bind_int64(stmt, 1, id)
            if sqlite3_step(stmt) == SQLITE_DONE { n += Int(sqlite3_changes(db)) }
        }
        return n
    }

    static func ids(_ db: OpaquePointer, _ sql: String, keep: (String) -> Bool) -> [Int64] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: [Int64] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let t = sqlite3_column_text(stmt, 1), keep(String(cString: t)) {
                out.append(sqlite3_column_int64(stmt, 0))
            }
        }
        return out
    }

    static func deleteHistory(_ db: OpaquePointer, engine: BrowserData.Engine, sites: Set<String>) -> Int {
        let match: (String) -> Bool = { url in
            guard let s = site(ofURL: url) else { return false }
            return sites.contains(s)
        }
        switch engine {
        case .safari:
            let list = ids(db, "SELECT id, url FROM history_items", keep: match)
            _ = deleteEach(db, "DELETE FROM history_visits WHERE history_item = ?", ids: list)
            return deleteEach(db, "DELETE FROM history_items WHERE id = ?", ids: list)
        case .chromium:
            let list = ids(db, "SELECT id, url FROM urls", keep: match)
            _ = deleteEach(db, "DELETE FROM visits WHERE url = ?", ids: list)
            _ = deleteEach(db, "DELETE FROM keyword_search_terms WHERE url_id = ?", ids: list)
            // «Siti più visitati»: le tabelle segments/segment_usage non ci sono in tutte le versioni;
            // se mancano la DELETE non si prepara e si va avanti.
            _ = deleteEach(db, "DELETE FROM segment_usage WHERE segment_id IN (SELECT id FROM segments WHERE url_id = ?)", ids: list)
            _ = deleteEach(db, "DELETE FROM segments WHERE url_id = ?", ids: list)
            return deleteEach(db, "DELETE FROM urls WHERE id = ?", ids: list)
        }
    }

    static func deleteCookies(_ db: OpaquePointer, sites: Set<String>) -> Int {
        let list = ids(db, "SELECT rowid, host_key FROM cookies") { sites.contains(site(ofHost: $0)) }
        return deleteEach(db, "DELETE FROM cookies WHERE rowid = ?", ids: list)
    }
}
#endif
