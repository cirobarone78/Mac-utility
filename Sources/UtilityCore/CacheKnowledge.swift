import Foundation

/// Spiegazione in italiano di una voce proposta dalla pulizia.
public struct CacheInfo: Sendable, Hashable {
    /// Nome comprensibile, es. "Google Chrome – cache di navigazione".
    public let title: String
    /// Che cos'è.
    public let what: String
    /// Cosa succede se la elimini.
    public let effect: String
    /// Rischio specifico della voce (prevale su quello della categoria).
    public let risk: CleanupCategory.Risk
    /// App che la usano: se sono aperte conviene chiuderle prima.
    public let bundleIDs: [String]
    /// Voce da non proporre mai (es. dati di sincronizzazione di iCloud).
    public let neverPropose: Bool

    init(_ title: String, what: String, effect: String, risk: CleanupCategory.Risk = .safe,
         apps: [String] = [], neverPropose: Bool = false) {
        self.title = title
        self.what = what
        self.effect = effect
        self.risk = risk
        self.bundleIDs = apps
        self.neverPropose = neverPropose
    }
}

/// Conoscenze sulle cartelle che si trovano di solito tra cache, log e residui di sviluppo.
public enum CacheKnowledge {
    static let regenerates = L("L'app la ricrea da sola quando serve. Non perdi dati.")

