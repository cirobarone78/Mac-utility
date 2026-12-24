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
    /// Spostamento nel Cestino in corso (evita un secondo avvio). Comune a «Tutti» e «Doppioni».
    private var trashing = false

    // Doppioni: lo stesso allegato salvato più volte.
    enum Mode: String, CaseIterable { case all, duplicates }
    @Published var mode: Mode = .all
    @Published var dupGroups: [MailDuplicateGroup] = []
    @Published var dupSelected: Set<URL> = []
    @Published var findingDups = false
    @Published var dupStatus = ""
    /// true dopo ogni analisi/cestinamento: i gruppi vanno ricalcolati al prossimo ingresso in «Doppioni».
    private var dupsStale = true
    private var dupTask: Task<Void, Never>?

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
        resetDuplicates()
    }

    /// Annulla il calcolo dei doppioni in corso e dimentica i gruppi (non valgono più).
    private func resetDuplicates() {
        dupTask?.cancel()
        dupTask = nil
        dupGroups = []
        dupSelected = []
        dupsStale = true
        findingDups = false
        dupStatus = ""
    }

    func analyze(policy: SafetyPolicy) {
        task?.cancel()
        scanning = true
        message = nil
        selected = []
        source = nil
        kind = nil
        group = nil
        resetDuplicates()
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
            // «Analizza di nuovo» mentre si guardano i doppioni: il segmento non cambia, si ricalcola qui.
            if mode == .duplicates { findDuplicates() }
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
            // I gruppi di doppioni calcolati prima non valgono più: si ricalcolano al prossimo ingresso.
            if !moved.isEmpty {
                dupGroups = Self.pruned(dupGroups, keeping: Set((self.result?.items ?? []).map(\.url)))
                dupSelected.subtract(moved)
                dupsStale = true
            }
            trashing = false
        }
    }

    func restoreLast() {
        guard let id = lastOperationID else { return }
        message = (Restore.run(id) ?? L("Già ripristinato.")) + " " + L("Riapri Mail o Messaggi per rivederli.")
        lastOperationID = nil
        result = nil
        resetDuplicates()
    }

    // MARK: - Doppioni

    /// Calcola i gruppi di doppioni sugli allegati trovati (tutti, senza i filtri della vista «Tutti»).
    /// Rientrare nel segmento senza una nuova analisi non rifà l'hashing.
    func findDuplicates() {
        guard let items = result?.items, !scanning, !findingDups, dupsStale else { return }
        dupTask?.cancel()
        findingDups = true
        dupStatus = ""
        let box = WeakRef(self)
        dupTask = Task {
            let groups = await Self.findDups(in: items) { msg in
                Task { @MainActor in box.value?.dupStatus = msg }
            }
            if Task.isCancelled { return }
            // Un cestinamento finito nel frattempo: le copie già spostate non si mostrano.
            let present = Set((result?.items ?? []).map(\.url))
            dupGroups = Self.pruned(groups, keeping: present)
            // Proposta: si tiene la prima copia di ogni gruppo, le altre vanno nel Cestino.
            dupSelected = Set(dupGroups.flatMap { $0.items.dropFirst().map(\.url) })
            dupsStale = false
            findingDups = false
            dupStatus = ""
        }
    }

    /// Toglie dai gruppi le copie che non ci sono più; un gruppo con una sola copia sparisce.
    static func pruned(_ groups: [MailDuplicateGroup], keeping present: Set<URL>) -> [MailDuplicateGroup] {
        groups.compactMap { g in
            let rest = g.items.filter { present.contains($0.url) }
            return rest.count > 1 ? MailDuplicateGroup(id: g.id, bytesEach: g.bytesEach, items: rest) : nil
        }
    }

    nonisolated static func findDups(in items: [MailAttachment],
                                     progress: @escaping @Sendable (String) -> Void) async -> [MailDuplicateGroup] {
        MailAttachmentDuplicates.find(in: items, progress: progress, isCancelled: { Task.isCancelled })
    }

    /// Non permette di selezionare tutte le copie di un gruppo: almeno una resta.
    func toggleDup(_ item: MailAttachment, in group: MailDuplicateGroup) {
        if dupSelected.contains(item.url) {
            dupSelected.remove(item.url)
        } else if group.items.filter({ !dupSelected.contains($0.url) }).count > 1 {
            dupSelected.insert(item.url)
        }
    }

    func selectProposedDuplicates() {
        dupSelected = Set(dupGroups.flatMap { $0.items.dropFirst().map(\.url) })
    }

    var dupSelectedItems: [MailAttachment] { dupGroups.flatMap(\.items).filter { dupSelected.contains($0.url) } }
    var dupSelectedBytes: Int64 { dupSelectedItems.reduce(0) { $0 + $1.bytes } }

    var dupConfirmationText: String {
        let sources = Set(dupSelectedItems.map(\.source))
        var parts = [L("Si tiene la copia più vecchia, preferendo quella dentro Mail; le copie «Aperti da Mail» vanno nel Cestino per prime.")]
        if sources.contains(.mail) { parts.append(Self.mailWarning) }
        if sources.contains(.messages) { parts.append(Self.messagesWarning) }
        parts.append(L("Puoi rimetterli a posto da Cronologia › Ripristina finché non svuoti il Cestino."))
        return parts.joined(separator: "\n\n")
    }

    /// Cestina le copie selezionate: subito prima ricalcola l'impronta e toglie solo ciò che è
    /// ancora identico alla copia tenuta. Stesso tipo di operazione del modulo: Cronologia e Ripristina invariati.
    func trashDuplicates(policy: SafetyPolicy) {
        guard !trashing, !findingDups, !dupSelected.isEmpty else { return }
        let plan = dupGroups.compactMap { g -> (DiskItem, [DiskItem])? in
            // Almeno una copia resta sempre: quella non selezionata (la prima, se lo fossero tutte).
            let keep = g.items.first { !dupSelected.contains($0.url) } ?? g.items[0]
            let remove = g.items.filter { dupSelected.contains($0.url) && $0.url != keep.url }
                .map { DiskItem(url: $0.url, bytes: $0.bytes, isDirectory: false) }
            return remove.isEmpty ? nil : (DiskItem(url: keep.url, bytes: keep.bytes, isDirectory: false), remove)
        }
        guard !plan.isEmpty else { return }
        trashing = true
        dupStatus = L("Ricontrollo che le copie siano ancora identiche…")
        Task {
            let (report, changed) = await Self.verifyAndTrashDups(plan, policy: policy)
            lastOperationID = report.operationID
            var text = L("\(report.moved.count) allegati nel Cestino (\(Bytes.format(report.bytes))).")
            if changed > 0 { text += L(" \(changed) lasciati dove sono: non sono più identici alla copia tenuta.") }
            if let first = report.skipped.first {
                text += " " + L("Saltati \(report.skipped.count). Motivo: \(first.reason)")
            }
            message = text
            let moved = Set(report.moved)
            self.result?.items.removeAll { moved.contains($0.url) }
            selected.subtract(moved)
            dupGroups = Self.pruned(dupGroups, keeping: Set((self.result?.items ?? []).map(\.url)))
            // Restano selezionate solo le copie ancora in un gruppo.
            dupSelected = dupSelected.intersection(dupGroups.flatMap { $0.items.map(\.url) })
            dupStatus = ""
            trashing = false
        }
    }

    nonisolated static func verifyAndTrashDups(_ plan: [(DiskItem, [DiskItem])], policy: SafetyPolicy)
        async -> (SafeRemover.Report, Int) {
        var items: [DiskItem] = []
        var changed = 0
        for (keep, remove) in plan {
            let ok = DuplicateFinder.verify(keep: keep, remove: remove)
            changed += remove.count - ok.count
            items += ok
        }
        return (SafeRemover(policy: policy).moveToTrash(items, kind: "Allegati Mail e Messaggi"), changed)
    }
}

