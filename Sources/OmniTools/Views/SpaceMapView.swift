import SwiftUI
import AppKit
import UtilityCore

/// «Mappa dello spazio»: una scansione sola, poi si naviga nell'albero tenuto in memoria.
@MainActor
final class SpaceMapModel: ObservableObject {
    enum Style: String, CaseIterable {
        case sunburst = "Anelli", treemap = "Riquadri"
        /// Nome mostrato (tradotto); il rawValue resta l'identificativo.
        var title: String {
            switch self {
            case .sunburst: L("Anelli")
            case .treemap: L("Riquadri")
            }
        }
    }
    enum Coloring: String, CaseIterable {
        case kind = "Tipo", age = "Età"
        /// Nome mostrato (tradotto); il rawValue resta l'identificativo.
        var title: String {
            switch self {
            case .kind: L("Tipo")
            case .age: L("Età")
            }
        }
    }

    /// Cartella da analizzare quando «Tutto il disco» è spento.
    @Published var folder = URL(fileURLWithPath: NSHomeDirectory())
    @Published var wholeDisk = false
    @Published var style: Style = .sunburst
    @Published var coloring: Coloring = .kind
    /// Voce scelta nell'elenco a destra.
    @Published var selectedID: Int?
    @Published var message: String?

    @Published private(set) var tree: SpaceTree?
    /// Dalla radice alla cartella mostrata.
    @Published private(set) var path: [SpaceNode] = []
    /// Cambia quando cambia l'albero: i disegni in memoria vanno rifatti.
    @Published private(set) var revision = 0
    @Published private(set) var scanning = false
    @Published private(set) var progress = SpaceScanProgress.Snapshot()
    /// La raccolta: elementi messi da parte per il Cestino.
    @Published private(set) var collected: [SpaceNode] = []
    @Published private(set) var trashing = false
    @Published private(set) var lastOperationID: String?

    private var task: Task<Void, Never>?

    init() {}

    var current: SpaceNode? { path.last }
    var collectedBytes: Int64 { collected.reduce(Int64(0)) { $0 + $1.bytes } }

    // MARK: Scansione

