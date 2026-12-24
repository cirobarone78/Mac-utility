import SwiftUI
import Photos
import UIKit

/// Cosa occupa spazio nella libreria di Foto: foto e video salvati da WhatsApp, video grandi, screenshot.
/// I file dentro WhatsApp non sono raggiungibili da nessuna app: qui ci sono quelli finiti nel rullino.
@MainActor
final class SpaceModel: ObservableObject {
    enum Category: String, CaseIterable, Identifiable {
        case whatsapp = "WhatsApp", videos = "Video grandi", screenshots = "Screenshot"
        var id: String { rawValue }
        /// Nome mostrato nel selettore (tradotto; il rawValue resta l'identificativo).
        var title: String {
            switch self {
            case .whatsapp: "WhatsApp"
            case .videos: L("Video grandi")
            case .screenshots: L("Screenshot")
            }
        }
        var icon: String {
            switch self {
            case .whatsapp: "bubble.left.and.bubble.right"
            case .videos: "video"
            case .screenshots: "camera.viewfinder"
            }
        }
    }

    struct Item: Identifiable, Hashable {
        let id: String
        var bytes: Int64
        /// Falso = `bytes` è una stima: a schermo va sempre con «~».
        var isExact: Bool
        let date: Date?
        let isVideo: Bool
        let duration: TimeInterval
        let isFavorite: Bool
    }

    /// Un mese di screenshot.
    struct Month: Identifiable {
        let id: String
        let title: String
        let items: [Item]
        let bytes: Int64
    }

    /// Conteggio e byte di un insieme di elementi; esatto solo se lo sono tutti.
    struct Total: Equatable {
        var count = 0
        var bytes: Int64 = 0
        var isExact = true

        mutating func add(_ item: Item) {
            count += 1
            bytes += item.bytes
            if !item.isExact { isExact = false }
        }
        var sizeText: String { SpaceModel.sizeText(bytes, isExact: isExact) }
    }

    /// Avanzamento della lettura delle dimensioni esatte.
    struct ExactProgress: Equatable {
        let done: Int
        let total: Int
    }

    struct Library {
        var items: [Item] = []
        var months: [Month] = []
        var assets: [String: PHAsset] = [:]
        /// Video da misurare, dal più pesante secondo la stima.
        var toMeasure: [PHAsset] = []
        var noWhatsAppAlbum = false
    }

    /// Nelle prove sul simulatore i video sono piccolissimi: lì la soglia è zero.
    nonisolated static let largeVideoBytes: Int64 = TestOption.isOn("omniVideo") ? 0 : 50_000_000
    nonisolated static let blockSize = 32

    @Published var category: Category = .whatsapp
    /// Gli elementi mostrati (per i video, solo quelli sopra la soglia).
    @Published private(set) var items: [Item] = [] { didSet { recount() } }
    @Published private(set) var months: [Month] = []
    @Published private(set) var selected: Set<String> = [] { didSet { recount() } }
    @Published private(set) var total = Total()
    @Published private(set) var selection = Total()
    @Published private(set) var loading = false
    @Published private(set) var deleting = false
    @Published private(set) var exactProgress: ExactProgress?
    @Published private(set) var message: String?
    @Published private(set) var noWhatsAppAlbum = false
    /// Quanti elementi non preferiti ci sono, e quanti di questi sono selezionati.
    private(set) var selectableCount = 0
    private var selectedSelectable = 0

    /// Tutti gli elementi letti, in ordine fisso; `positions` trova un elemento dal suo id.
    private var all: [Item] = []
    private var positions: [String: Int] = [:]
    private var assets: [String: PHAsset] = [:]
    private var pending: [PHAsset] = []
    private var measureTotal = 0
    private var loadTask: Task<Void, Never>?
    private var exactTask: Task<Void, Never>?
    private var visible = false

    /// «1,2 GB» se esatto, «~1,2 GB» se stimato.
    nonisolated static func sizeText(_ bytes: Int64, isExact: Bool) -> String {
        let text = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return isExact ? text : "~" + text
    }

    func asset(_ id: String) -> PHAsset? { assets[id] }

    // MARK: Lettura

    func appear() {
        visible = true
        if all.isEmpty { if !loading { load() } } else { measureExactSizes() }
    }

    /// Fuori dalla sezione non si lavora: al ritorno si riprende da dove si era.
    func disappear() {
        visible = false
        guard exactTask != nil else { return }
        stopMeasuring()
        showMeasured()
    }

