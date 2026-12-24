import SwiftUI
import AppKit

// Linguaggio comune delle schermate-risultato: riga grande con icona vera, chip del livello
// accanto al nome, motivo in una riga, percorso dietro «Mostra i dettagli», azioni sempre visibili.
// Il raggruppamento per motivo evita di ripetere sei volte la stessa spiegazione.

// MARK: - Icona del risultato

/// L'icona vera del file o dell'app se il percorso esiste, altrimenti il quadratino col simbolo.
struct ResultIcon: View {
    let path: String?
    let fallbackSymbol: String
    let color: Color
    var size: CGFloat = 32

    var body: some View {
        if let path, FileManager.default.fileExists(atPath: path) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                .resizable().interpolation(.high)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            IconBadge(symbol: fallbackSymbol, color: color, size: size, style: .soft)
        }
    }
}

// MARK: - Riga di risultato

/// Riga standard: nome in evidenza, chip del livello ACCANTO al nome, motivo in parole semplici,
/// percorso e fatti dietro il chevron, azioni piccole sempre visibili a destra.
/// `trailing` è il posto delle azioni proprie della vista (Disattiva, Sposta nel Cestino…):
/// restano loro a gestire conferme e Cestino.
struct ResultRow<Trailing: View>: View {
    let title: String
    var severity: (label: String, color: Color)?
    var badges: [(text: String, color: Color)]
    var reason: String?
    var metric: String?
    var path: String?
    var details: [String]
    var fallbackSymbol: String
    var accent: Color
    var askAI: (() -> Void)?
    private let trailing: () -> Trailing

    @State private var expanded = false
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(title: String,
         severity: (label: String, color: Color)? = nil,
         badges: [(text: String, color: Color)] = [],
         reason: String? = nil,
         metric: String? = nil,
         path: String? = nil,
         details: [String] = [],
         fallbackSymbol: String = "doc",
         accent: Color = Brand.accent,
         askAI: (() -> Void)? = nil,
         @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title; self.severity = severity; self.badges = badges
        self.reason = reason; self.metric = metric; self.path = path
        self.details = details; self.fallbackSymbol = fallbackSymbol
        self.accent = accent; self.askAI = askAI; self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .top, spacing: DS.s3) {
            ResultIcon(path: path, fallbackSymbol: fallbackSymbol,
                       color: severity?.color ?? accent, size: 32)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: DS.s2) {
                    Text(title).font(.headline)
                        .lineLimit(1).truncationMode(.middle)
                    if let severity { Badge(text: severity.label, color: severity.color) }
                    ForEach(badges.indices, id: \.self) {
                        Badge(text: badges[$0].text, color: badges[$0].color)
                    }
                }
                if let reason {
                    Text(reason).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(expanded ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if expanded { expandedDetails }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: DS.s2)
            if let metric {
                Text(metric).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            controls
        }
        .padding(.vertical, DS.s2).padding(.horizontal, DS.s1)
        .background(accent.opacity(hovering ? 0.06 : 0),
                    in: RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu { menuItems }
    }

    /// Azioni sempre visibili: prima quelle della vista, poi Finder, AI e il chevron dei dettagli.
    private var controls: some View {
        HStack(spacing: DS.s1) {
            trailing()
            if let path {
                Button { Finder.reveal(URL(fileURLWithPath: path)) } label: {
                    Image(systemName: "folder")
                }
                .help(L("Mostra nel Finder"))
                .accessibilityLabel(Text("Mostra nel Finder"))
            }
            if let askAI {
                Button(action: askAI) { Image(systemName: "sparkles") }
                    .help(L("Chiedi all'AI cos'è"))
                    .accessibilityLabel(Text("Chiedi all'AI cos'è"))
            }
            if path != nil || !details.isEmpty {
                Button {
                    if reduceMotion { expanded.toggle() } else { withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() } }
                } label: {
                    Image(systemName: "chevron.down.circle")
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                }
                .help(expanded ? L("Nascondi i dettagli") : L("Mostra i dettagli"))
                .accessibilityLabel(expanded ? Text("Nascondi i dettagli") : Text("Mostra i dettagli"))
            }
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .controlSize(.regular)
    }

    @ViewBuilder private var expandedDetails: some View {
        if let path {
            Text(path).font(.caption.monospaced()).foregroundStyle(.tertiary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        ForEach(details.indices, id: \.self) { i in
            Text(details[i]).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var menuItems: some View {
        if let askAI { Button("Chiedi all'AI cos'è", systemImage: "sparkles", action: askAI) }
        if let path {
            Button("Mostra nel Finder") { Finder.reveal(URL(fileURLWithPath: path)) }
            Button("Copia il percorso") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(path, forType: .string)
            }
        }
    }
}

extension ResultRow where Trailing == EmptyView {
    init(title: String,
         severity: (label: String, color: Color)? = nil,
         badges: [(text: String, color: Color)] = [],
         reason: String? = nil,
         metric: String? = nil,
         path: String? = nil,
         details: [String] = [],
         fallbackSymbol: String = "doc",
         accent: Color = Brand.accent,
         askAI: (() -> Void)? = nil) {
        self.init(title: title, severity: severity, badges: badges, reason: reason,
                  metric: metric, path: path, details: details, fallbackSymbol: fallbackSymbol,
                  accent: accent, askAI: askAI) { EmptyView() }
    }
}

// MARK: - Gruppo con lo stesso motivo

/// Quando molti elementi condividono la stessa spiegazione, il motivo si scrive UNA volta
/// in testa e gli elementi diventano chip compatte in griglia adattiva (2-4 colonne).
struct ReasonGroup<Item: Identifiable, Chip: View>: View {
    let reason: String
    let severity: (label: String, color: Color)
    let items: [Item]
    var minChipWidth: CGFloat = 230
    let chip: (Item) -> Chip

    init(reason: String, severity: (label: String, color: Color), items: [Item],
         minChipWidth: CGFloat = 230, @ViewBuilder chip: @escaping (Item) -> Chip) {
        self.reason = reason; self.severity = severity; self.items = items
        self.minChipWidth = minChipWidth; self.chip = chip
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.s2) {
            HStack(spacing: DS.s2) {
                Badge(text: severity.label, color: severity.color)
                Text(L("\(items.count) elementi con lo stesso motivo"))
                    .font(.subheadline.weight(.semibold))
            }
            Text(reason).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: minChipWidth, maximum: 420),
                                         spacing: DS.s2, alignment: .topLeading)],
                      alignment: .leading, spacing: DS.s2) {
                ForEach(items) { chip($0) }
            }
        }
        .padding(.vertical, DS.s2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: "\(severity.label), \(reason)"))
    }
}

