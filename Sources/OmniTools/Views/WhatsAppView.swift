import SwiftUI
import AppKit
import QuickLookThumbnailing
import UtilityCore

@MainActor
final class WhatsAppModel: ObservableObject {
    enum Age: Int, CaseIterable, Identifiable {
        case any = 0, m3 = 3, m6 = 6, y1 = 12, y2 = 24
        var id: Int { rawValue }
        var label: String {
            switch self {
            case .any: L("qualsiasi data")
            case .m3: L("più vecchi di 3 mesi")
            case .m6: L("più vecchi di 6 mesi")
            case .y1: L("più vecchi di 1 anno")
            case .y2: L("più vecchi di 2 anni")
            }
        }
    }

    /// Nome del tipo di media nella lingua del Mac (il rawValue resta l'identificatore italiano).
    nonisolated static func kindName(_ kind: WhatsAppMedia.Kind) -> String {
        switch kind {
        case .photo: L("Foto")
        case .video: L("Video")
        case .audio: L("Vocali e audio")
        case .document: L("Documenti")
        case .sticker: L("Sticker e GIF")
        case .other: L("Altro")
        }
    }

    @Published var root = WhatsAppScanner.dataFolder()
    @Published var scanning = false
    @Published var status = ""
    @Published var result: WhatsAppScanResult?
    @Published var selected: Set<URL> = []
    @Published var message: String?
    @Published var lastOperationID: String?
    @Published var running = false

    // Filtri
    @Published var kind: WhatsAppMedia.Kind?
    @Published var chat: String?
    @Published var age: Age = .any
    @Published var minMB: Double = 0
    @Published var onlyDuplicates = false

    private var task: Task<Void, Never>?

    func refreshRunning() {
        running = NSRunningApplication.runningApplications(withBundleIdentifier: WhatsAppScanner.bundleID).isEmpty == false
    }

    func quitWhatsApp() {
        NSRunningApplication.runningApplications(withBundleIdentifier: WhatsAppScanner.bundleID).forEach { $0.terminate() }
        Task { try? await Task.sleep(nanoseconds: 1_500_000_000); refreshRunning() }
    }

    func analyze(policy: SafetyPolicy) {
        guard let root else { return }
        task?.cancel()
        scanning = true
        message = nil
        selected = []
        refreshRunning()
        let box = WeakRef(self)
        task = Task {
            let r = await Self.run(root, policy: policy) { n in
                Task { @MainActor in box.value?.status = L("\(n) file letti…") }
            }
            if Task.isCancelled { return }
            result = r
            scanning = false
            status = ""
            if r.mediaFolderUnreadable || (r.media.isEmpty && r.deniedFolders > 0) {
                message = L("macOS non permette a OmniTools di leggere i dati di WhatsApp. ") + Finder.fullDiskAccessSteps
            } else if r.media.isEmpty {
                let shortRoot = Finder.short(root)
                message = L("Nessun contenuto trovato in \(shortRoot). Se in WhatsApp hai foto e video, controlla di aver dato a OmniTools l'Accesso completo al disco (pulsante «Apri le impostazioni della privacy» qui sotto).")
            } else if r.deniedFolders > 0 {
                message = L("Attenzione: \(r.deniedFolders) cartelle non leggibili per mancanza di permessi; il totale potrebbe essere incompleto.")
            }
        }
    }

    nonisolated static func run(_ root: URL, policy: SafetyPolicy,
                                progress: @escaping @Sendable (Int) -> Void) async -> WhatsAppScanResult {
        WhatsAppScanner.scan(root: root, policy: policy, progress: progress, isCancelled: { Task.isCancelled })
    }

    var filtered: [WhatsAppMedia] {
        guard let result else { return [] }
        let cutoff = age == .any ? nil : Calendar.current.date(byAdding: .month, value: -age.rawValue, to: Date())
        let minBytes = Int64(minMB * 1_000_000)
        return result.media.filter { m in
            (kind == nil || m.kind == kind)
                && (chat == nil || m.chatID == chat)
                && (cutoff == nil || (m.date ?? .distantFuture) < cutoff!)
                && m.bytes >= minBytes
                && (!onlyDuplicates || result.duplicates.contains(m.url))
        }
        .sorted { $0.bytes > $1.bytes }
    }

    struct Total: Identifiable {
        let id: String
        let name: String
        let bytes: Int64
        let count: Int
    }