    func load(keepingMessage: Bool = false) {
        loadTask?.cancel()
        stopMeasuring()
        loading = true
        if !keepingMessage { message = nil }
        selected = []
        show(Library())
        let category = category
        loadTask = Task {
            let library = await Self.fetch(category)
            if Task.isCancelled { return }
            show(library)
            loading = false
            measureExactSizes()
        }
    }

    private func show(_ library: Library) {
        all = library.items
        assets = library.assets
        pending = library.toMeasure
        measureTotal = library.toMeasure.count
        noWhatsAppAlbum = library.noWhatsAppAlbum
        months = library.months
        indexPositions()
        items = shown()
    }

    private func indexPositions() {
        positions = Dictionary(all.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// I video si filtrano e ordinano sulla dimensione migliore che si ha: esatta, o stima.
    private func shown() -> [Item] {
        guard category == .videos else { return all }
        return all.filter { $0.bytes >= Self.largeVideoBytes }
            .sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.id < $1.id }
    }

    /// Lettura veloce: solo i dati già nella libreria, con dimensioni stimate.
    nonisolated static func fetch(_ category: Category) async -> Library {
        var library = Library()
        let options = PHFetchOptions()
        // Screenshot dal più vecchio (sono quelli da togliere), il resto dal più recente.
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: category == .screenshots)]
        var result: PHFetchResult<PHAsset>?
        switch category {
        case .whatsapp:
            let albums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
            var album: PHAssetCollection?
            albums.enumerateObjects { c, _, stop in
                if c.localizedTitle?.localizedCaseInsensitiveContains("whatsapp") == true { album = c; stop.pointee = true }
            }
            if let album {
                result = PHAsset.fetchAssets(in: album, options: options)
            } else {
                library.noWhatsAppAlbum = true
            }
        case .videos:
            result = PHAsset.fetchAssets(with: .video, options: options)
        case .screenshots:
            // Le immagini caricate nel simulatore non sono segnate come screenshot: lì valgono tutte.
            if !TestOption.isOn("omniScreenshot") {
                options.predicate = NSPredicate(format: "(mediaSubtypes & %d) != 0", PHAssetMediaSubtype.photoScreenshot.rawValue)
            }
            result = PHAsset.fetchAssets(with: .image, options: options)
        }
        var items: [Item] = []
        var assets: [String: PHAsset] = [:]
        var videos: [(asset: PHAsset, bytes: Int64)] = []
        result?.enumerateObjects { asset, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            let bytes = AssetSizer.estimatedBytes(asset)
            let isVideo = asset.mediaType == .video
            assets[asset.localIdentifier] = asset
            items.append(Item(id: asset.localIdentifier, bytes: bytes, isExact: false, date: asset.creationDate,
                              isVideo: isVideo, duration: asset.duration, isFavorite: asset.isFavorite))
            if isVideo { videos.append((asset, bytes)) }
        }
        if category == .screenshots {
            library.months = byMonth(items)
            items = library.months.flatMap(\.items)
        }
        library.items = items
        library.assets = assets
        library.toMeasure = videos.sorted { $0.bytes > $1.bytes }.map(\.asset)
        return library
    }

    /// Mesi nell'ordine degli elementi (già per data); quelli senza data in fondo.
    nonisolated static func byMonth(_ items: [Item]) -> [Month] {
        let calendar = Calendar.current
        var order: [String] = []
        var groups: [String: [Item]] = [:]
        var undated: [Item] = []
        for item in items {
            guard let date = item.date else { undated.append(item); continue }
            let parts = calendar.dateComponents([.year, .month], from: date)
            let key = "\(parts.year ?? 0)-\(parts.month ?? 0)"
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(item)
        }
        var months = order.compactMap { key -> Month? in
            guard let group = groups[key], let date = group.first?.date else { return nil }
            return month(key, title: date.formatted(.dateTime.month(.wide).year()), group)
        }
        if !undated.isEmpty { months.append(month("undated", title: L("Senza data"), undated)) }
        return months
    }

    nonisolated private static func month(_ id: String, title: String, _ items: [Item]) -> Month {
        Month(id: id, title: title, items: items, bytes: items.reduce(0) { $0 + $1.bytes })
    }

    // MARK: Dimensioni esatte dei video

    /// Sostituisce le stime dei video con la dimensione vera, a blocchi. Si misurano anche i video
    /// stimati sotto la soglia: la stima può sbagliare in entrambe le direzioni.
    private func measureExactSizes() {
        guard visible, exactTask == nil, !pending.isEmpty else { return }
        exactProgress = ExactProgress(done: measureTotal - pending.count, total: measureTotal)
        exactTask = Task { [weak self] in
            var lastShown = Date()
            while !Task.isCancelled, let block = self?.nextBlock() {
                let sizes = await SpaceModel.exactSizes(block)
                if Task.isCancelled { return }
                self?.store(sizes, for: block)
                // Al massimo un riordino al secondo: le righe non devono saltare sotto il dito.
                if Date().timeIntervalSince(lastShown) >= 1 {
                    self?.showMeasured()
                    lastShown = Date()
                }
            }
            if Task.isCancelled { return }
            self?.showMeasured()
            self?.stopMeasuring()
        }
    }

    private func stopMeasuring() {
        exactTask?.cancel()
        exactTask = nil
        exactProgress = nil
    }

    private func nextBlock() -> [PHAsset]? {
        pending.isEmpty ? nil : Array(pending.prefix(Self.blockSize))
    }

    nonisolated static func exactSizes(_ block: [PHAsset]) async -> [String: Int64] {
        await withTaskGroup(of: (String, Int64?).self) { group in
            for asset in block {
                group.addTask { (asset.localIdentifier, await AssetSizer.exactVideoBytes(asset)) }
            }
            var sizes: [String: Int64] = [:]
            for await (id, bytes) in group {
                if let bytes { sizes[id] = bytes }
            }
            return sizes
        }
    }

    private func store(_ sizes: [String: Int64], for block: [PHAsset]) {
        let done = Set(block.map(\.localIdentifier))
        pending.removeAll { done.contains($0.localIdentifier) }
        for (id, bytes) in sizes {
            guard let position = positions[id] else { continue }   // eliminato nel frattempo
            all[position].bytes = bytes
            all[position].isExact = true
        }
    }

    private func showMeasured() {
        items = shown()
        // Un video sceso sotto la soglia sparisce dall'elenco: non deve restare selezionato di nascosto.
        let kept = selected.intersection(items.map(\.id))
        if kept.count != selected.count { selected = kept }
        if exactTask != nil {
            exactProgress = ExactProgress(done: measureTotal - pending.count, total: measureTotal)
        }
    }

    // MARK: Selezione (mai automatica; i comandi su più elementi saltano i preferiti)

    private func recount() {
        var total = Total(), selection = Total()
        var selectable = 0, selectedSelectable = 0
        for item in items {
            total.add(item)
            let isSelected = selected.contains(item.id)
            if isSelected { selection.add(item) }
            if !item.isFavorite {
                selectable += 1
                if isSelected { selectedSelectable += 1 }
            }
        }
        selectableCount = selectable
        self.selectedSelectable = selectedSelectable
        self.total = total
        self.selection = selection
    }

    var allSelected: Bool { !selected.isEmpty && selectedSelectable == selectableCount }

    func toggle(_ item: Item) {
        if selected.contains(item.id) { selected.remove(item.id) } else { selected.insert(item.id) }
    }

    func selectAll() { selected = Set(items.lazy.filter { !$0.isFavorite }.map(\.id)) }

    func deselectAll() { selected = [] }

    func isSelected(_ month: Month) -> Bool {
        month.items.contains { selected.contains($0.id) }
            && month.items.allSatisfy { $0.isFavorite || selected.contains($0.id) }
    }

    func toggle(_ month: Month) {
        if isSelected(month) {
            selected.subtract(month.items.map(\.id))
        } else {
            selected.formUnion(month.items.lazy.filter { !$0.isFavorite }.map(\.id))
        }
    }

    /// Sostituisce la selezione: passando da «1 mese» a «1 anno» non devono restare scelti i più recenti.
    func select(olderThanMonths count: Int) {
        guard let limit = Calendar.current.date(byAdding: .month, value: -count, to: Date()) else { return }
        selected = Set(items.filter { (item: Item) -> Bool in
            guard let date = item.date else { return false }
            return !item.isFavorite && date < limit
        }.map(\.id))
        message = selected.isEmpty ? L("Nessuno screenshot così vecchio, a parte eventuali preferiti.") : nil
    }

    // MARK: Eliminazione

    func delete() {
        let chosen = selected.compactMap { assets[$0] }
        guard !chosen.isEmpty, !deleting else { return }
        let freed = selection.sizeText
        deleting = true
        Task {
            defer { deleting = false }
            do {
                // iOS mostra la sua conferma; le foto restano 30 giorni in «Eliminati di recente».
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.deleteAssets(chosen as NSArray)
                }
                message = L("Eliminati \(chosen.count) elementi (\(freed)). Restano 30 giorni in Foto › Eliminati di recente: svuotalo per liberare lo spazio subito.")
                if loading {
                    load(keepingMessage: true)   // la lettura in corso può contenere gli eliminati
                } else {
                    remove(Set(chosen.map(\.localIdentifier)))
                }
            } catch {
                message = L("Nessun elemento eliminato.")
            }
        }
    }

    /// Toglie gli eliminati senza rileggere tutto: le dimensioni esatte già lette restano.
    private func remove(_ gone: Set<String>) {
        all.removeAll { gone.contains($0.id) }
        indexPositions()
        for id in gone { assets[id] = nil }
        pending.removeAll { gone.contains($0.localIdentifier) }
        months = months.compactMap { month in
            let rest = month.items.filter { !gone.contains($0.id) }
            if rest.count == month.items.count { return month }
            return rest.isEmpty ? nil : Self.month(month.id, title: month.title, rest)
        }
        selected.subtract(gone)
        items = shown()
    }
}

