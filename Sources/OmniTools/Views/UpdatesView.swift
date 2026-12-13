import SwiftUI
import AppKit
import UtilityCore

@MainActor
final class UpdatesModel: ObservableObject {
    @Published var report: UpdateReport?
    @Published var brew: [AppUpdate] = []
    @Published var system: [AppUpdate]?
    @Published var running = false
    @Published var checkingSystem = false
    @Published var status = ""
    @Published var copied: String?

    let hasBrew = UpdateChecker.brewPrefix != nil

    func run() {
        running = true
        status = L("Leggo le app installate…")
        let box = WeakRef(self)
        Task {
            let apps = await Self.apps()
            report = await UpdateChecker.check(apps: apps) { msg in Task { @MainActor in box.value?.status = msg } }
            if hasBrew {
                status = L("Controllo Homebrew…")
                brew = await Self.brewUpdates()
            }
            running = false
        }
    }

    nonisolated static func apps() async -> [InstalledApp] { AppUninstaller.installedApps(withSizes: false) }
    nonisolated static func brewUpdates() async -> [AppUpdate] { await UpdateChecker.homebrew() }
    nonisolated static func systemUpdates() async -> [AppUpdate] { UpdateChecker.macOS() }

    func checkSystem() {
        checkingSystem = true
        Task {
            system = await Self.systemUpdates()
            checkingSystem = false
        }
    }

    /// Aggiornamento in corso: id dell'aggiornamento → messaggio da mostrare.
    @Published var installing: [String: String] = [:]
    /// Esito dell'ultimo aggiornamento per app: id → messaggio (riuscito o errore).
    @Published var outcome: [String: (ok: Bool, text: String)] = [:]

    func install(_ u: AppUpdate) {
        guard let app = u.appURL, let download = u.download, installing[u.id] == nil else { return }
        // Un'app aperta non si può sostituire bene: si chiede di chiuderla prima.
        if let bundle = Bundle(url: app)?.bundleIdentifier,
           !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty {
            outcome[u.id] = (false, L("\(u.name) è aperta: chiudila e premi di nuovo «Aggiorna»."))
            return
        }
        outcome[u.id] = nil
        installing[u.id] = L("Preparo…")
        let box = WeakRef(self), id = u.id
        Task {
            do {
                let version = try await AppUpdater.update(installed: app, download: download) { msg in
                    Task { @MainActor in if box.value?.installing[id] != nil { box.value?.installing[id] = msg } }
                }
                installing[id] = nil
                outcome[id] = (true, L("Aggiornata alla \(version). La versione vecchia è nel Cestino."))
            } catch {
                installing[id] = nil
                outcome[id] = (false, error.localizedDescription)
            }
        }
    }

    /// Errore nell'aprire il Terminale per «brew upgrade» (nil = nessun errore).
    @Published var brewUpgradeError: String?

    /// Apre il Terminale con «brew upgrade» già avviato. Usa il percorso completo di brew
    /// (funziona anche senza PATH) tramite un file .command temporaneo: niente AppleScript,
    /// quindi nessun permesso di automazione da chiedere.
    func upgradeBrewInTerminal() {
        brewUpgradeError = nil
        guard let prefix = UpdateChecker.brewPrefix else {
            brewUpgradeError = L("Homebrew non trovato su questo Mac.")
            return
        }
        let brew = (prefix as NSString).appendingPathComponent("bin/brew")
        // Virgolette singole per la shell: un apostrofo nel percorso diventa '\''.
        let quoted = "'" + brew.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let script = "#!/bin/zsh\n\(quoted) upgrade\n"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("omnitools-brew-upgrade-\(UUID().uuidString).command")
        do {
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            if !NSWorkspace.shared.open(url) {
                brewUpgradeError = L("Non riesco ad aprire il Terminale.")
            }
        } catch {
            brewUpgradeError = L("Non riesco ad aprire il Terminale.")
        }
    }

    func copy(_ command: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        copied = command
    }
}

struct UpdatesView: View {
    @ObservedObject private var model = ModelStore.shared.updates
    @State private var confirm: AppUpdate?
    @State private var showBrew = false
    @State private var confirmBrewUpgrade = false