    func scan() {
        task?.cancel()
        let target = wholeDisk ? URL(fileURLWithPath: "/") : folder
        var settings = SpaceScanner.Options()
        // Su tutto il disco le cartelle sono centinaia di migliaia: quelle minuscole si riuniscono.
        settings.foldSmallFolders = wholeDisk
        // Una costante: un «var» catturato dal Task darebbe errore di concorrenza.
        let options = settings
        let tracker = SpaceScanProgress()
        scanning = true
        progress = SpaceScanProgress.Snapshot()
        message = nil
        task = Task { [weak self] in
            let ticker = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    if Task.isCancelled { break }
                    self?.progress = tracker.snapshot
                }
            }
            let result = await SpaceScanner.scan(root: target, options: options, progress: tracker)
            ticker.cancel()
            if Task.isCancelled || result.cancelled { return }
            self?.show(result)
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        scanning = false
        message = tree == nil ? L("Analisi annullata.") : L("Analisi annullata: resta la mappa di prima.")
    }

    private func show(_ result: SpaceTree) {
        tree = result
        path = [result.root]
        selectedID = nil
        collected = []
        lastOperationID = nil
        revision += 1
        scanning = false
    }

    // MARK: Navigazione

    /// Entra nelle cartelle indicate, una dentro l'altra a partire da quella mostrata.
    /// Se l'ultima voce non è una cartella apribile, resta selezionata nell'elenco.
    func open(_ chain: [SpaceNode]) {
        var newPath = path
        var selection: Int?
        for node in chain {
            if node.role == .folder, !node.children.isEmpty {
                newPath.append(node)
            } else {
                selection = node.id > 0 ? node.id : nil
                break
            }
        }
        path = newPath
        selectedID = selection
    }

    func goUp() {
        guard path.count > 1 else { return }
        let left = path.removeLast()
        selectedID = left.id
    }

    func go(to index: Int) {
        guard index >= 0, index < path.count else { return }
        path = Array(path.prefix(index + 1))
        selectedID = nil
    }

    // MARK: Raccolta

    func canCollect(_ node: SpaceNode, policy: SafetyPolicy) -> Bool {
        node.isRealItem && !policy.isProtected(node.url)
    }

    func isCollected(_ node: SpaceNode) -> Bool {
        collected.contains { $0.id == node.id }
    }

    @discardableResult
    func collect(_ node: SpaceNode, policy: SafetyPolicy) -> Bool {
        guard node.isRealItem else {
            message = L("«\(node.name)» è un riepilogo: non si può aggiungere alla raccolta.")
            return false
        }
        if policy.isProtected(node.url) {
            message = L("«\(node.name)» è protetto dalle regole di sicurezza: non si può aggiungere alla raccolta.")
            return false
        }
        if isCollected(node) { return false }
        let nodePath = node.url.path
        if let container = collected.first(where: { nodePath.hasPrefix($0.url.path + "/") }) {
            message = L("«\(node.name)» è già dentro «\(container.name)», che è nella raccolta.")
            return false
        }
        // Se si aggiunge una cartella, ciò che conteneva ed era già in raccolta sarebbe contato due volte.
        collected.removeAll { $0.url.path.hasPrefix(nodePath + "/") }
        collected.append(node)
        return true
    }

    /// Elementi trascinati dall'elenco della cartella mostrata.
    func collect(urls: [URL], policy: SafetyPolicy) -> Bool {
        guard let current else { return false }
        var added = false
        var known = false
        for url in urls {
            let wanted = url.standardizedFileURL.path
            guard let node = current.children.first(where: {
                $0.isRealItem && $0.url.standardizedFileURL.path == wanted
            }) else { continue }
            known = true
            if collect(node, policy: policy) { added = true }
        }
        if !known { message = L("Nella raccolta entrano solo gli elementi dell'elenco qui sopra.") }
        return added
    }

    func uncollect(_ node: SpaceNode) {
        collected.removeAll { $0.id == node.id }
    }

    func emptyCollection() {
        collected = []
    }

    func trashCollected(policy: SafetyPolicy) {
        let nodes = collected
        guard !nodes.isEmpty, !trashing else { return }
        trashing = true
        let items = nodes.map {
            DiskItem(url: $0.url, bytes: $0.bytes, isDirectory: $0.role == .folder, modified: $0.modified)
        }
        Task {
            let report = await Trash.move(items, policy: policy, kind: "Mappa dello spazio")
            let movedPaths = Set(report.moved.map { $0.path })
            let gone = Set(nodes.filter { movedPaths.contains($0.url.path) }.map { $0.id })
            remove(gone)
            collected.removeAll { gone.contains($0.id) }
            lastOperationID = report.operationID
            trashing = false
            if report.moved.isEmpty {
                let reason = report.skipped.first?.reason ?? L("errore sconosciuto")
                message = L("Niente spostato: \(reason).")
            } else {
                var text = L("\(report.moved.count) elementi nel Cestino (\(Bytes.format(report.bytes))).")
                if let first = report.skipped.first {
                    text += " " + L("\(report.skipped.count) non spostati: \(first.reason).")
                }
                message = text
            }
        }
    }

    func restoreLast() {
        guard let id = lastOperationID else { return }
        let text = Restore.run(id) ?? L("Operazione già ripristinata.")
        lastOperationID = nil
        message = text + " " + L("Premi «Analizza di nuovo» per aggiornare la mappa.")
    }

    /// Toglie dall'albero ciò che è finito nel Cestino, senza riscandire.
    private func remove(_ ids: Set<Int>) {
        guard var updated = tree, !ids.isEmpty else { return }
        updated.root = updated.root.removing(ids)
        tree = updated
        var newPath = [updated.root]
        for old in path.dropFirst() {
            guard let next = newPath[newPath.count - 1].children.first(where: { $0.id == old.id }) else { break }
            newPath.append(next)
        }
        path = newPath
        if let selected = selectedID, ids.contains(selected) { selectedID = nil }
        revision += 1
    }
}

// MARK: - Colori

/// Colori della mappa: ognuno ha la variante per il tema scuro e per quello chiaro.
enum SpacePalette {
    /// Nello stesso ordine di `SpaceKind`.
    static let kinds: [Color] = [
        Color(dark: 0x60A5FA, light: 0x2563EB),   // documenti
        Color(dark: 0xF472B6, light: 0xDB2777),   // immagini
        Color(dark: 0xA78BFA, light: 0x7C3AED),   // video
        Color(dark: 0xFB923C, light: 0xC2410C),   // audio
        Color(dark: 0xFACC15, light: 0xA16207),   // archivi
        Color(dark: 0x2DD4C8, light: 0x0F766E),   // app
        Color(dark: 0x4ADE80, light: 0x15803D),   // sviluppo
        Color(dark: 0x94A3B8, light: 0x64748B),   // sistema
        Color(dark: 0x7C8AA0, light: 0x8794A6),   // altro
    ]
    /// Nello stesso ordine di `SpaceAge`: dal più recente al più vecchio, poi «data ignota».
    static let ages: [Color] = [
        Color(dark: 0x2DD4C8, light: 0x0F766E),
        Color(dark: 0x4ADE80, light: 0x15803D),
        Color(dark: 0xFACC15, light: 0xA16207),
        Color(dark: 0xFB923C, light: 0xC2410C),
        Color(dark: 0xF87171, light: 0xB91C1C),
        Color(dark: 0x7C8AA0, light: 0x8794A6),
    ]
    static let unattributed = Color(dark: 0x475569, light: 0xB6C0CC)
    static let group = Color(dark: 0x56637A, light: 0xA9B4C2)
    /// Testo sopra i colori: scuro sui toni vivi del tema scuro, bianco su quelli pieni del tema chiaro.
    static let label = Color(dark: 0x04070F, light: 0xFFFFFF)

