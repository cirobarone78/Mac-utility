import SwiftUI

// Linguaggio visivo comune del redesign «Riquadri grandi»: spaziature, colori dei gruppi
// e componenti (riquadri, quadrati-icona, testate di gruppo, stati vuoti).
// Riusa Brand e Color(dark:light:) di AppState.swift: qui non si ridefiniscono.

/// Scala di spaziatura e raggi unica per tutta l'app.
enum DS {
    static let s1: CGFloat = 4, s2: CGFloat = 8, s3: CGFloat = 12, s4: CGFloat = 16, s5: CGFloat = 20, s6: CGFloat = 28
    static let radiusCard: CGFloat = 14      // riquadri e tile
    static let radiusBadge: CGFloat = 12     // quadrato dell'icona
    static let radiusSmall: CGFloat = 8      // righe interne, messaggi
    static let tileMin: CGFloat = 230        // GridItem(.adaptive(minimum: DS.tileMin), spacing: DS.s4)
}

/// Colori dei gruppi. Variante chiara con contrasto ≥ 4,5:1 sul bianco di Brand.card,
/// variante scura leggibile su #0C1628.
extension Color {
    static let dsTeal   = Color(dark: 0x2DD4C8, light: 0x0F766E)  // = Brand.accent (alias per simmetria)
    static let dsBlue   = Color(dark: 0x60A5FA, light: 0x2563EB)
    static let dsIndigo = Color(dark: 0x818CF8, light: 0x4F46E5)
    static let dsOrange = Color(dark: 0xFB923C, light: 0xC2410C)
    static let dsGreen  = Color(dark: 0x4ADE80, light: 0x15803D)
    static let dsPurple = Color(dark: 0xC084FC, light: 0x6D28D9)
    static let dsSlate  = Color(dark: 0x94A3B8, light: 0x475569)
}

// MARK: - Riquadro

/// Fondo e bordo standard dei riquadri: Brand.card con un filo del colore d'accento.
struct OmniCardStyle: ViewModifier {
    var accent: Color = Brand.accent

    func body(content: Content) -> some View {
        content
            .background(Brand.card, in: RoundedRectangle(cornerRadius: DS.radiusCard, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.radiusCard, style: .continuous)
                .strokeBorder(accent.opacity(0.15)))
    }
}

extension View {
    /// Riquadro standard (sfondo Brand.card + bordo leggero del colore indicato).
    func omniCard(accent: Color = Brand.accent) -> some View {
        modifier(OmniCardStyle(accent: accent))
    }
}

// MARK: - Quadrato dell'icona

/// Il quadrato colorato con il simbolo di ogni riquadro e testata.
/// Dimensioni d'uso: 36 (righe), 44 (testate), 56 (riquadri), 72 (testata di gruppo).
struct IconBadge: View {
    enum Style { case filled, soft }

    let symbol: String
    let color: Color
    var size: CGFloat = 44
    var style: Style = .filled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.radiusBadge * size / 56, style: .continuous)
        Image(systemName: symbol)
            .symbolRenderingMode(.hierarchical)
            .font(.system(size: size * 0.46, weight: .semibold))   // icona, non testo: dimensione fissa ammessa
            .foregroundStyle(style == .filled ? AnyShapeStyle(Color.white) : AnyShapeStyle(color))
            .frame(width: size, height: size)
            .background {
                switch style {
                case .filled: shape.fill(color.gradient)
                case .soft: shape.fill(color.opacity(0.14))
                }
            }
            .accessibilityHidden(true)
    }
}

// MARK: - Riquadro grande

