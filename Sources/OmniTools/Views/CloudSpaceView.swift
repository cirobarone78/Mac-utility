import SwiftUI
import AppKit
import UtilityCore

@MainActor
final class CloudSpaceModel: ObservableObject {
    static let shared = CloudSpaceModel()

    @Published var report: CloudSpaceReport?
    @Published var selected: Set<URL> = []
    /// I file non usati da almeno questi mesi vengono proposti.
    @Published var months = 6
    @Published var scanning = false
    @Published var working = false
    @Published var status = ""
    @Published var message: String?
    private var task: Task<Void, Never>?

    var candidates: [CloudDownload] { report?.candidates ?? [] }
    var selectedItems: [CloudDownload] { candidates.filter { selected.contains($0.url) } }
    var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.bytes } }

    /// - Parameter keepMessage: true dopo una rimozione, per lasciare visibile il suo esito.
    func scan(policy: SafetyPolicy, keepMessage: Bool = false) {
        task?.cancel()
        scanning = true
        status = ""
        if !keepMessage { message = nil }
        let wanted = months
        let box = WeakRef(self)
        task = Task {
            let found = await Self.find(months: wanted, policy: policy) { msg in
                Task { @MainActor in box.value?.status = msg }
            }
            if Task.isCancelled {
                if !keepMessage { message = L("Analisi interrotta: l'elenco può essere incompleto.") }
            }
            report = found
            // Niente è preselezionato: la rimozione del download non passa dal Cestino, scegli tu.
            selected = []
            scanning = false
        }
    }

    func cancel() { task?.cancel() }

    nonisolated static func find(months: Int, policy: SafetyPolicy,
                                 progress: @escaping @Sendable (String) -> Void) async -> CloudSpaceReport {
        CloudEvict.scan(months: months, policy: policy, progress: progress, isCancelled: { Task.isCancelled })
    }

    func evict(policy: SafetyPolicy) {
        let chosen = selectedItems
        guard !chosen.isEmpty else { return }
        working = true
        status = L("Rimuovo il download di \(chosen.count) file…")
        Task {
            let r = await Self.run(chosen, policy: policy)
            var parts: [String] = []
            if !r.evicted.isEmpty {
                parts.append(L("Download rimosso per \(r.evicted.count) file (\(Bytes.format(r.bytes))). Sono ancora su iCloud: nel Finder hanno la nuvoletta e si riscaricano aprendoli."))
            }
            if !r.skipped.isEmpty {
                let list = r.skipped.prefix(3).map { "\($0.url.lastPathComponent) (\($0.reason))" }.joined(separator: "; ")
                parts.append(L("Saltati \(r.skipped.count): \(list)."))
            }
            let summary = parts.joined(separator: " ")
            working = false
            message = summary.isEmpty ? nil : summary
            scan(policy: policy, keepMessage: true)
        }
    }

    nonisolated static func run(_ items: [CloudDownload], policy: SafetyPolicy) async -> CloudEvict.Result {
        CloudEvict.evict(items, policy: policy)
    }
}

