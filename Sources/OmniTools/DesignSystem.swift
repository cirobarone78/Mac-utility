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
    static let contentMax: CGFloat = 1160    // colonna leggibile delle schermate modulo (ModulePage .column)
    static let contentWide: CGFloat = 1440   // pagine a riquadri (ModulePage .wide, pageColumn)
    static let pagePad: CGFloat = 20         // margine laterale e superiore della testata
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

// MARK: - Superficie di vetro

/// Superficie «vetro» comune a riquadri, tile e testate. Tre vie:
/// - riduci trasparenza attivo: fondo solido Brand.card con il filo d'accento (il look di prima);
/// - macOS 26 compilato con Xcode 26: Liquid Glass di sistema (`glassEffect`);
/// - macOS 14-15 (e Xcode 15/16): vetro smerigliato con i materiali SwiftUI.
///
/// Perché `#if compiler(>=6.2)` e non altro: controlla la versione del COMPILATORE (Xcode 26 = Swift 6.2
/// con l'SDK macOS 26), indipendente dal language mode. `#if swift(>=6.2)` guarderebbe il language mode,
/// qui fisso a Swift 5 (project.yml), e sarebbe sempre falso; `#if canImport` non distingue le API nuove
/// di SwiftUI. Il ramo 26 è solo aggiuntivo: se un giorno non compilasse, si cancella il blocco `#if`
/// e resta il vetro smerigliato completo. Non mettere lì dentro nulla di necessario.
private struct OmniGlassSurface: ViewModifier {
    var accent: Color
    var radius: CGFloat = DS.radiusCard

    // Non private: renderebbero privato l'init sintetizzato (la struttura resta comunque privata al file).
    @Environment(\.accessibilityReduceTransparency) var reduceTransparency
    @Environment(\.colorScheme) var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if reduceTransparency {
            // Identico al look precedente: solido, niente trasparenze.
            content
                .background(Brand.card, in: shape)
                .overlay(shape.strokeBorder(accent.opacity(0.15)))
        } else {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                content
                    .glassEffect(.regular.tint(accent.opacity(0.12)), in: shape)
                    .overlay(shape.strokeBorder(accent.opacity(0.22)))
            } else {
                frosted(content, shape: shape)
            }
            #else
            frosted(content, shape: shape)
            #endif
        }
    }

    /// macOS 14-15: vetro smerigliato. Il bianco del filo di luce è più marcato in chiaro,
    /// dove il materiale sul fondo «cool-paper» è già quasi bianco; l'ombra è più tenue.
    private func frosted(_ content: Content, shape: RoundedRectangle) -> some View {
        let dark = colorScheme == .dark
        let small = radius < DS.radiusCard
        return content
            .background(.ultraThinMaterial, in: shape)
            .background(Brand.card.opacity(dark ? 0.18 : 0.30), in: shape)   // àncora di marca sotto il materiale
            .overlay(shape.strokeBorder(
                LinearGradient(colors: [Color.white.opacity(dark ? 0.35 : 0.70),
                                        Color.white.opacity(dark ? 0.04 : 0.20),
                                        accent.opacity(0.35)],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: 1))
            .shadow(color: .black.opacity(dark ? 0.18 : 0.10), radius: small ? 6 : 14, y: small ? 2 : 6)
    }
}

// MARK: - Riquadro

/// Fondo e bordo standard dei riquadri: superficie di vetro con un filo del colore d'accento
/// (solida Brand.card se è attivo «Riduci trasparenza»).
struct OmniCardStyle: ViewModifier {
    var accent: Color = Brand.accent

    func body(content: Content) -> some View {
        content.modifier(OmniGlassSurface(accent: accent))
    }
}

extension View {
    /// Riquadro standard (vetro + bordo leggero del colore indicato).
    func omniCard(accent: Color = Brand.accent) -> some View {
        modifier(OmniCardStyle(accent: accent))
    }