struct SpaceScreen: View {
    @StateObject private var model = SpaceModel()
    @State private var authorized = [PHAuthorizationStatus.authorized, .limited].contains(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    @State private var canAsk = PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined

    var body: some View {
        NavigationStack {
            Group {
                if !authorized {
                    welcome
                } else {
                    content
                }
            }
            .navigationTitle("Spazio")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !model.items.isEmpty {
                        if model.category == .screenshots { ageMenu }
                        Button(model.allSelected ? L("Nessuno") : L("Tutti")) {
                            if model.allSelected { model.deselectAll() } else { model.selectAll() }
                        }
                        .disabled(!model.allSelected && model.selectableCount == 0)
                    }
                }
            }
        }
        .onAppear {
            refreshAccess()
            if TestOption.isOn("omniVideo") { model.category = .videos }
            if TestOption.isOn("omniScreenshot") { model.category = .screenshots }
            if authorized { model.appear() }
        }
        .onDisappear { model.disappear() }
        .onChange(of: authorized) { _, allowed in if allowed { model.appear() } }
        .onChange(of: model.category) { _, _ in model.load() }
    }

    /// Il permesso può essere stato dato nella sezione Foto.
    private func refreshAccess() {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        authorized = status == .authorized || status == .limited
        canAsk = status == .notDetermined
    }

    private var welcome: some View {
        WelcomePage(icon: "internaldrive", title: L("Cosa occupa spazio"),
                    text: L("OmniTools misura foto e video sul dispositivo e ti mostra per primi quelli che pesano di più."),
                    note: canAsk ? nil : L("Per vedere cosa pesa consenti l'accesso: Impostazioni › OmniTools › Foto."),
                    actionTitle: canAsk ? L("Consenti l'accesso a Foto") : L("Apri Impostazioni"),
                    actionIcon: canAsk ? "photo.badge.checkmark" : "gear",
                    points: [
                        .init(icon: "video", title: L("Video grandi"),
                              text: L("Dal più pesante, con durata e dimensione."), color: Theme.accent),
                        .init(icon: "camera.viewfinder", title: L("Screenshot vecchi"),
                              text: L("Mese per mese, da togliere in pochi tocchi."), color: WelcomePage.blue),
                        .init(icon: "bubble.left.and.bubble.right", title: L("Foto e video dalle chat"),
                              text: L("Quelli che WhatsApp ha salvato nel rullino."), color: WelcomePage.purple)
                    ]) {
            guard canAsk else { return WelcomePage.openSettings() }
            Task {
                _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                refreshAccess()
            }
        }
    }

    private var content: some View {
        Group {
            if isEmptyResult { emptyList } else if model.category == .screenshots { screenshots } else { list }
        }
        // Su iPad i margini ai lati dell'elenco hanno lo stesso sfondo dell'elenco.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !model.selected.isEmpty { deleteBar }
        }
    }

    private var ageMenu: some View {
        Menu {
            Section("Seleziona più vecchi di…") {
                Button("1 mese") { model.select(olderThanMonths: 1) }
                Button("3 mesi") { model.select(olderThanMonths: 3) }
                Button("1 anno") { model.select(olderThanMonths: 12) }
            }
        } label: {
            Label("Seleziona i più vecchi", systemImage: "calendar")
        }
    }

    /// Sempre a portata di mano, anche in fondo a un elenco lungo.
    private var deleteBar: some View {
        Button(role: .destructive) { model.delete() } label: {
            Label("Elimina \(model.selection.count) (\(model.selection.sizeText))", systemImage: "trash")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(model.deleting)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .padding()
        .background(.bar)
    }

    // MARK: Parti comuni

    private var picker: some View {
        Picker("Cosa", selection: $model.category) {
            ForEach(SpaceModel.Category.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
        }
        .pickerStyle(.segmented)
    }

    @ViewBuilder private var status: some View {
        if model.loading {
            ProgressView("Calcolo le dimensioni…")
        } else if model.items.isEmpty {
            EmptyView()   // lo dice il riquadro di emptyList, a misure finite
        } else if model.total.count == 1 {
            Text(model.total.isExact ? L("1 elemento · \(model.total.sizeText)") : L("1 elemento · \(model.total.sizeText) (stima)"))
                .foregroundStyle(.secondary)
        } else if model.total.isExact {
            Text("\(model.total.count) elementi · \(model.total.sizeText)").foregroundStyle(.secondary)
        } else {
            Text("\(model.total.count) elementi · \(model.total.sizeText) (stima)").foregroundStyle(.secondary)
        }
        if let progress = model.exactProgress {
            ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1))) {
                Text("Dimensioni esatte… \(progress.done) di \(progress.total)")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var emptyText: String {
        switch model.category {
        case .whatsapp: L("Nessuna foto o video di WhatsApp.")
        case .videos: L("Nessun video grande.")
        case .screenshots: L("Nessuno screenshot.")
        }
    }

    @ViewBuilder private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch model.category {
            case .whatsapp:
                if model.noWhatsAppAlbum {
                    Text("Non c'è l'album «WhatsApp» in Foto: WhatsApp non salva nel rullino. I file restano dentro WhatsApp: liberali da WhatsApp › Impostazioni › Spazio e dati › Gestisci spazio.")
                } else {
                    Text("Foto e video che WhatsApp ha salvato nel rullino: restano comunque nelle chat. Per non farli tornare: WhatsApp › Impostazioni › Chat › «Salva nel rullino» spento.")
                }
            case .videos:
                Text("Video più grandi di 50 MB, dal più pesante. Prima di eliminare, se vuoi tenerli, copiali sul Mac con OmniTools › iPhone e iPad.")
            case .screenshots:
                Text("Gli screenshot si accumulano in fretta e quasi mai servono a lungo.")
            }
            if !model.items.isEmpty {
                if model.category == .screenshots {
                    Text("Il segno «~» indica una dimensione stimata.")
                } else {
                    Text("Il segno «~» indica una dimensione stimata: succede per le foto e per alcuni video (modificati, al rallentatore o presenti solo su iCloud).")
                }
                Text("Gli elementi preferiti, con la stella, si selezionano solo toccandoli uno per uno.")
            }
        }
    }

    private var isEmptyResult: Bool { !model.loading && model.items.isEmpty && model.exactProgress == nil }

    private var emptyList: some View {
        List {
            Section { picker }
            if let m = model.message {
                Section { Text(m).font(.callout) }
            }
            Section {
                EmptyCard(icon: model.category.icon, title: emptyText, text: L("Qui non c'è niente da togliere."))
            } footer: {
                footer
            }
            Section { StorageCard() }
        }
        .scrollContentBackground(.hidden)
        .frame(maxWidth: 700)
    }

    // MARK: WhatsApp e video

    private var list: some View {
        List {
            Section {
                picker
                status
            } footer: {
                footer
            }
            if let m = model.message {
                Section { Text(m).font(.callout) }
            }
            Section {
                ForEach(model.items) { item in
                    Button { model.toggle(item) } label: { row(item) }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(model.selected.contains(item.id) ? .isSelected : [])
                }
            }
        }
        .scrollContentBackground(.hidden)
        .frame(maxWidth: 700)   // su iPad righe leggibili, al centro
    }

    private func row(_ item: SpaceModel.Item) -> some View {
        let isSelected = model.selected.contains(item.id)
        let size = SpaceModel.sizeText(item.bytes, isExact: true)
        return HStack(spacing: 12) {
            Thumbnail(asset: model.asset(item.id)).frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(SpaceModel.sizeText(item.bytes, isExact: item.isExact)).bold()
                        .accessibilityLabel(item.isExact ? size : L("circa \(size)"))
                    if item.isFavorite {
                        Image(systemName: "star.fill").font(.caption).foregroundStyle(.yellow)
                            .accessibilityLabel(L("preferito"))
                    }
                }
                HStack(spacing: 6) {
                    if item.isVideo { Text(Duration.seconds(item.duration).formatted(.time(pattern: .minuteSecond))) }
                    if let d = item.date { Text(d, format: .dateTime.day().month().year()) }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title3).foregroundStyle(isSelected ? Color.red : .secondary)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }

    // MARK: Screenshot per mese

    /// Griglia vera e non TileWrap dentro List: con mesi da centinaia di screenshot si creano
    /// solo le miniature visibili.
    private var screenshots: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    picker
                    status
                    footer.font(.footnote).foregroundStyle(.secondary)
                    if let m = model.message { Text(m).font(.callout) }
                }
                .padding(.horizontal)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 10)], spacing: 10,
                          pinnedViews: [.sectionHeaders]) {
                    ForEach(model.months) { month in
                        Section {
                            ForEach(month.items) { item in
                                Button { model.toggle(item) } label: {
                                    ScreenshotTile(asset: model.asset(item.id), item: item,
                                                   isSelected: model.selected.contains(item.id))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(tileLabel(item))
                                .accessibilityAddTraits(model.selected.contains(item.id) ? .isSelected : [])
                            }
                        } header: {
                            monthHeader(month)
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.vertical)
        }
    }

    private func monthHeader(_ month: SpaceModel.Month) -> some View {
        let title = Text("\(month.title) · \(month.items.count) screenshot · \(SpaceModel.sizeText(month.bytes, isExact: false))")
            .font(.subheadline.bold())
        let button = Button(model.isSelected(month) ? L("Deseleziona") : L("Seleziona il mese")) { model.toggle(month) }
            .font(.subheadline)
            .disabled(month.items.allSatisfy(\.isFavorite) && !model.isSelected(month))
        // Con i caratteri grandi il pulsante va a capo.
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { title; Spacer(minLength: 0); button }
            VStack(alignment: .leading, spacing: 4) { title; button }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.bar)
        .padding(.horizontal, -16)   // la fascia del mese arriva ai bordi, le miniature no
    }

    private func tileLabel(_ item: SpaceModel.Item) -> String {
        var parts = [L("Screenshot")]
        if let date = item.date { parts.append(date.formatted(date: .long, time: .shortened)) }
        if item.isFavorite { parts.append(L("preferito")) }
        return parts.joined(separator: ", ")
    }
}

