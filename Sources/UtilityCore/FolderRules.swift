#if os(macOS)
import Foundation

// Il tipo di file (FileKind) si salva nel JSON delle regole con il suo nome italiano.
extension FileKind: Codable {}

/// Una regola automatica alla Hazel: una cartella da tenere d'occhio, condizioni
/// (tutte devono valere) e un'azione (sposta in una cartella o manda nel Cestino).
/// Niente viene mai cancellato: lo spostamento finisce in Cronologia ed è ripristinabile.
public struct FolderRule: Codable, Identifiable, Hashable, Sendable {
    public enum RuleAction: String, Codable, CaseIterable, Sendable {
        case move = "sposta"
        case trash = "cestino"

        public var label: String {
            switch self {
            case .move: L("Sposta in una cartella")
            case .trash: L("Sposta nel Cestino")
            }
        }
    }

    public var id = UUID()
    public var name: String
    public var enabled: Bool
    /// Cartella sorvegliata (accetta «~» per la home). Solo il primo livello, niente sottocartelle.
    public var folder: String
    /// Condizione: famiglia del file (nil = qualsiasi).
    public var kind: FileKind?
    /// Condizione: il nome contiene una di queste parole (separate da virgola; basta una).
    public var nameContains: String?
    /// Condizione: estensioni ammesse, senza punto (vuoto = qualsiasi).
    public var extensions: [String]
    /// Condizione: più vecchio di tanti giorni (data di aggiunta alla cartella; se manca, di modifica).
    public var minAgeDays: Int?
    /// Condizione: più grande di tanti MB.
    public var minSizeMB: Int?
    public var action: RuleAction
    /// Cartella di destinazione (solo per `.move`; accetta «~»).
    public var target: String?
    /// Dentro la destinazione, una sottocartella per anno-mese («2026-12») in base alla data del file.
    public var monthlySubfolder: Bool
    /// Ultima esecuzione e suo esito, per la lista.
    public var lastRun: Date?
    public var lastResult: String?

    public init(name: String, enabled: Bool = true, folder: String,
                kind: FileKind? = nil, nameContains: String? = nil, extensions: [String] = [],
                minAgeDays: Int? = nil, minSizeMB: Int? = nil,
                action: RuleAction, target: String? = nil, monthlySubfolder: Bool = false) {
        self.name = name
        self.enabled = enabled
        self.folder = folder
        self.kind = kind
        self.nameContains = nameContains
        self.extensions = extensions
        self.minAgeDays = minAgeDays
        self.minSizeMB = minSizeMB
        self.action = action
        self.target = target
        self.monthlySubfolder = monthlySubfolder
    }

    /// Le condizioni in parole, per la lista ("PDF · più vecchi di 30 giorni…").
    public var conditionsText: String {
        var parts: [String] = []
        if let kind { parts.append(localizedKindName(kind)) }
        if let words = nameContains, !words.trimmingCharacters(in: .whitespaces).isEmpty {
            let trimmed = words.trimmingCharacters(in: .whitespaces)
            parts.append(L("nome con «\(trimmed)»"))
        }
        if !extensions.isEmpty { parts.append("." + extensions.joined(separator: ", .")) }
        if let days = minAgeDays { parts.append(L("più vecchi di \(days) giorni")) }
        if let mb = minSizeMB { parts.append(L("sopra i \(mb) MB")) }
        return parts.isEmpty ? L("tutti i file") : parts.joined(separator: " · ")
    }
}

/// Un'azione prevista dall'anteprima («Prova adesso») prima di eseguire davvero.
public struct PlannedRuleAction: Identifiable, Hashable, Sendable {
    public let url: URL
    public let bytes: Int64
    /// Dove finirà il file (nil = Cestino). Il nome definitivo può ricevere « 2», « 3» se occupato.
    public let destination: URL?
    public var id: URL { url }
}

/// Esito di un'esecuzione.
public struct RuleRunResult: Sendable {
    public var moved = 0
    public var trashed = 0
    public var bytes: Int64 = 0
    public var errors: [String] = []
    /// Identificativo dell'operazione in Cronologia (per il tasto «Ripristina»).
    public var operationID: String?

    public init() {}

