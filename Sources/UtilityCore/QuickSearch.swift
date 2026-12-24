import Foundation

/// Ricerca rapida (⌘K): dalle parole di chi scrive («il Mac è lento») alla schermata giusta.
/// Solo confronto di testi, tutto in locale: niente rete e niente AI.
public enum QuickSearch {

    public struct Entry: Sendable {
        public let id: String
        let title: [String]
        let phrases: [[String]]
        let blurb: [String]

        /// `phrases`: sinonimi e problemi, dal più tipico al meno (a parità conta l'ordine).
        public init(id: String, title: String, blurb: String, phrases: [String]) {
            self.id = id
            self.title = QuickSearch.words(title)
            self.blurb = QuickSearch.words(blurb)
            self.phrases = phrases.map(QuickSearch.tokens)
        }
    }

    /// Gli identificatori che corrispondono, dal più pertinente. Testo vuoto = nessun risultato.
    public static func search(_ query: String, in entries: [Entry], limit: Int = 8) -> [String] {
        let wanted = tokens(query)
        guard !wanted.isEmpty else { return [] }
        var found: [(id: String, matched: Int, score: Double, order: Int)] = []
        for (order, entry) in entries.enumerated() {
            var matched = 0
            var score = 0.0
            for token in wanted {
                let s = relevance(of: token, in: entry)
                if s > 0 { matched += 1; score += s }
            }
            // In una frase qualche parola può non dire nulla: ne deve corrispondere almeno metà.
            guard matched > 0, matched * 2 >= wanted.count else { continue }
            if entry.title == wanted || entry.phrases.contains(wanted) { score += 6 }
            found.append((entry.id, matched, score, order))
        }
        found.sort {
            if $0.matched != $1.matched { return $0.matched > $1.matched }
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.order < $1.order
        }
        return found.prefix(limit).map(\.id)
    }

    // MARK: - Punteggi

    private static func relevance(of token: String, in entry: Entry) -> Double {
        var best = 0.0
        for w in entry.title { best = max(best, closeness(token, w) * 10) }
        for (i, phrase) in entry.phrases.enumerated() {
            for w in phrase { best = max(best, closeness(token, w) * 8 - Double(i) * 0.05) }
        }
        for w in entry.blurb { best = max(best, closeness(token, w) * 3) }
        return best
    }

    /// 1 = uguali, 0 = nessuna somiglianza.
    static func closeness(_ token: String, _ word: String) -> Double {
        if token == word { return 1 }
        // Mentre si scrive: «batt» trova «batteria».
        if token.count >= 2, word.hasPrefix(token) { return 0.8 }
        let shorter = min(token.count, word.count)
        guard shorter >= 4 else { return 0 }
        // Stessa radice: lento/lentissimo, doppie/doppioni, piena/pieno.
        let common = zip(token, word).prefix { $0 == $1 }.count
        if common >= max(4, shorter - 1) { return 0.6 }
        // Un errore di battitura («baterria» no, «bateria» sì), solo su parole non corte.
        if shorter >= 5, token.first == word.first, isOneEditAway(token, word) { return 0.5 }
        return 0
    }

    /// Una lettera in più, in meno, sbagliata o due vicine scambiate.
    static func isOneEditAway(_ a: String, _ b: String) -> Bool {
        let (s, l) = a.count <= b.count ? (Array(a), Array(b)) : (Array(b), Array(a))
        guard l.count - s.count <= 1 else { return false }
        var i = 0
        while i < s.count, s[i] == l[i] { i += 1 }
        if s.count < l.count { return s[i...].elementsEqual(l[(i + 1)...]) }
        if i == s.count { return true }
        if s[(i + 1)...].elementsEqual(l[(i + 1)...]) { return true }
        return i + 1 < s.count && s[i] == l[i + 1] && s[i + 1] == l[i]
            && s[(i + 2)...].elementsEqual(l[(i + 2)...])
    }

    // MARK: - Parole

    /// Minuscole senza accenti, divise a ogni segno che non è lettera o cifra.
    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }.map { String($0) }
    }

    /// Le parole che contano; se restano solo parole vuote («mac») si tengono tutte.
    static func tokens(_ text: String) -> [String] {
        let all = words(text)
        let useful = all.filter { $0.count > 1 && !emptyWords.contains($0) }
        return useful.isEmpty ? all : useful
    }

    private static let emptyWords: Set<String> = [
        "il", "lo", "la", "le", "gli", "un", "uno", "una", "di", "da", "del", "dello", "della", "dei", "degli",
        "delle", "al", "allo", "alla", "ai", "all", "dell", "nel", "nella", "sul", "sulla", "con", "per", "tra",
        "mi", "mio", "mia", "miei", "mie", "ho", "ha", "che", "chi", "non", "piu", "si", "se", "come", "cosa",
        "sono", "va", "troppo", "molto", "voglio", "vorrei", "posso", "mac", "computer",
        "the", "an", "my", "is", "are", "of", "to", "in", "on", "for", "and", "it", "how", "what", "do", "can",
        "too", "very", "want", "not",
    ]
}