struct CloudSpaceView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject private var model = CloudSpaceModel.shared
    @State private var confirming = false

    /// Colore del gruppo (Spazio): lo stesso della testata.
    private var accent: Color { Module.cloudSpace.group.map { SidebarGroup($0).color } ?? Brand.accent }

    var body: some View {
        ModulePage(.cloudSpace,
                   subtitle: L("I file di iCloud Drive che occupano spazio sul Mac anche se non li apri da mesi. Si può togliere la copia sul Mac: il file resta su iCloud.")) {
            controls
        } content: {
          VStack(alignment: .leading, spacing: 0) {
            if let r = model.report { tiles(r) }
            if let m = model.message {
                Text(m).font(.callout).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(DS.s3)
                    .background(accent.opacity(0.1), in: RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous))
                    .padding(.horizontal, 20).padding(.bottom, 8)
            }
            content
          }
        }
        .confirmationDialog("Rimuovere il download di \(model.selected.count) file (\(Bytes.format(model.selectedBytes)))?",
                            isPresented: $confirming, titleVisibility: .visible) {
            Button("Rimuovi download", role: .destructive) { model.evict(policy: state.policy) }
        } message: {
            Text(L("I file NON vengono cancellati: restano su iCloud e nel Finder compaiono con la nuvoletta.") + " "
                 + L("Dal Mac sparisce solo la copia scaricata, quindi questa operazione non passa dal Cestino e non ha «Ripristina»: per riavere un file basta aprirlo (serve Internet, e i file grandi richiedono tempo).") + " "
                 + L("Vengono toccati solo i file già caricati del tutto su iCloud."))
        }
    }

    private var controls: some View {
        HStack {
            Button(model.report == nil ? L("Analizza") : L("Analizza di nuovo")) { model.scan(policy: state.policy) }
                .buttonStyle(.borderedProminent).disabled(model.scanning || model.working)
            Picker("Non aperti da", selection: $model.months) {
                Text("3 mesi").tag(3)
                Text("6 mesi").tag(6)
                Text("1 anno").tag(12)
                Text("2 anni").tag(24)
            }
            .frame(maxWidth: 230).disabled(model.scanning || model.working)
            if model.scanning { Button("Interrompi") { model.cancel() } }
            if !model.selected.isEmpty {
                Button("Rimuovi download di \(model.selected.count) file (\(Bytes.format(model.selectedBytes)))") { confirming = true }
                    .disabled(model.scanning || model.working)
            }
            Spacer()
        }
    }

    private func tiles(_ r: CloudSpaceReport) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: DS.s3)], spacing: DS.s3) {
            tile(L("Scaricato da iCloud sul Mac"), Bytes.format(r.downloadedBytes), "icloud.and.arrow.down")
            tile(L("Liberabile (non usati da \(monthsLabel))"), Bytes.format(r.freeableBytes), "arrow.up.bin")
            tile(L("File proposti"), "\(r.candidates.count)", "doc.on.doc")
        }
        .padding(.horizontal, 20).padding(.bottom, 10)
    }

    private var monthsLabel: String {
        switch model.months {
        case 12: return L("1 anno")
        case 24: return L("2 anni")
        default: return L("\(model.months) mesi")
        }
    }

    private func tile(_ title: String, _ value: String, _ icon: String) -> some View {
        HStack(spacing: DS.s3) {
            IconBadge(symbol: icon, color: accent, size: 36, style: .soft)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Text(value).font(.title3.bold().monospacedDigit())
            }
            Spacer(minLength: 0)
        }
        .padding(DS.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .omniCard(accent: accent)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var content: some View {
        if model.scanning || model.working {
            ProgressView(model.status.isEmpty ? L("Analisi in corso…") : model.status)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let r = model.report {
            List {
                iCloudSection(r)
                if !r.others.isEmpty { othersSection(r.others) }
            }
        } else {
            EmptyStateCard(symbol: "icloud.and.arrow.down", color: accent,
                           title: Text("Premi «Analizza»"),
                           detail: Text("Guarda solo i file già scaricati: non fa scaricare nulla e non tocca niente finché non confermi."),
                           highlights: [
                               EmptyStateHighlight("icloud", title: Text("Cosa controlla"),
                                                   text: Text("I file di iCloud Drive già scaricati sul Mac che non apri da mesi.")),
                               EmptyStateHighlight("icloud.and.arrow.up", title: Text("Come funziona"),
                                                   text: Text("Si toglie solo la copia sul Mac: il file resta su iCloud e puoi riscaricarlo quando serve.")),
                               EmptyStateHighlight("hand.raised", title: Text("Decidi tu"),
                                                   text: Text("Non fa scaricare nulla e non tocca niente finché non confermi."))
                           ]) {
                Button("Analizza") { model.scan(policy: state.policy) }
                    .buttonStyle(.borderedProminent).disabled(model.scanning || model.working)
            }
        }
    }

    @ViewBuilder
    private func iCloudSection(_ r: CloudSpaceReport) -> some View {
        Section {
            if !r.iCloudFound {
                Text("Su questo Mac non c'è iCloud Drive.").foregroundStyle(.secondary)
            } else if r.candidates.isEmpty {
                Text("Nessun file scaricato, già al sicuro su iCloud e non usato da \(monthsLabel) (sopra 1 MB).")
                    .foregroundStyle(.secondary)
            } else {
                Text("«Rimuovi download» toglie dal Mac solo la copia scaricata. Il file resta su iCloud e si riscarica aprendolo. Non è ripristinabile dal Cestino perché nulla viene cancellato.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(r.candidates) { item in row(item) }
            }
        } header: {
            HStack {
                Toggle(isOn: Binding(
                    get: { !r.candidates.isEmpty && r.candidates.allSatisfy { model.selected.contains($0.url) } },
                    set: { on in model.selected = on ? Set(r.candidates.map(\.url)) : [] })) {
                    Text("iCloud Drive: scaricati e non usati da \(monthsLabel)").font(.callout.bold())
                }
                .disabled(r.candidates.isEmpty)
                Spacer()
                Text(Bytes.format(r.freeableBytes)).font(.caption.monospacedDigit())
            }
        }
    }

    private func row(_ item: CloudDownload) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Toggle("", isOn: Binding(get: { model.selected.contains(item.url) },
                                     set: { if $0 { model.selected.insert(item.url) } else { model.selected.remove(item.url) } }))
                .labelsHidden()
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.url.lastPathComponent).lineLimit(1)
                    Badge(text: L("resta su iCloud · si riscarica"), color: .orange)
                }
                Text(Finder.short(item.url.deletingLastPathComponent())).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text(usage(item.lastUsed)).font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer()
            Text(Bytes.format(item.bytes)).font(.callout.monospacedDigit())
        }
        .contextMenu {
            Button("Mostra nel Finder") { Finder.reveal(item.url) }
        }
    }

    private func othersSection(_ others: [OtherCloudSpace]) -> some View {
        Section {
            Text("Per Google Drive, OneDrive e simili OmniTools mostra solo quanto spazio occupano sul Mac. Per liberarlo: nel Finder fai clic destro sulla cartella o sul file e scegli «Rimuovi download» (in alcune app si chiama «Rendi disponibile solo online» o «Libera spazio»). Il file resta nel cloud.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(others) { other in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(other.name)
                        Text("\(other.downloadedFiles) file scaricati sul Mac").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(Bytes.format(other.downloadedBytes)).font(.callout.monospacedDigit())
                    Button("Mostra nel Finder") { NSWorkspace.shared.open(other.url) }
                }
            }
        } header: {
            Text("Altri servizi cloud").font(.callout.bold())
        }
    }

    private func usage(_ d: Date?) -> String {
        guard let d else { return L("ultimo uso sconosciuto") }
        let days = Int(Date().timeIntervalSince(d) / 86_400)
        if days < 60 { return L("usato \(days) giorni fa") }
        if days < 730 { return L("non usato da \(days / 30) mesi") }
        return L("non usato da \(days / 365) anni")
    }
}
