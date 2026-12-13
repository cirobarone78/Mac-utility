import SwiftUI

/// I 7 gruppi della barra laterale. Dentro ogni gruppo si sceglie la funzione dai riquadri.
/// La Panoramica (.dashboard) non sta in nessun gruppo: è la voce Home in cima.
/// I rawValue, i titoli e le icone di Module non cambiano: deep link e Comandi Rapidi restano validi.
struct SidebarGroup: Identifiable {
    enum ID: String, CaseIterable { case care, storage, apps, performance, protection, ai, records }

    let id: ID
    /// Moduli nell'ordine di visualizzazione.
    let modules: [Module]

    var title: String {
        switch id {
        case .care: L("Pulizia e salute")
        case .storage: L("Spazio")
        case .apps: L("Applicazioni")
        case .performance: L("Prestazioni")
        case .protection: L("Protezione")
        case .ai: L("Assistente AI")
        case .records: L("Cronologia e regole")
        }
    }

    /// Descrizione di una riga del gruppo.
    var blurb: String {
        switch id {
        case .care: L("Pulizia intelligente, spazio da liberare e controlli periodici.")
        case .storage: L("Cosa occupa il disco e come fare ordine.")
        case .apps: L("Installa, aggiorna, disinstalla e controlla cosa parte da solo.")
        case .performance: L("Velocità, memoria, temperatura e batteria.")
        case .protection: L("Le difese del Mac, le truffe e i tuoi dati.")
        case .ai: L("Fai una domanda e lascia fare all'assistente.")
        case .records: L("Quello che l'app ha fatto e le sue regole di sicurezza.")
        }
    }

    var icon: String {
        switch id {
        case .care: "sparkles"
        case .storage: "internaldrive"
        case .apps: "square.grid.2x2"
        case .performance: "speedometer"
        case .protection: "shield.lefthalf.filled"
        case .ai: "brain.head.profile"
        case .records: "clock.arrow.circlepath"
        }
    }

    var color: Color {
        switch id {
        case .care: .dsTeal
        case .storage: .dsBlue
        case .apps: .dsIndigo
        case .performance: .dsOrange
        case .protection: .dsGreen
        case .ai: .dsPurple
        case .records: .dsSlate
        }
    }

    /// Il gruppo con questo identificatore (tutti gli ID hanno un gruppo: vedi `all`).
    init(_ id: ID) {
        self = SidebarGroup.all.first { $0.id == id } ?? SidebarGroup(id: id, modules: [])
    }

    private init(id: ID, modules: [Module]) {
        self.id = id
        self.modules = modules
    }

    static let all: [SidebarGroup] = {
        let groups = [
            SidebarGroup(id: .care, modules: [.smartCare, .cleanup, .duplicates, .devtools, .maintenance, .doctor]),
            SidebarGroup(id: .storage, modules: [.space, .spaceMap, .disks, .photos, .cloudSpace, .whatsapp,
                                                 .mailAttachments, .phone, .organize, .automations]),
            SidebarGroup(id: .apps, modules: [.uninstall, .updates, .startup, .extensions]),
            SidebarGroup(id: .performance, modules: [.system, .freeMemory, .thermal, .battery, .network, .sysMaintenance]),
            SidebarGroup(id: .protection, modules: [.security, .guardian, .virustotal, .phishing, .breaches, .privacy,
                                                    .mediaWatch, .exposure, .vault, .backup]),
            SidebarGroup(id: .ai, modules: [.assistant, .rename]),
            SidebarGroup(id: .records, modules: [.history, .rules]),
        ]
        assertConsistent(groups)
        return groups
    }()

    /// Controllo di coerenza (solo in DEBUG): ogni modulo tranne la Panoramica sta in un solo gruppo,
    /// e gli elenchi qui sopra coincidono con Module.group.
    private static func assertConsistent(_ groups: [SidebarGroup]) {
        let listed = groups.flatMap(\.modules)
        assert(Set(groups.map(\.id)) == Set(ID.allCases), "Ogni SidebarGroup.ID deve avere un gruppo")
        assert(listed.count == Set(listed).count, "Un modulo compare in più di un gruppo")
        assert(Set(listed).union([.dashboard]) == Set(Module.allCases), "Moduli non assegnati a nessun gruppo")
        for g in groups {
            for m in g.modules {
                assert(m.group == g.id, "Module.group non coincide con SidebarGroup.all per \(m.rawValue)")
            }
        }
    }
}