    /// Voci note in ~/Library/Caches (nome esatto della cartella, minuscolo).
    static let known: [String: CacheInfo] = [
        // Browser
        "google": CacheInfo(L("Google Chrome – cache di navigazione"),
            what: L("Copie temporanee di pagine, immagini e script dei siti visitati con Chrome (e di altri programmi Google, come l'aggiornamento automatico)."),
            effect: L("Segnalibri, password, cronologia e accessi ai siti NON stanno qui e restano intatti. Per qualche giorno i siti si aprono un po' più lentamente. Chiudi Chrome prima di pulire."),
            apps: ["com.google.Chrome"]),
        "com.google.chrome": CacheInfo(L("Google Chrome – cache"),
            what: L("Cache di navigazione di Chrome."), effect: L("Come sopra: niente segnalibri o password, solo pagine salvate temporaneamente."),
            apps: ["com.google.Chrome"]),
        "com.apple.safari": CacheInfo(L("Safari – cache di navigazione"),
            what: L("Copie temporanee delle pagine visitate con Safari."),
            effect: L("Segnalibri, password e cronologia restano. Chiudi Safari prima di pulire."),
            apps: ["com.apple.Safari"]),
        "firefox": CacheInfo(L("Firefox – cache di navigazione"), what: L("Copie temporanee delle pagine visitate con Firefox."),
            effect: L("Profilo, segnalibri e password restano."), apps: ["org.mozilla.firefox"]),
        "mozilla": CacheInfo(L("Firefox – cache di navigazione"), what: L("Copie temporanee delle pagine visitate con Firefox."),
            effect: L("Profilo, segnalibri e password restano."), apps: ["org.mozilla.firefox"]),
        "microsoft edge": CacheInfo(L("Microsoft Edge – cache di navigazione"), what: L("Pagine visitate con Edge."),
            effect: L("Preferiti e password restano."), apps: ["com.microsoft.edgemac"]),
        "bravesoftware": CacheInfo(L("Brave – cache di navigazione"), what: L("Pagine visitate con Brave."),
            effect: L("Preferiti e password restano."), apps: ["com.brave.Browser"]),

        // Sviluppo
        "org.swift.swiftpm": CacheInfo(L("Swift Package Manager – pacchetti scaricati"),
            what: L("Copie dei pacchetti Swift usati dai progetti (anche da OmniTools)."),
            effect: L("Alla prossima compilazione vengono riscaricati: serve la connessione e qualche minuto in più.")),
        "homebrew": CacheInfo(L("Homebrew – installer già scaricati"),
            what: L("Archivi dei programmi installati con brew, tenuti per reinstallazioni veloci."),
            effect: L("Nessun effetto sui programmi installati. Equivale a «brew cleanup».")),
        "pip": CacheInfo(L("Python (pip) – pacchetti scaricati"),
            what: L("Pacchetti Python già scaricati."), effect: L("Si riscaricano alla prossima installazione.")),
        "com.apple.python": CacheInfo(L("Python di Apple – file compilati"),
            what: L("Versioni precompilate (.pyc) degli script Python."), effect: regenerates),
        "cocoapods": CacheInfo(L("CocoaPods – librerie iOS scaricate"),
            what: L("Librerie scaricate per i progetti iOS (per esempio l'app OmniNeo con Capacitor)."),
            effect: L("Si riscaricano al prossimo «pod install».")),
        "node-gyp": CacheInfo(L("Node.js – intestazioni per moduli nativi"),
            what: L("File di Node usati per compilare moduli nativi."), effect: L("Si riscaricano quando servono.")),
        "yarn": CacheInfo(L("Yarn – pacchetti scaricati"), what: L("Pacchetti JavaScript scaricati da Yarn."),
            effect: L("Si riscaricano alla prossima installazione.")),
        "pnpm": CacheInfo(L("pnpm – pacchetti scaricati"), what: L("Pacchetti JavaScript scaricati da pnpm."),
            effect: L("Si riscaricano alla prossima installazione.")),
        "go-build": CacheInfo(L("Go – compilazioni"), what: L("Risultati intermedi del compilatore Go."), effect: regenerates),
        "ms-playwright": CacheInfo(L("Playwright – browser per i test automatici"),
            what: L("I browser (Chromium, Firefox, WebKit) installati da Playwright. Non è una vera cache."),
            effect: L("Se usi Playwright dovrai reinstallarli con «npx playwright install». Se non lo usi più, puoi eliminarli."),
            risk: .review),
        "codex": CacheInfo(L("Codex – cache"), what: L("File temporanei dello strumento Codex."),
            effect: L("Si ricreano al prossimo uso.")),
        "jetbrains": CacheInfo(L("JetBrains – indici dei progetti"),
            what: L("Indici costruiti da IntelliJ, PyCharm, Android Studio…"),
            effect: L("Alla prossima apertura l'IDE re-indicizza i progetti, anche per diversi minuti."), risk: .review),
        "com.apple.dt.xcode": CacheInfo(L("Xcode – cache"), what: L("File temporanei di Xcode."),
            effect: regenerates + " " + L("Chiudi Xcode prima di pulire."), apps: ["com.apple.dt.Xcode"]),

        // App comuni
        "com.anthropic.claudefordesktop.shipit": CacheInfo(L("App Claude – aggiornamenti già installati"),
            what: L("Pacchetti di aggiornamento dell'app Claude scaricati in passato."),
            effect: L("Nessun effetto: l'aggiornamento è già installato.")),
        "com.microsoft.vscode.shipit": CacheInfo(L("VS Code – aggiornamenti già installati"),
            what: L("Pacchetti di aggiornamento già installati."), effect: L("Nessun effetto.")),
        "com.spotify.client": CacheInfo(L("Spotify – brani in cache"),
            what: L("Brani ascoltati di recente e, talvolta, quelli scaricati per l'ascolto offline."),
            effect: L("I brani scaricati per l'offline potrebbero dover essere riscaricati."), risk: .review,
            apps: ["com.spotify.client"]),
        "com.tinyspeck.slackmacgap": CacheInfo(L("Slack – cache"), what: L("Immagini e file visti in Slack."),
            effect: regenerates, apps: ["com.tinyspeck.slackmacgap"]),
        "us.zoom.xos": CacheInfo(L("Zoom – cache"), what: L("File temporanei di Zoom."), effect: regenerates, apps: ["us.zoom.xos"]),
        "adobe": CacheInfo(L("Adobe – cache multimediale"),
            what: L("Anteprime e cache multimediali di Photoshop, Premiere, Lightroom…"),
            effect: L("Si ricreano, ma l'app può essere lenta per un po'."), risk: .review),

        // macOS
        "geoservices": CacheInfo(L("Mappe di Apple – riquadri della mappa"),
            what: L("Pezzi di mappa già scaricati da Mappe e dalle app che mostrano mappe."), effect: L("Si riscaricano quando apri una mappa.")),
        "com.apple.e5rt.e5bundlecache": CacheInfo(L("Apple Intelligence – modelli preparati"),
            what: L("Versioni ottimizzate dei modelli di Apple Intelligence per questo Mac."),
            effect: L("macOS le ricrea in background: per un po' qualche funzione può essere più lenta.")),
        "com.apple.parsecd": CacheInfo(L("Spotlight e Siri – suggerimenti"),
            what: L("Suggerimenti scaricati per Spotlight, Safari e Siri."), effect: regenerates),
        "com.apple.helpd": CacheInfo(L("Aiuto di macOS"), what: L("Pagine di aiuto già scaricate."), effect: regenerates),
        "com.apple.tipsd": CacheInfo(L("App Suggerimenti"), what: L("Contenuti dell'app Suggerimenti."), effect: regenerates),
        "com.apple.tv": CacheInfo(L("App TV – copertine e anteprime"), what: L("Copertine e dati del catalogo."),
            effect: L("I film scaricati per l'offline NON stanno qui."), apps: ["com.apple.TV"]),
        "com.apple.games": CacheInfo(L("App Giochi"), what: L("Copertine e dati di Apple Games."), effect: regenerates),
        "com.apple.visualintelligencecore": CacheInfo(L("Intelligenza visiva di Apple"),
            what: L("Dati per riconoscere oggetti e testo nelle immagini."), effect: regenerates),
        "com.apple.nsurlsessiond": CacheInfo(L("Download in corso di sistema"),
            what: L("Download in background di macOS e delle app (anche quelli non ancora finiti)."),
            effect: L("Un download in corso ripartirebbe da capo."), risk: .review),

        // Da non toccare mai: sincronizzazione di iCloud e simili.
        "com.apple.bird": CacheInfo(L("iCloud Drive"), what: L("Stato della sincronizzazione di iCloud Drive."),
            effect: L("Non va toccato."), neverPropose: true),
        "cloudkit": CacheInfo(L("iCloud (CloudKit)"), what: L("Dati di sincronizzazione delle app con iCloud."),
            effect: L("Non va toccato."), neverPropose: true),
        "com.apple.cloudkit": CacheInfo(L("iCloud (CloudKit)"), what: L("Dati di sincronizzazione delle app con iCloud."),
            effect: L("Non va toccato."), neverPropose: true),
        "familycircle": CacheInfo(L("In famiglia"), what: L("Dati di Condivisione in famiglia."), effect: L("Non va toccato."), neverPropose: true),
    ]