/// Chip compatta di un elemento raggruppato: icona vera + nome; percorso e azioni nel menu
/// contestuale e nei due bottoni che compaiono comunque (piccoli, a destra).
struct ResultChip: View {
    let title: String
    var path: String? = nil
    var fallbackSymbol: String = "app.dashed"
    var accent: Color = Brand.accent
    var askAI: (() -> Void)? = nil

    @State private var hovering = false

    init(title: String, path: String? = nil, fallbackSymbol: String = "app.dashed",
         accent: Color = Brand.accent, askAI: (() -> Void)? = nil) {
        self.title = title; self.path = path; self.fallbackSymbol = fallbackSymbol
        self.accent = accent; self.askAI = askAI
    }

    var body: some View {
        HStack(spacing: DS.s2) {
            ResultIcon(path: path, fallbackSymbol: fallbackSymbol, color: accent, size: 26)
            Text(title).font(.body).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                if let path {
                    Button { Finder.reveal(URL(fileURLWithPath: path)) } label: {
                        Image(systemName: "folder")
                    }
                    .help(L("Mostra nel Finder"))
                    .accessibilityLabel(Text("Mostra nel Finder"))
                }
                if let askAI {
                    Button(action: askAI) { Image(systemName: "sparkles") }
                        .help(L("Chiedi all'AI cos'è"))
                        .accessibilityLabel(Text("Chiedi all'AI cos'è"))
                }
            }
            .buttonStyle(.borderless).foregroundStyle(.secondary)
            .opacity(hovering ? 1 : 0.55)
        }
        .padding(.horizontal, DS.s3).padding(.vertical, DS.s2)
        .omniGlass(accent: accent, radius: DS.radiusSmall)
        .onHover { hovering = $0 }
        .contextMenu {
            if let askAI { Button("Chiedi all'AI cos'è", systemImage: "sparkles", action: askAI) }
            if let path {
                Button("Mostra nel Finder") { Finder.reveal(URL(fileURLWithPath: path)) }
                Button("Copia il percorso") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(path, forType: .string)
                }
            }
        }
        .help(path ?? title)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Sezione a riquadro

/// Sezione dei risultati come riquadro richiudibile (pattern di CleanupView.categoryCard):
/// icona, titolo, conteggi per livello, chevron. Il contenuto lo passa il chiamante.
struct ResultSectionCard<Content: View>: View {
    let icon: String
    let title: String
    let accent: Color
    var counts: [(label: String, color: Color, count: Int)]
    private let content: () -> Content

