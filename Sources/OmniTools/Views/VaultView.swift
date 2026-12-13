import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers
import UtilityCore

@MainActor
final class VaultModel: ObservableObject {
    @Published var vaults: [VaultInfo] = []
    @Published var message: String?
    @Published var busy = false
    @Published var lastOperationID: String?

    private static let key = VaultSettings.pathsKey

    var paths: [String] {
        get { UserDefaults.standard.stringArray(forKey: Self.key) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: Self.key) }
    }

    func reload() {
        let urls = paths.map { URL(fileURLWithPath: $0) }
        Task { vaults = await Self.status(urls) }
    }

    nonisolated static func status(_ urls: [URL]) async -> [VaultInfo] { Vault.status(urls) }

    func remember(_ url: URL) {
        if !paths.contains(url.path) { paths.append(url.path) }
        reload()
    }

    func forget(_ v: VaultInfo) {
        VaultBiometry.disable(for: v.url)
        paths.removeAll { $0 == v.url.path }
        reload()
    }

    func create(folder: URL, name: String, sizeGB: Int, password: String) {
        busy = true
        Task {
            let result = await Self.make(folder: folder, name: name, sizeGB: sizeGB, password: password)
            switch result {
            case .success(let url):
                remember(url)
                let vaultName = url.deletingPathExtension().lastPathComponent
                message = L("Cassaforte «\(vaultName)» creata. Aprila per metterci i file.")
            case .failure(let e):
                message = e.localizedDescription
            }
            busy = false
        }
    }

    nonisolated static func make(folder: URL, name: String, sizeGB: Int, password: String) async -> Result<URL, Error> {
        Result { try Vault.create(in: folder, name: name, sizeGB: sizeGB, password: password) }
    }

    func open(_ v: VaultInfo, password: String, viaBiometry: Bool = false) {
        busy = true
        Task {
            let r = await Self.attach(v.url, password: password)
            switch r {
            case .success(let mount):
                message = L("Aperta in \(mount). Ricordati di chiuderla quando hai finito.")
                NSWorkspace.shared.open(URL(fileURLWithPath: mount))
                if !viaBiometry, VaultBiometry.canUse, !VaultBiometry.isEnabled(for: v.url), !biometryDeclined(v.url) {
                    biometryOfferPassword = password
                    biometryOffer = v
                }
            case .failure(let e):
                if viaBiometry, let ve = e as? VaultError, case .wrongPassword = ve {
                    // La password della cassaforte è cambiata fuori da OmniTools: quella salvata non vale più.
                    VaultBiometry.disable(for: v.url)
                    message = L("La password salvata per il Touch ID non è più quella giusta: apri con la password e riattiva «Sblocca con Touch ID».")
                } else {
                    message = e.localizedDescription
                }
            }
            busy = false
            reload()
        }
    }

    nonisolated static func attach(_ url: URL, password: String) async -> Result<String, Error> {
        Result { try Vault.open(url, password: password) }
    }

    // MARK: - Sblocca con Touch ID

    /// Proposta «aprila con il Touch ID la prossima volta», mostrata dopo un'apertura con password riuscita.
    @Published var biometryOffer: VaultInfo?
    private var biometryOfferPassword: String?
    private static let declinedKey = "vault.biometryDeclined"

    private func biometryDeclined(_ url: URL) -> Bool {
        (UserDefaults.standard.stringArray(forKey: Self.declinedKey) ?? []).contains(url.path)
    }

    func acceptBiometryOffer() {
        if let v = biometryOffer, let p = biometryOfferPassword {
            message = VaultBiometry.enable(for: v.url, password: p)
                ? L("Fatto: la prossima volta puoi aprire «\(v.name)» con il Touch ID.")
                : L("Non sono riuscito a salvare la password nel Portachiavi.")
        }
        biometryOffer = nil
        biometryOfferPassword = nil
    }

    func declineBiometryOffer() {
        if let v = biometryOffer {
            var list = UserDefaults.standard.stringArray(forKey: Self.declinedKey) ?? []
            if !list.contains(v.url.path) {
                list.append(v.url.path)
                UserDefaults.standard.set(list, forKey: Self.declinedKey)
            }
        }
        biometryOffer = nil
        biometryOfferPassword = nil
    }

    /// Attivazione dal menu: prima si conferma la password (controllata senza montare la cassaforte).
    func enableBiometry(_ v: VaultInfo, password: String) {
        busy = true
        Task {
            if await Self.verify(v.url, password: password) {
                message = VaultBiometry.enable(for: v.url, password: password)
                    ? L("Fatto: la prossima volta puoi aprire «\(v.name)» con il Touch ID.")
                    : L("Non sono riuscito a salvare la password nel Portachiavi.")
            } else {
                message = L("La password non è quella giusta: Touch ID non attivato.")
            }
            busy = false
        }
    }

    nonisolated static func verify(_ url: URL, password: String) async -> Bool {
        Vault.verifyPassword(url, password: password)
    }

    func disableBiometry(_ v: VaultInfo) {
        VaultBiometry.disable(for: v.url)
        message = L("Touch ID disattivato per «\(v.name)»: la password è stata tolta dal Portachiavi.")
    }

    /// Apre col Touch ID; se non riesce (annullato, impronte cambiate…) `fallback`
    /// riporta alla finestra della password.
    func openWithBiometry(_ v: VaultInfo, fallback: @escaping () -> Void) {
        Task {
            if let pwd = await VaultBiometry.readPassword(for: v.url) {
                open(v, password: pwd, viaBiometry: true)
            } else {
                if !VaultBiometry.isEnabled(for: v.url) {
                    message = L("La password salvata per il Touch ID non è più valida (per esempio perché le impronte registrate sono cambiate): apri con la password e riattiva «Sblocca con Touch ID».")
                }
                fallback()
            }
        }
    }

    func close(_ v: VaultInfo) {
        guard let m = v.mountPoint else { return }
        do {
            try Vault.close(m)
            message = L("Cassaforte chiusa: ora il contenuto è illeggibile senza password.")
        } catch {
            message = error.localizedDescription
        }
        reload()
    }

    func moveIn(_ files: [URL], to v: VaultInfo) {
        guard let m = v.mountPoint else { return }
        busy = true
        message = L("Copio e controllo i file…")
        Task {
            // Copia e confronto possono durare: si fanno fuori dal filo principale.
            let r = await Self.transfer(files, mountPoint: m)
            lastOperationID = r.operationID
            var text = r.moved == 1
                ? L("1 elemento copiato nella cassaforte e verificato: l'originale è nel Cestino.")
                : L("\(r.moved) elementi copiati nella cassaforte e verificati: gli originali sono nel Cestino.")
            if r.moved > 0 {
                text += " " + L("Finché non svuoti il Cestino si leggono ancora da lì.")
            }
            if !r.errors.isEmpty { text += " " + L("Problemi:") + " " + r.errors.prefix(3).joined(separator: "; ") }
            message = text
            busy = false
            reload()
        }
    }

    nonisolated static func transfer(_ files: [URL], mountPoint: String) async
        -> (moved: Int, errors: [String], operationID: String?) {
        Vault.moveIn(files, mountPoint: mountPoint)
    }

    func restoreLast() {
        guard let id = lastOperationID else { return }
        message = Restore.run(id)
        lastOperationID = nil
        reload()
    }

    func addExisting() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "sparsebundle") ?? .data, .diskImage]
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = L("Aggiungi")
        if panel.runModal() == .OK, let url = panel.url { remember(url) }
    }
}

