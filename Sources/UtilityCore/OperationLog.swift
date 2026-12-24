import Foundation

/// Un'operazione eseguita da OmniTools, con tutto il necessario per tornare indietro.
public struct OperationRecord: Codable, Identifiable, Sendable, Hashable {
    /// Uno spostamento: `from` = dove stava il file, `to` = dove è finito (sottocartella o Cestino).
    public struct Move: Codable, Sendable, Hashable {
        public let from: String
        public let to: String
        /// true quando al ripristino il file attuale va prima spostato nel Cestino
        /// (es. un database del browser ripulito che torna alla versione di prima).
        public var replace: Bool?
        /// Cestino della home (~/.Trash) o di un disco esterno (/Volumes/…/.Trashes/<utente>/).
        public var toTrash: Bool { to.contains("/.Trash/") || to.contains("/.Trashes/") }

        public init(from: String, to: String, replace: Bool? = nil) {
            self.from = from
            self.to = to
            self.replace = replace
        }
    }

    public let id: String
    public let date: Date
    /// "Pulizia disco", "Duplicati", "Riordino", "Assistente AI"…
    public let kind: String
    public var summary: String
    public var moves: [Move]
    public var createdFolders: [String]
    public var bytes: Int64
    public var restored = false

    public init(kind: String, summary: String, moves: [Move] = [], createdFolders: [String] = [],
                bytes: Int64 = 0, date: Date = Date()) {
        self.id = String(format: "%.0f", date.timeIntervalSince1970 * 1000) + "-" + UUID().uuidString.prefix(6)
        self.date = date
        self.kind = kind
        self.summary = summary
        self.moves = moves
        self.createdFolders = createdFolders
        self.bytes = bytes
    }
}

public struct RestoreResult: Sendable {
    public var restored = 0
    /// File non più nel Cestino (svuotato o già rimessi a posto a mano).
    public var missing = 0
    /// Al posto originale c'è già un altro file con lo stesso nome.
    public var conflicts = 0
    public var errors: [String] = []

    public var message: String {
        var parts = [L("\(restored) elementi rimessi al loro posto.")]
        if missing > 0 { parts.append(L("\(missing) non più disponibili (Cestino svuotato o già ripristinati a mano).")) }
        if conflicts > 0 { parts.append(L("\(conflicts) lasciati dove sono: al loro posto c'è già un file con lo stesso nome.")) }
        if !errors.isEmpty {
            let problems = errors.prefix(3).joined(separator: "; ")
            parts.append(L("Problemi: \(problems)"))
        }
        return parts.joined(separator: " ")
    }
}

/// Cronologia delle operazioni: ~/Library/Application Support/OmniTools/operazioni/
public enum OperationLog {
    /// Inviata (oggetto nil) dopo ogni `save` e ogni `restore`: chi tiene un riepilogo lo ricalcola.
    /// Può arrivare da qualsiasi thread e a raffiche (lo stesso record si salva più volte).
    public static let savedNotification = Notification.Name("OmniTools.OperationLog.saved")

    public static var folder: URL {
        SafetyPolicy.defaultFileURL.deletingLastPathComponent().appendingPathComponent("operazioni", isDirectory: true)
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public static func save(_ record: OperationRecord, in folder: URL = folder) {
        guard !record.moves.isEmpty || !record.createdFolders.isEmpty, isValidID(record.id) else { return }
        // Cartella leggibile solo dall'utente: i record contengono percorsi completi.
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try? encoder.encode(record).write(to: folder.appendingPathComponent(record.id + ".json"), options: .atomic)
        NotificationCenter.default.post(name: savedNotification, object: nil)
    }

    /// Gli identificativi sono cifre, lettere e trattini: niente «/» o «..» nel nome del file.
    static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.count < 80 && id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
    }

    /// Un ripristino accettabile: si rimette a posto solo da un Cestino, dalla cassaforte
    /// o da una cartella non protetta (riordino, rinomina), e mai verso un percorso protetto.
    /// Così un record modificato da altri non può far spostare file a piacere.
    static func isPlausible(_ move: OperationRecord.Move, kind: String, policy: SafetyPolicy,
                            home: String = NSHomeDirectory()) -> Bool {
        if policy.isProtected(URL(fileURLWithPath: move.from), home: home) { return false }
        let to = move.to
        if to.contains("/.Trash/") || to.contains("/.Trashes/") { return true }
        // Fuori dal Cestino non si sposta una cartella che contiene un percorso protetto.
        if policy.protectedDescendant(of: URL(fileURLWithPath: to), home: home) != nil { return false }
        if kind == "Cassaforte" && to.hasPrefix("/Volumes/") { return true }
        return !policy.isProtected(URL(fileURLWithPath: to), home: home)
    }

