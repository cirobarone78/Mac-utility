import Foundation
import Combine   // ObservableObject e @Published
import Darwin    // open / O_EVTONLY
import UtilityCore

/// Esegue le Regole automatiche in sottofondo: tiene d'occhio le cartelle delle regole accese
/// (con una pausa di ~30 secondi dopo ogni cambiamento, per lasciar finire chi sta scrivendo)
/// e in ogni caso ricontrolla ogni ora. Spento finché nessuna regola è accesa.
/// Con la batteria sotto il 20% e senza alimentatore non fa nulla: riproverà al giro dopo.
@MainActor
final class AutomationService: ObservableObject {
    static let shared = AutomationService()

    /// Le regole, nell'ordine scelto dall'utente. Si salvano a ogni modifica.
    @Published private(set) var rules: [FolderRule] = []
    /// true mentre un'esecuzione (automatica o manuale) è in corso.
    @Published private(set) var running = false

    /// Un osservatore per ogni cartella sorvegliata (percorso → sorgente DispatchSource).
    private var watchers: [String: DispatchSourceFileSystemObject] = [:]
    private let queue = DispatchQueue(label: "app.omnitools.automazioni", qos: .utility)
    private var debounce: Task<Void, Never>?
    private var timer: Task<Void, Never>?

    private init() {
        rules = FolderRulesStore.load()
    }

    // MARK: - Gestione delle regole

    func add(_ rule: FolderRule) {
        rules.append(rule)
        persist()
    }

    func update(_ rule: FolderRule) {
        guard let i = rules.firstIndex(where: { $0.id == rule.id }) else { return }
        // Data ed esito dell'ultima esecuzione si conservano anche dopo una modifica.
        var updated = rule
        updated.lastRun = rules[i].lastRun
        updated.lastResult = rules[i].lastResult
        rules[i] = updated
        persist()
    }

    func remove(_ id: UUID) {
        rules.removeAll { $0.id == id }
        persist()
    }

    func setEnabled(_ id: UUID, _ on: Bool) {
        guard let i = rules.firstIndex(where: { $0.id == id }) else { return }
        rules[i].enabled = on
        persist()
    }

    /// Registra l'esito di un'esecuzione (anche di «Prova adesso» dalla schermata).
    func noteResult(id: UUID, message: String) {
        guard let i = rules.firstIndex(where: { $0.id == id }) else { return }
        rules[i].lastRun = Date()
        rules[i].lastResult = message
        FolderRulesStore.save(rules)
    }

    private func persist() {
        FolderRulesStore.save(rules)
        rearmWatchers()
    }

    // MARK: - Avvio e sorveglianza

    /// Da chiamare una volta all'avvio dell'app.
    func start() {
        rearmWatchers()
        guard timer == nil else { return }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(180))   // lascia avviare il Mac in pace
            while !Task.isCancelled {
                await self?.runEnabled(auto: true)
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

    /// Accende gli osservatori sulle cartelle delle regole attive e spegne quelli non più necessari.
    private func rearmWatchers() {
        let home = NSHomeDirectory()
        let wanted = Set(rules.filter(\.enabled)
            .map { URL(fileURLWithPath: SafetyPolicy.expand($0.folder, home: home)).standardizedFileURL.path }
            .filter { FileManager.default.fileExists(atPath: $0) })
        for (path, source) in watchers where !wanted.contains(path) {
            source.cancel()
            watchers[path] = nil
        }
        for path in wanted where watchers[path] == nil {
            let fd = open(path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                                                                   eventMask: [.write, .extend, .rename, .delete],
                                                                   queue: queue)
            source.setEventHandler {
                Task { @MainActor in AutomationService.shared.folderChanged() }
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            watchers[path] = source
        }
    }

    /// Qualcosa è cambiato in una cartella sorvegliata: si aspettano ~30 secondi
    /// (un download scrive molti file di seguito) e poi si esegue una volta sola.
    func folderChanged() {
        guard debounce == nil else { return }
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard let self, !Task.isCancelled else { return }
            self.debounce = nil
            await self.runEnabled(auto: true)
        }
    }

    // MARK: - Esecuzione

    /// Esegue tutte le regole accese. Con `auto` true salta il giro se il Mac è a batteria
    /// sotto il 20% e, se qualcosa è stato spostato, manda una notifica riassuntiva.
    func runEnabled(auto: Bool) async {
        guard !running else { return }
        let enabled = rules.filter(\.enabled)
        guard !enabled.isEmpty else { return }
        running = true
        defer { running = false }

        if auto {
            let battery = await Self.battery()
            if !battery.pluggedIn, let charge = battery.charge, charge < 0.2 { return }
        }

        let policy = AppState.shared.policy
        let home = NSHomeDirectory()
        var total = 0
        for rule in enabled {
            guard FileManager.default.fileExists(atPath: SafetyPolicy.expand(rule.folder, home: home)) else { continue }
            let result = await Self.run(rule, policy: policy)
            noteResult(id: rule.id, message: result.message)
            total += result.moved + result.trashed
        }
        if total > 0 {
            Notifier.post(L("Regole automatiche"),
                          total == 1 ? L("1 file spostato. Puoi ripristinarlo dalla Cronologia.")
                                     : L("\(total) file spostati. Puoi ripristinarli dalla Cronologia."),
                          id: "automations", module: "automations")
        }
    }

    nonisolated static func battery() async -> BatteryHealth { Battery.read() }

    nonisolated static func run(_ rule: FolderRule, policy: SafetyPolicy) async -> RuleRunResult {
        FolderRules.apply(rule, policy: policy)
    }
}