    public var message: String {
        var parts: [String] = []
        if moved > 0 { parts.append(moved == 1 ? L("1 spostato") : L("\(moved) spostati")) }
        if trashed > 0 { parts.append(L("\(trashed) nel Cestino")) }
        var text = parts.isEmpty ? L("Nessun file da spostare.") : parts.joined(separator: ", ") + "."
        if let first = errors.first {
            let others = errors.count - 1
            text += " " + (errors.count == 1 ? L("Problema: \(first)") : L("Problemi: \(first) (e altri \(others))"))
        }
        return text
    }
}

/// Salvataggio delle regole: ~/Library/Application Support/OmniTools/regole-automatiche.json,
/// leggibile solo dall'utente (contiene percorsi personali).
public enum FolderRulesStore {
    public static var fileURL: URL {
        SafetyPolicy.defaultFileURL.deletingLastPathComponent().appendingPathComponent("regole-automatiche.json")
    }

    public static func load(from url: URL = fileURL) -> [FolderRule] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return (try? d.decode([FolderRule].self, from: data)) ?? []
    }

    public static func save(_ rules: [FolderRule], to url: URL = fileURL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? e.encode(rules) else { return }
        try? data.write(to: url, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// Il motore delle regole automatiche: anteprima ed esecuzione su UNA cartella, primo livello,
/// con le stesse protezioni del resto dell'app (Regole di sicurezza, Cestino, Cronologia).
public enum FolderRules {
    /// Nome dell'operazione in Cronologia.
    public static let operationKind = "Regole automatiche"
    /// Download ancora in corso: non si toccano.
    static let partialExtensions: Set<String> = ["download", "crdownload", "part"]
    /// File modificati da meno di così (secondi): probabilmente qualcuno ci sta ancora lavorando.
    static let freshSeconds: TimeInterval = 120

    /// Un file della cartella com'è adesso. `date` = data di aggiunta alla cartella
    /// (se il disco la conosce), altrimenti di modifica.
    struct Candidate {
        let url: URL
        let bytes: Int64
        let date: Date?
        let modified: Date?
    }

    // MARK: - Controlli preliminari

    /// Perché la regola NON va bene (nil = tutto a posto). Si rifiutano cartelle di sistema,
    /// la home intera, le zone protette dalle Regole di sicurezza e una destinazione
    /// dentro la cartella sorvegliata.
    public static func checkProblem(_ rule: FolderRule, policy: SafetyPolicy,
                                    home: String = NSHomeDirectory()) -> String? {
        let homePath = URL(fileURLWithPath: home).standardizedFileURL.path

        func structural(_ url: URL, _ what: String) -> String? {
            let path = url.path
            if path == "/" || url.pathComponents.count <= 2 {
                return L("\(what) non può essere una cartella di sistema («\(path)»).")
            }
            if path == homePath {
                return L("\(what) non può essere la cartella Inizio intera: scegli una sottocartella (es. Download o Scrivania).")
            }
            if SafetyPolicy.libraryRoots.contains(where: { path == homePath + "/" + $0 }) {
                return L("\(what) non può essere «\(url.lastPathComponent)»: è una cartella riservata al sistema.")
            }
            // Se un file qualsiasi lì dentro risulterebbe protetto, la zona non si tocca.
            if policy.isProtected(url.appendingPathComponent("omnitools-sonda.tmp"), home: home) {
                return L("\(what) («\(path)») è in una zona protetta dalle Regole di sicurezza.")
            }
            return nil
        }

        let folderPath = SafetyPolicy.expand(rule.folder.trimmingCharacters(in: .whitespaces), home: home)
        guard !folderPath.isEmpty else { return L("Scegli la cartella da tenere d'occhio.") }
        let folder = URL(fileURLWithPath: folderPath).standardizedFileURL
        if let problem = structural(folder, L("La cartella sorvegliata")) { return problem }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir), !isDir.boolValue {
            return L("«\(folder.lastPathComponent)» è un file, non una cartella.")
        }

        if rule.action == .move {
            let targetPath = SafetyPolicy.expand((rule.target ?? "").trimmingCharacters(in: .whitespaces), home: home)
            guard !targetPath.isEmpty else { return L("Scegli la cartella di destinazione.") }
            let target = URL(fileURLWithPath: targetPath).standardizedFileURL
            if let problem = structural(target, L("La destinazione")) { return problem }
            if (target.path + "/").hasPrefix(folder.path + "/") {
                return L("La destinazione non può stare dentro la cartella sorvegliata (il file verrebbe ripreso in un giro senza fine).")
            }
        }
        return nil
    }

    // MARK: - Lettura e condizioni

    /// I file di primo livello della cartella: niente nascosti, cartelle o collegamenti.
    static func candidates(in folder: URL) -> [Candidate] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
                                         .contentModificationDateKey, .addedToDirectoryDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
        return urls.compactMap { url in
            guard let v = try? url.resourceValues(forKeys: keys),
                  v.isRegularFile == true, v.isSymbolicLink != true else { return nil }
            let modified = v.contentModificationDate
            return Candidate(url: url, bytes: Int64(v.fileSize ?? 0),
                             date: v.addedToDirectoryDate ?? modified, modified: modified)
        }
    }

    /// Estensioni normalizzate: minuscole, senza punto né spazi.
    static func normalizedExtensions(_ list: [String]) -> Set<String> {
        Set(list.map { $0.lowercased().trimmingCharacters(in: .whitespaces) }
            .map { $0.hasPrefix(".") ? String($0.dropFirst()) : $0 }
            .filter { !$0.isEmpty })
    }

    /// true se il file passa TUTTE le condizioni della regola (e non è un download a metà
    /// né un file toccato negli ultimi due minuti).
    static func matches(_ rule: FolderRule, _ c: Candidate, now: Date) -> Bool {
        let ext = c.url.pathExtension.lowercased()
        if partialExtensions.contains(ext) { return false }
        if let modified = c.modified, now.timeIntervalSince(modified) < freshSeconds { return false }

        if let kind = rule.kind, FileKind.of(c.url) != kind { return false }

        if let needle = rule.nameContains?.trimmingCharacters(in: .whitespaces), !needle.isEmpty {
            let name = c.url.lastPathComponent.lowercased()
            let terms = needle.lowercased().split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if !terms.isEmpty, !terms.contains(where: { name.contains($0) }) { return false }
        }

        let allowed = normalizedExtensions(rule.extensions)
        if !allowed.isEmpty, !allowed.contains(ext) { return false }

        if let days = rule.minAgeDays {
            guard let date = c.date, now.timeIntervalSince(date) >= Double(days) * 86_400 else { return false }
        }
        if let mb = rule.minSizeMB, c.bytes <= Int64(mb) * 1_000_000 { return false }
        return true
    }

    /// Dove finisce un file spostato (nil = Cestino). Con la sottocartella per mese
    /// si usa la data del file («2026-12»), o quella di oggi se il file non ne ha.
    static func destinationFolder(for rule: FolderRule, fileDate: Date?, now: Date,
                                  home: String) -> URL? {
        guard rule.action == .move, let raw = rule.target else { return nil }
        var dir = URL(fileURLWithPath: SafetyPolicy.expand(raw, home: home)).standardizedFileURL
        if rule.monthlySubfolder {
            let f = DateFormatter()
            f.locale = Locale(identifier: "it_IT")
            f.dateFormat = "yyyy-MM"
            dir = dir.appendingPathComponent(f.string(from: fileDate ?? now), isDirectory: true)
        }
        return dir
    }

    // MARK: - Anteprima ed esecuzione

    /// Prova a secco: cosa farebbe la regola, senza toccare nulla.
    public static func preview(_ rule: FolderRule, policy: SafetyPolicy, now: Date = Date(),
                               home: String = NSHomeDirectory()) -> [PlannedRuleAction] {
        guard checkProblem(rule, policy: policy, home: home) == nil else { return [] }
        let folder = URL(fileURLWithPath: SafetyPolicy.expand(rule.folder, home: home)).standardizedFileURL
        return candidates(in: folder)
            .filter { matches(rule, $0, now: now) && !policy.isProtected($0.url, home: home) }
            .map { c in
                PlannedRuleAction(url: c.url, bytes: c.bytes,
                                  destination: destinationFolder(for: rule, fileDate: c.date, now: now, home: home))
            }
            .sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
    }

    /// Esegue la regola. Tutti gli spostamenti (anche quelli nel Cestino) finiscono in UN'UNICA
    /// voce di Cronologia («Regole automatiche»), ripristinabile in un colpo. Mai sovrascrivere:
    /// in caso di nome occupato si aggiunge « 2», « 3»…
    /// - Parameter trash: sostituibile nei test (per non toccare il Cestino vero); restituisce
    ///   il percorso del file dentro il Cestino.
    public static func apply(_ rule: FolderRule, policy: SafetyPolicy, now: Date = Date(),
                             home: String = NSHomeDirectory(),
                             recordsFolder: URL = OperationLog.folder,
                             trash: ((URL) throws -> String?)? = nil) -> RuleRunResult {
        var result = RuleRunResult()
        if let problem = checkProblem(rule, policy: policy, home: home) {
            result.errors.append(problem)
            return result
        }
        let fm = FileManager.default
        let trashFile: (URL) throws -> String?
        if let trash {
            trashFile = trash
        } else {
            trashFile = { url in
                var inTrash: NSURL?
                try fm.trashItem(at: url, resultingItemURL: &inTrash)
                return inTrash?.path
            }
        }

        var moves: [OperationRecord.Move] = []
        var created: [String] = []

        /// Crea la cartella (e le intermedie) ricordando quelle nuove: al ripristino, se vuote, si tolgono.
        func ensureFolder(_ dir: URL) throws {
            var missing: [URL] = []
            var current = dir
            while !fm.fileExists(atPath: current.path) {
                missing.append(current)
                let parent = current.deletingLastPathComponent()
                if parent.path == current.path { break }
                current = parent
            }
            guard !missing.isEmpty else { return }
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            created += missing.reversed().map(\.path)
        }

        for planned in preview(rule, policy: policy, now: now, home: home) {
            let name = planned.url.lastPathComponent
            if let dir = planned.destination {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: dir.path, isDirectory: &isDir), !isDir.boolValue {
                    result.errors.append(L("\(dir.lastPathComponent): esiste già un file con questo nome"))
                    continue
                }
                do {
                    try ensureFolder(dir)
                    let dest = FolderOrganizer.uniqueDestination(for: name, in: dir)
                    try fm.moveItem(at: planned.url, to: dest)
                    moves.append(.init(from: planned.url.path, to: dest.path))
                    result.moved += 1
                    result.bytes += planned.bytes
                } catch {
                    result.errors.append("\(name): \(error.localizedDescription)")
                }
            } else {
                do {
                    if let dest = try trashFile(planned.url) {
                        moves.append(.init(from: planned.url.path, to: dest))
                    }
                    result.trashed += 1
                    result.bytes += planned.bytes
                } catch {
                    result.errors.append("\(name): \(error.localizedDescription)")
                }
            }
        }

        if !moves.isEmpty || !created.isEmpty {
            let record = OperationRecord(kind: operationKind,
                                         summary: L("«\(rule.name)»: \(result.message)"),
                                         moves: moves, createdFolders: created, bytes: result.bytes)
            OperationLog.save(record, in: recordsFolder)
            result.operationID = record.id
        }
        Journal.append(lines: moves.map {
            $0.toTrash ? "CESTINO\t\($0.from)" : "SPOSTATO\t\($0.from)\t→ \($0.to)"
        })
        return result
    }

    // MARK: - Regole pronte

    /// Tre regole d'esempio da aggiungere con un clic. La prima parte spenta:
    /// manda nel Cestino tutti i Download vecchi, meglio dare un'occhiata prima.
    public static func templates(home: String = NSHomeDirectory()) -> [FolderRule] {
        [
            FolderRule(name: L("Download vecchi di 30 giorni nel Cestino"),
                       enabled: false,
                       folder: home + "/Downloads",
                       minAgeDays: 30,
                       action: .trash),
            FolderRule(name: L("Screenshot dalla Scrivania in Immagini/Screenshot"),
                       enabled: true,
                       folder: home + "/Desktop",
                       kind: .images,
                       nameContains: "Schermata, Screenshot, Istantanea",
                       action: .move,
                       target: home + "/Pictures/Screenshot"),
            FolderRule(name: L("Installer (.dmg/.pkg) vecchi di 7 giorni nel Cestino"),
                       enabled: true,
                       folder: home + "/Downloads",
                       extensions: ["dmg", "pkg"],
                       minAgeDays: 7,
                       action: .trash),
        ]
    }
}

/// Nome a schermo della famiglia di file (il rawValue resta l'identificativo italiano).
fileprivate func localizedKindName(_ kind: FileKind) -> String {
    switch kind {
    case .pdf: L("PDF")
    case .images: L("Immagini")
    case .video: L("Video")
    case .audio: L("Audio")
    case .documents: L("Documenti")
    case .spreadsheets: L("Fogli di calcolo")
    case .presentations: L("Presentazioni")
    case .ebooks: L("Libri")
    case .archives: L("Archivi")
    case .installers: L("Installer")
    case .code: L("Codice")
    case .other: L("Altro")
    }
}
#endif