    var byKind: [Total] {
        guard let result else { return [] }
        return Dictionary(grouping: result.media, by: \.kind)
            .map { Total(id: $0.key.rawValue, name: Self.kindName($0.key), bytes: $0.value.reduce(0) { $0 + $1.bytes }, count: $0.value.count) }
            .sorted { $0.bytes > $1.bytes }
    }

    var byChat: [Total] {
        guard let result else { return [] }
        return Dictionary(grouping: result.media, by: \.chatID)
            .map { Total(id: $0.key, name: $0.value.first?.chatName ?? $0.key,
                         bytes: $0.value.reduce(0) { $0 + $1.bytes }, count: $0.value.count) }
            .sorted { $0.bytes > $1.bytes }
    }

    var duplicateBytes: Int64 {
        guard let result else { return 0 }
        return result.media.filter { result.duplicates.contains($0.url) }.reduce(0) { $0 + $1.bytes }
    }

    var selectedBytes: Int64 { (result?.media ?? []).filter { selected.contains($0.url) }.reduce(0) { $0 + $1.bytes } }

    func trash(policy: SafetyPolicy) {
        guard let result else { return }
        let items = result.media.filter { selected.contains($0.url) }
            .map { DiskItem(url: $0.url, bytes: $0.bytes, isDirectory: false) }
        let r = SafeRemover(policy: policy).moveToTrash(items, kind: "WhatsApp")
        lastOperationID = r.operationID
        let movedSize = Bytes.format(r.bytes)
        message = L("\(r.moved.count) file di WhatsApp nel Cestino (\(movedSize)).")
            + (r.skipped.isEmpty ? "" : L(" Saltati \(r.skipped.count). Motivo: \(r.skipped[0].reason)"))
        let moved = Set(r.moved)
        self.result?.media.removeAll { moved.contains($0.url) }
        self.result?.duplicates.subtract(moved)
        selected.subtract(moved)
    }

    func restoreLast() {
        guard let id = lastOperationID else { return }
        message = (Restore.run(id) ?? L("Già ripristinato.")) + L(" Riapri WhatsApp per vedere di nuovo gli allegati.")
        lastOperationID = nil
        result = nil
    }
}

