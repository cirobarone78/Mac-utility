import Foundation

// Traduzioni dell'app per iPhone. Le chiavi sono le frasi italiane esatte (con %lld / %@ al posto delle
// interpolazioni): se una traduzione manca si vede l'italiano, mai una chiave tecnica.
// Tabella: iOS/OmniToolsiOS/Localization/<lingua>.lproj/Localizable.strings (Bundle.main).
// Nelle interpolazioni solo Int e String: gli altri tipi si convertono prima in String.
// (UtilityCore ha il suo L() interno, con la sua tabella: moduli diversi, nessun conflitto.)

/// Frase tradotta nella lingua del telefono (ripiego: l'italiano). Es. `L("Nessuna foto eliminata.")`.
@inline(__always) func L(_ s: String.LocalizationValue) -> String { String(localized: s) }
