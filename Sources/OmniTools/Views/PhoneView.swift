import SwiftUI
import AppKit
import ImageCaptureCore
import UtilityCore

/// iPhone e iPad collegati col cavo: copia foto e video sul Mac o in una cartella del cloud,
/// controlla che la copia sia integra e solo dopo, se lo chiedi, li cancella dal dispositivo.
/// Usa lo stesso sistema dell'app Acquisizione Immagine di Apple.
final class PhoneModel: NSObject, ObservableObject, ICDeviceBrowserDelegate, ICCameraDeviceDelegate {
    @Published var deviceName: String?
    @Published var items: [PhoneItem] = []
    @Published var selected: Set<String> = []
    @Published var status = ""
    @Published var message: String?
    @Published var ready = false
    @Published var locked = false
    @Published var canDelete = false
    @Published var working = false
    @Published var destination: URL?
    @Published var started = false

    private var browser: ICDeviceBrowser?
    private var camera: ICCameraDevice?
    private var files: [String: ICCameraFile] = [:]
    private var cancelRequested = false

    // MARK: - Collegamento

    func start() {
        guard browser == nil else { return }
        started = true
        status = L("Collega l'iPhone o l'iPad con il cavo e sbloccalo…")
        let b = ICDeviceBrowser()
        b.delegate = self
        b.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue: ICDeviceTypeMask.camera.rawValue
                                                   | ICDeviceLocationTypeMask.local.rawValue)!
        browser = b
        b.start()
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        guard camera == nil, let cam = device as? ICCameraDevice else { return }
        camera = cam
        cam.delegate = self
        deviceName = cam.name ?? L("Dispositivo")
        let shownName = deviceName ?? L("il dispositivo")
        status = L("Apro \(shownName)…")
        cam.requestOpenSession()
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        guard device === camera else { return }
        reset(L("Dispositivo scollegato."))
    }

    func didRemove(_ device: ICDevice) {
        guard device === camera else { return }
        reset(L("Dispositivo scollegato."))
    }

    private func reset(_ text: String) {
        camera = nil
        files = [:]
        items = []
        selected = []
        ready = false
        locked = false
        deviceName = nil
        status = text
    }

    func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        if let error {
            let reason = error.localizedDescription
            status = L("Non riesco ad aprire il dispositivo: \(reason)")
            return
        }
        refreshLock()
        if !locked { status = L("Leggo l'elenco di foto e video…") }
    }

    func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {}

    private func refreshLock() {
        locked = camera?.isAccessRestrictedAppleDevice ?? false
        if locked {
            let shownName = deviceName ?? L("il dispositivo")
            status = L("Sblocca \(shownName) e tocca «Autorizza» (o «Consenti») quando te lo chiede.")
        }
    }

    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {
        locked = false
        status = L("Leggo l'elenco di foto e video…")
    }

    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) { refreshLock() }

    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        loadCatalog()
    }

    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {
        if ready { loadCatalog() }
    }

    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {
        if ready { loadCatalog() }
    }

    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {
        canDelete = camera.capabilities.contains(ICDeviceCapability.cameraDeviceCanDeleteOneFile.rawValue)
    }
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}

    private func loadCatalog() {
        guard let cam = camera else { return }
        var map: [String: ICCameraFile] = [:]
        var list: [PhoneItem] = []
        for case let file as ICCameraFile in cam.mediaFiles ?? [] {
            let name = file.name ?? L("senza nome")
            let id = (file.parentFolder?.name ?? "") + "/" + name
            guard map[id] == nil else { continue }
            map[id] = file
            list.append(PhoneItem(id: id, name: name, bytes: Int64(file.fileSize),
                                  date: file.fileCreationDate ?? file.creationDate))
        }
        files = map
        items = list.sorted { $0.bytes > $1.bytes }
        selected = selected.intersection(Set(map.keys))
        canDelete = cam.capabilities.contains(ICDeviceCapability.cameraDeviceCanDeleteOneFile.rawValue)
        ready = true
        locked = false
        status = ""
    }

    // MARK: - Selezione

    var selectedItems: [PhoneItem] { items.filter { selected.contains($0.id) } }
    var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.bytes } }

    func select(_ kind: PhoneItem.Kind?, olderThanMonths months: Int = 0, minBytes: Int64 = 0) {
        let cutoff = months > 0 ? Calendar.current.date(byAdding: .month, value: -months, to: Date()) : nil
        let chosen = items.filter { item in
            (kind == nil || item.kind == kind)
                && item.bytes >= minBytes
                && (cutoff == nil || (item.date.map { $0 < cutoff! } ?? false))
        }
        selected = PhoneMedia.withLivePhotoPartners(Set(chosen.map(\.id)), in: items)
    }

    func toggle(_ item: PhoneItem) {
        if selected.contains(item.id) {
            let stems = Set([item.stem])
            selected.subtract(items.filter { stems.contains($0.stem) }.map(\.id))
        } else {
            selected = PhoneMedia.withLivePhotoPartners(selected.union([item.id]), in: items)
        }
    }

    // MARK: - Copia e cancellazione

    func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L("Usa questa cartella")
        panel.message = L("Dove copiare foto e video? Puoi scegliere una cartella di iCloud Drive, Google Drive, Dropbox o un disco esterno.")
        let icloud = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Mobile Documents/com~apple~CloudDocs")
        panel.directoryURL = FileManager.default.fileExists(atPath: icloud.path) ? icloud
            : URL(fileURLWithPath: NSHomeDirectory() + "/Pictures")
        if panel.runModal() == .OK { destination = panel.url }
    }

    func cancel() { cancelRequested = true }

    /// Copia i file selezionati; se `thenDelete`, cancella dal dispositivo solo quelli copiati e verificati.
    func copySelected(thenDelete: Bool) {
        guard let dest = destination, !selected.isEmpty, !working else { return }
        let device = deviceName ?? "iPhone"
        let root = dest.appendingPathComponent("\(device) - foto e video")
        let todo = selectedItems.compactMap { item in files[item.id].map { (item, $0) } }
        working = true
        cancelRequested = false
        message = nil
        Task { @MainActor in
            var copied: [(PhoneItem, ICCameraFile)] = []
            var failed = 0
            var done: Int64 = 0
            let total = max(todo.reduce(0) { $0 + $1.0.bytes }, 1)
            for (index, pair) in todo.enumerated() {
                if cancelRequested { break }
                let (item, file) = pair
                let current = index + 1
                let percent = "\(Int(done * 100 / total))%"
                status = L("Copio \(current) di \(todo.count) — \(percent)")
                let folder = root.appendingPathComponent(PhoneMedia.folderName(for: item.date))
                if let url = await Self.download(file, into: folder),
                   PhoneMedia.isCompleteCopy(at: url, expectedBytes: item.bytes) {
                    copied.append(pair)
                } else {
                    failed += 1
                }
                done += item.bytes
            }
            let copiedSize = Bytes.format(copied.reduce(0) { $0 + $1.0.bytes })
            let rootPath = root.path
            var text = L("Copiati e verificati \(copied.count) file (\(copiedSize)) in «\(rootPath)».")
            if failed > 0 { text += L(" \(failed) non copiati: restano sul dispositivo.") }
            if cancelRequested { text += L(" Interrotto da te.") }

            if thenDelete, !copied.isEmpty, !cancelRequested {
                status = L("Cancello dal dispositivo i file copiati…")
                let before = Set(files.keys)
                await Self.delete(copied.map(\.1), on: camera)
                loadCatalog()
                let removed = before.subtracting(files.keys).count
                text += L(" Cancellati dal dispositivo: \(removed).")
                if removed < copied.count {
                    text += L(" Alcuni non sono stati cancellati (iOS lo ha impedito): li trovi ancora qui.")
                }
            }
            Journal.append(lines: ["IPHONE\t" + text])
            message = text
            status = ""
            working = false
        }
    }

    /// Scarica un file nella cartella; restituisce dove è stato salvato.
    @MainActor
    static func download(_ file: ICCameraFile, into folder: URL) async -> URL? {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return await withCheckedContinuation { (cont: CheckedContinuation<URL?, Never>) in
            let options: [ICDownloadOption: Any] = [.downloadsDirectoryURL: folder, .overwrite: false]
            _ = file.requestDownload(options: options) { name, error in
                if error == nil, let name {
                    cont.resume(returning: folder.appendingPathComponent(name))
                } else {
                    cont.resume(returning: nil)
                }
            }
        }
    }

    @MainActor
    static func delete(_ files: [ICCameraFile], on camera: ICCameraDevice?) async {
        guard let camera, !files.isEmpty else { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            _ = camera.requestDeleteFiles(files, deleteFailed: { _ in }, completion: { _, _ in
                cont.resume()
            })
        }
        // Lascia al dispositivo il tempo di aggiornare l'elenco.
        try? await Task.sleep(nanoseconds: 1_500_000_000)
    }
}

