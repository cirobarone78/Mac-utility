import SwiftUI

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject private var explain = ExplainCenter.shared

    var body: some View {
        NavigationSplitView {
            List(selection: $state.selection) {
                ForEach(SidebarSection.all) { section in
                    Section(section.title) {
                        ForEach(section.modules) { row($0) }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 210, ideal: 230)
        } detail: {
            Group {
                switch state.selection ?? .dashboard {
                case .dashboard: DashboardView()
                case .space: SpaceView()
                case .cleanup: CleanupView()
                case .duplicates: DuplicatesView()
                case .photos: PhotosView()
                case .whatsapp: WhatsAppView()
                case .system: SystemView()
                case .startup: StartupView()
                case .organize: OrganizeView()
                case .assistant: AssistantView()
                case .doctor: DoctorView()
                case .rename: RenameView()
                case .security: SecurityView()
                case .history: HistoryView()
                case .rules: RulesView()
                case .uninstall: UninstallView()
                case .updates: UpdatesView()
                case .privacy: PrivacyView()
                case .backup: BackupView()
                case .virustotal: VirusTotalView()
                case .breaches: BreachesView()
                case .phishing: PhishingView()
                case .network: NetworkView()
                case .battery: BatteryView()
                case .mediaWatch: MediaWatchView()
                case .vault: VaultView()
                case .maintenance: MaintenanceView()
                case .devtools: DevToolsView()
                case .smartCare: SmartCareView()
                case .spaceMap: SpaceMapView()
                case .sysMaintenance: SystemMaintenanceView()
                case .extensions: ExtensionsView()
                case .cloudSpace: CloudSpaceView()
                case .exposure: ExposureView()
                case .guardian: GuardianView()
                case .phone: PhoneView()
                case .automations: AutomationsView()
                case .disks: DisksView()
                case .mailAttachments: MailAttachmentsView()
                case .thermal: ThermalView()
                case .freeMemory: MemoryView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .scrollContentBackground(.hidden)
            .background(Brand.background)
        }
        .sheet(item: $explain.current) { q in ExplainSheet(question: q) }
    }

    private func row(_ m: Module) -> some View {
        Label(m.title, systemImage: m.icon).tag(m)
    }
}

/// Intestazione comune delle schermate.
struct ModuleHeader: View {
    let module: Module
    let subtitle: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: module.icon)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Brand.accent)
                .frame(width: 44, height: 44)
                .background(Brand.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text(module.title).font(.title2.bold())
                Text(subtitle).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding([.horizontal, .top], 20)
        .padding(.bottom, 8)
    }
}

/// Barra proporzionale per le dimensioni.
struct SizeBar: View {
    let fraction: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(Brand.accent.gradient)
                    .frame(width: max(2, g.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: 6)
    }
}