struct VaultView: View {
    @ObservedObject private var model = ModelStore.shared.vault
    @State private var creating = false
    @State private var opening: VaultInfo?
    /// Cassaforte per cui si sta attivando «Sblocca con Touch ID» dal menu (chiede la password).
    @State private var enrolling: VaultInfo?
    /// Letto una volta sola: se il Mac non ha il Touch ID, l'opzione non compare proprio.
    @State private var biometryAvailable = VaultBiometry.canUse
    @State private var pendingMove: (files: [URL], vault: VaultInfo)?
    /// File mandati qui da «Dati personali esposti», in attesa di una cassaforte aperta.
    @State private var queued: [URL] = []
    static let pendingKey = "vault.pendingFiles"
    @AppStorage(VaultSettings.minutesKey) private var autoLockMinutes = VaultSettings.defaultMinutes

    /// Quanti dei file trascinati stanno su iCloud Drive o su un altro servizio cloud.
    private var pendingCloudCount: Int {
        (pendingMove?.files ?? []).filter { Vault.isCloudPath($0) }.count
    }

    private func clearQueue() {
        queued = []
        UserDefaults.standard.removeObject(forKey: Self.pendingKey)
    }

    private var moveExplanation: String {
        var text = L("Ogni file viene copiato nella cassaforte e la copia viene controllata; solo dopo l'originale va nel Cestino (non viene cancellato). Finché non svuoti il Cestino si legge ancora da lì. Anche dopo averlo svuotato, l'originale può restare recuperabile da Time Machine e dalle istantanee locali del Mac. «Ripristina» rimette l'originale al suo posto e toglie la copia dalla cassaforte, finché è aperta.")
        if pendingCloudCount > 0 {
            let first = pendingCloudCount == 1
                ? L("Attenzione: 1 file sta in una cartella sincronizzata (iCloud Drive o un altro servizio cloud).")
                : L("Attenzione: \(pendingCloudCount) file stanno in una cartella sincronizzata (iCloud Drive o un altro servizio cloud).")
            text += "\n\n" + first + " " + L("Una copia resta anche sui server del servizio: su iCloud Drive in «Eliminati di recente» per 30 giorni, e gli altri servizi hanno un loro cestino. Per toglierla davvero svuotala da lì.")
        }
        return text
    }

