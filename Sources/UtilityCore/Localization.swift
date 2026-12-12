import Foundation

// Traduzioni del motore. Le chiavi sono le frasi italiane esatte (con %lld / %@ al posto delle
// interpolazioni): se una traduzione manca si vede l'italiano, mai una chiave tecnica.
// Tabella: Sources/UtilityCore/Resources/<lingua>.lproj/Localizable.strings (Bundle.module).
// Nelle interpolazioni solo Int e String: gli altri tipi si convertono prima in String.
//
// ATTENZIONE: WidgetSnapshot.swift (e WidgetSnapshot+Health.swift) NON devono usare L():
// WidgetSnapshot.swift è compilato anche nel widget, dove Bundle.module non esiste.
// Lì si usa NSLocalizedString (Bundle.main) e le chiavi vanno nelle tabelle di app, widget e iOS.

/// Frase tradotta nella lingua del sistema (ripiego: l'italiano), dalla tabella del motore.
@inline(__always) func L(_ s: String.LocalizationValue) -> String {
    String(localized: s, bundle: Bundle.module)
}

/// Il bundle delle traduzioni del motore, per i test (Bundle.module non si vede da fuori il modulo).
enum UtilityCoreLocalization {
    static var bundle: Bundle { Bundle.module }
}
