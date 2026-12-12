import Foundation
import Security
import LocalAuthentication

/// «Sblocca con Touch ID» per la Cassaforte: la password sta nel Portachiavi come voce
/// solo di questo Mac (mai su iCloud) e viene riletta soltanto dopo un Touch ID riuscito.
///
/// Nota tecnica: l'app è firmata con un semplice certificato di sviluppo, senza profilo
/// di provisioning, quindi non può usare il portachiavi «data protection» con il vincolo
/// biometrico del Secure Enclave (SecAccessControl + kSecUseDataProtectionKeychain
/// richiedono l'entitlement keychain-access-groups). Il Touch ID qui fa da cancello
/// dentro l'app: la voce resta comunque leggibile solo da OmniTools (il Portachiavi
/// chiede conferma a qualunque altra app), e se le impronte registrate sul Mac cambiano
/// la password salvata viene buttata via e si torna alla password scritta a mano.
enum VaultBiometry {
    private static func account(_ url: URL) -> String {
        "vault-touchid:" + url.standardizedFileURL.path
    }

    /// Com'erano le impronte registrate quando si è attivato il Touch ID (per accorgersi dei cambi).
    private static func stateKey(_ url: URL) -> String {
        "vault.biometryState:" + url.standardizedFileURL.path
    }

    /// true se questo Mac ha il Touch ID pronto (sensore presente e impronte registrate).
    static var canUse: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    /// true se per questa cassaforte c'è una password salvata nel Portachiavi.
    static func isEnabled(for url: URL) -> Bool {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: "OmniTools",
                                    kSecAttrAccount as String: account(url),
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    /// Salva la password nel Portachiavi (voce di questo Mac soltanto) e si segna
    /// com'è il Touch ID in questo momento.
    @discardableResult
    static func enable(for url: URL, password: String) -> Bool {
        disable(for: url)
        let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: "OmniTools",
                                   kSecAttrAccount as String: account(url),
                                   kSecAttrLabel as String: L("OmniTools · Cassaforte (Touch ID)"),
                                   kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                   kSecValueData as String: Data(password.utf8)]
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { return false }
        let context = LAContext()
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil),
           let state = context.evaluatedPolicyDomainState {
            UserDefaults.standard.set(state.base64EncodedString(), forKey: stateKey(url))
        }
        return true
    }

    /// Toglie la password dal Portachiavi.
    static func disable(for url: URL) {
        Keychain.deleteKey(account(url))
        UserDefaults.standard.removeObject(forKey: stateKey(url))
    }

    /// Chiede il Touch ID e, se riesce, restituisce la password salvata.
    /// nil = annullato, Touch ID non disponibile o impronte cambiate: si torna alla password.
    static func readPassword(for url: URL, reason: String = L("sbloccare la Cassaforte")) async -> String? {
        let context = LAContext()
        context.localizedCancelTitle = L("Usa la password")
        var err: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) else { return nil }
        // Impronte aggiunte o tolte dopo l'attivazione: la password salvata non vale più.
        if let saved = UserDefaults.standard.string(forKey: stateKey(url)),
           let state = context.evaluatedPolicyDomainState,
           saved != state.base64EncodedString() {
            disable(for: url)
            return nil
        }
        let ok = (try? await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                                                    localizedReason: reason)) ?? false
        guard ok else { return nil }
        return Keychain.readKey(account(url))
    }
}
