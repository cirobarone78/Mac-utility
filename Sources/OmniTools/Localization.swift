import Foundation

// Traduzioni dell'app. Le chiavi sono le frasi italiane esatte (con %lld / %@ al posto delle
// interpolazioni): se una traduzione manca si vede l'italiano, mai una chiave tecnica.
// Tabella: macOS/Localization/<lingua>.lproj/Localizable.strings (Bundle.main).
// Nelle interpolazioni solo Int e String: gli altri tipi si convertono prima in String.

/// Frase tradotta nella lingua del Mac (ripiego: l'italiano). Es. `L("Caldo da \(minutes) minuti.")`.
@inline(__always) func L(_ s: String.LocalizationValue) -> String { String(localized: s) }
