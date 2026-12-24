import SwiftUI
import AppKit
import UtilityCore

@MainActor
final class CleanupModel: ObservableObject {
    @Published var findings: [CleanupFinding] = []
    @Published var selected: Set<URL> = []
    @Published var scanning = false
    @Published var lastReport: String?
    @Published var includeDeveloper = true
    /// App aperte in questo momento (identificativi), per avvisare prima di pulire.
    @Published var runningApps: Set<String> = []
    /// Ultima pulizia, ripristinabile con un clic.
    @Published var lastOperationID: String?
    @Published var trashBytes: Int64 = 0

    var selectedBytes: Int64 {
        findings.filter { selected.contains($0.id) }.reduce(0) { $0 + $1.item.bytes }
    }

    struct Group: Identifiable {
        let category: CleanupCategory
        let items: [CleanupFinding]
        var id: String { category.id }
        var bytes: Int64 { items.reduce(0) { $0 + $1.item.bytes } }
    }

    var groups: [Group] {
        let byCat = Dictionary(grouping: findings, by: { $0.category.id })
        return CleanupCatalog.standard.compactMap { cat in
            byCat[cat.id].map { Group(category: cat, items: $0) }
        }
    }

    func scan(policy: SafetyPolicy) {
        scanning = true
        lastReport = nil
        refreshRunningApps()
        let cats = CleanupCatalog.standard.filter { includeDeveloper || !$0.forDevelopers }
        Task {
            // La scansione gira fuori dal thread principale; l'interfaccia si aggiorna qui.
            let found = await Self.scan(cats, policy: policy)
            trashBytes = await Self.trashSize()
            findings = found
            // Preselezionate solo le voci sicure: quelle «da controllare» le spunti tu.
            selected = Set(found.filter { $0.risk == .safe }.map(\.id))
            scanning = false
        }
    }

    nonisolated static func trashSize() async -> Int64 {
        DiskScanner().size(of: URL(fileURLWithPath: NSHomeDirectory() + "/.Trash"))
    }

    nonisolated static func scan(_ cats: [CleanupCategory], policy: SafetyPolicy) async -> [CleanupFinding] {
        CleanupCatalog.scan(cats, policy: policy, appName: appName(for:), isCancelled: { Task.isCancelled })
    }

    /// Nome dell'app installata con questo identificativo (es. "com.spotify.client" → "Spotify").
    nonisolated static func appName(for bundleID: String) -> String? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    func refreshRunningApps() {
        runningApps = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }

    /// Nomi delle app aperte che usano questa voce.
    func openApps(for f: CleanupFinding) -> [String] {
        f.info.bundleIDs.filter { runningApps.contains($0) }.map { Self.appName(for: $0) ?? $0 }
    }

    func clean(policy: SafetyPolicy) {
        let items = findings.filter { selected.contains($0.id) }.map(\.item)
        scanning = true
        Task {
            let report = await Trash.move(items, policy: policy, kind: "Pulizia disco")
            lastOperationID = report.operationID
            let reasons: [String] = report.skipped.prefix(3).map { "\($0.url.lastPathComponent) (\($0.reason))" }
            var text = L("Spostati nel Cestino \(report.moved.count) elementi (\(Bytes.format(report.bytes))).")
            if !report.skipped.isEmpty {
                let list = reasons.joined(separator: "; ")
                text += L(" Saltati \(report.skipped.count): \(list).")
            }
            lastReport = text + L(" Lo spazio si libera svuotando il Cestino.")
            findings.removeAll { report.moved.contains($0.id) }
            selected.subtract(report.moved)
            scanning = false
        }
    }

    func restoreLast() {
        guard let id = lastOperationID else { return }
        lastReport = Restore.run(id) ?? L("Questa pulizia è già stata ripristinata.")
        lastOperationID = nil
        findings = []
    }
}