struct PhoneView: View {
    @ObservedObject private var model = ModelStore.shared.phone
    @State private var kindFilter: PhoneItem.Kind?
    @State private var confirmDelete = false

    var body: some View {
        ModulePage(.phone,
                   subtitle: L("Sposta foto e video dell'iPhone o dell'iPad sul Mac o nel cloud e libera spazio sul dispositivo. Si cancella solo ciò che è stato copiato e verificato."),
                   layout: .full) {
            if !model.started {
                start
            } else if !model.ready {
                waiting
            } else {
                content
            }
        }
        .alert("Copiare e cancellare dal dispositivo?", isPresented: $confirmDelete) {
            Button("Copia e cancella", role: .destructive) { model.copySelected(thenDelete: true) }
            Button("Annulla", role: .cancel) {}
        } message: {
            Text("Copio \(model.selected.count) file (\(Bytes.format(model.selectedBytes))) e controllo che ogni copia sia completa. Solo dopo cancello dal dispositivo quelli copiati bene.\n\nSe sul dispositivo è attivo Foto di iCloud, cancellare qui li toglie anche da iCloud e dagli altri dispositivi. Sul dispositivo restano 30 giorni in «Eliminati di recente» solo se Foto di iCloud è attivo; altrimenti la copia sul Mac è l'unica.")
        }
    }