    var body: some View {
        ModulePage(.vault,
                   subtitle: L("Una cartella cifrata con password per i documenti delicati: referti, documenti d'identità, contratti.")) {
            Button("Nuova cassaforte…") { creating = true }.buttonStyle(.borderedProminent)
            Button("Aggiungi una cassaforte esistente…") { model.addExisting() }
            if model.busy { ProgressView().controlSize(.small) }
            Spacer()
            Picker("Chiudi da sola dopo", selection: $autoLockMinutes) {
                Text("5 minuti senza usare il Mac").tag(5)
                Text("15 minuti senza usare il Mac").tag(15)
                Text("30 minuti senza usare il Mac").tag(30)
                Text("1 ora senza usare il Mac").tag(60)
                Text("Mai").tag(0)
            }
            .fixedSize()
            .help("Le cassaforti aperte si chiudono comunque da sole quando il Mac va in stop, quando blocchi lo schermo e quando esci da OmniTools.")
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                if let m = model.message {
                    HStack {
                        Text(m).font(.callout)
                        Spacer()
                        if model.lastOperationID != nil { Button("Ripristina") { model.restoreLast() } }
                    }
                    .padding(10).background(Brand.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    .padding(.horizontal, 20).padding(.bottom, 8)
                }
                if model.vaults.isEmpty {
                    EmptyStateCard(symbol: Module.vault.icon, color: .dsGreen,
                                   title: Text("Nessuna cassaforte"),
                                   detail: Text("È un'immagine disco cifrata AES-256 di macOS: chiusa è illeggibile, aperta funziona come un disco nel Finder. La password non viene salvata da nessuna parte."),
                                   highlights: [
                                       EmptyStateHighlight("lock", title: Text("Come funziona"),
                                                           text: Text("È un'immagine disco cifrata (AES-256) di macOS: chiusa è illeggibile, aperta funziona come un disco nel Finder.")),
                                       EmptyStateHighlight("key", title: Text("Riservatezza"),
                                                           text: Text("La password non viene salvata da nessuna parte: senza, nessuno apre la cassaforte.")),
                                       EmptyStateHighlight("lock.rotation", title: Text("Da sapere"),
                                                           text: Text("Le cassaforti aperte si chiudono da sole: in stop, al blocco dello schermo, all'uscita dall'app o dopo il tempo che scegli."))
                                   ]) {
                        Button("Nuova cassaforte…") { creating = true }.buttonStyle(.borderedProminent)
                    }
                } else {
                    List(model.vaults) { v in vaultRow(v) }
                }
                Text("Le cassaforti aperte si chiudono da sole quando il Mac va in stop, quando blocchi lo schermo e quando esci da OmniTools. Mettere un file nella cassaforte non cancella le vecchie copie: l'originale va nel Cestino e può restare in Time Machine, nelle istantanee locali e, per iCloud Drive, in «Eliminati di recente» per 30 giorni.")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 20).padding(.vertical, 8)
            }
        }
        .safeAreaInset(edge: .top) {
            if !queued.isEmpty {
                HStack {
                    Image(systemName: "tray.and.arrow.down").foregroundStyle(Brand.accent)
                    Text("\(queued.count) file da mettere al sicuro (da «Dati personali esposti»).")
                    Spacer()
                    if let open = model.vaults.first(where: { $0.isOpen }) {
                        Button("Metti in «\(open.name)»") { pendingMove = (queued, open); clearQueue() }
                            .buttonStyle(.borderedProminent)
                    } else {
                        Text("Apri prima una cassaforte.").font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Annulla") { clearQueue() }
                }
                .padding(10).background(Brand.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 20).padding(.top, 4)
            }
        }
        .onAppear {
            VaultAutoLock.shared.start()
            model.reload()
            queued = (UserDefaults.standard.stringArray(forKey: Self.pendingKey) ?? [])
                .map { URL(fileURLWithPath: $0) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
        }
        .onReceive(NotificationCenter.default.publisher(for: VaultSettings.didLock)) { _ in
            model.message = L("Cassaforti chiuse automaticamente.")
            model.reload()
        }
        .sheet(isPresented: $creating) {
            CreateVaultSheet { folder, name, size, password in
                model.create(folder: folder, name: name, sizeGB: size, password: password)
            }
        }
        .sheet(item: $opening) { v in
            PasswordSheet(title: L("Apri «\(v.name)»")) { password in model.open(v, password: password) }
        }
        .sheet(item: $enrolling) { v in
            PasswordSheet(title: L("Conferma la password di «\(v.name)»"), confirm: L("Attiva Touch ID")) { password in
                model.enableBiometry(v, password: password)
            }
        }
        .confirmationDialog("Aprire «\(model.biometryOffer?.name ?? "")» con il Touch ID la prossima volta?",
                            isPresented: Binding(get: { model.biometryOffer != nil },
                                                 set: { if !$0 { model.declineBiometryOffer() } }),
                            titleVisibility: .visible) {
            Button("Sì, usa il Touch ID") { model.acceptBiometryOffer() }
            Button("No, solo la password", role: .cancel) { model.declineBiometryOffer() }
        } message: {
            Text("La password finisce nel Portachiavi di questo Mac (mai su iCloud), leggibile solo da OmniTools e solo dopo un Touch ID riuscito. Se il Touch ID non va o le impronte cambiano, si torna alla password. Puoi ripensarci quando vuoi dal menu «…» della cassaforte.")
        }
        .confirmationDialog("Mettere \(pendingMove?.files.count ?? 0) file nella cassaforte?",
                            isPresented: Binding(get: { pendingMove != nil }, set: { if !$0 { pendingMove = nil } }),
                            titleVisibility: .visible) {
            Button("Copia, verifica e metti l'originale nel Cestino") {
                if let p = pendingMove { model.moveIn(p.files, to: p.vault) }
                pendingMove = nil
            }
        } message: {
            Text(moveExplanation)
        }
    }

    private func vaultRow(_ v: VaultInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: v.isOpen ? "lock.open.fill" : "lock.fill")
                    .font(.title2).foregroundStyle(v.isOpen ? Color.orange : Brand.accent).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(v.name).font(.headline)
                    Text(Finder.short(v.url) + " · " + Bytes.format(v.bytes) + " · " + (v.isOpen ? L("aperta") : L("chiusa")))
                        .font(.caption).foregroundStyle(.secondary)
                    if !v.exists { Text("File non trovato: forse è stato spostato.").font(.caption).foregroundStyle(.orange) }
                }
                Spacer()
                if v.isOpen {
                    Button("Mostra") { if let m = v.mountPoint { NSWorkspace.shared.open(URL(fileURLWithPath: m)) } }
                    Button("Chiudi") { model.close(v) }.buttonStyle(.borderedProminent)
                } else if v.exists {
                    if biometryAvailable && VaultBiometry.isEnabled(for: v.url) {
                        Button {
                            model.openWithBiometry(v) { opening = v }
                        } label: {
                            Label("Apri con Touch ID", systemImage: "touchid")
                        }
                        .buttonStyle(.borderedProminent)
                        Button("Apri…") { opening = v }
                    } else {
                        Button("Apri…") { opening = v }.buttonStyle(.borderedProminent)
                    }
                }
                Menu {
                    Button("Mostra nel Finder") { Finder.reveal(v.url) }
                    if biometryAvailable {
                        if VaultBiometry.isEnabled(for: v.url) {
                            Button("Disattiva «Sblocca con Touch ID»") { model.disableBiometry(v) }
                        } else if v.exists {
                            Button("Attiva «Sblocca con Touch ID»…") { enrolling = v }
                        }
                    }
                    Button("Togli dall'elenco (il file resta)") { model.forget(v) }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize()
            }
            if v.isOpen {
                Text("Trascina qui i file da mettere al sicuro")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(RoundedRectangle(cornerRadius: 8).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5])).foregroundStyle(.secondary))
                    .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                        collect(providers) { urls in if !urls.isEmpty { pendingMove = (urls, v) } }
                        return true
                    }
            }
        }
        .padding(.vertical, 4)
    }

    private func collect(_ providers: [NSItemProvider], done: @escaping ([URL]) -> Void) {
        let group = DispatchGroup()
        let box = URLBox()
        for p in providers {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url { box.append(url) }
                group.leave()
            }
        }
        group.notify(queue: .main) { done(box.urls) }
    }
}