    /// Superficie di vetro con un raggio diverso da quello dei riquadri (bolle, pannelli, righe interne).
    func omniGlass(accent: Color = Brand.accent, radius: CGFloat = DS.radiusCard) -> some View {
        modifier(OmniGlassSurface(accent: accent, radius: radius))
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
                case .filled:
                    // Lucido alla «Impostazioni di Sistema»: riflesso bianco sulla sola metà superiore.
                    shape.fill(color.gradient)
                        .overlay(shape.fill(LinearGradient(colors: [Color.white.opacity(0.28), .clear],
                                                           startPoint: .top, endPoint: .center)))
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
                    .buttonStyle(OmniProminentButtonStyle(tint: color))
            }
        }
        .padding(DS.s4)
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        .modifier(OmniGlassSurface(accent: color))
        // Bordo accentuato al passaggio del puntatore, sopra il filo del vetro.
        .overlay(RoundedRectangle(cornerRadius: DS.radiusCard, style: .continuous)
            .strokeBorder(color.opacity(hovering ? 0.35 : 0), lineWidth: 1.5))
        .shadow(color: .black.opacity(hovering && !reduceMotion ? 0.22 : 0), radius: 12, y: 5)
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

/// Testata delle pagine di gruppo: grande simbolo illustrativo su vetro velato dal colore del gruppo.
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
        // Sfumatura del gruppo sopra il vetro (il vetro sta sotto, aggiunto dal modificatore).
        .background(
            LinearGradient(colors: [group.color.opacity(0.18), .clear],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: DS.radiusCard, style: .continuous))
        .modifier(OmniGlassSurface(accent: group.color))
    }
}

// MARK: - Pulsante primario

/// Pulsante principale: capsula sfumata del colore indicato, testo bianco, alone leggero.
/// Uguale su tutte le versioni di macOS (non dipende dal Liquid Glass).
struct OmniProminentButtonStyle: ButtonStyle {
    var tint: Color = Brand.accent

    // Interni (non private) per lasciare utilizzabile l'init sintetizzato OmniProminentButtonStyle(tint:).
    @Environment(\.isEnabled) var isEnabled
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.bold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, DS.s4)
            .padding(.vertical, 6)
            .background(
                Capsule().fill(LinearGradient(colors: [tint, tint.opacity(0.72)],
                                              startPoint: .top, endPoint: .bottom)))
            .shadow(color: tint.opacity(isEnabled ? 0.45 : 0), radius: 8, y: 2)
            .opacity(isEnabled ? 1 : 0.5)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(Capsule())
    }
}

// MARK: - Stato vuoto

/// Un riquadro informativo sotto lo stato vuoto: icona, titolo breve, spiegazione.
/// I testi si passano come Text (letterali localizzati, o L() già tradotto avvolto in Text).
struct EmptyStateHighlight {
    let symbol: String
    let title: Text
    let text: Text

    init(_ symbol: String, title: Text, text: Text) {
        self.symbol = symbol
        self.title = title
        self.text = text
    }
}

/// Stato vuoto amichevole: quadrato-icona grande e morbido, titolo, spiegazione e azioni
/// su un pannello di vetro con un alone morbido dietro.
/// Niente ContentUnavailableView: su macOS non si espande in modo affidabile e la pagina
/// finiva rimpicciolita e centrata nella finestra. Questa vista invece occupa tutta la
/// regione che riceve e ci si centra dentro (in ModulePage: lo spazio sotto testata e comandi).
/// Se serve come avviso sopra un elenco, il chiamante ne limita l'altezza con .frame(maxHeight:).
/// I testi si passano come Text: un letterale in Text resta localizzato come oggi,
/// una frase già passata da L() si avvolge in Text senza tradurla due volte.
///
/// Due forme:
/// - compatta (nessun `highlights` e nessun `tip`): il pannello da solo, per gli avvisi in linea
///   e per gli stati-risultato («Nessun doppione»…);
/// - pagina («module landing», con `highlights` e/o `tip`): pannello grande + riquadri informativi
///   in griglia + consiglio, in una ScrollView che riempie la regione. Centrata in verticale quando
///   c'è spazio, scorre quando manca: il minimo verticale è ~0 e non spinge mai fuori la testata.
struct EmptyStateCard<Actions: View>: View {
    let symbol: String
    let color: Color
    let title: Text
    let detail: Text?
    let highlights: [EmptyStateHighlight]
    let tip: Text?
    let actions: () -> Actions

