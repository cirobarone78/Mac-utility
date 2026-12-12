import SwiftUI
import AppKit
import UtilityCore

/// Nome e colori di OmniNeo (stessi valori di site.css / site-refresh.css).
/// Ogni colore ha la variante scura e quella chiara e segue il tema del Mac.
enum Brand {
    static let name = "OmniTools"

    /// Teal OmniNeo: #2dd4c8 su scuro, #0f766e su chiaro.
    static let accent = Color(dark: 0x2DD4C8, light: 0x0F766E)
    /// Sfondo: blu notte #04070f su scuro, «cool-paper» #eef2f6 su chiaro.
    static let background = Color(dark: 0x04070F, light: 0xEEF2F6)
    /// Riquadri: #0c1628 su scuro, bianco su chiaro.
    static let card = Color(dark: 0x0C1628, light: 0xFFFFFF)
}

extension Color {
    init(dark: UInt32, light: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                           green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

enum Module: String, CaseIterable, Identifiable {
    case dashboard, space, cleanup, duplicates, photos, whatsapp, system, startup, security, organize, assistant, doctor, rename, history, rules
    case uninstall, updates, privacy, backup, virustotal, breaches, phishing
    case network, battery, mediaWatch, vault, maintenance, devtools
    case smartCare, spaceMap, sysMaintenance, extensions, cloudSpace, exposure, guardian, phone, automations
    case disks, mailAttachments, thermal, freeMemory
    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard: "Panoramica"
        case .space: "Analisi spazio"
        case .cleanup: "Pulizia disco"
        case .duplicates: "Duplicati"
        case .photos: "Foto e cloud"
        case .whatsapp: "WhatsApp"
        case .system: "Stato del sistema"
        case .startup: "Avvio e sfondo"
        case .organize: "Riordina cartelle"
        case .assistant: "Assistente AI"
        case .doctor: "Medico del Mac"
        case .rename: "Rinomina intelligente"
        case .security: "Controllo sicurezza"
        case .history: "Cronologia"
        case .rules: "Regole di sicurezza"
        case .uninstall: "Disinstalla app"
        case .updates: "Aggiornamenti"
        case .privacy: "Privacy"
        case .backup: "Backup"
        case .virustotal: "Controlla un file sospetto"
        case .breaches: "Password e email rubate"
        case .phishing: "Link e messaggi sospetti"
        case .network: "Rete e Wi-Fi"
        case .battery: "Batteria"
        case .mediaWatch: "Fotocamera e microfono"
        case .vault: "Cassaforte"
        case .maintenance: "Controllo periodico"
        case .devtools: "Strumenti di sviluppo"
        case .smartCare: "Pulizia intelligente"
        case .spaceMap: "Mappa dello spazio"
        case .sysMaintenance: "Manutenzione di sistema"
        case .extensions: "Estensioni"
        case .cloudSpace: "Spazio nel cloud"
        case .exposure: "Dati personali esposti"
        case .guardian: "Sorveglianza"
        case .phone: "iPhone e iPad"
        case .automations: "Regole automatiche"
        case .disks: "Dischi esterni"
        case .mailAttachments: "Allegati di Mail e Messaggi"
        case .thermal: "Temperatura e ventole"
        case .freeMemory: "Libera memoria"
        }
    }

    var icon: String {
        switch self {
        case .dashboard: "gauge.with.dots.needle.67percent"
        case .space: "chart.pie"
        case .cleanup: "sparkles"
        case .duplicates: "doc.on.doc"
        case .photos: "photo.on.rectangle.angled"
        case .whatsapp: "bubble.left.and.bubble.right"
        case .system: "cpu"
        case .startup: "power"
        case .organize: "folder.badge.gearshape"
        case .assistant: "brain"
        case .doctor: "stethoscope"
        case .rename: "character.cursor.ibeam"
        case .security: "checkmark.shield"
        case .history: "clock.arrow.circlepath"
        case .rules: "lock.shield"
        case .uninstall: "trash.square"
        case .updates: "arrow.down.app"
        case .privacy: "hand.raised"
        case .backup: "externaldrive.badge.timemachine"
        case .virustotal: "magnifyingglass.circle"
        case .breaches: "person.badge.key"
        case .phishing: "envelope.badge.shield.half.filled"
        case .network: "wifi"
        case .battery: "battery.75percent"
        case .mediaWatch: "web.camera"
        case .vault: "lock.rectangle.stack"
        case .maintenance: "calendar.badge.clock"
        case .devtools: "hammer"
        case .smartCare: "wand.and.stars"
        case .spaceMap: "chart.pie.fill"
        case .sysMaintenance: "wrench.and.screwdriver"
        case .extensions: "puzzlepiece.extension"
        case .cloudSpace: "icloud.and.arrow.down"
        case .exposure: "eye.trianglebadge.exclamationmark"
        case .guardian: "binoculars"
        case .phone: "iphone.and.arrow.forward"
        case .automations: "gearshape.arrow.triangle.2.circlepath"
        case .disks: "externaldrive"
        case .mailAttachments: "paperclip"
        case .thermal: "thermometer.medium"
        case .freeMemory: "memorychip"
        }
    }
}

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()
    @Published var policy: SafetyPolicy = SafetyPolicy.load()
    @Published var selection: Module? = .dashboard

    func savePolicy() { try? policy.save() }
}