extension Module {
    /// Gruppo di appartenenza. Switch ESAUSTIVO senza default: aggiungere un Module
    /// senza assegnarlo a un gruppo deve essere un errore di compilazione.
    var group: SidebarGroup.ID? {
        switch self {
        case .dashboard: nil
        case .smartCare, .cleanup, .duplicates, .devtools, .maintenance, .doctor: .care
        case .space, .spaceMap, .disks, .photos, .cloudSpace, .whatsapp, .mailAttachments, .phone, .organize, .automations: .storage
        case .uninstall, .updates, .startup, .extensions: .apps
        case .system, .freeMemory, .thermal, .battery, .network, .sysMaintenance: .performance
        case .security, .guardian, .virustotal, .phishing, .breaches, .privacy, .mediaWatch, .exposure, .vault, .backup: .protection
        case .assistant, .rename: .ai
        case .history, .rules: .records
        }
    }

    /// Descrizione di una riga per il riquadro del modulo.
    var blurb: String {
        switch self {
        case .dashboard: L("Lo stato del tuo Mac a colpo d'occhio")
        case .smartCare: L("Un solo controllo per spazio, protezione e prestazioni.")
        case .cleanup: L("Togli cache, log e avanzi inutili in sicurezza.")
        case .duplicates: L("Trova i file doppi e tieni solo una copia.")
        case .devtools: L("Libera lo spazio occupato dagli strumenti di sviluppo.")
        case .maintenance: L("Il controllo periodico automatico del Mac.")
        case .doctor: L("Una visita completa quando qualcosa non va.")
        case .space: L("Guarda cosa occupa il disco, cartella per cartella.")
        case .spaceMap: L("La mappa colorata dello spazio occupato.")
        case .disks: L("Controlla e libera i dischi esterni collegati.")
        case .photos: L("Doppioni e spazio della libreria di Foto.")
        case .cloudSpace: L("Sposta nel cloud i file che usi poco.")
        case .whatsapp: L("Fai spazio tra foto e video di WhatsApp.")
        case .mailAttachments: L("Gli allegati salvati da Mail e Messaggi.")
        case .phone: L("Fai spazio quando colleghi iPhone o iPad.")
        case .organize: L("Rimetti in ordine le cartelle piene di file.")
        case .automations: L("Regole che tengono in ordine da sole.")
        case .uninstall: L("Elimina un'app con tutti i suoi file.")
        case .updates: L("Le app con una versione più recente.")
        case .startup: L("Cosa parte da solo all'accensione.")
        case .extensions: L("Le estensioni installate dalle app.")
        case .system: L("Processore, memoria, disco e rete in tempo reale.")
        case .freeMemory: L("Chiudi il superfluo e libera la memoria.")
        case .thermal: L("Temperature e ventole del Mac.")
        case .battery: L("Salute e consumi della batteria.")
        case .network: L("La qualità della rete e del Wi-Fi.")
        case .sysMaintenance: L("Le pulizie di sistema di macOS.")
        case .security: L("Un controllo completo delle difese del Mac.")
        case .guardian: L("Avvisa se qualcosa cambia nelle cartelle importanti.")
        case .virustotal: L("Controlla un file che non ti convince.")
        case .phishing: L("Riconosci link e messaggi di truffa.")
        case .breaches: L("Scopri se le tue password sono finite in rete.")
        case .privacy: L("Cancella le tracce di navigazione e d'uso.")
        case .mediaWatch: L("Chi usa fotocamera e microfono.")
        case .exposure: L("I dati personali sparsi nei tuoi file.")
        case .vault: L("File riservati chiusi a chiave.")
        case .backup: L("Quando è stato fatto l'ultimo backup.")
        case .assistant: L("Fai una domanda, l'assistente ti guida.")
        case .rename: L("Rinomina tanti file con un colpo solo.")
        case .history: L("Tutto quello che l'app ha fatto, con ripristino.")
        case .rules: L("Le regole di sicurezza delle pulizie.")
        }
    }
}
