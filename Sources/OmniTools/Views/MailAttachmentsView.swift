import SwiftUI
import AppKit
import QuickLookThumbnailing
import UtilityCore

@MainActor
final class MailAttachmentsModel: ObservableObject {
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

    /// Avvisi onesti su cosa succede togliendo un allegato, per origine.
    static let mailWarning = L("Qui ci sono solo le copie locali: i messaggi di Mail non vengono toccati. Con un account di tipo IMAP (il più comune: iCloud, Gmail…) Mail può riscaricare l'allegato dal server; se invece la casella è POP o «Sul mio Mac», questa può essere l'unica copia: togli solo ciò che non ti serve più.")
    static let messagesWarning = L("L'allegato sparisce dalla conversazione su questo Mac: il messaggio resta, con l'anteprima vuota. Gli altri tuoi dispositivi non vengono toccati, perché togliere il solo file non si sincronizza; anzi, con «Messaggi su iCloud» attivo il Mac potrebbe riscaricarlo da solo.")
    static let downloadsNote = L("copie create aprendo gli allegati: gli originali restano nei messaggi")

    @Published var scanning = false
    @Published var status = ""
    @Published var result: MailAttachmentsScanResult?
    @Published var selected: Set<URL> = []
    @Published var message: String?
    @Published var lastOperationID: String?
    @Published var mailRunning = false
    @Published var messagesRunning = false

    // Filtri
    @Published var source: MailAttachment.Source?
    @Published var kind: FileKind?
    @Published var group: String?
    @Published var age: Age = .any
    @Published var minMB: Double = 0

    private var task: Task<Void, Never>?
    /// Spostamento nel Cestino in corso (evita un secondo avvio).
    private var trashing = false

    var running: Bool { mailRunning || messagesRunning }

    /// La scansione ha trovato le cartelle ma macOS non le lascia leggere.
    var needsPermission: Bool {
        guard let r = result else { return false }
        return !r.unreadable.isEmpty || (r.items.isEmpty && r.deniedFolders > 0)
    }