/// Nomi delle impostazioni della cassaforte (fuori dalla classe, così si leggono da qualunque filo).
enum VaultSettings {
    static let minutesKey = "vault.autoLockMinutes"
    static let pathsKey = "vault.paths"
    static let defaultMinutes = 15
    /// Inviata (sul filo principale) dopo una chiusura automatica riuscita, così la vista si aggiorna.
    static let didLock = Notification.Name("OmniTools.vaultDidAutoLock")
}

/// Chiude da sola le cassaforti aperte: quando il Mac va in stop, quando si blocca lo schermo,
/// quando si esce da OmniTools e dopo un po' che nessuno usa il Mac (impostazione «vault.autoLockMinutes»).
@MainActor
final class VaultAutoLock {
    static let shared = VaultAutoLock()

    /// Minuti senza usare il Mac dopo i quali si chiude tutto. 0 = mai.
    static var minutes: Int {
        UserDefaults.standard.object(forKey: VaultSettings.minutesKey) as? Int ?? VaultSettings.defaultMinutes
    }

    private var started = false
    private var tokens: [NSObjectProtocol] = []
    private var timer: Timer?
    /// Per non richiudere a ogni giro mentre il Mac resta inutilizzato.
    private var lockedForThisIdle = false
    private var working = false

    private init() {}