    @State private var collapsed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(icon: String, title: String, accent: Color,
         counts: [(label: String, color: Color, count: Int)] = [],
         @ViewBuilder content: @escaping () -> Content) {
        self.icon = icon; self.title = title; self.accent = accent
        self.counts = counts; self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if reduceMotion { collapsed.toggle() } else { withAnimation(.easeOut(duration: 0.15)) { collapsed.toggle() } }
            } label: {
                HStack(spacing: DS.s3) {
                    IconBadge(symbol: icon, color: accent, size: 36, style: .soft)
                    Text(title).font(.headline)
                    ForEach(counts.indices, id: \.self) { i in
                        if counts[i].count > 0 {
                            Badge(text: "\(counts[i].count) \(counts[i].label)", color: counts[i].color)
                        }
                    }
                    Spacer(minLength: DS.s2)
                    Image(systemName: "chevron.down")
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(collapsed ? -90 : 0))
                }
                .padding(DS.s4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityHint(collapsed ? Text("Mostra i dettagli") : Text("Nascondi i dettagli"))

            if !collapsed {
                Divider().padding(.horizontal, DS.s4)
                VStack(alignment: .leading, spacing: 0) { content() }
                    .padding(.horizontal, DS.s4).padding(.vertical, DS.s2)
            }
        }
        .omniCard(accent: accent)
    }
}

// MARK: - Tile riassuntiva che filtra

/// La casella di riepilogo per categoria, ora cliccabile: filtra l'elenco sotto.
/// Selezionata = anello del colore del livello.
struct SummaryFilterTile: View {
    let icon: String
    let title: String
    let level: (label: String, color: Color)
    var count: Int = 0
    let selected: Bool
    let action: () -> Void

    init(icon: String, title: String, level: (label: String, color: Color),
         count: Int = 0, selected: Bool, action: @escaping () -> Void) {
        self.icon = icon; self.title = title; self.level = level
        self.count = count; self.selected = selected; self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.s3) {
                IconBadge(symbol: icon, color: level.color, size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.callout.weight(.medium))
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: DS.s2) {
                        Badge(text: level.label, color: level.color)
                        if count > 0 {
                            Text(verbatim: "\(count)").font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(DS.s3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .omniCard(accent: level.color)
        .overlay(RoundedRectangle(cornerRadius: DS.radiusCard, style: .continuous)
            .strokeBorder(level.color.opacity(selected ? 0.8 : 0), lineWidth: 2))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(Text("Mostra solo questa area"))
    }
}

// MARK: - Banner informativo

/// Avviso corto e leggibile (.callout, non .caption), con il resto dietro «Scopri di più».
struct InfoBanner: View {
    let icon: String
    let text: Text
    var more: Text? = nil
    var accent: Color = Brand.accent

    @State private var showMore = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(icon: String = "info.circle", text: Text, more: Text? = nil, accent: Color = Brand.accent) {
        self.icon = icon; self.text = text; self.more = more; self.accent = accent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.s2) {
            HStack(alignment: .firstTextBaseline, spacing: DS.s2) {
                Image(systemName: icon).foregroundStyle(accent).accessibilityHidden(true)
                text.font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if more != nil {
                    Button(showMore ? L("Nascondi") : L("Scopri di più")) {
                        if reduceMotion { showMore.toggle() } else { withAnimation(.easeOut(duration: 0.15)) { showMore.toggle() } }
                    }
                    .buttonStyle(.borderless).font(.callout)
                }
            }
            if showMore, let more {
                more.font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 24)
            }
        }
        .padding(DS.s3)
        .omniCard(accent: accent)
    }
}

// MARK: - Numeri in evidenza

/// Un numero della striscia dei risultati: etichetta e valore già localizzati/formattati dal chiamante.
struct StatBox {
    let label: String
    let value: String
    var icon: String? = nil
    var color: Color? = nil   // nil = testo primario

    init(_ label: String, _ value: String, icon: String? = nil, color: Color? = nil) {
        self.label = label; self.value = value; self.icon = icon; self.color = color
    }
}

/// La striscia «a colpo d'occhio» in testa ai risultati: quanto si può liberare, cosa è selezionato.
/// Valore grande sopra, etichetta sotto; le caselle vanno a capo da sole nelle finestre strette.
struct StatStrip: View {
    let stats: [StatBox]
    var accent: Color = Brand.accent

    init(stats: [StatBox], accent: Color = Brand.accent) {
        self.stats = stats; self.accent = accent
    }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 300), spacing: DS.s4, alignment: .topLeading)],
                  alignment: .leading, spacing: DS.s3) {
            ForEach(stats.indices, id: \.self) { i in
                let s = stats[i]
                HStack(spacing: DS.s3) {
                    if let icon = s.icon {
                        IconBadge(symbol: icon, color: s.color ?? accent, size: 32, style: .soft)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: s.value)
                            .font(.title3.bold().monospacedDigit())
                            .foregroundStyle(s.color.map { AnyShapeStyle($0) } ?? AnyShapeStyle(HierarchicalShapeStyle.primary))
                        Text(verbatim: s.label)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text(verbatim: "\(s.label): \(s.value)"))
            }
        }
        .padding(DS.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .omniCard(accent: accent)
    }
}
