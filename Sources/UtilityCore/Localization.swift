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

    /// true se il motore sta mostrando i testi in inglese (la tabella scelta dal sistema per questo
    /// bundle), false per l'italiano e per ogni ripiego.
    static var isEnglish: Bool {
        Bundle.module.preferredLocalizations.first?.hasPrefix("en") ?? false
    }

    /// Separatore decimale coerente con la lingua mostrata: «.» in inglese, «,» in italiano.
    /// In italiano il testo resta identico a prima (virgola).
    static var decimalSeparator: String { isEnglish ? "." : "," }

    /// Locale per le date MOSTRATE (non per nomi di file o confronti di testo): quello del sistema
    /// se è già inglese (en_GB, en_US…), altrimenti en_US quando il testo è in inglese; it_IT in italiano.
    static var displayLocale: Locale {
        guard isEnglish else { return Locale(identifier: "it_IT") }
        return Locale.current.language.languageCode == .english ? Locale.current : Locale(identifier: "en_US")
    }
}