    private var urls: [URL] {
        (UserDefaults.standard.stringArray(forKey: VaultSettings.pathsKey) ?? []).map { URL(fileURLWithPath: $0) }
    }

    /// Si può chiamare più volte (dalla vista o all'avvio dell'app): parte una volta sola.
    func start() {
        guard !started else { return }
        started = true
        // Stop del Mac: si chiude subito, prima che il Mac si addormenti.
        tokens.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { VaultAutoLock.shared.lockNow(force: false) }
            })
        // Uscita dall'app: se un file è ancora aperto si chiude lo stesso (ultima occasione).
        tokens.append(NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { VaultAutoLock.shared.lockNow(force: true) }
            })
        // Schermo bloccato.
        tokens.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { VaultAutoLock.shared.lockInBackground() }
            })
        // Mac inutilizzato: si controlla ogni mezzo minuto da quanto non arrivano tasti o movimenti.
        let t = Timer(timeInterval: 30, repeats: true) { _ in
            MainActor.assumeIsolated { VaultAutoLock.shared.checkIdle() }
        }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func checkIdle() {
        let minutes = Self.minutes
        guard minutes > 0 else { lockedForThisIdle = false; return }
        let anyInput = CGEventType(rawValue: ~0) ?? .null
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        if idle >= Double(minutes) * 60 {
            guard !lockedForThisIdle else { return }
            lockedForThisIdle = true
            lockInBackground()
        } else {
            lockedForThisIdle = false
        }
    }

    /// Chiude tutto subito, aspettando la fine (stop del Mac e uscita dall'app non aspettano).
    func lockNow(force: Bool) {
        let list = urls
        guard !list.isEmpty else { return }
        let r = Vault.closeAll(list, force: force)
        if r.closed > 0 { NotificationCenter.default.post(name: VaultSettings.didLock, object: nil) }
    }

    /// Chiude tutto senza bloccare la finestra. Se un file è ancora aperto in un'altra app
    /// quella cassaforte resta aperta: non si forza, per non perdere modifiche non salvate.
    func lockInBackground() {
        let list = urls
        guard !list.isEmpty, !working else { return }
        working = true
        Task {
            let closed = await Self.closeAll(list)
            working = false
            if closed > 0 { NotificationCenter.default.post(name: VaultSettings.didLock, object: nil) }
        }
    }

    nonisolated private static func closeAll(_ urls: [URL]) async -> Int {
        Vault.closeAll(urls, force: false).closed
    }
}

