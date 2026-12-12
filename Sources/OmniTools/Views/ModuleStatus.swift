import SwiftUI
import UtilityCore

/// Righe di stato vive dei riquadri delle pagine di gruppo.
/// Usano SOLO dati già in memoria (monitor di sistema, punteggio di salute, servizi in sottofondo):
/// nessuna scansione nuova. Chi le mostra deve osservare gli oggetti da cui leggono.
enum ModuleStatus {
    struct Line {
        let text: String
        let color: Color?
    }

    /// Riga di stato per il riquadro del modulo. nil = usa Module.blurb.
    @MainActor static func line(for m: Module) -> Line? {
        let s = SystemMonitor.shared.snapshot
        switch m {
        case .space, .disks:
            guard s.diskTotal > 0 else { return nil }
            let diskFree = Bytes.format(s.diskFree)
            let diskTotal = Bytes.format(s.diskTotal)
            return Line(text: L("\(diskFree) liberi su \(diskTotal)"), color: nil)

        case .freeMemory:
            guard s.memoryUsed > 0 else { return nil }
            let memUsed = Bytes.format(Int64(s.memoryUsed))
            let memTotal = Bytes.format(Int64(s.memoryTotal))
            return Line(text: L("\(memUsed) di \(memTotal)"), color: nil)

        case .system:
            guard s.ready else { return nil }
            let cpuPercent = "\(Int(s.cpuUsage * 100))%"
            return Line(text: L("\(cpuPercent) in uso"), color: nil)

        case .battery:
            guard let b = s.battery else { return nil }
            let percent = "\(Int((b * 100).rounded()))%"
            let source = s.charging ? L("Collegato all'alimentazione") : L("A batteria")
            return Line(text: "\(percent) · \(source)", color: nil)

        case .smartCare:
            guard let score = HealthCenter.shared.score?.score else { return nil }
            return Line(text: L("Salute del Mac: \(score) su 100"), color: nil)

        case .cleanup:
            return factorLine(.reclaimable)
        case .backup:
            return factorLine(.backup)
        case .security:
            return factorLine(.protection)
        case .updates:
            return factorLine(.updates)

        case .maintenance:
            guard let date = Maintenance.shared.last?.date else { return nil }
            let when = date.formatted(date: .abbreviated, time: .omitted)
            return Line(text: L("Ultimo controllo: \(when)"), color: nil)

        case .guardian:
            return GuardianService.shared.enabled
                ? Line(text: L("Sorveglianza attiva"), color: nil)
                : Line(text: L("Sorveglianza spenta"), color: .dsOrange)

        case .mediaWatch:
            let media = MediaMonitor.shared.state
            return (media.cameraOn || media.micOn)
                ? Line(text: L("Fotocamera o microfono in uso"), color: .dsOrange)
                : Line(text: L("Tutto spento"), color: nil)

        case .history:
            guard let op = HealthCenter.shared.lastOperation else { return nil }
            let when = op.date.formatted(date: .abbreviated, time: .shortened)
            return Line(text: "\(op.kind) · \(when)", color: nil)

        case .dashboard, .duplicates, .devtools, .doctor,
             .spaceMap, .photos, .cloudSpace, .whatsapp, .mailAttachments, .phone, .organize, .automations,
             .uninstall, .startup, .extensions,
             .thermal, .network, .sysMaintenance,
             .virustotal, .phishing, .breaches, .privacy, .exposure, .vault,
             .assistant, .rename, .rules:
            return nil
        }
    }

    /// Il testo del fattore di salute di quell'area, colorato solo se segnala un problema.
    @MainActor private static func factorLine(_ area: HealthScore.Area) -> Line? {
        guard let factor = HealthCenter.shared.score?.factors.first(where: { $0.area == area }) else { return nil }
        // Colore solo per avvisi e problemi gravi: il giallo di «.info» non regge il contrasto su bianco.
        switch factor.severity {
        case .ok, .info: return Line(text: factor.text, color: nil)
        case .warning: return Line(text: factor.text, color: .dsOrange)
        case .critical: return Line(text: factor.text, color: factor.severity.color)
        }
    }
}
