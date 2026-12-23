import SwiftUI
import AppKit
import UtilityCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if let url = Resources.bundle.url(forResource: "AppIcon", withExtension: "png"),
           let icon = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = icon
        }
        if Self.launchedAtLogin {
            // Aperta all'accesso: solo l'icona nella barra dei menu, niente finestra né Dock.
            NSApp.setActivationPolicy(.accessory)
            DispatchQueue.main.async {
                NSApp.windows.filter { $0.identifier?.rawValue.contains("main") == true }.forEach { $0.close() }
            }
        } else {
            // Necessario anche quando si avvia con `swift run` (senza bundle .app).
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
        Notifier.setUp()
        DisksWatcher.start()
        // Menu Servizi › «Controlla con OmniTools» (da Safari, Mail, Messaggi, Note…).
        NSApp.servicesProvider = ServiceProvider.shared
        NSUpdateDynamicServices()
        BrowserCleaner.cleanTemporaryFolder()
        Task { @MainActor in
            VaultAutoLock.shared.start()
            GuardianService.shared.start()
            NetworkWatch.shared.start()
            SystemMonitor.shared.start()
            MediaMonitor.shared.start()
            Maintenance.shared.start()
            AutomationService.shared.start()
            AutoReportService.shared.start()
            ScheduledCleanupService.shared.start()
            HeatAlertService.shared.start()
            WidgetBridge.startObserving()
            if MediaMonitor.notifyEnabled || Maintenance.shared.enabled || AutoReportService.shared.enabled
                || ScheduledCleanupService.shared.enabled || HeatAlertService.enabled {
                Notifier.requestPermission()
            }
        }
    }

    /// true se macOS ha aperto l'app all'accesso (elemento di login).
    static var launchedAtLogin: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        // Codici Apple Event: 'oapp' (apri app), 'prdt' (dati), 'lgit' (aperta come elemento di login).
        let openApplication: UInt32 = 0x6F61_7070, propData: UInt32 = 0x7072_6474, loginItem: UInt32 = 0x6C67_6974
        return event.eventID == openApplication
            && event.paramDescriptor(forKeyword: propData)?.enumCodeValue == loginItem
    }

    /// L'icona nella barra dei menu resta attiva: chiudere la finestra non chiude l'app.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

/// La struttura dell'app non osserva nulla che cambi spesso (monitor, preferenze):
/// se lo facesse, SwiftUI ricostruirebbe finestra e barra dei menu a ogni aggiornamento.
@main
struct OmniToolsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup(Brand.name, id: "main") {
            ContentView()
                .environmentObject(AppState.shared)
                .environmentObject(SystemMonitor.shared)
                .frame(minWidth: 960, minHeight: 620)
                .tint(Brand.accent)
                .omniOnboarding()
        }
        // Il frame salvato o il tiling non possono scendere sotto il minimo del contenuto:
        // un frame più piccolo rendeva insoddisfacibili i vincoli di AppKit (colonne sfalsate).
        .windowResizability(.contentMinSize)
        .commands { QuickSearchCommands() }

        Settings {
            SettingsView()
                .environmentObject(AppState.shared)
                .tint(Brand.accent)
        }

        MenuBarExtra {
            MenuBarPanel()
                .environmentObject(AppState.shared)
                .environmentObject(SystemMonitor.shared)
                .tint(Brand.accent)
        } label: {
            MenuBarLabel()
        }
        .menuBarExtraStyle(.window)
    }
}