    /// true per gli elementi di sistema che non vanno mai proposti (iCloud, In famiglia…).
    public static func isNeverPropose(_ name: String) -> Bool {
        let key = name.lowercased()
        return known.contains { $0.value.neverPropose && (key == $0.key || key.hasPrefix($0.key + ".")) }
    }

    /// Spiega una voce trovata dalla pulizia.
    public static func info(for item: DiskItem, category: CleanupCategory,
                            appName: (String) -> String? = { _ in nil }) -> CacheInfo {
        let name = item.url.lastPathComponent
        let key = name.lowercased()

        switch category.id {
        case "user-caches":
            if let k = known[key] { return k }
            if key.hasPrefix("com.apple.") {
                let service = String(name.dropFirst("com.apple.".count))
                return CacheInfo(L("macOS – cache di «\(service)»"),
                                 what: L("Cache di un servizio di sistema di Apple."), effect: L("macOS la ricrea da solo."))
            }
            if key.contains("."), let app = appName(name) {
                return CacheInfo(L("\(app) – cache"), what: L("File temporanei dell'app \(app)."),
                                 effect: regenerates + " " + L("Meglio chiudere \(app) prima di pulire."), apps: [name])
            }
            return CacheInfo(name, what: L("Cache di un'app o di un programma (cartella «\(name)»)."), effect: regenerates)

        case "user-logs":
            return CacheInfo(L("Log – \(name)"), what: L("Registri di funzionamento e rapporti di arresto anomalo."),
                             effect: L("Servono solo per diagnosticare problemi passati. Nessun effetto sulle app."))

        case "xcode-derived":
            let project = name.split(separator: "-").dropLast().joined(separator: "-")
            let projectName = project.isEmpty ? name : project
            return CacheInfo(L("Progetto «\(projectName)» – compilazioni di Xcode"),
                             what: L("Risultati intermedi della compilazione e indici del progetto."),
                             effect: L("La prossima build del progetto sarà più lunga. Chiudi Xcode prima di pulire."),
                             apps: ["com.apple.dt.Xcode"])

        case "xcode-devicesupport":
            return CacheInfo(L("Supporto per iPhone/iPad «\(name)»"),
                             what: L("Simboli di debug copiati da un iPhone o iPad collegato in passato con questa versione di iOS."),
                             effect: L("Se ricolleghi un dispositivo con questa versione, Xcode li ricopia (qualche minuto)."),
                             risk: .review)

        case "xcode-apps":
            let info = NSDictionary(contentsOf: item.url.appendingPathComponent("Contents/Info.plist"))
            let v = info?["CFBundleShortVersionString"] as? String ?? "?"
            return CacheInfo("Xcode \(v) (\(name))",
                             what: L("Una copia di Xcode in più rispetto a quella che usi."),
                             effect: L("Se ti serve di nuovo si riscarica da developer.apple.com › Downloads. La versione in uso non è tra queste."),
                             risk: .review)

        case "xcode-archives":
            let info = NSDictionary(contentsOf: item.url.appendingPathComponent("Info.plist"))
            let app = info?["Name"] as? String ?? item.url.deletingPathExtension().lastPathComponent
            let short = (info?["ApplicationProperties"] as? [String: Any])?["CFBundleShortVersionString"] as? String
            let when = item.modified.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? ""
            let title = short.map { L("Archivio di «\(app)» \($0) del \(when)") } ?? L("Archivio di «\(app)» del \(when)")
            return CacheInfo(title,
                             what: L("Build pubblicate o pronte per gli store, con i simboli per leggere i rapporti di arresto."),
                             effect: L("Senza archivio non puoi più decifrare i crash di quella versione pubblicata. Tieni almeno le ultime."),
                             risk: .review)

        case "simulator-caches":
            return CacheInfo(L("Simulatori iOS – \(name)"), what: L("Cache dei simulatori."), effect: regenerates)

        case "gradle":
            return CacheInfo(L("Gradle (Android) – \(name)"),
                             what: L("Librerie e risultati di build per i progetti Android (es. l'app OmniNeo per Play)."),
                             effect: L("La prossima build Android le riscarica: serve la connessione e più tempo."))

        case "npm":
            return CacheInfo(L("npm – \(name)"), what: L("Pacchetti JavaScript già scaricati."),
                             effect: L("Si riscaricano alla prossima installazione."))

        case "installed-installers":
            return CacheInfo(L("Installatore: \(name)"), what: L("Pacchetto d'installazione di un'app che risulta già installata."),
                             effect: L("L'app resta installata. Se un giorno ti serve di nuovo, si riscarica dal sito."), risk: .review)

        case "mail-downloads":
            return CacheInfo(L("Allegati di Mail – \(name)"), what: L("Copia di un allegato aperto da Mail."),
                             effect: L("L'allegato resta nel messaggio: Mail lo ricopia se lo riapri."))

        case "ios-updates":
            return CacheInfo(L("Aggiornamento iOS – \(name)"), what: L("File di aggiornamento per iPhone o iPad scaricato dal Mac."),
                             effect: L("Si riscarica se ti serve di nuovo."))

        case "ios-backups":
            let info = NSDictionary(contentsOf: item.url.appendingPathComponent("Info.plist"))
            let device = info?["Device Name"] as? String ?? L("dispositivo")
            let when = (info?["Last Backup Date"] as? Date).map { $0.formatted(date: .abbreviated, time: .omitted) } ?? L("data sconosciuta")
            return CacheInfo(L("Backup di «\(device)» del \(when)"),
                             what: L("Copia completa di un iPhone o iPad fatta sul Mac."),
                             effect: L("Toglilo solo se quel dispositivo ha un backup più recente su iCloud o non lo usi più: è l'unica copia di quei dati."),
                             risk: .review)

        case "sandbox-caches":
            let bundle = item.url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
            let app = appName(bundle) ?? bundle
            return CacheInfo(L("\(app) – cache"), what: L("Cache dell'app «isolata» \(app)."),
                             effect: regenerates + " " + L("Meglio chiudere \(app) prima di pulire."), risk: .review, apps: [bundle])

        case "old-downloads":
            return CacheInfo(name, what: L("Elemento della cartella Download non aperto né modificato da oltre 90 giorni."),
                             effect: L("Controllalo: potrebbe essere un documento che ti serve."), risk: .review)

        default:
            return CacheInfo(name, what: category.detail, effect: regenerates, risk: category.risk)
        }
    }
}
