#if os(macOS)
import Foundation
import SQLite3

/// Un permesso concesso (o negato) a un'app: fotocamera, microfono, schermo…
public struct PrivacyGrant: Identifiable, Hashable, Sendable {
    public let service: String
    /// Identificativo dell'app (o percorso del programma).
    public let client: String
    public let clientIsPath: Bool
    public let allowed: Bool
    public let modified: Date?
    /// Il permesso sta nel registro di sistema: si revoca solo da Impostazioni.
    public let systemWide: Bool
    /// Solo per «Automazione»: l'app che viene comandata (es. "com.apple.finder").
    public let target: String?
    public var id: String { service + "|" + client + (target.map { "|" + $0 } ?? "") }

    public init(service: String, client: String, clientIsPath: Bool, allowed: Bool, modified: Date?,
                systemWide: Bool, target: String? = nil) {
        self.service = service
        self.client = client
        self.clientIsPath = clientIsPath
        self.allowed = allowed
        self.modified = modified
        self.systemWide = systemWide
        self.target = target
    }

    /// OmniTools stessa: i suoi permessi non si tolgono da qui (smetterebbe di funzionare).
    public var isOmniTools: Bool { client.caseInsensitiveCompare(PrivacyPermissions.ownBundleID) == .orderedSame }

    public var serviceName: String { PrivacyPermissions.names[service]?.name ?? service }
    public var shortService: String { service.replacingOccurrences(of: "kTCCService", with: "") }
}

public enum PrivacyPermissions {
    /// Nome in italiano e voce di Impostazioni › Privacy e sicurezza.
    public static let names: [String: (name: String, pane: String, order: Int)] = [
        "kTCCServiceCamera": (L("Fotocamera"), "Privacy_Camera", 0),
        "kTCCServiceMicrophone": (L("Microfono"), "Privacy_Microphone", 1),
        "kTCCServiceScreenCapture": (L("Registrazione dello schermo"), "Privacy_ScreenCapture", 2),
        "kTCCServiceSystemPolicyAllFiles": (L("Accesso completo al disco"), "Privacy_AllFiles", 3),
        "kTCCServiceAccessibility": (L("Accessibilità (controllo del Mac)"), "Privacy_Accessibility", 4),
        "kTCCServiceListenEvent": (L("Monitoraggio dell'input (tastiera)"), "Privacy_ListenEvent", 5),
        "kTCCServicePostEvent": (L("Controllo di tastiera e mouse"), "Privacy_Accessibility", 6),
        "kTCCServiceAddressBook": (L("Contatti"), "Privacy_Contacts", 7),
        "kTCCServiceCalendar": (L("Calendari"), "Privacy_Calendars", 8),
        "kTCCServiceReminders": (L("Promemoria"), "Privacy_Reminders", 9),
        "kTCCServicePhotos": (L("Foto"), "Privacy_Photos", 10),
        "kTCCServiceAppleEvents": (L("Automazione"), "Privacy_Automation", 11),
        "kTCCServiceSystemPolicyDesktopFolder": (L("Cartella Scrivania"), "Privacy_FilesAndFolders", 12),
        "kTCCServiceSystemPolicyDocumentsFolder": (L("Cartella Documenti"), "Privacy_FilesAndFolders", 13),
        "kTCCServiceSystemPolicyDownloadsFolder": (L("Cartella Download"), "Privacy_FilesAndFolders", 14),
        "kTCCServiceSystemPolicyRemovableVolumes": (L("Dischi rimovibili"), "Privacy_FilesAndFolders", 15),
        "kTCCServiceBluetoothAlways": (L("Bluetooth"), "Privacy_Bluetooth", 16),
        "kTCCServiceSystemPolicyAppBundles": (L("Gestione app"), "Privacy_AppBundles", 17),
        "kTCCServiceSystemPolicyAppData": (L("Dati di altre app"), "Privacy", 18),
        "kTCCServiceSystemPolicyNetworkVolumes": (L("Volumi di rete"), "Privacy_FilesAndFolders", 19),
        "kTCCServiceFileProviderDomain": (L("Provider di file"), "Privacy_FilesAndFolders", 20),
        "kTCCServiceSpeechRecognition": (L("Riconoscimento vocale"), "Privacy_SpeechRecognition", 21),
        "kTCCServiceMediaLibrary": (L("Musica e media"), "Privacy_Media", 22),
        "kTCCServiceDeveloperTool": (L("Strumenti per sviluppatori"), "Privacy_DevTools", 23),
        "kTCCServiceUserTracking": (L("Tracciamento tra app e siti"), "Privacy", 24),
    ]

