import Foundation

// Traduzioni dell'app. Le chiavi sono le frasi italiane esatte (con %lld / %@ al posto delle
// interpolazioni): se una traduzione manca si vede l'italiano, mai una chiave tecnica.
// Tabella: macOS/Localization/<lingua>.lproj/Localizable.strings (Bundle.main).
// Nelle interpolazioni solo Int e String: gli altri tipi si convertono prima in String.

/// Frase tradotta nella lingua del Mac (ripiego: l'italiano). Es. `L("Caldo da \(minutes) minuti.")`.
@inline(__always) func L(_ s: String.LocalizationValue) -> String { String(localized: s) }

/// Formati che seguono la lingua in cui l'app sta mostrando i testi (la tabella scelta per Bundle.main),
/// non le impostazioni regionali: un Mac in inglese con regione Italia legge «1.5 W», non «1,5 W».
enum AppLocalization {
    /// true se l'app è in inglese; false in italiano e in ogni ripiego.
    static var isEnglish: Bool {
        Bundle.main.preferredLocalizations.first?.hasPrefix("en") ?? false
    }

    /// Separatore decimale: «.» in inglese, «,» in italiano (testo identico a prima).
    static var decimalSeparator: String { isEnglish ? "." : "," }

    /// Locale per le date MOSTRATE (mai per nomi di file o confronti): quello del sistema se è già
    /// inglese, altrimenti en_US quando l'app è in inglese; it_IT in italiano.
    static var displayLocale: Locale {
        guard isEnglish else { return Locale(identifier: "it_IT") }
        return Locale.current.language.languageCode == .english ? Locale.current : Locale(identifier: "en_US")
    }
}
