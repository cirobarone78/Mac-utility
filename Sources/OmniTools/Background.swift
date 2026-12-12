import SwiftUI
import AppKit
import UserNotifications
import CoreLocation
import ServiceManagement
import Darwin
import UtilityCore

// MARK: - Notifiche

enum Notifier {
    /// Da chiamare una volta all'avvio: collega chi mostra le notifiche anche con l'app in primo piano
    /// e chi, al clic, apre la schermata giusta.
    static func setUp() {
        UNUserNotificationCenter.current().delegate = NotificationRouter.shared
    }

    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// - Parameter module: la schermata da aprire al clic (il `rawValue` di `Module`, es. "mediaWatch").
    static func post(_ title: String, _ body: String, id: String = UUID().uuidString, module: String? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if let module { content.userInfo = [NotificationRouter.moduleKey: module] }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}

/// Riceve le notifiche di OmniTools: le mostra anche quando l'app è in primo piano e, al clic,
/// porta avanti la finestra principale sulla schermata indicata dalla notifica.
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = NotificationRouter()
    static let moduleKey = "module"
    static let openMainWindow = Notification.Name("OmniTools.openMainWindow")

    /// true quando un clic su una notifica chiedeva di aprire la finestra principale ma non ce n'era
    /// nessuna: chi può aprirla la apre e rimette il valore a false. Si legge e si scrive solo dal filo principale.
    var pendingOpen = false

    private override init() { super.init() }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let module = response.notification.request.content.userInfo[NotificationRouter.moduleKey] as? String
        completionHandler()
        Task { @MainActor in
            NotificationRouter.shared.open(module: module)
        }
    }

    /// Seleziona la schermata e porta avanti la finestra principale (o segnala che va aperta).
    @MainActor
    func open(module: String?) {
        if let module, let target = Module(rawValue: module) {
            AppState.shared.selection = target
        }
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("main") == true }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            pendingOpen = true
            // L'icona nella barra dei menu c'è sempre: è lei che apre la finestra (vedi MenuBarLabel).
            NotificationCenter.default.post(name: NotificationRouter.openMainWindow, object: nil)
        }
    }
}

// MARK: - Fotocamera e microfono

/// Segue fotocamera e microfono: macOS avvisa quando si accendono o si spengono (più un controllo
/// di sicurezza ogni 30 secondi), qui si avvisa l'utente e si tiene il registro.
@MainActor
final class MediaMonitor: ObservableObject {
    static let shared = MediaMonitor()
    @Published private(set) var state = MediaState()
    @Published private(set) var cameraApps: [String] = []
    @Published private(set) var micApps: [String] = []
    private var watcher: MediaWatcher?

    static var notifyEnabled: Bool {
        UserDefaults.standard.object(forKey: "media.notify") as? Bool ?? true
    }

    func start() {
        guard watcher == nil else { return }
        // Il sorvegliante lavora su una sua coda; qui si torna sul filo principale per aggiornare la finestra.
        let w = MediaWatcher { newState in
            Task { @MainActor in MediaMonitor.shared.update(newState) }
        }
        watcher = w
        w.start()
    }

    nonisolated static func read() async -> MediaState { MediaDevices.state() }

    private func update(_ s: MediaState) {
        let old = state
        guard s != old else { return }
        state = s
        var names: [String] = []
        for c in s.micClients {
            let n = Self.name(for: c)
            if !names.contains(n) { names.append(n) }
        }
        micApps = names
        if s.cameraOn != old.cameraOn {
            cameraApps = s.cameraOn ? Self.cameraCandidates() : []
            event(.camera, on: s.cameraOn, apps: cameraApps)
        }
        if s.micOn != old.micOn || (s.micOn && Set(s.micClients) != Set(old.micClients) && !micApps.isEmpty) {
            event(.microphone, on: s.micOn, apps: micApps)
        }
    }