struct WhatsAppView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject private var model = ModelStore.shared.whatsapp
    @State private var confirming = false

    var body: some View {
        ModulePage(.whatsapp,
                   subtitle: L("Quanto occupano foto, video, vocali e documenti delle chat. Tutto finisce nel Cestino, con «Ripristina»."),
                   layout: .full) {
            VStack(alignment: .leading, spacing: 0) {
                if let m = model.message, model.result?.media.isEmpty ?? false {
                    Label(m, systemImage: "lock.shield").font(.callout).foregroundStyle(.orange)
                        .padding(.horizontal, 20).padding(.bottom, 8)
                    HStack {
                        Button("Apri le impostazioni della privacy") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                        }
                        Button("Mostra la cartella di WhatsApp") { if let r = model.root { Finder.reveal(r) } }
                    }
                    .padding(.horizontal, 20).padding(.bottom, 8)
                }
                if model.root == nil {
                    EmptyStateCard(symbol: Module.whatsapp.icon, color: .dsBlue,
                                   title: Text("WhatsApp per Mac non trovata"),
                                   detail: Text("Installa l'app WhatsApp dal Mac App Store e accedi al tuo account."))
                } else {
                    header
                    Divider()
                    content
                }
            }
        }
        .onAppear { model.refreshRunning() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshRunning()
        }
        .confirmationDialog("Spostare nel Cestino \(model.selected.count) file di WhatsApp?", isPresented: $confirming) {
            Button("Sposta nel Cestino (\(Bytes.format(model.selectedBytes)))", role: .destructive) {
                model.trash(policy: state.policy)
            }
        } message: {
            Text("I messaggi restano nelle chat, ma questi allegati risulteranno «non disponibili» su questo Mac (sul telefono non cambia nulla). Puoi rimetterli a posto da Cronologia › Ripristina finché non svuoti il Cestino.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.running {
                HStack {
                    Label("WhatsApp è aperta: chiudila prima di eliminare qualcosa.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Chiudi WhatsApp") { model.quitWhatsApp() }
                }
                .font(.callout)
            }
            if let r = model.result {
                StatStrip(stats: [
                    StatBox(L("Spazio su questo Mac"), Bytes.format(r.totalBytes), icon: "externaldrive"),
                    StatBox(L("File trovati"), r.media.count.formatted(), icon: "photo.on.rectangle"),
                    StatBox(L("Copie identiche"), Bytes.format(model.duplicateBytes), icon: "doc.on.doc", color: .dsOrange),
                    StatBox(L("Selezionati"), Bytes.format(model.selectedBytes), icon: "checkmark.circle", color: .dsBlue)
                ], accent: .dsBlue)
            }
            HStack {
                if model.result == nil {
                    Text("I media restano sul telefono: qui si libera solo lo spazio del Mac.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if model.scanning {
                    Button("Interrompi") { model.result = nil; model.scanning = false }
                } else {
                    Button(model.result == nil ? L("Analizza") : L("Analizza di nuovo")) { model.analyze(policy: state.policy) }
                        .buttonStyle(.borderedProminent)
                }
            }
            if let m = model.message {
                HStack {
                    Text(m).font(.caption).foregroundStyle(.secondary)
                    if model.lastOperationID != nil { Button("Ripristina") { model.restoreLast() }.controlSize(.small) }
                }
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 10)
    }

    @ViewBuilder
    private var content: some View {
        if model.scanning {
            ProgressView(model.status.isEmpty ? L("Leggo i media di WhatsApp…") : model.status)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let result = model.result, !result.media.isEmpty {
            HSplitView {
                summary.frame(minWidth: 260, idealWidth: 300, maxWidth: 360)
                fileList.frame(minWidth: 420)
            }
        } else {
            EmptyStateCard(symbol: Module.whatsapp.icon, color: .dsBlue,
                           title: Text("Premi «Analizza»"),
                           detail: Text("Vedrai quanto spazio occupano foto, video, vocali e documenti, chat per chat, e potrai scegliere cosa togliere dal Mac."),
                           highlights: [
                               EmptyStateHighlight("photo.on.rectangle", title: Text("Cosa controlla"),
                                                   text: Text("Quanto spazio occupano foto, video, vocali e documenti, chat per chat.")),
                               EmptyStateHighlight("arrow.uturn.backward", title: Text("Niente si perde"),
                                                   text: Text("Ciò che togli va nel Cestino e si recupera con «Ripristina».")),
                               EmptyStateHighlight("iphone", title: Text("Da sapere"),
                                                   text: Text("Si tolgono solo le copie salvate sul Mac: le chat e il telefono non si toccano."))
                           ]) {
                Button("Analizza") { model.analyze(policy: state.policy) }
                    .buttonStyle(.borderedProminent)
                if model.lastOperationID != nil { Button("Ripristina") { model.restoreLast() } }
            }
        }
    }

    // MARK: - Riepilogo (clic = filtro)

    private var summary: some View {
        List {
            Section("Per tipo") {
                totalRow(L("Tutti i tipi"), bytes: model.result?.totalBytes ?? 0, active: model.kind == nil) { model.kind = nil }
                ForEach(model.byKind) { t in
                    totalRow("\(t.name) (\(t.count))", bytes: t.bytes, active: model.kind?.rawValue == t.id) {
                        model.kind = WhatsAppMedia.Kind(rawValue: t.id)
                    }
                }
            }
            Section("Per chat") {
                totalRow(L("Tutte le chat"), bytes: model.result?.totalBytes ?? 0, active: model.chat == nil) { model.chat = nil }
                ForEach(model.byChat.prefix(60)) { t in
                    totalRow(t.name, bytes: t.bytes, active: model.chat == t.id) { model.chat = t.id }
                }
            }
        }
    }

    private func totalRow(_ title: String, bytes: Int64, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(title).lineLimit(1).fontWeight(active ? .semibold : .regular)
                    Spacer()
                    Text(Bytes.format(bytes)).monospacedDigit().foregroundStyle(.secondary)
                }
                SizeBar(fraction: Double(bytes) / Double(max(1, model.result?.totalBytes ?? 1)),
                        tint: active ? Brand.accent : .dsSlate)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(active ? Brand.accent : .primary)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    // MARK: - Elenco filtrato

    private var fileList: some View {
        let files = model.filtered
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("", selection: $model.age) {
                    ForEach(WhatsAppModel.Age.allCases) { Text($0.label).tag($0) }
                }
                .frame(width: 190)
                HStack(spacing: 4) {
                    Text("almeno")
                    Slider(value: $model.minMB, in: 0...100, step: 5).frame(width: 90)
                    Text("\(Int(model.minMB)) MB").monospacedDigit().frame(width: 50, alignment: .leading)
                }
                Toggle("solo copie identiche", isOn: $model.onlyDuplicates)
            }
            .font(.callout)
            .padding(10)

            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 200), spacing: DS.s3, alignment: .top)],
                          spacing: DS.s3) {
                    ForEach(files.prefix(1500)) { m in
                        WhatsAppTile(media: m, isDuplicate: model.result?.duplicates.contains(m.url) == true,
                                     selected: Binding(get: { model.selected.contains(m.url) },
                                                       set: { on in if on { model.selected.insert(m.url) } else { model.selected.remove(m.url) } }))
                    }
                }
                .padding(DS.s3)
            }

            HStack {
                Text("\(files.count) file · \(Bytes.format(files.reduce(0) { $0 + $1.bytes }))")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Seleziona tutti questi") { model.selected.formUnion(files.map(\.url)) }
                Button("Deseleziona") { model.selected = [] }
                Spacer()
                Text("Selezionati: \(Bytes.format(model.selectedBytes))").monospacedDigit()
                Button("Sposta nel Cestino…") { confirming = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.selected.isEmpty || model.running)
                    .help(model.running ? L("Chiudi prima WhatsApp") : "")
            }
            .padding(12)
        }
    }
}

