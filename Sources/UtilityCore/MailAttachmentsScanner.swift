import Foundation
import SQLite3

/// Un allegato salvato sul Mac da Mail o da Messaggi.
public struct MailAttachment: Identifiable, Hashable, Sendable {
    public enum Source: String, CaseIterable, Sendable {
        case mail = "Mail"                       // ~/Library/Mail/V*/… copia locale scaricata
        case mailDownloads = "Aperti da Mail"    // copie create aprendo l'allegato: sicure da togliere
        case messages = "Messaggi"               // ~/Library/Messages/Attachments
    }

    public let url: URL
    public let bytes: Int64
    /// Data di ultima modifica del file.
    public let date: Date?
    public let kind: FileKind
    public let source: Source
    /// Chiave del raggruppamento. Mail: "uuid-account/INBOX"; Messaggi: "messaggi/<nome della chat>".
    public let group: String
    /// Nome leggibile del gruppo. Mail: "INBOX" o "Archivio › 2019"; Messaggi: nome della chat o "—".
    public let groupName: String
    public var id: URL { url }

    public init(url: URL, bytes: Int64, date: Date?, kind: FileKind, source: Source, group: String, groupName: String) {
        self.url = url
        self.bytes = bytes
        self.date = date
        self.kind = kind
        self.source = source
        self.group = group
        self.groupName = groupName
    }
}

public struct MailAttachmentsScanResult: Sendable {
    public var items: [MailAttachment] = []
    /// Cartelle che macOS non ha lasciato leggere durante l'esplorazione.
    public var deniedFolders = 0
    /// Per sorgente: la cartella esiste ma macOS non lascia elencarla (manca Accesso completo al disco).
    public var unreadable: Set<MailAttachment.Source> = []
    /// Almeno una cartella di Mail o Messaggi esiste su questo Mac.
    public var foundAnyRoot = false
    public var totalBytes: Int64 { items.reduce(0) { $0 + $1.bytes } }

    public init() {}
}

/// Totale di un gruppo (casella di Mail o conversazione di Messaggi).
public struct MailAttachmentGroupTotal: Identifiable, Hashable, Sendable {
    /// Origine e gruppo insieme (unico anche tra origini diverse).
    public let id: String
    /// Il valore di `MailAttachment.group`, da passare al filtro.
    public let group: String
    public let name: String
    public let source: MailAttachment.Source
    public let bytes: Int64
    public let count: Int
}

/// Trova gli allegati che Mail e Messaggi tengono sul Mac. Non legge mai i messaggi di Mail
/// né il loro indice; di Messaggi legge solo i nomi delle chat, dal database aperto in sola lettura.
public enum MailAttachmentsScanner {
    public static let mailBundleID = "com.apple.mail"
    public static let messagesBundleID = "com.apple.MobileSMS"

    /// File che non vanno mai toccati: messaggi, indici, database, impostazioni.
    /// In più: i file il cui nome comincia per «Envelope Index» (l'indice di Mail).
    static let neverTouchExtensions: Set<String> = ["emlx", "emlxpart", "plist", "db", "db-wal", "db-shm",
                                                   "sqlite", "sqlite-wal", "sqlite-shm", "sqlitedb", "lock", "json", "xml"]
    /// Dati delle app dentro Messaggi (giochi, sondaggi…): toglierli rompe la bolla e pesano poco. Non si mostrano.
    static let hiddenMessagesExtensions: Set<String> = ["pluginpayloadattachment"]

    // MARK: - Cartelle

    static func mailFolder(_ home: String) -> URL {
        URL(fileURLWithPath: home + "/Library/Mail", isDirectory: true)
    }

    static func messagesFolder(_ home: String) -> URL {
        URL(fileURLWithPath: home + "/Library/Messages", isDirectory: true)
    }

    static func messagesAttachments(_ home: String) -> URL {
        URL(fileURLWithPath: home + "/Library/Messages/Attachments", isDirectory: true)
    }