    private func event(_ device: MediaEvent.Device, on: Bool, apps: [String]) {
        MediaLog.append(MediaEvent(device: device, on: on, apps: apps))
        guard on, Self.notifyEnabled else { return }
        let list = apps.joined(separator: ", ")
        let who = apps.isEmpty ? "" : (device == .camera && apps.count > 1 ? L("Probabilmente: \(list)") : L("Da: \(list)"))
        Notifier.post(device.turnedOnTitle, who.isEmpty ? device.inUseText : who,
                      id: "media-\(device.rawValue)", module: "mediaWatch")
    }

    /// Percorso vero del programma con questo numero di processo, chiesto a macOS.
    /// Non ci si fida dell'identificativo che il programma dichiara di sé: può scrivere quello che vuole.
    static func executablePath(pid: Int32) -> String? {
        guard pid > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))   // PROC_PIDPATHINFO_MAXSIZE
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    /// Dal percorso del programma al nome dell'app che lo contiene, risalendo fino alla cartella «.app»
    /// più esterna (così un processo di aiuto dentro Chrome risulta «Google Chrome»).
    static func appName(fromExecutable path: String) -> String {
        let parts = (path as NSString).pathComponents
        if let index = parts.firstIndex(where: { $0.lowercased().hasSuffix(".app") }) {
            let appPath = NSString.path(withComponents: Array(parts[...index]))
            let shown = FileManager.default.displayName(atPath: appPath)
            return shown.lowercased().hasSuffix(".app") ? String(shown.dropLast(4)) : shown
        }
        // I processi delle pagine web di sistema non stanno dentro un'app.
        if path.contains("/WebKit.framework/") { return L("Safari o un'app con pagine web") }
        return (path as NSString).lastPathComponent
    }

    /// Nome dell'app che usa il microfono (anche quando è un suo processo di aiuto).
    static func name(for c: MediaClient) -> String {
        if let path = executablePath(pid: c.pid) { return appName(fromExecutable: path) }
        // Il percorso non si legge (processo già finito o di sistema): si chiede all'elenco delle app aperte.
        if let app = NSRunningApplication(processIdentifier: c.pid), let n = app.localizedName {
            if let bid = app.bundleIdentifier, let main = mainApp(for: bid) { return main }
            return n
        }
        // Ultima risorsa: l'identificativo dichiarato dal programma, segnalato come non verificato.
        if let bid = c.bundleID { return L("\(bid) (nome dichiarato, non verificato)") }
        return "PID \(c.pid)"
    }

    static func mainApp(for bundleID: String) -> String? {
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        // L'app con l'identificativo più lungo che sia un prefisso (com.google.Chrome per com.google.Chrome.helper).
        if let app = running.filter({ guard let b = $0.bundleIdentifier else { return false }
            return bundleID == b || bundleID.hasPrefix(b + ".") }).max(by: { ($0.bundleIdentifier?.count ?? 0) < ($1.bundleIdentifier?.count ?? 0) }) {
            return app.localizedName
        }
        if bundleID.hasPrefix("com.apple.WebKit") { return L("Safari o un'app con pagine web") }
        return nil
    }

    /// macOS non dice quale app usa la fotocamera: si indicano le app aperte che hanno il permesso.
    static func cameraCandidates() -> [String] {
        let allowed = Set(PrivacyPermissions.list().grants
            .filter { $0.service == "kTCCServiceCamera" && $0.allowed && !$0.clientIsPath }.map(\.client))
        let names = NSWorkspace.shared.runningApplications.compactMap { app -> String? in
            guard let b = app.bundleIdentifier, allowed.contains(b) else { return nil }
            return app.localizedName
        }
        if !names.isEmpty { return names }
        // Senza Accesso completo al disco il registro dei permessi non è leggibile: app note.
        let known = ["us.zoom.xos", "com.apple.FaceTime", "com.microsoft.teams2", "com.microsoft.teams",
                     "com.google.Chrome", "com.apple.Safari", "com.hnc.Discord", "com.skype.skype",
                     "net.whatsapp.WhatsApp", "com.apple.PhotoBooth", "com.obsproject.obs-studio"]
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard let b = app.bundleIdentifier, known.contains(b) else { return nil }
            return app.localizedName
        }
    }
}

// MARK: - Manutenzione automatica