    /// Tutte le operazioni, dalla più recente.
    public static func list(in folder: URL = folder) -> [OperationRecord] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(OperationRecord.self, from: Data(contentsOf: $0)) }
            .sorted { $0.date > $1.date }
    }

    /// L'ultima operazione non ancora ripristinata, tra quelle dei tipi indicati (tutti se vuoto).
    public static func latest(kinds: Set<String> = [], in folder: URL = folder) -> OperationRecord? {
        list(in: folder).first { !$0.restored && (kinds.isEmpty || kinds.contains($0.kind)) }
    }

    /// Rimette ogni file dov'era (anche dal Cestino) e toglie le cartelle create, se vuote.
    /// Se qualcosa non torna (conflitto, errore) l'operazione resta ripristinabile per riprovare.
    @discardableResult
    public static func restore(_ record: OperationRecord, in folder: URL = folder,
                               policy: SafetyPolicy = SafetyPolicy.load(),
                               home: String = NSHomeDirectory()) -> RestoreResult {
        let fm = FileManager.default
        var result = RestoreResult()
        var remaining: [OperationRecord.Move] = []
        #if os(macOS)
        // A browser aperto i suoi database non si toccano: potrebbe perdere dati o rovinarli.
        // Si rinuncia prima di spostare qualsiasi cosa; l'operazione resta ripristinabile.
        if record.kind == "Privacy", let name = BrowserCleaner.openBrowser(owning: record.moves.map(\.from), home: home) {
            result.errors.append(L("\(name) è aperto: chiudilo e riprova. Non ho modificato niente."))
            return result
        }
        #endif
        // «replace» (rimettere un file al posto di quello attuale) è previsto solo per i database dei browser
        // e, con controlli propri, per tornare alla versione precedente di un'app aggiornata.
        let replaceAllowed = record.kind == "Privacy"
        for move in record.moves.reversed() {
            guard isPlausible(move, kind: record.kind, policy: policy) else {
                let name = (move.from as NSString).lastPathComponent
                result.errors.append(L("\(name): percorso non valido, ignorato"))
                remaining.append(move)
                continue
            }
            guard fm.fileExists(atPath: move.to) else { result.missing += 1; continue }
            let replaceDatabase = replaceAllowed && move.replace == true
            var replace = replaceDatabase
            #if os(macOS)
            if record.kind == AppUpdater.recordKind, fm.fileExists(atPath: move.from) {
                switch AppUpdater.restoreCheck(move) {
                case .allowed: replace = true
                case .running(let name):
                    result.errors.append(L("\(name) è aperta: chiudila e riprova. Non ho modificato niente."))
                    remaining.append(move)
                    continue
                case .refused: break
                }
            }
            #endif
            /// Ciò che si è tolto di mezzo: se poi la versione di prima non torna, si rimette com'era.
            var displaced: [(from: String, trash: String)] = []
            func putAside(_ path: String) -> Bool {
                var inTrash: NSURL?
                guard (try? fm.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &inTrash)) != nil else { return false }
                if let trash = inTrash?.path { displaced.append((from: path, trash: trash)) }
                return true
            }
            func putBackDisplaced() {
                for d in displaced where !fm.fileExists(atPath: d.from) { try? fm.moveItem(atPath: d.trash, toPath: d.from) }
            }
            if fm.fileExists(atPath: move.from) {
                // La versione attuale va nel Cestino (si può sempre recuperare), poi torna quella di prima.
                guard replace, putAside(move.from)
                else { result.conflicts += 1; remaining.append(move); continue }
            }
            if replaceDatabase {
                // I file di appoggio di un database (-wal, -shm) creati dopo non devono restare
                // accanto alla versione rimessa a posto.
                let recorded = Set(record.moves.map(\.from))
                for suffix in ["-wal", "-shm", "-journal"] {
                    let side = move.from + suffix
                    if !recorded.contains(side), fm.fileExists(atPath: side) {
                        _ = putAside(side)
                    }
                }
            }
            do {
                try fm.createDirectory(atPath: (move.from as NSString).deletingLastPathComponent,
                                       withIntermediateDirectories: true)
                try fm.moveItem(atPath: move.to, toPath: move.from)
                result.restored += 1
            } catch let error where FinderBridge.isPermissionError(error) {
                do {
                    try FinderBridge.moveBack(from: move.to, to: move.from)
                    result.restored += 1
                } catch {
                    putBackDisplaced()
                    result.errors.append("\((move.from as NSString).lastPathComponent): \(error.localizedDescription)")
                    remaining.append(move)
                }
            } catch {
                putBackDisplaced()
                result.errors.append("\((move.from as NSString).lastPathComponent): \(error.localizedDescription)")
                remaining.append(move)
            }
        }
        for dir in record.createdFolders.reversed() {
            if (try? fm.contentsOfDirectory(atPath: dir))?.filter({ $0 != ".DS_Store" }).isEmpty == true {
                try? fm.removeItem(atPath: dir)   // cartella vuota creata da noi
            }
        }
        var updated = record
        // A ripristino completo si tiene l'elenco originale (la Cronologia lo mostra);
        // altrimenti restano solo le mosse da riprovare.
        updated.moves = remaining.isEmpty ? record.moves : remaining.reversed()
        updated.restored = remaining.isEmpty
        if isValidID(record.id) {
            try? encoder.encode(updated).write(to: folder.appendingPathComponent(record.id + ".json"), options: .atomic)
        }
        Journal.append(lines: ["RIPRISTINATO\t\(record.kind): \(record.summary) — \(result.message)"])
        NotificationCenter.default.post(name: savedNotification, object: nil)
        return result
    }
}