struct CleanupView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject private var model = ModelStore.shared.cleanup
    @State private var confirming = false
    /// Categorie chiuse dall'utente (di partenza sono tutte aperte).
    @State private var collapsedCategories: Set<String> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Colore del gruppo «Pulizia e salute».
    private let tint = Color.dsTeal

    var body: some View {
        ModulePage(.cleanup, subtitle: L("Cache, log e residui. Clicca una voce per sapere cos'è. Tutto finisce nel Cestino.")) {
            Toggle("Includi strumenti di sviluppo (Xcode, Gradle, npm)", isOn: $model.includeDeveloper)
            Spacer()
            if model.trashBytes > 100_000_000 {
                Button("Cestino: \(Bytes.format(model.trashBytes))", systemImage: "trash") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: NSHomeDirectory() + "/.Trash"))
                }
                .help("Lo spazio dei file nel Cestino torna libero solo quando lo svuoti.")
            }
            analyzeButton
        } content: {
          VStack(alignment: .leading, spacing: 0) {
            if model.scanning {
                VStack(spacing: DS.s4) {
                    IconBadge(symbol: Module.cleanup.icon, color: tint, size: 56, style: .soft)
                    ProgressView("Analisi in corso…")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.findings.isEmpty {
                EmptyStateCard(symbol: Module.cleanup.icon, color: tint,
                               title: Text("Premi «Analizza»"),
                               detail: Text(model.lastReport ?? L("Vedrai cosa si può eliminare, e perché, prima di toccare qualsiasi cosa.")),
                               highlights: [
                                   EmptyStateHighlight("magnifyingglass", title: Text("Cosa controlla"),
                                                       text: Text("Cache, registri e residui di app disinstallate: file che il Mac sa ricreare da solo.")),
                                   EmptyStateHighlight("arrow.uturn.backward", title: Text("Niente si perde"),
                                                       text: Text("Tutto va nel Cestino e ogni pulizia si può rimettere a posto da «Cronologia e regole».")),
                                   EmptyStateHighlight("checklist", title: Text("Decidi tu"),
                                                       text: Text("Prima vedi l'elenco completo, voce per voce, con il perché. Non si sposta nulla senza la tua conferma."))
                               ],
                               tip: Text("Se programmi, attiva «Includi strumenti di sviluppo» per vedere anche le cache di Xcode, Gradle e npm.")) {
                    Button("Analizza", systemImage: "magnifyingglass") { model.scan(policy: state.policy) }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.scanning)
                    if model.lastOperationID != nil {
                        Button("Ripristina: rimetti tutto com'era") { model.restoreLast() }
                    }
                }
            } else {
                StatStrip(stats: stats, accent: tint)
                    .padding(.horizontal, DS.s5).padding(.bottom, DS.s2)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: DS.s4) {
                        ForEach(model.groups) { group in
                            categoryCard(group)
                        }
                    }
                    .padding(.horizontal, DS.s5).padding(.vertical, DS.s2)
                }
                footer
            }
          }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshRunningApps()
        }
        .confirmationDialog("Spostare nel Cestino \(model.selected.count) elementi?",
                            isPresented: $confirming) {
            Button("Sposta nel Cestino (\(Bytes.format(model.selectedBytes)))", role: .destructive) {
                model.clean(policy: state.policy)
            }
        } message: {
            Text(confirmMessage)
        }
    }

    /// «Analizza» è l'azione principale finché non ci sono risultati; dopo passa in secondo piano.
    @ViewBuilder
    private var analyzeButton: some View {
        let title = model.findings.isEmpty ? L("Analizza") : L("Analizza di nuovo")
        if model.findings.isEmpty {
            Button(title, systemImage: "magnifyingglass") { model.scan(policy: state.policy) }
                .buttonStyle(.borderedProminent)
                .disabled(model.scanning)
        } else {
            Button(title, systemImage: "arrow.clockwise") { model.scan(policy: state.policy) }
                .buttonStyle(.bordered)
                .disabled(model.scanning)
        }
    }

    /// I numeri in testa ai risultati: quanto si può liberare, quanto è selezionato, quanto va guardato.
    private var stats: [StatBox] {
        let total = model.findings.reduce(Int64(0)) { $0 + $1.item.bytes }
        let review = model.findings.filter { $0.risk == .review }.reduce(Int64(0)) { $0 + $1.item.bytes }
        var boxes = [
            StatBox(L("Si può liberare"), Bytes.format(total), icon: "internaldrive"),
            StatBox(L("Selezionato"), Bytes.format(model.selectedBytes), icon: "checklist", color: tint)
        ]
        if review > 0 {
            boxes.append(StatBox(L("Da controllare"), Bytes.format(review),
                                 icon: "exclamationmark.triangle", color: .dsOrange))
        }
        return boxes
    }

    private func toggleCategory(_ id: String) {
        if collapsedCategories.contains(id) { collapsedCategories.remove(id) } else { collapsedCategories.insert(id) }
    }

    /// Una categoria come riquadro richiudibile: testata con icona, nome e peso, poi le voci.
    private func categoryCard(_ group: CleanupModel.Group) -> some View {
        let cat = group.category
        let collapsed = collapsedCategories.contains(group.id)
        let toReview = group.items.filter { $0.risk == .review }.count
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if reduceMotion { toggleCategory(group.id) } else { withAnimation(.easeOut(duration: 0.15)) { toggleCategory(group.id) } }
            } label: {
                HStack(alignment: .center, spacing: DS.s3) {
                    IconBadge(symbol: Self.icon(for: cat), color: tint, size: 36, style: .soft)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: DS.s2) {
                            Text(cat.name).font(.headline)
                            if toReview > 0 {
                                Badge(text: L("\(toReview) da controllare"), color: .dsOrange)
                            }
                        }
                        Text(cat.detail)
                            .font(.callout).foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: DS.s2)
                    Text(Bytes.format(group.bytes))
                        .font(.headline).monospacedDigit()
                        .foregroundStyle(tint)
                    Image(systemName: "chevron.down")
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(collapsed ? -90 : 0))
                        .accessibilityHidden(true)
                }
                .padding(DS.s4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            .accessibilityHint(collapsed ? Text("Mostra i dettagli") : Text("Nascondi i dettagli"))

            if !collapsed {
                Divider().padding(.horizontal, DS.s4)

                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(group.items.enumerated()), id: \.element.id) { index, f in
                        if index > 0 { Divider().padding(.leading, 44) }
                        CleanupRow(finding: f, selected: binding(f.id), openApps: model.openApps(for: f))
                            .padding(.vertical, DS.s2)
                    }
                }
                .padding(.horizontal, DS.s4).padding(.vertical, DS.s1)
            }
        }
        .omniCard(accent: tint)
    }

    /// Simbolo illustrativo per ogni categoria del catalogo (solo grafica).
    private static func icon(for cat: CleanupCategory) -> String {
        switch cat.id {
        case "user-caches": "archivebox"
        case "user-logs": "doc.text"
        case "installed-installers": "shippingbox"
        case "mail-downloads": "paperclip"
        case "ios-updates": "arrow.down.app"
        case "ios-backups": "iphone"
        case "sandbox-caches": "bag"
        case "old-downloads": "arrow.down.circle"
        case "simulator-caches": "ipad.and.iphone"
        case "gradle", "npm": "shippingbox.fill"
        default: cat.id.hasPrefix("xcode") ? "hammer" : "folder"
        }
    }

    private var confirmMessage: String {
        let open = Set(model.findings.filter { model.selected.contains($0.id) }.flatMap { model.openApps(for: $0) })
        let names = open.sorted().joined(separator: ", ")
        let warn = open.isEmpty ? "" : L("Sono ancora aperte: \(names). Chiudile prima, o alcuni file verranno saltati. ")
        return warn + L("Potrai recuperare tutto dal Cestino finché non lo svuoti.")
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: DS.s3) {
                if let r = model.lastReport {
                    Text(r).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if model.lastOperationID != nil {
                    Button("Ripristina", systemImage: "arrow.uturn.backward") { model.restoreLast() }
                }
                Spacer()
                Text("Selezionati: \(Bytes.format(model.selectedBytes))")
                    .font(.headline).monospacedDigit()
                Button("Sposta nel Cestino…", systemImage: "trash") { confirming = true }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(model.selected.isEmpty)
            }
            .padding(.horizontal, DS.s5).padding(.vertical, DS.s4)
            .background(.bar)   // barra d'azione di sistema (diventa opaca con «Riduci trasparenza»)
        }
    }

    private func binding(_ id: URL) -> Binding<Bool> {
        Binding(get: { model.selected.contains(id) },
                set: { on in if on { model.selected.insert(id) } else { model.selected.remove(id) } })
    }
}