    // Gli init espliciti qui sotto rendono innocuo il private (nessun init sintetizzato da proteggere).
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(symbol: String, color: Color = Brand.accent, title: Text, detail: Text? = nil,
         highlights: [EmptyStateHighlight] = [], tip: Text? = nil,
         @ViewBuilder actions: @escaping () -> Actions) {
        self.symbol = symbol
        self.color = color
        self.title = title
        self.detail = detail
        self.highlights = highlights
        self.tip = tip
        self.actions = actions
    }

    /// Pagina ricca solo se c'è qualcosa da aggiungere al pannello.
    private var isLanding: Bool { !highlights.isEmpty || tip != nil }

    @ViewBuilder
    var body: some View {
        if isLanding {
            landing
        } else {
            compact
        }
    }

    /// La forma compatta: identica allo stato vuoto di prima.
    private var compact: some View {
        panel(badgeSize: 72, titleFont: .title2.bold(), maxWidth: 460)
            .frame(maxWidth: .infinity, maxHeight: .infinity)   // si centra da solo nella regione libera
            .padding(DS.s5)
    }

    /// Il pannello di vetro: icona, titolo, spiegazione e azioni, con l'alone dietro.
    private func panel(badgeSize: CGFloat, titleFont: Font, maxWidth: CGFloat) -> some View {
        VStack(spacing: DS.s4) {
            IconBadge(symbol: symbol, color: color, size: badgeSize, style: .soft)
            title.font(titleFont)
                .accessibilityAddTraits(.isHeader)
            if let detail {
                detail.font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: DS.s3) { actions() }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: maxWidth)
        .padding(DS.s6)
        .omniGlass(accent: color)
        .background {
            // Alone colorato dietro il pannello: con «Riduci trasparenza» si salta (fondo solido).
            if !reduceTransparency {
                Circle().fill(color.opacity(0.16))
                    .frame(width: 340, height: 340)
                    .blur(radius: 70)
                    .allowsHitTesting(false)
            }
        }
    }

    /// La forma pagina: colonna leggibile (max 1040) centrata, con il fondo colorato ai lati.
    /// A ~760 pt la griglia ha 2 colonne, da ~1200 pt in su 3.
    private var landing: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: DS.s5) {
                    panel(badgeSize: 88, titleFont: .title.bold(), maxWidth: 560)
                    if !highlights.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 240, maximum: 360), spacing: DS.s4)],
                                  spacing: DS.s4) {
                            ForEach(highlights.indices, id: \.self) { i in
                                highlightCard(highlights[i])
                            }
                        }
                    }
                    if let tip {
                        Label {
                            tip.font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "lightbulb").foregroundStyle(color)
                        }
                        .padding(.top, DS.s1)
                    }
                }
                .frame(maxWidth: 1040)                  // colonna leggibile
                .padding(DS.s6)
                .frame(maxWidth: .infinity)             // centrata in orizzontale
                .frame(minHeight: geo.size.height)      // centrata in verticale quando c'è spazio
            }
        }
    }

    /// Un riquadro informativo: testo allineato a sinistra (il centrato resta solo nel pannello).
    private func highlightCard(_ h: EmptyStateHighlight) -> some View {
        HStack(alignment: .top, spacing: DS.s3) {
            IconBadge(symbol: h.symbol, color: color, size: 32, style: .soft)
            VStack(alignment: .leading, spacing: 4) {
                h.title.font(.subheadline.weight(.semibold))
                h.text.font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .multilineTextAlignment(.leading)
        .padding(DS.s4)
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
        .omniGlass(accent: color)
        .accessibilityElement(children: .combine)
    }
}

extension EmptyStateCard where Actions == EmptyView {
    init(symbol: String, color: Color = Brand.accent, title: Text, detail: Text? = nil,
         highlights: [EmptyStateHighlight] = [], tip: Text? = nil) {
        self.init(symbol: symbol, color: color, title: title, detail: detail,
                  highlights: highlights, tip: tip) { EmptyView() }
    }
}