/// Il riquadro grande della home e delle pagine di gruppo: tutto cliccabile.
struct FeatureTile: View {
    let icon: String; let color: Color; let title: String
    var status: String? = nil                  // riga di stato viva, se c'è
    var statusColor: Color? = nil              // es. severità (arancio/rosso)
    var action: (title: String, run: () -> Void)? = nil   // pulsante primario, raro
    let open: () -> Void                       // tap sull'intero riquadro

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    // Init esplicito: le proprietà private qui sopra renderebbero privato quello sintetizzato.
    init(icon: String, color: Color, title: String,
         status: String? = nil, statusColor: Color? = nil,
         action: (title: String, run: () -> Void)? = nil,
         open: @escaping () -> Void) {
        self.icon = icon; self.color = color; self.title = title
        self.status = status; self.statusColor = statusColor
        self.action = action; self.open = open
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.s3) {
            IconBadge(symbol: icon, color: color, size: 56)
            Text(title)
                .font(.headline)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .fixedSize(horizontal: false, vertical: true)
            if let status, !status.isEmpty {
                Text(status)
                    .font(.callout)
                    .foregroundStyle(statusColor.map { AnyShapeStyle($0) } ?? AnyShapeStyle(HierarchicalShapeStyle.secondary))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if let action {
                Button(action.title, action: action.run)
                    .buttonStyle(.borderedProminent)
                    .tint(color)
                    .controlSize(.regular)
            }
        }
        .padding(DS.s4)
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        .background(Brand.card, in: RoundedRectangle(cornerRadius: DS.radiusCard, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.radiusCard, style: .continuous)
            .strokeBorder(color.opacity(hovering ? 0.35 : 0.15), lineWidth: hovering ? 1.5 : 1))
        .shadow(color: .black.opacity(hovering && !reduceMotion ? 0.12 : 0), radius: 8, y: 3)
        .scaleEffect(hovering && !reduceMotion ? 1.01 : 1)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovering)
        .contentShape(RoundedRectangle(cornerRadius: DS.radiusCard, style: .continuous))
        .onTapGesture(perform: open)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(status.map { "\(title), \($0)" } ?? title)
        .accessibilityAction(.default, open)
        .modifier(TileSecondaryAction(action: action))
    }
}

/// Espone ai lettori di schermo il pulsante primario del riquadro (assorbito da .combine).
private struct TileSecondaryAction: ViewModifier {
    let action: (title: String, run: () -> Void)?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let action {
            content.accessibilityAction(named: Text(action.title), action.run)
        } else {
            content
        }
    }
}

// MARK: - Testata di gruppo

/// Testata delle pagine di gruppo: grande simbolo illustrativo su fascia sfumata del colore del gruppo.
struct GroupHeroHeader: View {
    let group: SidebarGroup

    var body: some View {
        HStack(alignment: .center, spacing: DS.s5) {
            Image(systemName: group.icon)
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 80, weight: .regular))   // illustrazione, non testo
                .foregroundStyle(group.color.gradient)
                .frame(width: 112, height: 112)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DS.s2) {
                Text(group.title)
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(group.blurb)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(DS.s6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [group.color.opacity(0.18), .clear],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: DS.radiusCard, style: .continuous))
    }
}

// MARK: - Stato vuoto

/// Stato vuoto amichevole: ContentUnavailableView con il quadrato-icona grande e morbido.
/// I testi si passano come Text: un letterale in Text resta localizzato come oggi,
/// una frase già passata da L() si avvolge in Text senza tradurla due volte.
struct EmptyStateCard<Actions: View>: View {
    let symbol: String
    let color: Color
    let title: Text
    let detail: Text?
    let actions: () -> Actions

    init(symbol: String, color: Color = Brand.accent, title: Text, detail: Text? = nil,
         @ViewBuilder actions: @escaping () -> Actions) {
        self.symbol = symbol
        self.color = color
        self.title = title
        self.detail = detail
        self.actions = actions
    }

    var body: some View {
        ContentUnavailableView {
            VStack(spacing: DS.s3) {
                IconBadge(symbol: symbol, color: color, size: 72, style: .soft)
                title.font(.title2.bold())
            }
        } description: {
            if let detail { detail }
        } actions: {
            actions()
        }
    }
}

extension EmptyStateCard where Actions == EmptyView {
    init(symbol: String, color: Color = Brand.accent, title: Text, detail: Text? = nil) {
        self.init(symbol: symbol, color: color, title: title, detail: detail) { EmptyView() }
    }
}