/// Un allegato nella griglia: miniatura con la dimensione stampata sopra, clic = selezionato per il Cestino.
private struct WhatsAppTile: View {
    let media: WhatsAppMedia
    let isDuplicate: Bool
    @Binding var selected: Bool
    @State private var thumb: NSImage?

    init(media: WhatsAppMedia, isDuplicate: Bool, selected: Binding<Bool>) {
        self.media = media
        self.isDuplicate = isDuplicate
        self._selected = selected
    }

    var body: some View {
        // Un vero pulsante, non un gesto: funziona anche con VoiceOver e da tastiera.
        Button { selected.toggle() } label: {
            VStack(alignment: .leading, spacing: 4) {
                preview
                Text(media.chatName).font(.caption).lineLimit(1)
                Text(details).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                if isDuplicate { Badge(text: L("copia"), color: Brand.accent) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(media.chatName)
        .accessibilityLabel(Text(verbatim: spokenLabel))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            Button("Apri") { NSWorkspace.shared.open(media.url) }
            Button("Mostra nel Finder") { Finder.reveal(media.url) }
            Button("Copia il percorso") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(media.url.path, forType: .string)
            }
        }
        .task(id: media.url) {
            guard media.kind == .photo || media.kind == .video || media.kind == .sticker else { return }
            thumb = await Thumbnails.load(media.url, size: CGSize(width: 240, height: 240))
        }
    }

    private var preview: some View {
        // L'immagine sta in overlay: così non allarga la casella, qualunque sia la sua proporzione.
        Rectangle().fill(.quaternary)
            .frame(maxWidth: .infinity)
            .frame(height: 110)
            .overlay {
                if let thumb {
                    Image(nsImage: thumb).resizable().scaledToFill()
                } else {
                    Image(systemName: icon).font(.largeTitle).foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .opacity(selected ? 0.55 : 1)
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(selected ? Color.red : .clear, lineWidth: 3))
            .overlay(alignment: .topLeading) { selectionMark.padding(6) }
            .overlay(alignment: .bottomTrailing) {
                Text(Bytes.format(media.bytes))
                    .font(.caption2.bold().monospacedDigit()).foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.black.opacity(0.65), in: Capsule())
                    .padding(6)
            }
    }

    /// Cerchio bianco su disco scuro (rosso se selezionato): si vede anche sopra le foto chiare.
    private var selectionMark: some View {
        ZStack {
            Circle().fill(selected ? Color.red : Color.black.opacity(0.55))
            Circle().strokeBorder(.white, lineWidth: 2)
            if selected {
                Image(systemName: "trash.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
            }
        }
        .frame(width: 24, height: 24)
        .shadow(radius: 2)
    }

    private var details: String {
        [WhatsAppModel.kindName(media.kind), media.date?.formatted(date: .abbreviated, time: .omitted)]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private var spokenLabel: String {
        var parts = [media.chatName, details, Bytes.format(media.bytes)]
        if isDuplicate { parts.append(L("copia")) }
        return parts.joined(separator: ", ")
    }

    private var icon: String {
        switch media.kind {
        case .photo: "photo"
        case .video: "film"
        case .audio: "waveform"
        case .document: "doc.text"
        case .sticker: "face.smiling"
        case .other: "doc"
        }
    }
}