struct MaintenanceReport: Codable {
    var date = Date()
    var cleanableBytes: Int64 = 0
    var updates: [String] = []
    var backupDays: Int?
    var backupConfigured = true
    var diskFree: Int64?
    var batteryCapacity: Double?
    var suggestChargeLimit: Bool? = nil
    var lines: [String] = []
}

@MainActor
final class Maintenance: ObservableObject {
    static let shared = Maintenance()

    enum Frequency: Int, CaseIterable, Identifiable {
        case daily = 1, weekly = 7, monthly = 30
        var id: Int { rawValue }
        var label: String {
            switch self {
            case .daily: L("Ogni giorno")
            case .weekly: L("Ogni settimana")
            case .monthly: L("Ogni mese")
            }
        }
    }

    @AppStorage("maintenance.enabled") var enabled = true
    @AppStorage("maintenance.frequency") var frequencyDays = 7
    @AppStorage("maintenance.updates") var checkUpdates = false
    @Published private(set) var running = false
    @Published private(set) var last: MaintenanceReport?
    private var timer: Task<Void, Never>?

    static var reportURL: URL {
        SafetyPolicy.defaultFileURL.deletingLastPathComponent().appendingPathComponent("manutenzione.json")
    }

    init() {
        if let data = try? Data(contentsOf: Self.reportURL) {
            let d = JSONDecoder()
            d.dateDecodingStrategy = .iso8601
            last = try? d.decode(MaintenanceReport.self, from: data)
        }
    }

    /// Ogni ora controlla se è il momento: così funziona anche se il Mac era spento o in stop.
    func start() {
        guard timer == nil else { return }
        timer = Task {
            try? await Task.sleep(for: .seconds(120))   // lascia avviare il Mac in pace
            while !Task.isCancelled {
                // Un campione all'ora delle abitudini di carica (serve al consiglio sul limite).
                let battery = await Self.readBattery()
                ChargeHabits.record(battery)
                if enabled, isDue { await run(notify: true) }
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

    nonisolated static func readBattery() async -> BatteryHealth { Battery.read() }

    var isDue: Bool {
        guard let date = last?.date else { return true }
        return Date().timeIntervalSince(date) >= Double(frequencyDays) * 86_400 - 600
    }

    var nextRun: Date? {
        guard enabled else { return nil }
        return (last?.date ?? Date()).addingTimeInterval(Double(frequencyDays) * 86_400)
    }

    func run(notify: Bool) async {
        guard !running else { return }
        running = true
        let policy = AppState.shared.policy
        let report = await Self.collect(policy: policy, updates: checkUpdates)
        last = report
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: Self.reportURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? e.encode(report).write(to: Self.reportURL, options: .atomic)
        running = false
        if notify && !report.lines.isEmpty {
            Notifier.post(L("OmniTools – Controllo periodico"), report.lines.prefix(4).joined(separator: " · "),
                          id: "maintenance", module: Module.maintenance.rawValue)
        }
    }

    /// Solo controlli: non cancella e non installa nulla.
    nonisolated static func collect(policy: SafetyPolicy, updates: Bool) async -> MaintenanceReport {
        var r = MaintenanceReport()
        let safe = CleanupCatalog.standard.filter { $0.risk == .safe }
        r.cleanableBytes = CleanupCatalog.scan(safe, policy: policy).filter { $0.risk == .safe }
            .reduce(0) { $0 + $1.item.bytes }
        if r.cleanableBytes > 1_000_000_000 {
            let size = Bytes.format(r.cleanableBytes)
            r.lines.append(L("\(size) da liberare"))
        }

        if updates {
            let apps = AppUninstaller.installedApps(withSizes: false)
            r.updates = await UpdateChecker.check(apps: apps).updates.map(\.name)
            if !r.updates.isEmpty { let count = r.updates.count; r.lines.append(L("\(count) app da aggiornare")) }
        }

        let backup = BackupCheck.run()
        r.backupConfigured = !backup.destinations.isEmpty
        if let last = backup.lastBackup { r.backupDays = Int(Date().timeIntervalSince(last) / 86_400) }
        if !r.backupConfigured { r.lines.append(L("Time Machine non configurato")) }
        else if let d = r.backupDays, d > 7 { r.lines.append(L("backup fermo da \(d) giorni")) }

        if let free = SystemMonitor.disk()?.free {
            r.diskFree = free
            if free < 20_000_000_000 { let size = Bytes.format(free); r.lines.append(L("solo \(size) liberi sul disco")) }
        }
        let battery = Battery.read()
        r.batteryCapacity = battery.maxCapacity
        if let c = battery.maxCapacity, c < 0.8 { let percent = "\(Int(c * 100))%"; r.lines.append(L("batteria al \(percent)")) }
        let suggest = ChargeHabits.summary().suggestsLimit && battery.chargeLimit == nil && !battery.holdingCharge
        r.suggestChargeLimit = suggest
        if suggest {
            let full = "100%", limit = "80%"
            r.lines.append(L("il Mac sta quasi sempre al \(full) in carica: imposta il limite all'\(limit)"))
        }
        // Sorveglianza: cosa è cambiato all'avvio rispetto alla linea di base salvata.
        r.lines += Guardian.periodicReport()
        return r
    }

    // Apertura automatica all'accesso (serve perché la manutenzione giri senza aprire l'app a mano).
    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {}
            objectWillChange.send()
        }
    }
}

// MARK: - Localizzazione (per leggere il nome della rete Wi-Fi)

@MainActor
final class LocationPermission: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = LocationPermission()
    private let manager = CLLocationManager()
    @Published var status: CLAuthorizationStatus