    static func color(_ kind: SpaceKind) -> Color { kinds[kind.rawValue] }
    static func color(_ age: SpaceAge) -> Color { ages[age.rawValue] }

    static func color(for node: SpaceNode, coloring: SpaceMapModel.Coloring, now: Date) -> Color {
        if node.role == .unattributed { return unattributed }
        if node.role == .group { return group }
        return coloring == .kind ? color(node.kind) : color(SpaceAge.of(node.modified, now: now))
    }

    static func clipped(_ name: String, to count: Int) -> String {
        name.count <= count ? name : String(name.prefix(max(1, count - 1))) + "…"
    }

    static func percent(_ part: Int64, of total: Int64) -> String {
        guard total > 0 else { return "" }
        let value = Double(part) / Double(total) * 100
        return value < 0.1 ? "< 0\(AppLocalization.decimalSeparator)1%" : String(format: "%.1f%%", value).replacingOccurrences(of: ".", with: AppLocalization.decimalSeparator)
    }
}

// MARK: - Disegni

/// Tiene in memoria settori e riquadri: si ricalcolano solo se cambia la cartella, l'albero o la dimensione.
final class SpaceMapLayoutCache {
    private var sunburstKey: [Int] = []
    private var segments: [SunburstSegment] = []
    private var treemapKey: [Int] = []
    private var cells: [TreemapCell] = []

    static let treemapHeader: Double = 15

    func sunburst(_ node: SpaceNode, revision: Int) -> [SunburstSegment] {
        let key = [node.id, revision]
        if key != sunburstKey {
            segments = SpaceLayout.sunburst(node, levels: SunburstGeometry.levels)
            sunburstKey = key
        }
        return segments
    }

    func treemap(_ node: SpaceNode, revision: Int, size: CGSize) -> [TreemapCell] {
        let width = Int(size.width.rounded(.down)), height = Int(size.height.rounded(.down))
        let key = [node.id, revision, width, height]
        if key != treemapKey {
            cells = SpaceLayout.treemap(node, in: CGRect(x: 0, y: 0, width: width, height: height),
                                        header: Self.treemapHeader)
            treemapKey = key
        }
        return cells
    }
}

/// Misure del grafico ad anelli dentro uno spazio dato.
struct SunburstGeometry {
    static let levels = 5

    let center: CGPoint
    let outer: Double
    let hole: Double

    init(size: CGSize) {
        center = CGPoint(x: size.width / 2, y: size.height / 2)
        outer = max(40, Double(min(size.width, size.height)) / 2 - 8)
        hole = outer * 0.24
    }

    private func offset(_ point: CGPoint) -> (dx: Double, dy: Double) {
        (dx: Double(point.x - center.x), dy: Double(point.y - center.y))
    }

    /// 0 = centro, 1…levels = anelli, nil = fuori.
    func ringIndex(at point: CGPoint) -> Int? {
        let d = offset(point)
        return SpaceLayout.ring(radius: (d.dx * d.dx + d.dy * d.dy).squareRoot(),
                                hole: hole, outer: outer, levels: Self.levels)
    }

    func segment(at point: CGPoint, in segments: [SunburstSegment]) -> SunburstSegment? {
        guard let index = ringIndex(at: point), index > 0 else { return nil }
        let d = offset(point)
        return SpaceLayout.hit(segments, ring: index, angle: SpaceLayout.angle(dx: d.dx, dy: d.dy))
    }

    func path(for segment: SunburstSegment) -> Path {
        let bounds = SpaceLayout.ringBounds(segment.depth, hole: hole, outer: outer, levels: Self.levels)
        let outerRadius = CGFloat(bounds.outer), innerRadius = CGFloat(bounds.inner)
        var path = Path()
        if segment.end - segment.start >= 2 * Double.pi - 0.0001 {
            // Giro completo: due cerchi, riempiti «a ciambella».
            path.addEllipse(in: CGRect(x: center.x - outerRadius, y: center.y - outerRadius,
                                       width: outerRadius * 2, height: outerRadius * 2))
            path.addEllipse(in: CGRect(x: center.x - innerRadius, y: center.y - innerRadius,
                                       width: innerRadius * 2, height: innerRadius * 2))
            return path
        }
        // Gli angoli dei settori partono dall'alto; quelli di SwiftUI da destra.
        let from = Angle.radians(segment.start - Double.pi / 2)
        let to = Angle.radians(segment.end - Double.pi / 2)
        path.addArc(center: center, radius: outerRadius, startAngle: from, endAngle: to, clockwise: false)
        path.addArc(center: center, radius: innerRadius, startAngle: to, endAngle: from, clockwise: true)
        path.closeSubpath()
        return path
    }