    func refreshRunning() {
        mailRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: MailAttachmentsScanner.mailBundleID).isEmpty
        messagesRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: MailAttachmentsScanner.messagesBundleID).isEmpty
    }

    func quit(bundleID: String) {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).forEach { $0.terminate() }
        Task { try? await Task.sleep(nanoseconds: 1_500_000_000); refreshRunning() }
    }

    func stop() {
        task?.cancel()
        task = nil
        result = nil
        scanning = false
        status = ""
    }

    func analyze(policy: SafetyPolicy) {
        task?.cancel()
        scanning = true
        message = nil
        selected = []
        source = nil
        kind = nil
        group = nil
        refreshRunning()
        let box = WeakRef(self)
        task = Task {
            let r = await Self.run(policy: policy) { n in
                Task { @MainActor in box.value?.status = L("\(n) allegati letti…") }
            }
            if Task.isCancelled { return }
            result = r
            scanning = false
            status = ""
            if !r.unreadable.isEmpty || (r.items.isEmpty && r.deniedFolders > 0) {
                message = L("macOS non permette a OmniTools di leggere gli allegati di Mail e Messaggi.") + " " + Finder.fullDiskAccessSteps
            } else if r.items.isEmpty {
                message = nil
            } else if r.deniedFolders > 0 {
                message = L("Attenzione: \(r.deniedFolders) cartelle non leggibili per mancanza di permessi; il totale potrebbe essere incompleto.")
            }
        }
    }

    nonisolated static func run(policy: SafetyPolicy,
                                progress: @escaping @Sendable (Int) -> Void) async -> MailAttachmentsScanResult {
        MailAttachmentsScanner.scan(policy: policy, progress: progress, isCancelled: { Task.isCancelled })
    }

    var filtered: [MailAttachment] {
        guard let result else { return [] }
        let cutoff = age == .any ? nil : Calendar.current.date(byAdding: .month, value: -age.rawValue, to: Date())
        return MailAttachmentsScanner.filter(result.items, source: source, kind: kind, group: group,
                                             cutoff: cutoff, minBytes: Int64(minMB * 1_000_000))
    }

    struct Total: Identifiable {
        let id: String
        let name: String
        let bytes: Int64
        let count: Int
    }

    struct SourceTotal: Identifiable {
        let source: MailAttachment.Source
        let bytes: Int64
        let count: Int
        var id: String { source.rawValue }
    }

    var bySource: [SourceTotal] {
        let items = result?.items ?? []
        return MailAttachment.Source.allCases.map { s -> SourceTotal in
            let list = items.filter { $0.source == s }
            return SourceTotal(source: s, bytes: list.reduce(0) { $0 + $1.bytes }, count: list.count)
        }
    }

    var byKind: [Total] {
        guard let result else { return [] }
        return Dictionary(grouping: result.items, by: \.kind)
            .map { Total(id: $0.key.rawValue, name: $0.key.mailUILabel, bytes: $0.value.reduce(0) { $0 + $1.bytes }, count: $0.value.count) }
            .sorted { $0.bytes > $1.bytes }
    }

    var byGroup: [MailAttachmentGroupTotal] {
        MailAttachmentsScanner.groupTotals(result?.items ?? [])
    }

    var selectedItems: [MailAttachment] { (result?.items ?? []).filter { selected.contains($0.url) } }

    var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.bytes } }

    /// Origini presenti nella selezione o nell'elenco filtrato (per gli avvisi).
    func involvedSources(_ files: [MailAttachment]) -> Set<MailAttachment.Source> {
        Set(files.map(\.source)).union(selectedItems.map(\.source))
    }

    var confirmationText: String {
        let sources = Set(selectedItems.map(\.source))
        var parts: [String] = []
        if sources.contains(.mail) { parts.append(Self.mailWarning) }
        if sources.contains(.messages) { parts.append(Self.messagesWarning) }
        if sources.contains(.mailDownloads) { parts.append(L("Gli allegati aperti da Mail sono \(Self.downloadsNote).")) }
        parts.append(L("Puoi rimetterli a posto da Cronologia › Ripristina finché non svuoti il Cestino."))
        return parts.joined(separator: "\n\n")
    }

    func trash(policy: SafetyPolicy) {
        guard let result else { return }
        guard !trashing else { return }
        let items = result.items.filter { selected.contains($0.url) }
            .map { DiskItem(url: $0.url, bytes: $0.bytes, isDirectory: $0.isPackage) }
        guard !items.isEmpty else { return }
        trashing = true
        // Lo spostamento avviene fuori dal thread principale: l'interfaccia non si blocca.
        Task {
            let r = await Trash.move(items, policy: policy, kind: "Allegati Mail e Messaggi")
            lastOperationID = r.operationID
            message = L("\(r.moved.count) allegati nel Cestino (\(Bytes.format(r.bytes))).")
                + (r.skipped.isEmpty ? "" : " " + L("Saltati \(r.skipped.count). Motivo: \(r.skipped[0].reason)"))
            let moved = Set(r.moved)
            self.result?.items.removeAll { moved.contains($0.url) }
            selected.subtract(moved)
            trashing = false
        }
    }

    func restoreLast() {
        guard let id = lastOperationID else { return }
        message = (Restore.run(id) ?? L("Già ripristinato.")) + " " + L("Riapri Mail o Messaggi per rivederli.")
        lastOperationID = nil
        result = nil
    }
}

