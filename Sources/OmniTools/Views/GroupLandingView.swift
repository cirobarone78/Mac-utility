import SwiftUI
import UtilityCore

/// Pagina di un gruppo della barra laterale: testata illustrata e un riquadro grande per ogni funzione.
/// Le righe di stato vengono da ModuleStatus (solo dati già in memoria); dove non c'è un dato pronto
/// il riquadro mostra la descrizione fissa del modulo.
struct GroupLandingView: View {
    let group: SidebarGroup

    @EnvironmentObject private var state: AppState
    // Osservati perché ModuleStatus legge da qui: quando cambiano, i riquadri si aggiornano.
    @ObservedObject private var monitor = SystemMonitor.shared
    @ObservedObject private var health = HealthCenter.shared
    @ObservedObject private var maintenance = Maintenance.shared
    @ObservedObject private var guardian = GuardianService.shared
    @ObservedObject private var media = MediaMonitor.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.s5) {
                GroupHeroHeader(group: group)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: DS.tileMin, maximum: 420), spacing: DS.s4)], spacing: DS.s4) {
                    ForEach(group.modules) { m in
                        tile(m)
                    }
                }
            }
            .padding(DS.s5)
            .pageColumn()
        }
        .onAppear { health.refresh() }   // in memoria per 10 minuti: di solito non ricalcola nulla
    }

    @MainActor private func tile(_ m: Module) -> some View {
        let line = ModuleStatus.line(for: m)
        let open = { state.selection = m }
        return FeatureTile(icon: m.icon, color: group.color, title: m.title,
                           status: line?.text ?? m.blurb,
                           statusColor: line?.color,
                           action: m == .smartCare ? (title: L("Analizza"), run: open) : nil,
                           open: open)
    }
}
