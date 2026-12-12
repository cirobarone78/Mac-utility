import AppKit
import UtilityCore

/// Riceve il servizio «Controlla con OmniTools» dal menu Servizi di macOS.
/// Fa solo l'analisi sul Mac: i controlli online restano sempre su clic dell'utente.
final class ServiceProvider: NSObject {
    static let shared = ServiceProvider()

    // Il selettore (checkText:userData:error:) deve combaciare con NSMessage in Info.plist.
    @objc func checkText(_ pboard: NSPasteboard, userData: String?,
                         error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        // La pasteboard vale solo durante la chiamata: si legge subito.
        let candidates = [pboard.string(forType: .string),
                          pboard.string(forType: NSPasteboard.PasteboardType("public.url"))]
        guard let text = ServiceText.prepare(candidates) else { return }
        Task { @MainActor in Self.handOff(text) }
    }

    @MainActor static func handOff(_ text: String) {
        let model = ModelStore.shared.phishing
        model.clear()
        model.input = text
        model.check()
        NotificationRouter.shared.open(module: Module.phishing.rawValue)
    }
}
