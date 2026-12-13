import Foundation
import Combine   // ObservableObject e @Published
import CoreServices
import UtilityCore

/// Qualcosa che è successo in una delle cartelle sorvegliate.
struct GuardianEvent: Identifiable {
    enum Change: Equatable {
        case added, changed, removed

        var label: String {
            switch self {
            case .added: L("nuovo")
            case .changed: L("modificato")
            case .removed: L("tolto")
            }
        }
    }

    let id = UUID()
    let date: Date
    let change: Change
    /// L'elemento com'è adesso (per quelli tolti: com'era prima).
    let item: GuardianItem
}

/// macOS chiama questa funzione (su una coda a parte) quando cambia qualcosa nelle cartelle sorvegliate.
/// Qui si leggono solo i percorsi e si passa subito al filo principale.
private func guardianStreamCallback(_ stream: ConstFSEventStreamRef, _ info: UnsafeMutableRawPointer?,
                                    _ count: Int, _ eventPaths: UnsafeMutableRawPointer,
                                    _ eventFlags: UnsafePointer<FSEventStreamEventFlags>,
                                    _ eventIds: UnsafePointer<FSEventStreamEventId>) {
    // Con kFSEventStreamCreateFlagUseCFTypes i percorsi arrivano come elenco di stringhe.
    let paths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String] ?? []
    guard !paths.isEmpty else { return }
    Task { @MainActor in
        GuardianService.shared.filesChanged(paths)
    }
}

/// Sorveglianza in tempo reale: tiene d'occhio le cartelle dove un programma può aggiungersi all'avvio
/// e avvisa appena compare o cambia qualcosa. Avvisa dopo il fatto: non può impedirlo
/// (per bloccare prima serve un permesso speciale di Apple, «Endpoint Security»).
@MainActor
final class GuardianService: ObservableObject {
    static let shared = GuardianService()
    static let enabledKey = "guardian.enabled"

