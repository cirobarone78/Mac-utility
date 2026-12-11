import Foundation
import UtilityCore
import WidgetKit

/// Passa al widget sulla scrivania (OmniToolsWidget) il riassunto dell'ultima analisi completa.
///
/// Si chiama dopo ogni analisi registrata nello storico: Pulizia intelligente (anche dopo la pulizia),
/// analisi automatica con report e azioni di Comandi Rapidi (che passano da `AutoReportService`).
/// Non deve MAI disturbare l'app: senza gruppo di app (build --legacy, `swift run`, firma ad-hoc)
/// o se il contenitore condiviso non si apre, non fa niente e non dice niente.
enum WidgetBridge {
    /// Il gruppo di app dall'Info.plist (chiave OmniAppGroup); nil = niente widget da aggiornare.
    /// Si legge una volta: l'Info.plist non cambia mentre l'app gira.
    private static let groupID: String? = WidgetSnapshot.groupID(in: .main)

    @MainActor
    static func publish(_ report: SmartCareReport, snapshot: HealthSnapshot) {
        guard let groupID = Self.groupID else { return }
        let summary = WidgetSnapshot(health: snapshot, lastBackup: report.backup?.lastBackup)
        // Scrittura piccola (pochi centinaia di byte): va bene sul thread principale.
        guard WidgetSnapshot.write(summary, groupID: groupID) else { return }
        WidgetCenter.shared.reloadAllTimelines()
    }
}