    var body: some View {
        ModulePage(.updates,
                   subtitle: L("Le app non aggiornate sono la porta d'ingresso più usata dai malware. Qui vedi quali sono indietro.")) {
            Button(model.report == nil ? L("Controlla gli aggiornamenti") : L("Controlla di nuovo")) { model.run() }
                .buttonStyle(.borderedProminent).disabled(model.running)
            Button("Aggiornamenti di macOS") { model.checkSystem() }.disabled(model.checkingSystem)
            Spacer()
        } content: {
            if model.running {
                ProgressView(model.status).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.report == nil && model.system == nil && !model.checkingSystem {
                EmptyStateCard(symbol: Module.updates.icon, color: .dsIndigo,
                               title: Text("Premi «Controlla gli aggiornamenti»"),
                               detail: Text("Chiede la versione più recente all'App Store, ai siti delle app e al catalogo di Homebrew. Non installa nulla da solo."),
                               highlights: [
                                   EmptyStateHighlight("bag", title: Text("Dove guarda"),
                                                       text: Text("Chiede la versione più recente all'App Store, ai siti ufficiali delle app e al catalogo di Homebrew.")),
                                   EmptyStateHighlight("hand.raised", title: Text("Decidi tu"),
                                                       text: Text("Non installa nulla da solo: ogni aggiornamento parte solo quando lo scegli tu.")),
                                   EmptyStateHighlight("arrow.uturn.backward", title: Text("Si può annullare"),
                                                       text: Text("La versione precedente va nel Cestino: se la nuova non ti piace, puoi rimetterla."))
                               ],
                               tip: Text("«Aggiornamenti di macOS» controlla anche il sistema, non solo le app.")) {
                    Button("Controlla gli aggiornamenti") { model.run() }
                        .buttonStyle(.borderedProminent).disabled(model.running)
                }
            } else {
                list
            }
        }
        .alert("Aggiornare \(confirm?.name ?? "")?", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
               presenting: confirm) { u in
            Button("Installa l'aggiornamento") { model.install(u) }
            Button("Annulla", role: .cancel) {}
        } message: { u in
            Text("Scarico la versione \(u.available) da \(u.download?.url.host ?? L("il sito ufficiale")). La installo solo se è firmata dallo stesso sviluppatore e approvata da Apple. La versione \(u.installed) va nel Cestino: se la nuova non ti piace, puoi rimetterla.")
        }
    }

    private var list: some View {
        List {
            if model.checkingSystem || model.system != nil {
                Section("macOS") {
                    if model.checkingSystem {
                        HStack { ProgressView().controlSize(.small); Text("Chiedo ad Apple (può volerci un minuto)…") }
                    } else if let sys = model.system, sys.isEmpty {
                        Label("macOS è aggiornato.", systemImage: "checkmark.circle").foregroundStyle(Brand.accent)
                    } else if let sys = model.system {
                        ForEach(sys) { u in
                            HStack {
                                Text(u.name)
                                Spacer()
                                Button("Apri Aggiornamento software") {
                                    Finder.open("x-apple.systempreferences:com.apple.Software-Update-Settings.extension")
                                }
                            }
                        }
                    }
                }
            }
            if let r = model.report {
                Section("App da aggiornare (\(r.updates.count))") {
                    if r.updates.isEmpty {
                        Label("Tutte le app controllate sono aggiornate (\(r.checked) controllate).", systemImage: "checkmark.circle")
                            .foregroundStyle(Brand.accent)
                    }
                    ForEach(r.updates) { u in updateRow(u) }
                }
                if model.hasBrew {
                    Section("Homebrew (\(model.brew.count))") {
                        // Sempre visibile, anche a sezione chiusa: spiega cosa sono questi pacchetti.
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Strumenti tecnici installati con Homebrew (di solito da programmi per sviluppatori). Non sono app che apri tu: se non programmi puoi ignorarli.")
                                .font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if !model.brew.isEmpty {
                                Button("Aggiorna tutto con Homebrew…") { confirmBrewUpgrade = true }
                            }
                            if let err = model.brewUpgradeError {
                                Text(err).font(.caption).foregroundStyle(Color.orange)
                            }
                        }
                        // Chiusa di default: l'elenco dei pacchetti si apre solo se serve.
                        DisclosureGroup("Pacchetti (\(model.brew.count))", isExpanded: $showBrew) {
                            if model.brew.isEmpty {
                                Text("Nessun pacchetto indietro rispetto al catalogo di Homebrew.").foregroundStyle(.secondary)
                            }
                            ForEach(model.brew) { u in updateRow(u) }
                            if let c = model.copied {
                                Text("Copiato: \(c) — incollalo nel Terminale.").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if !r.unknown.isEmpty {
                    Section {
                        DisclosureGroup("Da controllare a mano (\(r.unknown.count))") {
                            Text("Queste app non dicono da dove si aggiornano e non sono nel catalogo. Di solito hanno la voce «Controlla aggiornamenti» nel menu con il loro nome.")
                                .font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            ForEach(r.unknown) { app in
                                ResultRow(title: app.name,
                                          badges: app.version.isEmpty ? [] : [(text: app.version, color: Color.secondary)],
                                          path: app.url.path,
                                          fallbackSymbol: "app.dashed") {
                                    Button("Apri") { NSWorkspace.shared.open(app.url) }
                                        .buttonStyle(.bordered)
                                        .foregroundStyle(.primary)
                                }
                            }
                        }
                    }
                }
                if !r.failed.isEmpty {
                    Section("Non verificabili") {
                        // Solo nomi (niente percorso): più app possono avere lo stesso nome, quindi per indice.
                        ForEach(r.failed.indices, id: \.self) { i in
                            ResultRow(title: r.failed[i], fallbackSymbol: "app.dashed")
                        }
                    }
                }
            }
        }
        .confirmationDialog("Aprire il Terminale e aggiornare tutti i pacchetti Homebrew?",
                            isPresented: $confirmBrewUpgrade, titleVisibility: .visible) {
            Button("Apri il Terminale e aggiorna") { model.upgradeBrewInTerminal() }
            Button("Annulla", role: .cancel) {}
        } message: {
            Text("Si apre l'app Terminale con il comando “brew upgrade” già avviato. Puoi seguire l'avanzamento lì; ci vogliono alcuni minuti.")
        }
    }

    /// Nome della fonte a schermo (il rawValue resta l'identificativo italiano).
    private func sourceTitle(_ s: AppUpdate.Source) -> String { s.title }

    private func updateRow(_ u: AppUpdate) -> some View {
        HStack(spacing: 10) {
            if let app = u.appURL {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 22, height: 22)
            } else {
                Image(systemName: "shippingbox").frame(width: 22)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(u.name)
                Text("\(u.installed) → \(u.available) · \(sourceTitle(u.source))").font(.caption).foregroundStyle(.secondary)
                if let step = model.installing[u.id] {
                    HStack(spacing: 4) { ProgressView().controlSize(.mini); Text(step) }.font(.caption)
                } else if let result = model.outcome[u.id] {
                    Text(result.text).font(.caption)
                        .foregroundStyle(result.ok ? Brand.accent : Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            switch u.source {
            case .appStore:
                if let store = u.storeURL { Button("Apri nell'App Store") { NSWorkspace.shared.open(store) } }
            case .sparkle:
                if let app = u.appURL {
                    Button("Apri l'app") { NSWorkspace.shared.open(app) }
                        .help("L'app propone da sola l'aggiornamento, oppure dal menu con il suo nome › «Controlla aggiornamenti».")
                }
            case .homebrew:
                if let c = u.command { Button("Copia il comando") { model.copy(c) } }
            case .catalog:
                if u.download != nil, model.outcome[u.id]?.ok != true {
                    Button("Installa l'aggiornamento…") { confirm = u }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.installing[u.id] != nil)
                        .help("Scarica la versione nuova dal sito ufficiale, controlla che sia firmata dallo stesso sviluppatore e approvata da Apple, poi sostituisce l'app. La versione vecchia va nel Cestino.")
                }
                if let app = u.appURL {
                    Button("Apri l'app") { NSWorkspace.shared.open(app) }
                        .help("La versione più recente viene dal catalogo pubblico di Homebrew. Apri l'app e cerca «Controlla aggiornamenti» nel menu con il suo nome.")
                }
            case .macOS:
                EmptyView()
            }
        }
    }
}