    override init() {
        status = manager.authorizationStatus
        super.init()
        manager.delegate = self
    }

    /// 3 = sempre, 4 = mentre l'app è in uso.
    var granted: Bool { status.rawValue >= 3 }

    func request() {
        if status == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else {
            Finder.open("x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let s = manager.authorizationStatus
        Task { @MainActor in self.status = s }
    }
}

// MARK: - Dischi esterni

/// Avviso facoltativo (spento di default) quando si collega un disco esterno.
enum DisksWatcher {
    static let enabledKey = "disks.notifyOnMount"
    private static var token: NSObjectProtocol?
    /// Osservatori per il widget (dischi collegati/scollegati): attivi anche senza l'avviso.
    private static var widgetTokens: [NSObjectProtocol] = []

    /// Da chiamare una volta all'avvio, dal filo principale.
    static func start() {
        guard token == nil else { return }
        let center = NSWorkspace.shared.notificationCenter
        widgetTokens = [
            center.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { note in
                // Un volume del disco interno non cambia il conteggio dei dischi esterni.
                if let url = note.userInfo?["NSWorkspaceVolumeURLKey"] as? URL,
                   (try? url.resourceValues(forKeys: [.volumeIsInternalKey]))?.volumeIsInternal == true {
                    return
                }
                Task { @MainActor in WidgetBridge.scheduleSummaryUpdate() }
            },
            // Allo scollegamento il volume non si interroga più: si ricalcola e basta.
            center.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { _ in
                Task { @MainActor in WidgetBridge.scheduleSummaryUpdate() }
            },
        ]
        token = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { note in
                guard UserDefaults.standard.bool(forKey: DisksWatcher.enabledKey) else { return }
                // I volumi del disco interno (montati all'avvio o da Utility Disco) non sono «dischi collegati».
                if let url = note.userInfo?["NSWorkspaceVolumeURLKey"] as? URL,
                   (try? url.resourceValues(forKeys: [.volumeIsInternalKey]))?.volumeIsInternal == true {
                    return
                }
                let name = (note.userInfo?["NSWorkspaceVolumeLocalizedNameKey"] as? String)
                    ?? (note.userInfo?["NSDevicePath"] as? String).map { ($0 as NSString).lastPathComponent }
                    ?? L("Un disco")
                Notifier.post(L("Disco collegato"), L("«\(name)» è pronto. Ricordati di espellerlo prima di scollegarlo."),
                              module: Module.disks.rawValue)
            }
    }
}