struct MailAttachmentsView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject private var model = ModelStore.shared.mailAttachments
    @State private var confirming = false
    @State private var confirmingDups = false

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
        .confirmationDialog("Spostare nel Cestino \(model.dupSelected.count) copie?", isPresented: $confirmingDups) {
            Button("Sposta nel Cestino (\(Bytes.format(model.dupSelectedBytes)))", role: .destructive) {
                model.trashDuplicates(policy: state.policy)
            }
        } message: {
            Text(model.dupConfirmationText)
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
            HStack(spacing: DS.s3) {
                if let r = model.result {
                    // Senza cartelle di Mail e Messaggi i numeri sarebbero tutti zero: parla la scheda sotto.
                    if r.foundAnyRoot { statStrip(r) }
                } else {
                    Text("I messaggi non vengono toccati: si tolgono solo i file degli allegati salvati sul Mac.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if model.scanning {
                    Button("Interrompi") { model.stop() }
                        .fixedSize()
                } else {
                    Button(model.result == nil ? L("Analizza") : L("Analizza di nuovo")) { model.analyze(policy: state.policy) }
                        .buttonStyle(.borderedProminent)
                        .fixedSize()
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

    /// I numeri in evidenza; «Selezionati» segue il segmento aperto, come la barra in fondo.
    private func statStrip(_ r: MailAttachmentsScanResult) -> some View {
        let chosen = model.mode == .duplicates ? model.dupSelectedBytes : model.selectedBytes
        return StatStrip(stats: [
            StatBox(L("Allegati trovati"), r.items.count.formatted(), icon: "paperclip"),
            StatBox(L("Spazio sul Mac"), Bytes.format(r.totalBytes), icon: "internaldrive"),
            StatBox(L("Selezionati"), Bytes.format(chosen), icon: "checkmark.circle", color: .dsBlue)
        ], accent: .dsBlue)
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
            VStack(alignment: .leading, spacing: 0) {
                Picker("", selection: $model.mode) {
                    Text("Tutti gli allegati").tag(MailAttachmentsModel.Mode.all)
                    Text("Doppioni").tag(MailAttachmentsModel.Mode.duplicates)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 280)
                .padding(.horizontal, 12).padding(.bottom, 8)
                if model.mode == .all {
                    HSplitView {
                        summary.frame(minWidth: 260, idealWidth: 300, maxWidth: 360)
                        fileList.frame(minWidth: 420)
                    }
                } else {
                    duplicatesList
                }
            }
            .onChange(of: model.mode) { if model.mode == .duplicates { model.findDuplicates() } }
            .onAppear { if model.mode == .duplicates { model.findDuplicates() } }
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
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(title).lineLimit(1).fontWeight(active ? .semibold : .regular)
                    Spacer()
                    Text(Bytes.format(bytes)).monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.callout)
                SizeBar(fraction: Double(bytes) / Double(max(1, model.result?.totalBytes ?? 1)),
                        tint: active ? Brand.accent : .dsSlate)
                    .accessibilityHidden(true)
                if let note {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(active ? Brand.accent : .primary)
    }

    // MARK: - Doppioni

    /// I filtri di «Tutti gli allegati» non valgono qui: i gruppi si calcolano su tutti gli allegati
    /// trovati (un filtro che nasconde una copia renderebbe falsi i conteggi).
    @ViewBuilder
    private var duplicatesList: some View {
        if model.findingDups {
            ProgressView(model.dupStatus.isEmpty ? L("Confronto gli allegati…") : model.dupStatus)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.dupGroups.isEmpty {
            EmptyStateCard(symbol: "doc.on.doc", color: .dsBlue,
                           title: Text("Nessun doppione"),
                           detail: Text("Nessun allegato sopra i 100 kB è salvato due volte."))
        } else {
            Text("Lo stesso allegato salvato più volte (sopra i 100 kB). Una copia resta sempre: si tiene la più vecchia, preferendo quella dentro Mail.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12).padding(.bottom, 6)
            List {
                ForEach(model.dupGroups) { g in
                    Section {
                        ForEach(g.items) { m in dupRow(m, in: g) }
                    } header: {
                        HStack(spacing: DS.s2) {
                            Image(systemName: "doc.on.doc").foregroundStyle(Color.dsBlue).accessibilityHidden(true)
                            Text("\(g.items.count) copie da \(Bytes.format(g.bytesEach)) – recuperabili \(Bytes.format(g.wasted))")
                                .font(.callout.weight(.semibold))
                        }
                    }
                }
            }
            Divider()
            HStack {
                Text(model.dupStatus).font(.caption).foregroundStyle(.secondary)
                Button("Seleziona i doppioni") { model.selectProposedDuplicates() }
                Button("Deseleziona") { model.dupSelected = [] }
                Spacer()
                Text("Selezionati: \(Bytes.format(model.dupSelectedBytes))").monospacedDigit()
                Button("Sposta i doppioni nel Cestino…") { confirmingDups = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.dupSelected.isEmpty || model.running)
                    .help(model.running ? L("Chiudi prima Mail e Messaggi") : "")
            }
            .padding(12)
            .background(.bar)
        }
    }

    /// Una copia: spunta = va nel Cestino (regola «una copia resta sempre» in `toggleDup`).
    private func dupRow(_ m: MailAttachment, in g: MailDuplicateGroup) -> some View {
        let trashed = model.dupSelected.contains(m.url)
        return HStack(spacing: DS.s2) {
            Toggle(isOn: Binding(get: { model.dupSelected.contains(m.url) },
                                 set: { _ in model.toggleDup(m, in: g) })) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: DS.s2) {
                        Text(m.url.lastPathComponent).font(.body.weight(.medium))
                            .lineLimit(1).truncationMode(.middle)
                        Badge(text: trashed ? L("Va nel Cestino") : L("Si tiene"),
                              color: trashed ? Color.dsOrange : Color.dsGreen)
                        Badge(text: m.source.mailUILabel, color: Brand.accent)
                    }
                    Text(([m.groupName, m.date?.formatted(date: .abbreviated, time: .omitted)] as [String?])
                            .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: DS.s2)
            Text(Bytes.format(m.bytes)).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .help(Finder.short(m.url))
        .contextMenu {
            Button("Apri") { NSWorkspace.shared.open(m.url) }
            Button("Mostra nel Finder") { Finder.reveal(m.url) }
        }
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

            Divider()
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
            .background(.bar)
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
            .frame(width: 56, height: 56)
            .background(.quaternary)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.url.lastPathComponent).font(.headline)
                        .lineLimit(1).truncationMode(.middle)
                    Badge(text: item.source.mailUILabel, color: Brand.accent)
                }
                Text(detail)
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer()
            Text(Bytes.format(item.bytes)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        }
        .contextMenu {
            Button("Apri") { NSWorkspace.shared.open(item.url) }
            Button("Mostra nel Finder") { Finder.reveal(item.url) }
            Button("Copia il percorso") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.url.path, forType: .string)
            }
        }
        .task(id: item.url) {
            guard item.kind == .images || item.kind == .video || item.kind == .pdf || item.isPackage else { return }
            thumb = await Thumbnails.load(item.url, size: CGSize(width: 112, height: 112))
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
