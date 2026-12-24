import Foundation

// Traduzioni del widget. Le chiavi sono le frasi italiane esatte (con %lld / %@ al posto delle
// interpolazioni): se una traduzione manca si vede l'italiano, mai una chiave tecnica.
// Tabella: Sources/OmniToolsWidget/<lingua>.lproj/Localizable.strings (Bundle.main = il widget).
// Il widget segue la lingua del sistema, non quella scelta per OmniTools.

/// Frase tradotta nella lingua del sistema (ripiego: l'italiano). Es. `L("Spazio libero: non disponibile")`.
@inline(__always) func L(_ s: String.LocalizationValue) -> String { String(localized: s) }