    /// Dove scrivere il nome (a metà del settore), di quanto ruotarlo e quanti caratteri ci stanno. nil se è troppo piccolo.
    func label(for segment: SunburstSegment) -> (point: CGPoint, rotation: Double, characters: Int)? {
        let bounds = SpaceLayout.ringBounds(segment.depth, hole: hole, outer: outer, levels: Self.levels)
        let radius = (bounds.inner + bounds.outer) / 2
        let arc = min(segment.end - segment.start, Double.pi) * radius
        guard bounds.outer - bounds.inner >= 16, arc >= 40 else { return nil }
        let middle = (segment.start + segment.end) / 2
        let screen = middle - Double.pi / 2
        let point = CGPoint(x: center.x + CGFloat(cos(screen) * radius), y: center.y + CGFloat(sin(screen) * radius))
        // Nella metà bassa il testo sarebbe capovolto: lo si gira.
        let rotation = (middle > Double.pi / 2 && middle < 1.5 * Double.pi) ? middle + Double.pi : middle
        return (point: point, rotation: rotation, characters: Int(arc * 0.9 / 6.2))
    }
}

/// Il disegno (anelli o riquadri) della cartella mostrata. Il puntatore aggiorna solo questa vista.
private struct SpaceMapChart: View {
    let node: SpaceNode
    let revision: Int
    let style: SpaceMapModel.Style
    let coloring: SpaceMapModel.Coloring
    let canGoUp: Bool
    let onOpen: ([SpaceNode]) -> Void
    let onUp: () -> Void

    /// Posizione del settore o del riquadro sotto il puntatore.
    @State private var hover: Int? = nil
    @State private var cache = SpaceMapLayoutCache()

    init(node: SpaceNode, revision: Int, style: SpaceMapModel.Style, coloring: SpaceMapModel.Coloring,
         canGoUp: Bool, onOpen: @escaping ([SpaceNode]) -> Void, onUp: @escaping () -> Void) {
        self.node = node
        self.revision = revision
        self.style = style
        self.coloring = coloring
        self.canGoUp = canGoUp
        self.onOpen = onOpen
        self.onUp = onUp
    }

    var body: some View {
        GeometryReader { proxy in
            if node.bytes <= 0 {
                Text("Qui dentro non c'è nulla che occupi spazio.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if style == .sunburst {
                sunburst(proxy.size)
            } else {
                treemap(proxy.size)
            }
        }
        .onChange(of: node.id) { hover = nil }
        .onChange(of: revision) { hover = nil }
        .onChange(of: style) { hover = nil }
    }

    // MARK: Anelli

    private func sunburst(_ size: CGSize) -> some View {
        let segments = cache.sunburst(node, revision: revision)
        let geometry = SunburstGeometry(size: size)
        let hovered: SunburstSegment? = hover.flatMap { $0 < segments.count ? segments[$0] : nil }
        let now = Date()
        let mode = coloring
        let diameter = CGFloat(geometry.hole * 2)

        return ZStack {
            Canvas { context, _ in
                for segment in segments {
                    let isHovered = hovered?.id == segment.id
                    let color = SpacePalette.color(for: segment.node, coloring: mode, now: now)
                    let opacity = isHovered ? 1.0 : max(0.5, 0.94 - 0.11 * Double(segment.depth - 1))
                    let path = geometry.path(for: segment)
                    context.fill(path, with: .color(color.opacity(opacity)), style: FillStyle(eoFill: true))
                    context.stroke(path, with: .color(Brand.card), lineWidth: 1)
                }
                // Nomi solo dove c'è posto.
                for segment in segments where segment.depth <= 3 {
                    guard let label = geometry.label(for: segment), label.characters >= 4 else { continue }
                    let text = Text(SpacePalette.clipped(segment.node.name, to: label.characters))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(SpacePalette.label)
                    var rotated = context
                    rotated.translateBy(x: label.point.x, y: label.point.y)
                    rotated.rotate(by: .radians(label.rotation))
                    rotated.draw(text, at: .zero)
                }
                if let hovered {
                    context.stroke(geometry.path(for: hovered), with: .color(.primary), lineWidth: 1.5)
                }
            }

            // Al centro: la cartella mostrata, oppure ciò che sta sotto il puntatore.
            VStack(spacing: 2) {
                let shown = hovered?.node ?? node
                Text(shown.name).font(.callout.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center)
                Text(Bytes.format(shown.bytes)).font(.title3.bold()).monospacedDigit()
                if hovered != nil {
                    Text(SpacePalette.percent(shown.bytes, of: node.bytes)).font(.caption).foregroundStyle(.secondary)
                } else if canGoUp {
                    Label("Torna su", systemImage: "arrow.up").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(6)
            .frame(width: diameter * 0.92, height: diameter * 0.92)
            .position(geometry.center)
            .allowsHitTesting(false)

            hoverBar(hovered?.node)
        }
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let point):
                let found = geometry.segment(at: point, in: segments)?.id
                if found != hover { hover = found }
            case .ended:
                if hover != nil { hover = nil }
            @unknown default:
                break
            }
        }
        .gesture(SpatialTapGesture().onEnded { value in
            if geometry.ringIndex(at: value.location) == 0 {
                onUp()
                return
            }
            guard let segment = geometry.segment(at: value.location, in: segments) else { return }
            // Dal primo anello fino al settore scelto.
            var chain = [segment.node]
            var parent = segment.parent
            while let index = parent, index < segments.count {
                chain.insert(segments[index].node, at: 0)
                parent = segments[index].parent
            }
            onOpen(chain)
        })
    }

