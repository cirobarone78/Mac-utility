import Foundation

/// Un processo campionato dall'app (pid, percorso vero dell'eseguibile, memoria residente).
public struct ProcessSample: Sendable, Equatable {
    public let pid: Int32
    /// Percorso dell'eseguibile chiesto a macOS; "" se non leggibile.
    public let path: String
    public let residentBytes: UInt64

    public init(pid: Int32, path: String, residentBytes: UInt64) {
        self.pid = pid
        self.path = path
        self.residentBytes = residentBytes
    }
}

/// Un'app aperta (solo quelle con icona nel Dock: il filtro lo fa l'app).
public struct AppSample: Sendable, Equatable {
    public let pid: Int32
    public let name: String
    /// Cartella dell'app, es. "/Applications/Google Chrome.app".
    public let bundlePath: String
    public let bundleID: String?
    public let isFrontmost: Bool

    public init(pid: Int32, name: String, bundlePath: String, bundleID: String?, isFrontmost: Bool) {
        self.pid = pid
        self.name = name
        self.bundlePath = bundlePath
        self.bundleID = bundleID
        self.isFrontmost = isFrontmost
    }
}

/// Una riga del risultato: un'app con tutta la memoria dei suoi processi.
public struct AppMemoryRow: Identifiable, Sendable, Equatable {
    /// Il pid dell'app principale (per ritrovarla e chiuderla).
    public let pid: Int32
    public let name: String
    public let bundleID: String?
    public let bytes: UInt64
    public let processCount: Int
    public let isFrontmost: Bool
    public var id: Int32 { pid }

    public init(pid: Int32, name: String, bundleID: String?, bytes: UInt64, processCount: Int, isFrontmost: Bool) {
        self.pid = pid
        self.name = name
        self.bundleID = bundleID
        self.bytes = bytes
        self.processCount = processCount
        self.isFrontmost = isFrontmost
    }
}

/// «Libera memoria»: conti puri sulla memoria delle app. Niente letture dal Mac
/// (i campioni arrivano già pronti dall'app), quindi tutto verificabile con i test.
public enum MemoryRelief {
    /// Identificativo del Finder: non si propone mai di chiuderlo.
    static let finderBundleID = "com.apple.finder"

    // MARK: - Memoria per app

