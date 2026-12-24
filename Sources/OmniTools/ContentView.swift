import SwiftUI

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject private var explain = ExplainCenter.shared
    @ObservedObject private var quickSearch = QuickSearchCenter.shared

    var body: some View {
        NavigationSplitView {
            List(selection: sidebarBinding) {
                QuickSearchButton()
                Label {
                    Text(L("Home"))
                } icon: {
                    IconBadge(symbol: "house", color: .dsSlate, size: 24)
                }
                .tag(Pane.home)
                Section(L("Strumenti")) {
                    ForEach(SidebarGroup.all) { g in
                        Label {
                            Text(g.title)
                        } icon: {
                            // Quadrato colorato alla «Impostazioni di Sistema»: il colore orienta già in barra.
                            IconBadge(symbol: g.icon, color: g.color, size: 24)
                        }
                        .tag(Pane.group(g.id))
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
        } detail: {
            // In alto a sinistra e non al centro: una schermata che non si espande non deve
            // finire a metà finestra (le pagine ora sono comunque tutte «avide», vedi ModulePage).
            // Niente .id/.transition/.animation qui: smontare e rimontare l'intero dettaglio a ogni
            // clic lasciava ad AppKit colonne e toolbar con una geometria stantia (testata sparita).
            // Lo switch di `detailPane` cambia già l'identità: il cambio di schermata è istantaneo.
            ZStack(alignment: .topLeading) {
                detailPane
            }
            // minWidth/minHeight 0: nessuna schermata può imporre alla finestra un'altezza minima
            // maggiore di quella disponibile (la finestra veniva spinta oltre i bordi e spariva
            // la parte alta: barra laterale e titolo della pagina). Ciò che non entra scorre.
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
            .scrollContentBackground(.hidden)
            .background { GlassBackdrop(tint: backdropTint) }
        }
        .sheet(item: $explain.current) { q in ExplainSheet(question: q) }
        .sheet(isPresented: $quickSearch.isShown) { QuickSearchSheet().tint(Brand.accent) }
    }

    /// Il clic in barra laterale torna sempre alla pagina del gruppo (o alla Home);
    /// i deep link scrivono solo `selection` e il pannello si allinea da solo (AppState).
    @MainActor private var sidebarBinding: Binding<Pane?> {
        Binding(get: { state.pane }, set: { if let p = $0 { state.navigate(to: p) } })
    }

    /// Cosa mostrare a destra: un modulo, la pagina di un gruppo o la Home.
    private enum Detail: Hashable {
        case home
        case group(SidebarGroup.ID)
        case module(Module)
    }

    @MainActor private var detail: Detail {
        if let m = state.selection, m != .dashboard { return .module(m) }
        if state.selection == nil, case .group(let g) = state.pane { return .group(g) }
        return .home
    }

    /// Colore delle luci dello sfondo: quello del gruppo della schermata (teal in Home).
    @MainActor private var backdropTint: Color {
        switch detail {
        case .home: return Brand.accent
        case .group(let g): return SidebarGroup(g).color
        case .module(let m): return SidebarGroup.all.first { $0.modules.contains(m) }?.color ?? Brand.accent
        }
    }

    @MainActor @ViewBuilder
    private var detailPane: some View {
        switch detail {
        case .home: DashboardView()
        case .group(let g): GroupLandingView(group: SidebarGroup(g))
        case .module(let m): moduleView(for: m)
        }
    }

    /// La schermata di ogni modulo (la Panoramica è la Home).
    @MainActor @ViewBuilder
    private func moduleView(for module: Module) -> some View {
        switch module {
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
}

/// Intestazione comune delle schermate: «‹ gruppo» per tornare alla pagina del gruppo,
/// quadrato-icona nel colore del gruppo, titolo e sottotitolo.
struct ModuleHeader: View {
    let module: Module
    let subtitle: String

    /// Il gruppo del modulo (nil per la Panoramica, che è la Home).
    private var group: SidebarGroup? { module.group.map { SidebarGroup($0) } }

    var body: some View {
        let color = group?.color ?? Brand.accent
        VStack(alignment: .leading, spacing: DS.s2) {
            if let group {
                Button {
                    // Singleton e non EnvironmentObject: funziona anche nelle anteprime.
                    AppState.shared.selection = nil
                } label: {
                    HStack(spacing: DS.s1) {
                        Image(systemName: "chevron.backward")
                        Text(group.title)
                    }
                    .font(.callout.weight(.medium))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(color)
            }
            HStack(spacing: 14) {
                IconBadge(symbol: module.icon, color: color, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(module.title).font(.title2.bold())
                    Text(subtitle).foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .padding([.horizontal, .top], DS.pagePad)
        .padding(.bottom, 8)
    }
}

/// Barra proporzionale per le dimensioni (colore facoltativo, di norma quello del gruppo).
struct SizeBar: View {
    let fraction: Double
    var tint: Color = Brand.accent
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(tint.gradient)
                    .frame(width: max(2, g.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: 6)
    }
}