private struct ScreenshotTile: View {
    let asset: PHAsset?
    let item: SpaceModel.Item
    let isSelected: Bool
    @State private var image: UIImage?

    var body: some View {
        SelectableTile(image: image, isBest: item.isFavorite, isSelected: isSelected,
                       caption: item.isFavorite ? L("preferita") : (item.date?.formatted(date: .abbreviated, time: .omitted) ?? ""))
            .task(id: item.id) {
                guard let asset else { return }
                for await loaded in ThumbnailLoader.images(for: asset, side: 220) { image = loaded }
            }
    }
}

/// Miniatura di un elemento della libreria.
private struct Thumbnail: View {
    let asset: PHAsset?
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFill() } else { Rectangle().fill(.quaternary) }
        }
        .task(id: asset?.localIdentifier) {
            guard let asset else { return }
            for await loaded in ThumbnailLoader.images(for: asset, side: 112) { image = loaded }
        }
        .accessibilityHidden(true)
    }
}

private enum ThumbnailLoader {
    /// Prima l'anteprima rapida, poi quella nitida; mai da iCloud. Se la riga esce dallo schermo
    /// la richiesta si annulla, così scorrendo in fretta non si accumulano.
    static func images(for asset: PHAsset, side: CGFloat) -> AsyncStream<UIImage> {
        AsyncStream(UIImage.self, bufferingPolicy: .bufferingNewest(1)) { continuation in
            let options = PHImageRequestOptions()
            options.deliveryMode = .opportunistic
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = false
            let request = PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: side, height: side),
                                                                contentMode: .aspectFill, options: options) { image, info in
                if let image { continuation.yield(image) }
                let degraded = (info?[PHImageResultIsDegradedKey] as? NSNumber)?.boolValue ?? false
                if !degraded { continuation.finish() }
            }
            continuation.onTermination = { _ in PHImageManager.default().cancelImageRequest(request) }
        }
    }
}