    /// Identificativo di OmniTools: a sé stessa non toglie i permessi.
    public static let ownBundleID = "app.omnitools.mac"

    /// Permessi che danno accesso a dati molto personali o al controllo del Mac.
    public static let sensitive: Set<String> = [
        "kTCCServiceCamera", "kTCCServiceMicrophone", "kTCCServiceScreenCapture",
        "kTCCServiceSystemPolicyAllFiles", "kTCCServiceAccessibility", "kTCCServiceListenEvent",
    ]

    public struct Result: Sendable {
        public var grants: [PrivacyGrant] = []
        /// Nessun registro leggibile: serve Accesso completo al disco.
        public var needsFullDiskAccess = false
    }

    public static func list(home: String = NSHomeDirectory()) -> Result {
        var r = Result()
        let user = read(home + "/Library/Application Support/com.apple.TCC/TCC.db", systemWide: false)
        let system = read("/Library/Application Support/com.apple.TCC/TCC.db", systemWide: true)
        r.needsFullDiskAccess = user == nil && system == nil
        r.grants = ((user ?? []) + (system ?? []))
            .filter { names[$0.service] != nil }
            .sorted {
                let a = names[$0.service]?.order ?? 99, b = names[$1.service]?.order ?? 99
                return a != b ? a < b : $0.client < $1.client
            }
        return r
    }

    /// Legge un registro dei permessi. Prima in sola lettura normale (vede anche le modifiche
    /// più recenti); se macOS non lo consente, in modalità «immutable» come ripiego.
    static func read(_ path: String, systemWide: Bool) -> [PrivacyGrant]? {
        read(path, systemWide: systemWide, immutable: false) ?? read(path, systemWide: systemWide, immutable: true)
    }

    static func read(_ path: String, systemWide: Bool, immutable: Bool) -> [PrivacyGrant]? {
        var db: OpaquePointer?
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "?#")
        let uri = "file:" + (path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path)
            + (immutable ? "?mode=ro&immutable=1" : "?mode=ro")
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        // La colonna con l'app bersaglio (Automazione) non c'è nelle versioni più vecchie: in quel caso si legge senza.
        var hasTarget = true
        if sqlite3_prepare_v2(db, "SELECT service, client, client_type, auth_value, last_modified, indirect_object_identifier FROM access",
                              -1, &stmt, nil) != SQLITE_OK {
            sqlite3_finalize(stmt)
            stmt = nil
            hasTarget = false
            guard sqlite3_prepare_v2(db, "SELECT service, client, client_type, auth_value, last_modified FROM access",
                                     -1, &stmt, nil) == SQLITE_OK else {
                sqlite3_finalize(stmt)
                return nil
            }
        }
        defer { sqlite3_finalize(stmt) }
        var out: [PrivacyGrant] = []
        var code = sqlite3_step(stmt)
        while code == SQLITE_ROW {
            if let s = sqlite3_column_text(stmt, 0), let c = sqlite3_column_text(stmt, 1) {
                let service = String(cString: s)
                let modified = sqlite3_column_int64(stmt, 4)
                var target: String?
                if hasTarget, service == "kTCCServiceAppleEvents", let t = sqlite3_column_text(stmt, 5) {
                    let value = String(cString: t)
                    if !value.isEmpty && value != "UNUSED" { target = value }
                }
                out.append(PrivacyGrant(service: service, client: String(cString: c),
                                        clientIsPath: sqlite3_column_int(stmt, 2) == 1,
                                        allowed: sqlite3_column_int(stmt, 3) >= 2,
                                        modified: modified > 0 ? Date(timeIntervalSince1970: TimeInterval(modified)) : nil,
                                        systemWide: systemWide, target: target))
            }
            code = sqlite3_step(stmt)
        }
        // Lettura interrotta da un errore (es. file bloccato): meglio riprovare nell'altro modo che mostrare un elenco monco.
        return code == SQLITE_DONE ? out : nil
    }

    /// Toglie il permesso: l'app lo chiederà di nuovo la prossima volta che le serve.
    /// Funziona per i permessi dell'utente; quelli di sistema si tolgono da Impostazioni.
    /// OmniTools non toglie mai i permessi a sé stessa.
    public static func revoke(_ g: PrivacyGrant) -> Bool {
        guard !g.isOmniTools else { return false }
        guard !g.clientIsPath else { return false }
        return Shell.run("/usr/bin/tccutil", ["reset", g.shortService, g.client]).ok
    }

    /// Indirizzo della voce di Impostazioni › Privacy e sicurezza.
    public static func settingsURL(for service: String) -> URL? {
        let pane = names[service]?.pane ?? "Privacy"
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")
    }
}
#endif