/// Una voce della pulizia: casella, nome comprensibile, peso; cliccando si apre il dettaglio.
struct CleanupRow: View {
    let finding: CleanupFinding
    @Binding var selected: Bool
    let openApps: [String]
    @State private var expanded = false
    @State private var children: [DiskItem]?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: DS.s2) {
            HStack(alignment: .center, spacing: DS.s3) {
                Toggle("", isOn: $selected).labelsHidden()
                ResultIcon(path: finding.item.url.path, fallbackSymbol: "folder", color: .dsTeal, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(finding.info.title).font(.headline).lineLimit(1)
                        if finding.risk == .review {
                            Badge(text: L("da controllare"), color: .dsOrange)
                        }
                        if !openApps.isEmpty {
                            Badge(text: L("\(openApps.joined(separator: ", ")) aperta"), color: Self.openAppColor)
                        }
                    }
                    Text(finding.item.url.lastPathComponent)
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text(Bytes.format(finding.item.bytes))
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                actions
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if reduceMotion { expanded.toggle() } else { withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() } }
            }

            if expanded { detail }
        }
        .contextMenu {
            Button("Chiedi all'AI cos'è", systemImage: "sparkles") { askAI() }
            Button("Mostra nel Finder") { Finder.reveal(finding.item.url) }
        }
    }

    /// Finder e AI sempre a portata di clic, senza dover scoprire il menu contestuale.
    private var actions: some View {
        HStack(spacing: DS.s1) {
            Button { Finder.reveal(finding.item.url) } label: { Image(systemName: "folder") }
                .help(L("Mostra nel Finder"))
                .accessibilityLabel(Text("Mostra nel Finder"))
            Button { askAI() } label: { Image(systemName: "sparkles") }
                .help(L("Chiedi all'AI cos'è"))
                .accessibilityLabel(Text("Chiedi all'AI cos'è"))
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
    }

    private func askAI() {
        let personal = AIPrivacy.isPersonal(finding.item.url)
        ExplainCenter.shared.ask(AIPrivacy.safeName(finding.item.url, isDirectory: finding.item.isDirectory),
                                 context: "Voce proposta dalla pulizia del disco di un Mac (categoria: \(finding.category.name)). Percorso: \(AIPrivacy.safePath(finding.item.url)). Dimensione: \(Bytes.format(finding.item.bytes))."
                                    + (personal ? " " + AIPrivacy.personalNote : ""),
                                 shownAs: finding.item.url.lastPathComponent)
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 8) {
            labeled(L("Che cos'è"), finding.info.what)
            labeled(L("Se la elimini"), finding.info.effect)
            if !openApps.isEmpty {
                labeled(L("Attenzione"), L("\(openApps.joined(separator: ", ")) è aperta: chiudila prima di pulire, o alcuni file verranno saltati."))
            }
            Text("Percorso: \(Finder.short(finding.item.url))")
                .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)

            if finding.item.isDirectory {
                Text("Contenuto").font(.caption.bold()).foregroundStyle(.secondary)
                if let children {
                    if children.isEmpty {
                        Text("Nessuna sottocartella leggibile.").font(.caption).foregroundStyle(.secondary)
                    }
                    let top = max(1, children.first?.bytes ?? 1)
                    ForEach(children.prefix(12)) { c in
                        HStack(spacing: 8) {
                            Image(systemName: c.isDirectory ? "folder" : "doc").foregroundStyle(.secondary).frame(width: 14)
                            Text(c.url.lastPathComponent).font(.caption).lineLimit(1).truncationMode(.middle)
                                .frame(width: 260, alignment: .leading)
                            SizeBar(fraction: Double(c.bytes) / Double(top), tint: .dsTeal)
                            Text(Bytes.format(c.bytes)).font(.caption).monospacedDigit()
                                .foregroundStyle(.secondary).frame(width: 70, alignment: .trailing)
                        }
                        .contextMenu { Button("Mostra nel Finder") { Finder.reveal(c.url) } }
                    }
                    if children.count > 12 {
                        Text("…e altri \(children.count - 12) elementi").font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    HStack { ProgressView().controlSize(.small); Text("Misuro le sottocartelle…").font(.caption) }
                        .task { children = await Self.measure(finding.item.url) }
                }
            }

            Button("Mostra nel Finder") { Finder.reveal(finding.item.url) }
                .buttonStyle(.link).font(.caption)
        }
        .padding(DS.s3)
        .background(Color.dsTeal.opacity(0.07), in: RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous)
            .strokeBorder(Color.dsTeal.opacity(0.15)))
        .padding(.leading, 28)
    }

    private func labeled(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption.bold()).foregroundStyle(Color.dsTeal)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Giallo leggibile sia su scuro sia su chiaro (il .yellow di sistema sparisce sul bianco).
    static let openAppColor = Color(dark: 0xFACC15, light: 0xA16207)

    nonisolated static func measure(_ url: URL) async -> [DiskItem] {
        DiskScanner().children(of: url, isCancelled: { Task.isCancelled })
    }
}

struct Badge: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(.caption2.bold())
            .lineLimit(1)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.14), in: Capsule())
            .overlay(Capsule().strokeBorder(color.opacity(0.25)))
    }
}