    private var start: some View {
        EmptyStateCard(symbol: "iphone.and.arrow.forward", color: .dsBlue,
                       title: Text("Collega l'iPhone o l'iPad"),
                       detail: Text("Collegalo con il cavo, sbloccalo e premi «Cerca». La prima volta il dispositivo chiede «Autorizzare questo computer?»: tocca «Autorizza». WhatsApp tiene i suoi file chiusi nell'app: qui arrivano solo quelli salvati nel rullino."),
                       highlights: [
                           EmptyStateHighlight("iphone", title: Text("Come funziona"),
                                               text: Text("Sposta foto e video dell'iPhone o dell'iPad sul Mac o nel cloud, per liberare spazio sul dispositivo.")),
                           EmptyStateHighlight("checkmark.shield", title: Text("Niente si perde"),
                                               text: Text("Si cancella dal dispositivo solo ciò che è già stato copiato e verificato.")),
                           EmptyStateHighlight("bolt.horizontal", title: Text("Cosa serve"),
                                               text: Text("Collega il dispositivo con il cavo e sbloccalo: la prima volta tocca «Autorizza» sulla sua schermata."))
                       ]) {
            Button("Cerca") { model.start() }.buttonStyle(.borderedProminent)
        }
    }

    private var waiting: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(model.status.isEmpty ? L("In attesa del dispositivo…") : model.status)
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private var visible: [PhoneItem] {
        kindFilter.map { k in model.items.filter { $0.kind == k } } ?? model.items
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 16) {
                Label(model.deviceName ?? "", systemImage: "iphone").font(.headline)
                ForEach(PhoneMedia.summary(model.items)) { s in
                    Text("\(kindName(s.kind)): \(s.count) · \(Bytes.format(s.bytes))").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            HStack {
                Picker("Mostra", selection: $kindFilter) {
                    Text("Tutto").tag(PhoneItem.Kind?.none)
                    ForEach(PhoneItem.Kind.allCases, id: \.self) { Text(kindName($0)).tag(Optional($0)) }
                }
                .frame(width: 200)
                Menu("Seleziona") {
                    Button("Tutti i video") { model.select(.video) }
                    Button("Video più grandi di 100 MB") { model.select(.video, minBytes: 100_000_000) }
                    Button("Tutti gli screenshot") { model.select(.screenshot) }
                    Button("Tutto più vecchio di 1 anno") { model.select(nil, olderThanMonths: 12) }
                    Button("Tutto più vecchio di 6 mesi") { model.select(nil, olderThanMonths: 6) }
                    Button("Tutto") { model.select(nil) }
                    Divider()
                    Button("Niente") { model.selected = [] }
                }
                .frame(width: 140)
                Spacer()
                Text("Selezionati: \(model.selected.count) · \(Bytes.format(model.selectedBytes))").monospacedDigit()
            }
            List(visible) { item in
                HStack {
                    Toggle("", isOn: Binding(get: { model.selected.contains(item.id) }, set: { _ in model.toggle(item) }))
                        .labelsHidden()
                    Image(systemName: icon(item.kind)).frame(width: 20).foregroundStyle(.secondary)
                    Text(item.name)
                    Spacer()
                    if let d = item.date { Text(d, format: .dateTime.day().month().year()).foregroundStyle(.secondary) }
                    Text(Bytes.format(item.bytes)).monospacedDigit().frame(width: 90, alignment: .trailing)
                }
            }
            .frame(minHeight: 220)
            HStack {
                Button(model.destination == nil ? L("Scegli dove copiare…") : L("Cartella: \(model.destination!.lastPathComponent)")) {
                    model.chooseDestination()
                }
                .help(model.destination?.path ?? "")
                Spacer()
                if model.working {
                    ProgressView().controlSize(.small)
                    Text(model.status).font(.caption)
                    Button("Interrompi") { model.cancel() }
                } else {
                    Button("Solo copia") { model.copySelected(thenDelete: false) }
                        .disabled(model.destination == nil || model.selected.isEmpty)
                    Button("Copia e libera il dispositivo") { confirmDelete = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.destination == nil || model.selected.isEmpty || !model.canDelete)
                        .help(model.canDelete ? "" : L("Questo dispositivo non permette di cancellare dal Mac (succede con Foto di iCloud attivo): copia e poi cancella dall'app Foto."))
                }
            }
            if let m = model.message {
                Text(m).font(.callout).foregroundStyle(Brand.accent).fixedSize(horizontal: false, vertical: true)
            }
            if !model.canDelete {
                Text("Questo dispositivo non permette di cancellare dal Mac, di solito perché è attivo Foto di iCloud. In quel caso la via migliore è Impostazioni › Foto › «Ottimizza spazio iPhone».")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 16)
    }

    /// Nome del tipo nella lingua del Mac (il rawValue resta l'identificatore italiano).
    private func kindName(_ kind: PhoneItem.Kind) -> String {
        switch kind {
        case .photo: L("Foto")
        case .video: L("Video")
        case .screenshot: L("Screenshot")
        case .other: L("Altro")
        }
    }

    private func icon(_ kind: PhoneItem.Kind) -> String {
        switch kind {
        case .photo: "photo"
        case .video: "video"
        case .screenshot: "camera.viewfinder"
        case .other: "doc"
        }
    }
}