    // MARK: Riquadri

    private func treemap(_ size: CGSize) -> some View {
        let cells = cache.treemap(node, revision: revision, size: size)
        let hovered: TreemapCell? = hover.flatMap { $0 < cells.count ? cells[$0] : nil }
        let now = Date()
        let mode = coloring
        let header = SpaceMapLayoutCache.treemapHeader

        return ZStack {
            Canvas { context, _ in
                for cell in cells {
                    let color = SpacePalette.color(for: cell.node, coloring: mode, now: now)
                    let rect = cell.rect.insetBy(dx: 0.5, dy: 0.5)
                    if cell.isContainer {
                        context.fill(Path(rect), with: .color(color.opacity(0.22)))
                    } else {
                        context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(color.opacity(0.94)))
                    }
                }
                for cell in cells {
                    let rect = cell.rect
                    if cell.isContainer {
                        guard cell.depth == 1, SpaceLayout.headerFits(rect, header: header) else { continue }
                        let name = SpacePalette.clipped(cell.node.name, to: Int(Double(rect.width - 10) / 6.4))
                        context.draw(Text(name).font(.system(size: 10, weight: .semibold)).foregroundColor(.primary),
                                     at: CGPoint(x: rect.minX + 5, y: rect.minY + 2 + CGFloat(header) / 2),
                                     anchor: .leading)
                    } else if rect.width >= 54, rect.height >= 20 {
                        let name = SpacePalette.clipped(cell.node.name, to: Int(Double(rect.width - 8) / 6.2))
                        context.draw(Text(name).font(.system(size: 10, weight: .medium))
                                        .foregroundColor(SpacePalette.label),
                                     at: CGPoint(x: rect.minX + 4, y: rect.minY + 3), anchor: .topLeading)
                        if rect.height >= 36 {
                            context.draw(Text(Bytes.format(cell.node.bytes)).font(.system(size: 9))
                                            .foregroundColor(SpacePalette.label.opacity(0.8)),
                                         at: CGPoint(x: rect.minX + 4, y: rect.minY + 17), anchor: .topLeading)
                        }
                    }
                }
                if let hovered {
                    context.stroke(Path(hovered.rect.insetBy(dx: 1, dy: 1)), with: .color(.primary), lineWidth: 2)
                }
            }
            hoverBar(hovered?.node)
        }
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let point):
                let found = SpaceLayout.hit(cells, at: point)?.id
                if found != hover { hover = found }
            case .ended:
                if hover != nil { hover = nil }
            @unknown default:
                break
            }
        }
        .gesture(SpatialTapGesture().onEnded { value in
            guard var cell = SpaceLayout.hit(cells, at: value.location) else { return }
            // Un livello alla volta: si entra nel riquadro di primo livello che contiene il punto.
            while let index = cell.parent, index < cells.count { cell = cells[index] }
            onOpen([cell.node])
        })
    }

    /// Striscia in basso con il percorso e la dimensione di ciò che sta sotto il puntatore.
    private func hoverBar(_ hovered: SpaceNode?) -> some View {
        VStack {
            Spacer()
            if let hovered {
                HStack(spacing: 8) {
                    Text(hovered.isRealItem ? Finder.short(hovered.url) : hovered.name)
                        .lineLimit(1).truncationMode(.middle)
                    Text(Bytes.format(hovered.bytes)).monospacedDigit().bold()
                    Text(SpacePalette.percent(hovered.bytes, of: node.bytes)).foregroundStyle(.secondary)
                }
                .font(.caption)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(.regularMaterial, in: Capsule())
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 4)
        .allowsHitTesting(false)
    }
}