struct MailAttachmentsView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject private var model = ModelStore.shared.mailAttachments
    @State private var confirming = false

    var body: some View {
        ModulePage(.mailAttachments,
                   subtitle: L("Le copie locali degli allegati di Mail e Messaggi. Tutto finisce nel Cestino, con «Ripristina»."),
                   layout: .full) {
            VStack(alignment: .leading, spacing: 0) {
                if model.needsPermission {
                    permissionBox
                }
                if let r = model.result, !r.foundAnyRoot {
                    header
                    Divider()
                    EmptyStateCard(symbol: Module.mailAttachments.icon, color: .dsBlue,
                                   title: Text("Nessun allegato trovato"),
                                   detail: Text("Su questo Mac non ci sono le cartelle degli allegati di Mail e Messaggi."))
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
        .confirmationDialog("Spostare nel Cestino \(model.selected.count) allegati?", isPresented: $confirming) {
            Button("Sposta nel Cestino (\(Bytes.format(model.selectedBytes)))", role: .destructive) {
                model.trash(policy: state.policy)
            }
        } message: {
            Text(model.confirmationText)
        }
    }

    private var permissionBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(model.message ?? L("macOS non permette a OmniTools di leggere gli allegati di Mail e Messaggi."),
                  systemImage: "lock.shield")
                .font(.callout).foregroundStyle(.orange)
            HStack {
                Button("Apri le impostazioni della privacy") { Finder.open(Finder.fullDiskAccessSettings) }
                Button("Mostra la cartella") {
                    let home = NSHomeDirectory()
                    let target = MailAttachmentsScanner.roots().first?.url
                        ?? URL(fileURLWithPath: home + "/Library/Mail", isDirectory: true)
                    Finder.reveal(target)
                }
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 8)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.mailRunning {
                runningRow(L("Mail è aperta: chiudila prima di togliere qualcosa."), button: L("Chiudi Mail"),
                           bundleID: MailAttachmentsScanner.mailBundleID)
            }
            if model.messagesRunning {
                runningRow(L("Messaggi è aperta: chiudila prima di togliere qualcosa."), button: L("Chiudi Messaggi"),
                           bundleID: MailAttachmentsScanner.messagesBundleID)
            }
            HStack {
                if let r = model.result {
                    Text("\(r.items.count) allegati · \(Bytes.format(r.totalBytes))")
                        .font(.callout)
                } else {
                    Text("I messaggi non vengono toccati: si tolgono solo i file degli allegati salvati sul Mac.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if model.scanning {
                    Button("Interrompi") { model.stop() }
                } else {
                    Button(model.result == nil ? L("Analizza") : L("Analizza di nuovo")) { model.analyze(policy: state.policy) }
                        .buttonStyle(.borderedProminent)
                }
            }
            if let m = model.message, !model.needsPermission {
                HStack {
                    Text(m).font(.caption).foregroundStyle(.secondary)
                    if model.lastOperationID != nil { Button("Ripristina") { model.restoreLast() }.controlSize(.small) }
                }
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 10)
    }

    private func runningRow(_ text: String, button: String, bundleID: String) -> some View {
        HStack {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Spacer()
            Button(button) { model.quit(bundleID: bundleID) }
        }
        .font(.callout)
    }

    @ViewBuilder
    private var content: some View {
        if model.scanning {
            ProgressView(model.status.isEmpty ? L("Leggo gli allegati di Mail e Messaggi…") : model.status)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let result = model.result, !result.items.isEmpty {
            HSplitView {
                summary.frame(minWidth: 260, idealWidth: 300, maxWidth: 360)
                fileList.frame(minWidth: 420)
            }
        } else if model.result != nil {
            EmptyStateCard(symbol: Module.mailAttachments.icon, color: .dsBlue,
                           title: Text("Nessun allegato trovato"),
                           detail: Text("Mail e Messaggi non tengono allegati su questo Mac, oppure macOS non li lascia leggere.")) {
                if model.lastOperationID != nil { Button("Ripristina") { model.restoreLast() } }
            }
        } else {
            EmptyStateCard(symbol: Module.mailAttachments.icon, color: .dsBlue,
                           title: Text("Premi «Analizza»"),
                           detail: Text("Vedrai quanto spazio occupano gli allegati di Mail e Messaggi, casella per casella e conversazione per conversazione, e potrai scegliere cosa togliere dal Mac."),
                           highlights: [
                               EmptyStateHighlight("envelope", title: Text("Cosa controlla"),
                                                   text: Text("Quanto spazio occupano gli allegati di Mail e Messaggi, casella per casella e conversazione per conversazione.")),
                               EmptyStateHighlight("arrow.uturn.backward", title: Text("Niente si perde"),
                                                   text: Text("Tutto va nel Cestino e si recupera con «Ripristina».")),
                               EmptyStateHighlight("power", title: Text("Da sapere"),
                                                   text: Text("Meglio chiudere Mail e Messaggi prima di togliere qualcosa: l'app te lo ricorda."))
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
            Section("Per origine") {
                totalRow(L("Tutte le origini"), bytes: model.result?.totalBytes ?? 0, active: model.source == nil) {
                    model.source = nil
                }
                ForEach(model.bySource) { t in
                    totalRow("\(t.source.mailUILabel) (\(t.count))", bytes: t.bytes, active: model.source == t.source,
                             note: t.source == .mailDownloads ? MailAttachmentsModel.downloadsNote : nil) {
                        model.source = t.source
                    }
                }
            }
            Section("Per tipo") {
                totalRow(L("Tutti i tipi"), bytes: model.result?.totalBytes ?? 0, active: model.kind == nil) { model.kind = nil }
                ForEach(model.byKind) { t in
                    totalRow("\(t.name) (\(t.count))", bytes: t.bytes, active: model.kind?.rawValue == t.id) {
                        model.kind = FileKind(rawValue: t.id)
                    }
                }
            }
            Section("Per casella o conversazione") {
                totalRow(L("Tutte"), bytes: model.result?.totalBytes ?? 0, active: model.group == nil) { model.group = nil }
                ForEach(model.byGroup.prefix(60)) { t in
                    totalRow("\(t.name) · \(t.source.mailUILabel)", bytes: t.bytes, active: model.group == t.group) {
                        model.group = t.group
                    }
                }
            }
        }
    }

    private func totalRow(_ title: String, bytes: Int64, active: Bool, note: String? = nil,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(title).lineLimit(1).fontWeight(active ? .semibold : .regular)
                    Spacer()
                    Text(Bytes.format(bytes)).monospacedDigit().foregroundStyle(.secondary)
                }
                if let note {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(active ? Brand.accent : .primary)
    }

    // MARK: - Elenco filtrato

    private var fileList: some View {
        let files = model.filtered
        let involved = model.involvedSources(files)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Picker("", selection: $model.age) {
                    ForEach(MailAttachmentsModel.Age.allCases) { Text($0.label).tag($0) }
                }
                .frame(width: 190)
                HStack(spacing: 4) {
                    Text("almeno")
                    Slider(value: $model.minMB, in: 0...100, step: 5).frame(width: 90)
                    Text("\(Int(model.minMB)) MB").monospacedDigit().frame(width: 50, alignment: .leading)
                }
            }
            .font(.callout)
            .padding(10)

            if involved.contains(.mail) {
                Label(MailAttachmentsModel.mailWarning, systemImage: "envelope")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12).padding(.bottom, 6)
            }
            if involved.contains(.messages) {
                Label(MailAttachmentsModel.messagesWarning, systemImage: "message")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12).padding(.bottom, 6)
            }

            List(files.prefix(1500)) { m in
                MailAttachmentRow(item: m,
                                  selected: Binding(get: { model.selected.contains(m.url) },
                                                    set: { on in if on { model.selected.insert(m.url) } else { model.selected.remove(m.url) } }))
            }

            HStack {
                Text("\(files.count) allegati · \(Bytes.format(files.reduce(0) { $0 + $1.bytes }))")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Seleziona tutti questi") { model.selected.formUnion(files.map(\.url)) }
                Button("Deseleziona") { model.selected = [] }
                Spacer()
                Text("Selezionati: \(Bytes.format(model.selectedBytes))").monospacedDigit()
                Button("Sposta nel Cestino…") { confirming = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.selected.isEmpty || model.running)
                    .help(model.running ? L("Chiudi prima Mail e Messaggi") : "")
            }
            .padding(12)
        }
    }
}

private struct MailAttachmentRow: View {
    let item: MailAttachment
    @Binding var selected: Bool
    @State private var thumb: NSImage?

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: $selected).labelsHidden()
            Group {
                if let thumb {
                    Image(nsImage: thumb).resizable().scaledToFill()
                } else {
                    Image(systemName: icon).foregroundStyle(.secondary)
                }
            }
            .frame(width: 44, height: 44)
            .background(.quaternary)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Badge(text: item.source.mailUILabel, color: Brand.accent)
                }
                Text(detail)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(Bytes.format(item.bytes)).monospacedDigit().foregroundStyle(.secondary)
        }
        .contextMenu {
            Button("Apri") { NSWorkspace.shared.open(item.url) }
            Button("Mostra nel Finder") { Finder.reveal(item.url) }
        }
        .task(id: item.url) {
            guard item.kind == .images || item.kind == .video || item.kind == .pdf || item.isPackage else { return }
            thumb = await Thumbnails.load(item.url, size: CGSize(width: 88, height: 88))
        }
    }

    /// Riga secondaria: casella o chat · tipo · data.
    private var detail: String {
        let tipo: String = item.isPackage ? MailAttachmentsScanner.packageLabel(item.url) : item.kind.mailUILabel
        let parti: [String?] = [item.groupName, tipo, item.date?.formatted(date: .abbreviated, time: .omitted)]
        return parti.compactMap { $0 }.joined(separator: " · ")
    }

    private var icon: String {
        switch item.kind {
        case .images: "photo"
        case .video: "film"
        case .audio: "waveform"
        case .pdf: "doc.richtext"
        case .documents: "doc.text"
        case .spreadsheets: "tablecells"
        case .presentations: "rectangle.on.rectangle"
        case .archives: "archivebox"
        default: "paperclip"
        }
    }
}

// Nomi mostrati nella lingua del Mac: i `rawValue` restano gli identificatori italiani.
fileprivate extension MailAttachment.Source {
    var mailUILabel: String {
        switch self {
        case .mail: L("Mail")
        case .mailDownloads: L("Aperti da Mail")
        case .messages: L("Messaggi")
        }
    }
}

fileprivate extension FileKind {
    var mailUILabel: String {
        switch self {
        case .pdf: L("PDF")
        case .images: L("Immagini")
        case .video: L("Video")
        case .audio: L("Audio")
        case .documents: L("Documenti")
        case .spreadsheets: L("Fogli di calcolo")
        case .presentations: L("Presentazioni")
        case .ebooks: L("Libri")
        case .archives: L("Archivi")
        case .installers: L("Installer")
        case .code: L("Codice")
        case .other: L("Altro")
        }
    }
}