/// Parole con cui le persone cercano ogni schermata, in italiano e in inglese insieme
/// (non si mostrano mai, quindi non passano dalle traduzioni). Chiave = Module.rawValue dell'app.
public enum QuickSearchCatalog {
    public static let phrases: [String: [String]] = [
        "dashboard": ["home", "inizio", "panoramica", "salute del Mac", "overview"],
        "smartCare": ["disco pieno", "liberare spazio", "pulire tutto", "controllo completo", "clean up", "disk full", "free space"],
        "cleanup": ["cache", "log", "file inutili", "file temporanei", "spazzatura", "pulire", "svuotare cestino", "junk", "temporary files"],
        "duplicates": ["doppioni", "file doppi", "copie uguali", "duplicate files"],
        "devtools": ["Xcode", "simulatori", "Docker", "node", "Android", "emulatori", "modelli AI", "sviluppatore", "developer"],
        "maintenance": ["controllo automatico", "controllo mensile", "pulizia programmata", "promemoria", "schedule", "monthly check"],
        "doctor": ["problemi", "qualcosa non funziona", "blocca", "errore", "diagnosi", "visita", "help", "problem", "crash"],
        "space": ["cosa occupa spazio", "file grandi", "file pesanti", "cartelle grandi", "large files", "disk usage"],
        "spaceMap": ["mappa del disco", "grafico spazio", "riquadri", "disk map", "treemap"],
        "disks": ["chiavetta", "USB", "hard disk esterno", "espellere disco", "external drive"],
        "photos": ["foto doppie", "foto simili", "immagini", "libreria foto", "iCloud Foto", "pictures", "similar photos"],
        "cloudSpace": ["iCloud", "Google Drive", "OneDrive", "Dropbox", "rimuovi download", "cloud storage"],
        "whatsapp": ["foto di WhatsApp", "video di WhatsApp", "chat", "media ricevuti"],
        "mailAttachments": ["posta", "email", "allegati doppi", "iMessage", "attachments"],
        "phone": ["telefono", "copiare foto dal telefono", "cellulare", "spazio iPhone", "tablet"],
        "organize": ["mettere in ordine", "scrivania disordinata", "download in disordine", "desktop", "organizzare", "tidy", "sort files"],
        "automations": ["automatico", "regole cartelle", "spostare da solo", "automation"],
        "uninstall": ["eliminare app", "rimuovere programma", "togliere applicazione", "avanzi app", "remove app", "delete"],
        "updates": ["aggiornare app", "nuova versione", "Homebrew", "App Store", "update"],
        "startup": ["avvio lento", "programmi all'accensione", "parte da solo", "login", "elementi di accesso", "startup", "background"],
        "extensions": ["Safari", "Chrome", "plugin", "componenti aggiuntivi", "browser", "add-ons"],
        "system": ["CPU", "processore", "monitoraggio attività", "processi", "lento", "prestazioni", "activity monitor", "slow"],
        "freeMemory": ["lento", "RAM", "memoria piena", "chiudere app", "rallentato", "slow", "memory"],
        "thermal": ["scalda", "caldo", "ventola rumorosa", "surriscaldamento", "rumore", "hot", "fan", "noise", "temperature"],
        "battery": ["dura poco", "carica", "cicli", "autonomia", "alimentatore", "charge"],
        "network": ["internet lento", "wifi", "connessione", "velocità di rete", "router", "speed test", "connection"],
        "sysMaintenance": ["Spotlight", "DNS", "istantanee", "reindicizzare", "ricerca non funziona", "snapshots", "Apri con"],
        "security": ["virus", "malware", "sicuro", "FileVault", "firewall", "hacker", "protezione", "infected"],
        "guardian": ["avvisi", "controllo in tempo reale", "nuovi programmi all'avvio", "alert", "watch"],
        "virustotal": ["file sospetto", "virus in un file", "VirusTotal", "scaricato", "suspicious file"],
        "phishing": ["truffa", "email falsa", "link strano", "SMS", "messaggio sospetto", "scam", "fake email"],
        "breaches": ["password rubate", "password deboli", "furto dati", "account violato", "stolen password", "leak"],
        "privacy": ["cookie", "cronologia del browser", "tracce", "permessi delle app", "history", "permissions"],
        "mediaWatch": ["webcam", "microfono", "mi spiano", "registrazione", "camera", "microphone"],
        "exposure": ["codice fiscale", "IBAN", "carta di credito", "documenti riservati", "chiavi", "personal data"],
        "vault": ["proteggere file", "cifrare", "password su un file", "nascondere", "segreti", "encrypt", "lock files"],
        "backup": ["Time Machine", "copia di sicurezza", "salvare i dati"],
        "assistant": ["Claude", "chiedere", "domanda", "intelligenza artificiale", "chat", "ask", "AI"],
        "rename": ["rinominare file", "nomi dei file", "cambiare nome", "rename files"],
        "history": ["ripristinare", "annullare", "recuperare file", "cosa è stato cancellato", "undo", "restore"],
        "rules": ["cartelle protette", "escludere", "esclusioni", "file intoccabili", "exclude", "protected folders"],
        "settings": ["preferenze", "impostazioni", "chiave API", "notifiche", "preferences", "settings"],
    ]
}