    /// Gli avvisi da quando l'app è aperta, dal più recente.
    @Published private(set) var events: [GuardianEvent] = []
    @Published private(set) var running = false
    /// Le cartelle e i file sorvegliati in questo momento.
    @Published private(set) var watched: [String] = []
    /// Acceso o spento (si ricorda tra un avvio e l'altro; predefinito: acceso).
    @Published var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
            if enabled { start() } else { stop() }
        }
    }

    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "app.omnitools.guardian", qos: .utility)
    /// Com'erano gli elementi all'ultimo controllo (chiave → elemento). nil finché la prima lettura non finisce.
    private var snapshot: [String: GuardianItem]?
    /// I tipi di elementi da ricontrollare.
    private var dirty = Set<GuardianItem.Kind>()
    private var worker: Task<Void, Never>?
    private var safetyTimer: Task<Void, Never>?
    /// Cambia a ogni avvio/arresto: un controllo partito prima non scrive risultati vecchi.
    private var generation = 0
    /// Percorsi sorvegliati (anche nella forma «vera», senza collegamenti) con i tipi che contengono.
    private var roots: [(path: String, kinds: Set<GuardianItem.Kind>)] = []
    private var watchedKinds = Set<GuardianItem.Kind>()

    private init() {
        enabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    // MARK: - Avvio e arresto

    func start() {
        guard enabled, stream == nil else { return }
        let home = NSHomeDirectory()
        let userAgents = home + "/Library/LaunchAgents"
        // Solo ciò che esiste; la cartella di avvio dell'utente si sorveglia comunque,
        // perché è il primo posto dove un programma la creerebbe per aggiungersi.
        let points = Guardian.watchPoints(home: home).filter {
            $0.path == userAgents || FileManager.default.fileExists(atPath: $0.path)
        }
        guard !points.isEmpty else { return }
        let paths = points.map(\.path)

        var context = FSEventStreamContext(version: 0, info: nil, retain: nil, release: nil, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents
                                             | kFSEventStreamCreateFlagUseCFTypes
                                             | kFSEventStreamCreateFlagNoDefer)
        guard let created = FSEventStreamCreate(kCFAllocatorDefault, guardianStreamCallback, &context,
                                                paths as CFArray,
                                                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                                2.0, flags) else { return }
        FSEventStreamSetDispatchQueue(created, queue)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return
        }

        stream = created
        watched = paths
        running = true
        generation += 1
        dirty.removeAll()
        snapshot = nil
        watchedKinds = points.reduce(into: Set<GuardianItem.Kind>()) { $0.formUnion($1.kinds) }
        var list: [(path: String, kinds: Set<GuardianItem.Kind>)] = []
        for point in points {
            list.append((point.path, point.kinds))
            let real = URL(fileURLWithPath: point.path).resolvingSymlinksInPath().path
            if real != point.path { list.append((real, point.kinds)) }
        }
        roots = list
        Notifier.requestPermission()

        // Prima fotografia: da qui in poi si avvisa solo di ciò che cambia.
        let current = generation
        let kinds = watchedKinds
        Task {
            let items = await Self.scan(kinds: kinds)
            guard current == self.generation, self.stream != nil else { return }
            var map: [String: GuardianItem] = [:]
            for item in items { map[item.key] = item }
            self.snapshot = map
            self.dirty.removeAll()
        }

        // Controllo di sicurezza ogni ora, nel caso macOS non avesse segnalato un cambiamento.
        safetyTimer?.cancel()
        safetyTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3600))
                guard !Task.isCancelled, let self, self.stream != nil else { continue }
                self.dirty.formUnion(self.watchedKinds)
                self.schedule()
            }
        }
    }

    func stop() {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
        running = false
        watched = []
        roots = []
        snapshot = nil
        dirty.removeAll()
        generation += 1
        safetyTimer?.cancel()
        safetyTimer = nil
    }

    // MARK: - Cambiamenti

    /// Chiamata (sul filo principale) quando macOS segnala file cambiati nelle cartelle sorvegliate.
    func filesChanged(_ paths: [String]) {
        guard stream != nil else { return }
        var kinds = Set<GuardianItem.Kind>()
        for path in paths {
            for root in roots where path == root.path || path.hasPrefix(root.path + "/") {
                kinds.formUnion(root.kinds)
            }
        }
        guard !kinds.isEmpty else { return }
        dirty.formUnion(kinds)
        schedule()
    }

    /// Aspetta qualche secondo (un'installazione scrive molti file di seguito) e poi ricontrolla una volta sola.
    private func schedule() {
        guard worker == nil else { return }
        worker = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            await self?.process()
        }
    }

    private func process() async {
        defer {
            worker = nil
            if !dirty.isEmpty, stream != nil { schedule() }
        }
        guard stream != nil, !dirty.isEmpty else { return }
        // La prima fotografia non è ancora pronta: si riprova tra poco.
        guard let old = snapshot else { return }
        let kinds = dirty
        dirty.removeAll()
        let current = generation
        let fresh = await Self.scan(kinds: kinds)
        guard current == generation, stream != nil else { return }

        var updated = old.filter { !kinds.contains($0.value.kind) }
        var found: [GuardianEvent] = []
        let now = Date()
        for item in fresh {
            updated[item.key] = item
            if let before = old[item.key] {
                if before.fingerprint != item.fingerprint {
                    found.append(GuardianEvent(date: now, change: .changed, item: item))
                }
            } else {
                found.append(GuardianEvent(date: now, change: .added, item: item))
            }
        }
        let present = Set(fresh.map(\.key))
        for (key, item) in old where kinds.contains(item.kind) && !present.contains(key) {
            found.append(GuardianEvent(date: now, change: .removed, item: item))
        }
        snapshot = updated
        record(found)
    }

    nonisolated static func scan(kinds: Set<GuardianItem.Kind>) async -> [GuardianItem] {
        Guardian.inventory(only: kinds)
    }

    /// Mette gli avvisi in elenco e manda le notifiche (solo per ciò che compare o cambia).
    private func record(_ found: [GuardianEvent]) {
        guard !found.isEmpty else { return }
        // Ciò che l'utente ha già accettato così com'è (stessa impronta) non fa rumore:
        // per esempio un elemento rimesso al suo posto dalla Cronologia.
        let baseline = GuardianBaseline.load()
        let fresh = found.filter { event in
            event.change == .removed || baseline?.entries[event.item.key]?.fingerprint != event.item.fingerprint
        }
        guard !fresh.isEmpty else { return }
        events = Array((fresh.sorted { $0.item.level > $1.item.level } + events).prefix(100))

        let notable = fresh.filter { $0.change != .removed }
        if notable.count > 3 {
            let count = notable.count
            Notifier.post(L("Sorveglianza"),
                          L("\(count) programmi che partono da soli si sono aggiunti o sono cambiati. Apri «Sorveglianza» per vederli."),
                          id: "guardian-" + UUID().uuidString, module: "guardian")
        } else {
            for event in notable {
                let title = event.item.level == .suspicious ? L("Sorveglianza – elemento sospetto") : L("Sorveglianza")
                Notifier.post(title, Guardian.notificationBody(for: event.item, changed: event.change == .changed),
                              id: "guardian-" + event.id.uuidString, module: "guardian")
            }
        }
    }

    // MARK: - Azioni sugli avvisi

    func dismiss(_ event: GuardianEvent) {
        events.removeAll { $0.id == event.id }
    }

    /// Toglie tutti gli avvisi che riguardano questo elemento (dopo «Va bene» o «Disattiva»).
    func dismiss(key: String) {
        events.removeAll { $0.item.key == key }
    }

    func clearEvents() {
        events.removeAll()
    }
}