/// Raccoglie gli URL trascinati (arrivano da thread diversi).
final class URLBox: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [URL] = []
    func append(_ u: URL) { lock.lock(); list.append(u); lock.unlock() }
    var urls: [URL] { lock.lock(); defer { lock.unlock() }; return list }
}

struct PasswordSheet: View {
    let title: String
    var confirm: String = L("Apri")
    let onDone: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            SecureField("Password", text: $password).textFieldStyle(.roundedBorder)
                .onSubmit { submit() }
            HStack {
                Spacer()
                Button("Annulla") { dismiss() }
                Button(confirm) { submit() }.buttonStyle(.borderedProminent).disabled(password.isEmpty)
            }
        }
        .padding(20).frame(width: 360)
    }

    private func submit() {
        guard !password.isEmpty else { return }
        onDone(password)
        password = ""
        dismiss()
    }
}

struct CreateVaultSheet: View {
    let onCreate: (URL, String, Int, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = L("Cassaforte")
    @State private var folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    @State private var size = 10
    @State private var password = ""
    @State private var repeatPassword = ""
    @State private var understood = false

    private var strength: (String, Color) {
        let p = password
        var score = 0
        if p.count >= 10 { score += 1 }
        if p.count >= 14 { score += 1 }
        if p.rangeOfCharacter(from: .decimalDigits) != nil { score += 1 }
        if p.rangeOfCharacter(from: .uppercaseLetters) != nil && p.rangeOfCharacter(from: .lowercaseLetters) != nil { score += 1 }
        if p.rangeOfCharacter(from: CharacterSet.alphanumerics.inverted) != nil { score += 1 }
        switch score {
        case 0...1: return (L("debole"), .red)
        case 2...3: return (L("discreta"), .orange)
        default: return (L("forte"), Brand.accent)
        }
    }

    private var valid: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && password.count >= 8 && password == repeatPassword && understood
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Nuova cassaforte").font(.headline)
            TextField("Nome", text: $name).textFieldStyle(.roundedBorder)
            HStack {
                Text(L("Dove: \(Finder.short(folder))")).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Cambia…") { if let f = Finder.chooseFolder(start: folder) { folder = f } }
            }
            Picker("Dimensione massima", selection: $size) {
                ForEach([1, 5, 10, 25, 50, 100], id: \.self) { Text("\($0) GB").tag($0) }
            }
            Text("Occupa solo lo spazio dei file che ci metti, fino al massimo scelto.").font(.caption).foregroundStyle(.secondary)
            SecureField("Password (almeno 8 caratteri)", text: $password).textFieldStyle(.roundedBorder)
            SecureField("Ripeti la password", text: $repeatPassword).textFieldStyle(.roundedBorder)
            if !password.isEmpty {
                HStack {
                    Text("Robustezza: ") + Text(strength.0).foregroundColor(strength.1).bold()
                    if !repeatPassword.isEmpty && password != repeatPassword {
                        Text("· le password non coincidono").foregroundStyle(.red)
                    }
                }
                .font(.caption)
            }
            Toggle("Ho capito: se perdo la password, i file nella cassaforte sono persi per sempre. OmniTools non la conserva.",
                   isOn: $understood)
                .font(.callout)
            HStack {
                Spacer()
                Button("Annulla") { dismiss() }
                Button("Crea") {
                    onCreate(folder, name, size, password)
                    password = ""
                    repeatPassword = ""
                    dismiss()
                }
                .buttonStyle(.borderedProminent).disabled(!valid)
            }
        }
        .padding(20).frame(width: 440)
    }
}
