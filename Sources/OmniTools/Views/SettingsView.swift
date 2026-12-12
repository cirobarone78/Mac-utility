import SwiftUI

/// Finestra Impostazioni (⌘,): regole di sicurezza e cronologia delle operazioni.
struct SettingsView: View {
    var body: some View {
        TabView {
            RulesView()
                .tabItem { Label(Module.rules.title, systemImage: Module.rules.icon) }
            HistoryView()
                .tabItem { Label(Module.history.title, systemImage: Module.history.icon) }
            OnboardingSettingsTab()
                .tabItem { Label("Presentazione", systemImage: "sparkles.rectangle.stack") }
        }
        .frame(width: 720, height: 560)
    }
}