/// Ripristina un'operazione dalla Cronologia.
enum Restore {
    /// Messaggio per l'utente, oppure nil se l'operazione non esiste più o è già stata ripristinata.
    static func run(_ id: String) -> String? {
        guard let record = OperationLog.list().first(where: { $0.id == id }), !record.restored else { return nil }
        return OperationLog.restore(record).message
    }
}

enum Finder {
    static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static func chooseFolder(start: URL? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = start
        panel.prompt = "Scegli"
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Scelta di uno o più file (anche app).
    static func chooseFiles() -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = "Controlla"
        return panel.runModal() == .OK ? panel.urls : []
    }

    static func open(_ link: String) {
        if let url = URL(string: link) { NSWorkspace.shared.open(url) }
    }

    static let fullDiskAccessSettings = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
    /// Come concedere l'Accesso completo al disco (frase comune agli avvisi delle schermate).
    static let fullDiskAccessSteps = "Apri Impostazioni di Sistema › Privacy e sicurezza › Accesso completo al disco, attiva OmniTools (o aggiungilo con +), poi chiudi e riapri OmniTools."

    /// Accorcia il percorso sostituendo la home con "~".
    static func short(_ url: URL) -> String {
        let home = NSHomeDirectory()
        return url.path.hasPrefix(home) ? "~" + String(url.path.dropFirst(home.count)) : url.path
    }
}

/// Spostamenti nel Cestino fuori dal thread principale: con cartelle grandi (o con il controllo
/// del contenuto) possono richiedere secondi, e l'interfaccia non deve bloccarsi.
enum Trash {
    nonisolated static func move(_ items: [DiskItem], policy: SafetyPolicy, kind: String) async -> SafeRemover.Report {
        SafeRemover(policy: policy).moveToTrash(items, kind: kind)
    }
}

/// I modelli delle schermate vivono qui, non dentro le viste: così un'analisi lunga
/// (duplicati, strumenti di sviluppo, sicurezza…) non si perde cambiando voce nella barra laterale.
@MainActor
final class ModelStore {
    static let shared = ModelStore()
    lazy var assistant = AssistantModel()
    lazy var backup = BackupModel()
    lazy var battery = BatteryModel()
    lazy var breaches = BreachesModel()
    lazy var phishing = PhishingModel()
    lazy var cleanup = CleanupModel()
    lazy var devtools = DevToolsModel()
    lazy var doctor = DoctorModel()
    lazy var duplicates = DuplicatesModel()
    lazy var network = NetworkModel()
    lazy var organize = OrganizeModel()
    lazy var photoLibrary = PhotoLibraryModel()
    lazy var photos = PhotosModel()
    lazy var privacy = PrivacyModel()
    lazy var rename = RenameModel()
    lazy var security = SecurityModel()
    lazy var space = SpaceModel()
    lazy var uninstall = UninstallModel()
    lazy var updates = UpdatesModel()
    lazy var vault = VaultModel()
    lazy var virustotal = VirusTotalModel()
    lazy var whatsapp = WhatsAppModel()
    lazy var mailAttachments = MailAttachmentsModel()
    lazy var phone = PhoneModel()
    lazy var automations = AutomationsModel()
    lazy var smartCare = SmartCareModel()
    lazy var spaceMap = SpaceMapModel()
    lazy var sysMaintenance = SystemMaintenanceModel()
    lazy var disks = DisksModel()
}

/// Le sezioni della barra laterale. Regole di sicurezza e Cronologia sono anche nelle Impostazioni (⌘,).
struct SidebarSection: Identifiable {
    let title: String
    let modules: [Module]
    var id: String { title }

    static let all: [SidebarSection] = [
        SidebarSection(title: "Panoramica", modules: [.dashboard, .smartCare, .maintenance, .doctor]),
        SidebarSection(title: "Spazio", modules: [.space, .spaceMap, .disks, .cleanup, .devtools, .duplicates, .photos, .cloudSpace,
                                                  .whatsapp, .mailAttachments, .phone, .organize, .automations]),
        SidebarSection(title: "App", modules: [.uninstall, .updates, .startup, .extensions]),
        SidebarSection(title: "Prestazioni", modules: [.system, .freeMemory, .thermal, .battery, .network, .sysMaintenance]),
        SidebarSection(title: "Protezione", modules: [.security, .guardian, .virustotal, .phishing, .breaches, .privacy, .mediaWatch, .exposure,
                                                      .vault, .backup]),
        SidebarSection(title: "Assistente AI", modules: [.assistant, .rename]),
        SidebarSection(title: "Cronologia e regole", modules: [.history, .rules]),
    ]
}
