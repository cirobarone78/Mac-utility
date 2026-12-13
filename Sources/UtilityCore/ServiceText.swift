import Foundation

/// Prepara il testo arrivato dal menu Servizi: il primo candidato non vuoto, ripulito e limitato.
public enum ServiceText {
    /// Basta per qualunque email e tiene veloci le ricerche nel testo.
    public static let maxLength = 20_000

    public static func prepare(_ candidates: [String?], limit: Int = maxLength) -> String? {
        for candidate in candidates {
            guard let t = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { continue }
            return t.count > limit ? String(t.prefix(limit)) : t
        }
        return nil
    }
}
