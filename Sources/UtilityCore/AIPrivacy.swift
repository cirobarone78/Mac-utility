import Foundation

/// Cosa può arrivare all'AI. I nomi dei file personali (documenti, scrivania, download, cloud)
/// possono contenere dati sensibili, per esempio il nome di un paziente: non si inviano mai
/// senza un consenso esplicito. I file di sistema e delle app invece si possono nominare.
public enum AIPrivacy {
    /// true per i file dell'utente; false per sistema, app, cache e strumenti.
    public static func isPersonal(_ url: URL, home: String = NSHomeDirectory()) -> Bool {
        let path = url.standardizedFileURL.path
        if path.hasPrefix("/Users/Shared/") || path.hasPrefix("/Volumes/") { return true }
        guard path.hasPrefix(home + "/") else { return false }       // /Applications, /Library, /System…
        let rest = String(path.dropFirst(home.count + 1))
        // Nella Libreria: personali solo cloud, posta, messaggi e WhatsApp.
        if rest.hasPrefix("Library/") {
            let personal = ["Library/Mobile Documents", "Library/CloudStorage", "Library/Mail", "Library/Messages",
                            "Library/Group Containers/group.net.whatsapp", "Library/Containers/net.whatsapp"]
            return personal.contains { rest.hasPrefix($0) }
        }
        // Cartelle nascoste della home (.npm, .gradle, .cache…): strumenti, non documenti.
        if rest.hasPrefix(".") { return false }
        return true
    }

    /// Il nome da mostrare all'AI: quello vero per i file non personali, altrimenti solo il tipo.
    public static func safeName(_ url: URL, isDirectory: Bool, home: String = NSHomeDirectory()) -> String {
        guard isPersonal(url, home: home) else { return url.lastPathComponent }
        if isDirectory { return "una cartella personale" }
        let ext = url.pathExtension.lowercased()
        return ext.isEmpty ? "un file personale" : "un file personale .\(ext)"
    }

    /// Il percorso da mostrare all'AI: per i file personali solo la cartella principale (es. «~/Documents/…»).
    public static func safePath(_ url: URL, home: String = NSHomeDirectory()) -> String {
        let path = url.standardizedFileURL.path
        let short = path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
        guard isPersonal(url, home: home) else { return short }
        let parts = short.split(separator: "/").prefix(2)
        return parts.joined(separator: "/") + "/…"
    }

    /// Nota da aggiungere alle richieste che riguardano file personali.
    public static let personalNote = "Il nome del file non viene inviato per privacy: giudica da tipo, dimensione e posizione."
}