    static func mailDownloadsFolders(_ home: String) -> [URL] {
        [home + "/Library/Containers/com.apple.mail/Data/Library/Mail Downloads",
         home + "/Library/Mail Downloads"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// "V10", "V9"…: la cartella di Mail per versione del formato.
    static func isVersionFolder(_ name: String) -> Bool {
        guard name.count > 1, name.first == "V" || name.first == "v" else { return false }
        return name.dropFirst().allSatisfy { $0 >= "0" && $0 <= "9" }
    }

    /// Le cartelle da esplorare. Una cartella che non esiste semplicemente non compare.
    /// Se ~/Library/Mail esiste ma non si lascia elencare, compare lei stessa: la scansione
    /// lo scoprirà e segnalerà che manca il permesso.
    public static func roots(home: String = NSHomeDirectory()) -> [(url: URL, source: MailAttachment.Source)] {
        let fm = FileManager.default
        var out: [(url: URL, source: MailAttachment.Source)] = []
        let mail = mailFolder(home)
        if fm.fileExists(atPath: mail.path) {
            if let names = try? fm.contentsOfDirectory(atPath: mail.path) {
                for name in names.sorted() where isVersionFolder(name) {
                    let url = mail.appendingPathComponent(name, isDirectory: true)
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                        out.append((url: url, source: .mail))
                    }
                }
            } else {
                out.append((url: mail, source: .mail))
            }
        }
        for url in mailDownloadsFolders(home) where fm.fileExists(atPath: url.path) {
            out.append((url: url, source: .mailDownloads))
        }
        let messages = messagesAttachments(home)
        if fm.fileExists(atPath: messages.path) {
            out.append((url: messages, source: .messages))
        }
        return out
    }

    // MARK: - Riconoscimento

    /// I componenti del percorso di `url` dopo `root`, se `url` sta strettamente dentro `root`
    /// (nil altrimenti). Non distingue maiuscole e minuscole e regge i collegamenti simbolici
    /// del percorso (es. /var → /private/var).
    static func components(_ url: URL, under root: URL) -> [String]? {
        let std = url.standardizedFileURL
        let urlForms = [std, std.deletingLastPathComponent().resolvingSymlinksInPath()
                            .appendingPathComponent(std.lastPathComponent)]
        let rootStd = root.standardizedFileURL
        let rootForms = [rootStd, rootStd.resolvingSymlinksInPath()]
        for u in urlForms {
            let uc = u.pathComponents
            for r in rootForms {
                let rc = r.pathComponents
                guard uc.count > rc.count else { continue }
                if zip(uc, rc).allSatisfy({ $0.0.lowercased() == $0.1.lowercased() }) {
                    return Array(uc.dropFirst(rc.count))
                }
            }
        }
        return nil
    }

    /// true se il nome o l'estensione dicono che il file non va mai toccato.
    static func isNeverTouch(_ url: URL, source: MailAttachment.Source) -> Bool {
        let ext = url.pathExtension.lowercased()
        if neverTouchExtensions.contains(ext) { return true }
        if hiddenMessagesExtensions.contains(ext) { return true }
        return url.lastPathComponent.lowercased().hasPrefix("envelope index")
    }

    /// Solo il controllo sul percorso (nessun accesso al disco).
    static func classifyPath(url: URL, source: MailAttachment.Source, home: String) -> Bool {
        if isNeverTouch(url, source: source) { return false }
        switch source {
        case .mailDownloads:
            return mailDownloadsFolders(home).contains { components(url, under: $0) != nil }
        case .messages:
            return components(url, under: messagesAttachments(home)) != nil
        case .mail:
            // ~/Library/Mail/V<n>/…/Attachments/<almeno un altro livello>
            guard let rel = components(url, under: mailFolder(home)), rel.count >= 3,
                  isVersionFolder(rel[0]),
                  let att = rel.indices.dropFirst().first(where: { rel[$0] == "Attachments" }),
                  att < rel.count - 1 else { return false }
            return true
        }
    }

    /// «È un allegato rimovibile?»: un file regolare (non cartella, non collegamento) nella posizione
    /// giusta e con un'estensione permessa. Tutto il resto sotto ~/Library/Mail è invisibile al modulo.
    public static func classify(url: URL, source: MailAttachment.Source, home: String = NSHomeDirectory()) -> Bool {
        guard classifyPath(url: url, source: source, home: home) else { return false }
        return (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
    }

    // MARK: - Gruppi

    /// Casella di Mail ricavata dal percorso: l'account (UUID) resta solo nell'identificativo,
    /// le cartelle `.mbox` formano il nome (es. «Archivio › 2019»).
    public static func mailGroup(url: URL, home: String = NSHomeDirectory()) -> (id: String, name: String) {
        guard let rel = components(url, under: mailFolder(home)), rel.count >= 2, isVersionFolder(rel[0]) else {
            return (id: "mail", name: "Mail")
        }
        let account = rel[1]
        let boxes = rel.dropFirst(2).filter { $0.lowercased().hasSuffix(".mbox") }
            .map { String($0.dropLast(5)) }
        let name = boxes.isEmpty ? "Mail" : boxes.joined(separator: " › ")
        return (id: ([account] + boxes).joined(separator: "/"), name: name)
    }

    /// Il percorso nella forma in cui chat.db lo salva: "~/Library/Messages/Attachments/ab/cd/GUID/file".
    public static func messagesGroupKey(url: URL, home: String = NSHomeDirectory()) -> String {
        guard let rel = components(url, under: messagesFolder(home)) else { return url.path }
        return "~/Library/Messages/" + rel.joined(separator: "/")
    }

    // MARK: - Scansione

    public static func scan(home: String = NSHomeDirectory(), policy: SafetyPolicy,
                            progress: (Int) -> Void = { _ in },
                            isCancelled: () -> Bool = { false }) -> MailAttachmentsScanResult {
        var result = MailAttachmentsScanResult()
        let fm = FileManager.default
        let all = roots(home: home)
        result.foundAnyRoot = !all.isEmpty
        var names: [String: String]?
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey,
                                      .isDirectoryKey, .isPackageKey]
        var denied = 0

        for (root, source) in all {
            if isCancelled() { break }
            // Se macOS nega l'accesso, lo si scopre provando a elencare la cartella.
            do {
                _ = try fm.contentsOfDirectory(atPath: root.path)
            } catch {
                result.unreadable.insert(source)
                continue
            }
            if source == .messages && names == nil {
                names = chatNames(dbURL: messagesFolder(home).appendingPathComponent("chat.db"))
            }
            let e = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles],
                                  errorHandler: { _, _ in denied += 1; return true })
            while let url = e?.nextObject() as? URL {
                if isCancelled() { break }
                guard let v = try? url.resourceValues(forKeys: Set(keys)) else { continue }
                if v.isDirectory == true {
                    // Un documento-pacchetto (es. .pages) non si apre: i suoi pezzi non sono allegati.
                    // Le caselle .mbox di Mail invece sono cartelle da esplorare.
                    let ext = url.pathExtension.lowercased()
                    if v.isPackage == true && ext != "mbox" && ext != "imapmbox" { e?.skipDescendants() }
                    continue
                }
                guard v.isRegularFile == true,
                      classifyPath(url: url, source: source, home: home),
                      !policy.isProtected(url, home: home) else { continue }
                let group: (id: String, name: String)
                switch source {
                case .mail:
                    group = mailGroup(url: url, home: home)
                case .mailDownloads:
                    group = (id: "aperti-da-mail", name: MailAttachment.Source.mailDownloads.rawValue)
                case .messages:
                    let key = messagesGroupKey(url: url, home: home)
                    let table = names ?? [:]
                    let chat = table[key] ?? table[url.standardizedFileURL.path] ?? "—"
                    group = (id: "messaggi/" + chat, name: chat)
                }
                result.items.append(MailAttachment(url: url, bytes: Int64(v.fileSize ?? 0), date: v.contentModificationDate,
                                                   kind: FileKind.of(url), source: source,
                                                   group: group.id, groupName: group.name))
                if result.items.count % 500 == 0 { progress(result.items.count) }
            }
        }
        result.deniedFolders = denied
        return result
    }

    // MARK: - Filtri e totali (usati dalla schermata)

    /// Allegati che passano i filtri, dal più grande al più piccolo. `cutoff`: solo i file
    /// modificati prima di questa data (quelli senza data restano fuori).
    public static func filter(_ items: [MailAttachment], source: MailAttachment.Source? = nil, kind: FileKind? = nil,
                              group: String? = nil, cutoff: Date? = nil, minBytes: Int64 = 0) -> [MailAttachment] {
        items.filter { m in
            (source == nil || m.source == source)
                && (kind == nil || m.kind == kind)
                && (group == nil || m.group == group)
                && (cutoff.map { (m.date ?? .distantFuture) < $0 } ?? true)
                && m.bytes >= minBytes
        }
        .sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.url.path < $1.url.path }
    }

    /// Totali per casella o conversazione, dal più pesante.
    public static func groupTotals(_ items: [MailAttachment]) -> [MailAttachmentGroupTotal] {
        Dictionary(grouping: items, by: { $0.source.rawValue + "|" + $0.group })
            .compactMap { key, list -> MailAttachmentGroupTotal? in
                guard let first = list.first else { return nil }
                return MailAttachmentGroupTotal(id: key, group: first.group, name: first.groupName, source: first.source,
                                                bytes: list.reduce(0) { $0 + $1.bytes }, count: list.count)
            }
            .sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.id < $1.id }
    }

    // MARK: - Nomi delle chat di Messaggi

    /// Nome leggibile: i numeri restano come sono, gli identificativi «chat123…» diventano «Gruppo».
    static func chatDisplayName(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.hasPrefix("chat"), lower.count > 4, lower.dropFirst(4).allSatisfy({ $0 >= "0" && $0 <= "9" }) {
            return "Gruppo"
        }
        return raw
    }

    /// Nome della chat per ogni allegato (chiave = `attachment.filename` come sta nel database).
    /// Il database si apre in sola lettura senza bloccarlo; non si copia e non si scrive mai.
    /// Qualunque errore ⇒ nessun nome (il modulo funziona lo stesso).
    public static func chatNames(dbURL: URL) -> [String: String] {
        guard FileManager.default.fileExists(atPath: dbURL.path) else { return [:] }
        let uri = "file:" + (dbURL.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? dbURL.path)
            + "?mode=ro&immutable=1"
        var handle: OpaquePointer?
        guard sqlite3_open_v2(uri, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(handle)
            return [:]
        }
        defer { sqlite3_close(handle) }
        let sql = """
            SELECT a.filename, COALESCE(NULLIF(c.display_name,''), c.chat_identifier) FROM attachment a
            JOIN message_attachment_join maj ON maj.attachment_id = a.ROWID
            JOIN chat_message_join cmj ON cmj.message_id = maj.message_id
            JOIN chat c ON c.ROWID = cmj.chat_id
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else {
            sqlite3_finalize(stmt)
            return [:]
        }
        defer { sqlite3_finalize(stmt) }
        var out: [String: String] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let file = sqlite3_column_text(stmt, 0), let name = sqlite3_column_text(stmt, 1) else { continue }
            let key = String(cString: file)
            let value = chatDisplayName(String(cString: name))
            if out[key] == nil, !value.isEmpty { out[key] = value }
        }
        return out
    }
}