    /// Somma la memoria di ogni processo sotto l'app che lo contiene.
    /// - Il processo principale di un'app (stesso pid) conta sempre per quell'app, anche senza percorso.
    /// - Gli altri processi appartengono all'app la cui cartella li contiene (confronto con la «/» in coda,
    ///   così «Safari.app» non cattura «Safari.appX»); con app annidate vince la cartella più lunga.
    /// - Le app senza alcun processo campionato restano fuori. Ordine: memoria decrescente.
    public static func aggregate(apps: [AppSample], processes: [ProcessSample]) -> [AppMemoryRow] {
        guard !apps.isEmpty else { return [] }

        // Per pid: la prima app con quel pid (un pid appartiene a una sola app).
        var appIndexByPid: [Int32: Int] = [:]
        for (i, app) in apps.enumerated() where appIndexByPid[app.pid] == nil {
            appIndexByPid[app.pid] = i
        }
        // Cartelle normalizzate (senza «/» finali), dalla più lunga: la prima che combacia è la più interna.
        let bundles: [(index: Int, path: String)] = apps.enumerated()
            .map { (index: $0.offset, path: MemoryRelief.normalized($0.element.bundlePath)) }
            .filter { !$0.path.isEmpty && $0.path != "/" }
            .sorted { $0.path.count != $1.path.count ? $0.path.count > $1.path.count : $0.index < $1.index }

        var bytes = [UInt64](repeating: 0, count: apps.count)
        var counts = [Int](repeating: 0, count: apps.count)
        var seen = Set<Int32>()

        for process in processes {
            // Un pid si conta una volta sola, anche se il campione lo ripete.
            guard seen.insert(process.pid).inserted else { continue }
            let owner: Int?
            if let index = appIndexByPid[process.pid] {
                owner = index
            } else if process.path.isEmpty {
                owner = nil
            } else {
                owner = bundles.first(where: { MemoryRelief.contains(bundle: $0.path, path: process.path) })?.index
            }
            guard let index = owner else { continue }
            let (sum, overflow) = bytes[index].addingReportingOverflow(process.residentBytes)
            bytes[index] = overflow ? UInt64.max : sum
            counts[index] += 1
        }

        var rows: [AppMemoryRow] = []
        for (i, app) in apps.enumerated() where counts[i] > 0 {
            rows.append(AppMemoryRow(pid: app.pid, name: app.name, bundleID: app.bundleID,
                                     bytes: bytes[i], processCount: counts[i], isFrontmost: app.isFrontmost))
        }
        return rows.sorted { a, b in
            if a.bytes != b.bytes { return a.bytes > b.bytes }
            if a.name != b.name { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
            return a.pid < b.pid
        }
    }

    /// Le app che ha senso proporre di chiudere: fuori OmniTools stessa, il Finder e quelle leggere.
    /// L'app che si sta usando resta: la vista la segnala e decide l'utente.
    public static func candidates(_ rows: [AppMemoryRow], ownBundleID: String?,
                                  minBytes: UInt64 = 150_000_000) -> [AppMemoryRow] {
        rows.filter { row in
            guard row.bytes >= minBytes else { return false }
            guard let id = row.bundleID?.lowercased() else { return true }
            if id == finderBundleID { return false }
            if let own = ownBundleID?.lowercased(), id == own { return false }
            return true
        }
    }

    // MARK: - Testi

    /// Frase di apertura: la pressione della memoria spiegata in parole semplici.
    public static func headline(pressure: MemoryPressure, swapUsed: UInt64, cached: UInt64) -> String {
        let title = pressure.title
        let explanation = pressure.explanation
        var text = L("Pressione della memoria: \(title) — \(explanation).")
        switch pressure {
        case .normal:
            if cached > 0 {
                let cachedText = format(cached)
                text += " " + L("La memoria «piena» non è un problema: macOS usa quella libera per tenere pronti i file (adesso \(cachedText)) e la restituisce da sola.")
            } else {
                text += " " + L("La memoria «piena» non è un problema: macOS usa quella libera per tenere pronti i file e la restituisce da sola.")
            }
        case .warning, .critical:
            if swapUsed > 0 {
                let swapText = format(swapUsed)
                text += " " + L("Il Mac sta usando \(swapText) di disco come memoria di riserva: chiudere le app più pesanti aiuta davvero.")
            }
        }
        return text
    }

    /// Com'è andata dopo aver chiuso le app: la memoria usata prima e dopo.
    public static func freedText(before: UInt64, after: UInt64) -> String {
        if after < before {
            let freed = format(before - after)
            let fromText = format(before)
            let toText = format(after)
            return L("Memoria usata scesa di \(freed) (da \(fromText) a \(toText)).")
        }
        return L("La memoria usata non è scesa: normale, macOS la ridistribuisce con calma. L'importante è la pressione, non il numero.")
    }

    /// Testo della conferma prima di chiudere le app selezionate.
    public static func selectionText(_ selected: [AppMemoryRow]) -> String {
        guard !selected.isEmpty else { return L("Nessuna app selezionata.") }
        var total: UInt64 = 0
        for row in selected {
            let (sum, overflow) = total.addingReportingOverflow(row.bytes)
            total = overflow ? UInt64.max : sum
        }
        let count = selected.count
        let totalText = format(total)
        return L("Chiudo \(count) app (circa \(totalText) di memoria).") + " "
            + L("Il lavoro non salvato può andare perso: ogni app chiederà di salvare.")
    }

    // MARK: - Aiuti

    static func format(_ bytes: UInt64) -> String {
        Bytes.format(Int64(clamping: bytes))
    }

    /// Toglie le «/» finali (tranne per la radice).
    static func normalized(_ path: String) -> String {
        var p = path
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }

    /// Vero se `path` è la cartella stessa o sta dentro di essa (mai per semplice prefisso del nome).
    static func contains(bundle: String, path: String) -> Bool {
        path == bundle || path.hasPrefix(bundle + "/")
    }
}