/// Legenda dei colori, per tipo o per età.
private struct SpaceMapLegend: View {
    let coloring: SpaceMapModel.Coloring

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                if coloring == .kind {
                    ForEach(SpaceKind.allCases, id: \.rawValue) { kind in
                        entry(kind.title, SpacePalette.color(kind))
                    }
                } else {
                    ForEach(SpaceAge.allCases, id: \.rawValue) { age in
                        entry(age.title, SpacePalette.color(age))
                    }
                }
                entry(L("Elementi riuniti"), SpacePalette.group)
            }
        }
    }

    private func entry(_ title: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 10, height: 10)
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

// MARK: - Schermata

struct SpaceMapView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject private var model = ModelStore.shared.spaceMap
    @State private var confirmTrash = false
    @State private var dropTargeted = false

    var body: some View {
        // Testata standard (colore del gruppo Spazio e ritorno alla pagina del gruppo) fornita da ModulePage.
        ModulePage(.spaceMap,
                   subtitle: L("Guarda a colpo d'occhio cosa occupa il disco. Clic su un settore per entrare, clic al centro per tornare su."),
                   layout: .full) {
            // Un solo contenitore: il riquadro greedy di ModulePage va al blocco intero, non a ogni figlio.
            VStack(alignment: .leading, spacing: 0) {
                controls
                if let text = model.message { messageBar(text) }

                if model.scanning {
                    progressPanel
                } else if let tree = model.tree, let current = model.current {
                    content(tree, current)
                } else {
                    emptyState
                }
            }
        }
        .confirmationDialog("Spostare nel Cestino \(model.collected.count) elementi?", isPresented: $confirmTrash) {
            Button("Sposta nel Cestino (\(Bytes.format(model.collectedBytes)))", role: .destructive) {
                model.trashCollected(policy: state.policy)
            }
        } message: {
            Text("Potrai recuperarli dal Cestino, oppure con «Ripristina» subito dopo.")
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            IconBadge(symbol: model.wholeDisk ? "internaldrive" : "folder.fill", color: .dsBlue, size: 28, style: .soft)
            Text(model.wholeDisk ? L("Tutto il disco") : Finder.short(model.folder))
                .lineLimit(1).truncationMode(.middle)
            Button("Scegli cartella…") {
                if let url = Finder.chooseFolder(start: model.folder) {
                    model.folder = url
                    model.wholeDisk = false
                    model.scan()
                }
            }
            .disabled(model.scanning)
            Toggle("Tutto il disco", isOn: $model.wholeDisk)
                .toggleStyle(.checkbox)
                .disabled(model.scanning)
                .help("Parte dalla radice del disco. Non entra nei dischi esterni né negli altri volumi.")
            Button(model.tree == nil ? L("Analizza") : L("Analizza di nuovo")) { model.scan() }
                .buttonStyle(.borderedProminent)
                .tint(Color.dsBlue)
                .disabled(model.scanning)
            Spacer()
            Picker("", selection: $model.style) {
                ForEach(SpaceMapModel.Style.allCases, id: \.self) { Text($0.title) }
            }
            .pickerStyle(.segmented).frame(width: 160)
            Picker("Colore", selection: $model.coloring) {
                ForEach(SpaceMapModel.Coloring.allCases, id: \.self) { Text($0.title) }
            }
            .frame(width: 130)
        }
        .padding(.horizontal, DS.s5).padding(.bottom, DS.s2)
    }

    private func messageBar(_ text: String) -> some View {
        HStack(spacing: DS.s2) {
            Image(systemName: "info.circle.fill").foregroundStyle(Color.dsBlue)
                .accessibilityHidden(true)
            Text(text).font(.callout)
            Spacer()
            if model.lastOperationID != nil { Button("Ripristina") { model.restoreLast() } }
            Button { model.message = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).foregroundStyle(.secondary)
        }
        .padding(DS.s3)
        .background(Color.dsBlue.opacity(0.12), in: RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous)
            .strokeBorder(Color.dsBlue.opacity(0.15)))
        .padding(.horizontal, DS.s5).padding(.bottom, DS.s2)
    }

    private var progressPanel: some View {
        VStack(spacing: DS.s3) {
            IconBadge(symbol: "chart.pie.fill", color: .dsBlue, size: 56, style: .soft)
            ProgressView()
                .tint(Color.dsBlue)
            Text("\(model.progress.files.formatted()) file letti · \(Bytes.format(model.progress.bytes))")
                .font(.headline).monospacedDigit()
            Text(model.progress.folder.isEmpty ? L("Comincio…") : Finder.short(URL(fileURLWithPath: model.progress.folder)))
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: 520)
            Button("Interrompi") { model.cancel() }
        }
        .padding(DS.s6)
        .frame(maxWidth: 560)
        .omniCard(accent: .dsBlue)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        EmptyStateCard(symbol: "square.split.bottomrightquarter", color: .dsBlue,
                       title: Text("Scegli cosa analizzare"),
                       detail: Text("La lettura si fa una volta sola: poi entri e esci dalle cartelle senza attese."),
                       highlights: [
                           EmptyStateHighlight("square.split.bottomrightquarter", title: Text("Come funziona"),
                                               text: Text("Una mappa a riquadri: più un riquadro è grande, più spazio occupa.")),
                           EmptyStateHighlight("clock", title: Text("Quanto dura"),
                                               text: Text("La lettura si fa una volta sola: poi entri e esci dalle cartelle senza attese.")),
                           EmptyStateHighlight("person", title: Text("Decidi tu"),
                                               text: Text("Puoi analizzare solo la tua cartella personale oppure tutto il disco."))
                       ]) {
            HStack(spacing: DS.s3) {
                Button("Analizza la mia cartella") {
                    model.wholeDisk = false
                    model.scan()
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.dsBlue)
                Button("Analizza tutto il disco") {
                    model.wholeDisk = true
                    model.scan()
                }
            }
        }
    }

    private func content(_ tree: SpaceTree, _ current: SpaceNode) -> some View {
        VStack(alignment: .leading, spacing: DS.s2) {
            HStack(spacing: DS.s2) {
                Button { model.goUp() } label: { Image(systemName: "arrow.up") }
                    .disabled(model.path.count < 2)
                    .help("Torna alla cartella che contiene questa")
                breadcrumbs
                Spacer()
                Text("\(Bytes.format(current.bytes)) · \(current.fileCount.formatted()) file")
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            notes(tree, current)
            HStack(alignment: .top, spacing: DS.s4) {
                VStack(alignment: .leading, spacing: DS.s2) {
                    SpaceMapChart(node: current, revision: model.revision, style: model.style,
                                  coloring: model.coloring, canGoUp: model.path.count > 1,
                                  onOpen: { model.open($0) }, onUp: { model.goUp() })
                        .frame(minWidth: 300, maxWidth: .infinity, minHeight: 300, maxHeight: .infinity)
                    SpaceMapLegend(coloring: model.coloring)
                }
                .padding(DS.s3)
                .omniCard(accent: .dsBlue)
                sidePanel(current)
                    .frame(width: 330)
            }
        }
        .padding(.horizontal, DS.s5).padding(.bottom, DS.s4)
    }

    private var breadcrumbs: some View {
        HStack(spacing: 4) {
            ForEach(Array(model.path.enumerated()), id: \.offset) { index, node in
                if index > 0 { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
                Button(index == 0 && node.url.path != "/" ? Finder.short(node.url) : node.name) {
                    model.go(to: index)
                }
                .buttonStyle(.link)
            }
        }
        .lineLimit(1)
    }

    @ViewBuilder
    private func notes(_ tree: SpaceTree, _ current: SpaceNode) -> some View {
        if tree.unreadableFolders > 0 {
            HStack(spacing: 6) {
                Image(systemName: "lock").foregroundStyle(.secondary)
                Text("\(tree.unreadableFolders.formatted()) cartelle non si sono potute leggere: per vederle serve l'accesso completo al disco.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Apri Impostazioni") { Finder.open(Finder.fullDiskAccessSettings) }
                    .buttonStyle(.link).font(.caption)
            }
        }
        if current.cloudFiles > 0 {
            HStack(spacing: 6) {
                Image(systemName: "icloud").foregroundStyle(.secondary)
                Text("\(current.cloudFiles.formatted()) file sono solo nel cloud (\(Bytes.format(current.cloudBytes)) se scaricati): qui contano zero.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Elenco e raccolta

    private func sidePanel(_ current: SpaceNode) -> some View {
        let largest = max(1, current.children.first?.bytes ?? 1)
        let selected = current.children.first { $0.id == model.selectedID }
        let now = Date()
        return VStack(alignment: .leading, spacing: 8) {
            List(current.children, selection: $model.selectedID) { child in
                row(child, largest: largest, now: now)
                    .draggable(child.url)
            }
            .contextMenu(forSelectionType: Int.self) { ids in
                if let node = current.children.first(where: { ids.contains($0.id) }) {
                    if node.role == .folder, !node.children.isEmpty {
                        Button("Entra nella cartella") { model.open([node]) }
                    }
                    if node.role != .unattributed {
                        Button("Mostra nel Finder") { Finder.reveal(node.url) }
                    }
                    if node.role == .file {
                        Button("Anteprima") { NSWorkspace.shared.open(node.url) }
                    }
                    Button("Aggiungi alla raccolta") { _ = model.collect(node, policy: state.policy) }
                        .disabled(!model.canCollect(node, policy: state.policy))
                }
            } primaryAction: { ids in
                if let node = current.children.first(where: { ids.contains($0.id) }) { model.open([node]) }
            }
            .scrollContentBackground(.hidden)
            .clipShape(RoundedRectangle(cornerRadius: DS.radiusCard, style: .continuous))
            .omniGlass(accent: .dsBlue)   // vetro + filo blu (solido con «Riduci trasparenza»)

            HStack(spacing: 6) {
                Button("Mostra nel Finder") {
                    if let selected { Finder.reveal(selected.url) }
                }
                .disabled(selected == nil || selected?.role == .unattributed)
                Button("Anteprima") {
                    if let selected { NSWorkspace.shared.open(selected.url) }
                }
                .disabled(selected?.role != .file)
                .help("Apre il file con la sua app. Vale solo per i file, non per le cartelle.")
                Spacer()
                Button {
                    if let selected { _ = model.collect(selected, policy: state.policy) }
                } label: {
                    Image(systemName: "tray.and.arrow.down")
                }
                .disabled(selected.map { !model.canCollect($0, policy: state.policy) || model.isCollected($0) } ?? true)
                .help("Aggiungi alla raccolta")
            }
            .controlSize(.small)

            collector
        }
    }

    private func row(_ child: SpaceNode, largest: Int64, now: Date) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 3)
                .fill(SpacePalette.color(for: child, coloring: model.coloring, now: now))
                .frame(width: 10, height: 10)
            Image(systemName: icon(child)).foregroundStyle(.secondary).frame(width: 16)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(child.role == .smallFiles ? "\(child.name) (\(child.fileCount.formatted()))" : child.name)
                        .lineLimit(1).truncationMode(.middle)
                    if child.cloudOnly || child.cloudFiles > 0 {
                        Image(systemName: "icloud").font(.caption).foregroundStyle(.secondary)
                            .help(child.cloudOnly ? L("Solo nel cloud: non occupa spazio su questo Mac")
                                                  : L("Contiene file che sono solo nel cloud"))
                    }
                    if model.isCollected(child) { Badge(text: L("in raccolta"), color: .dsBlue) }
                }
                SizeBar(fraction: Double(child.bytes) / Double(largest), tint: .dsBlue)
            }
            Text(Bytes.format(child.bytes)).font(.callout).monospacedDigit()
                .frame(width: 76, alignment: .trailing)
        }
    }

    private func icon(_ node: SpaceNode) -> String {
        switch node.role {
        case .folder: "folder.fill"
        case .file: "doc"
        case .smallFiles, .group: "doc.on.doc"
        case .unattributed: "lock.shield"
        }
    }

    private var collector: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: DS.s2) {
                IconBadge(symbol: "tray.full", color: .dsBlue, size: 28, style: .soft)
                Text("Raccolta").font(.headline)
                Spacer()
                if !model.collected.isEmpty {
                    Text(Bytes.format(model.collectedBytes)).monospacedDigit().bold()
                }
            }
            if model.collected.isEmpty {
                Text("Trascina qui file e cartelle dall'elenco per metterli da parte. Vedrai quanto spazio liberi prima di spostarli nel Cestino.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(model.collected) { item in
                            HStack(spacing: 6) {
                                Image(systemName: item.role == .folder ? "folder.fill" : "doc")
                                    .foregroundStyle(.secondary).frame(width: 16)
                                Text(item.name).font(.callout).lineLimit(1).truncationMode(.middle)
                                    .help(Finder.short(item.url))
                                Spacer()
                                Text(Bytes.format(item.bytes)).font(.caption).monospacedDigit()
                                    .foregroundStyle(.secondary)
                                Button { model.uncollect(item) } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.plain).foregroundStyle(.secondary)
                                    .help("Togli dalla raccolta")
                            }
                        }
                    }
                }
                .frame(maxHeight: 110)
                HStack {
                    Button("Svuota") { model.emptyCollection() }
                    Spacer()
                    if model.trashing { ProgressView().controlSize(.small) }
                    Button("Sposta nel Cestino…", role: .destructive) { confirmTrash = true }
                        .disabled(model.trashing)
                }
                .controlSize(.small)
            }
        }
        .padding(DS.s3)
        .background(dropTargeted ? Color.dsBlue.opacity(0.08) : Color.clear,
                    in: RoundedRectangle(cornerRadius: DS.radiusCard, style: .continuous))
        .omniGlass(accent: .clear)   // il bordo è il tratteggio qui sotto: niente filo colorato in più
        .overlay(
            RoundedRectangle(cornerRadius: DS.radiusCard, style: .continuous)
                .strokeBorder(dropTargeted ? Color.dsBlue : Color.dsBlue.opacity(0.3),
                              style: StrokeStyle(lineWidth: dropTargeted ? 2 : 1, dash: [5, 4]))
        )
        .dropDestination(for: URL.self) { urls, _ in
            model.collect(urls: urls, policy: state.policy)
        } isTargeted: { targeted in
            dropTargeted = targeted
        }
    }
}
