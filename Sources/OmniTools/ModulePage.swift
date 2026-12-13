import SwiftUI

/// Larghezza della pagina di un modulo.
/// - column: colonna leggibile centrata (max DS.contentMax) per elenchi, moduli e testo;
/// - wide: più larga (max DS.contentWide) per le pagine a riquadri;
/// - full: da bordo a bordo per pannelli divisi, griglie di foto e mappa dello spazio.
enum ModulePageLayout { case column, wide, full }

/// Impalcatura comune delle schermate modulo: testata fissa in alto, riga dei comandi,
/// contenuto che riempie TUTTO lo spazio restante. La pagina non è mai centrata in verticale;
/// nelle finestre larghe la colonna si centra in orizzontale con un limite di leggibilità.
///
/// Uso con riga dei comandi:
///     ModulePage(.updates, subtitle: L("…")) { Button(…) ; Spacer() } content: { … }
/// Uso senza:
///     ModulePage(.history, subtitle: L("…")) { … }
struct ModulePage<Toolbar: View, Content: View>: View {
    let module: Module
    let subtitle: String
    let layout: ModulePageLayout
    private let hasToolbar: Bool
    // Nomi diversi da `toolbar`/`content`: un membro chiamato `toolbar` si confonderebbe
    // con il modificatore View.toolbar(…) di SwiftUI.
    private let makeToolbar: () -> Toolbar
    private let makeContent: () -> Content

    init(_ module: Module, subtitle: String, layout: ModulePageLayout = .column,
         @ViewBuilder toolbar: @escaping () -> Toolbar,
         @ViewBuilder content: @escaping () -> Content) {
        self.init(module: module, subtitle: subtitle, layout: layout, hasToolbar: true,
                  makeToolbar: toolbar, makeContent: content)
    }

    /// Init unico che assegna tutto: gli altri delegano qui, così l'init vincolato
    /// (Toolbar == EmptyView) non deve toccare direttamente le proprietà memorizzate.
    fileprivate init(module: Module, subtitle: String, layout: ModulePageLayout, hasToolbar: Bool,
                     makeToolbar: @escaping () -> Toolbar, makeContent: @escaping () -> Content) {
        self.module = module
        self.subtitle = subtitle
        self.layout = layout
        self.hasToolbar = hasToolbar
        self.makeToolbar = makeToolbar
        self.makeContent = makeContent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Testata e comandi alla loro altezza ideale e con priorità: è il contenuto a
            // comprimersi (o a scorrere) quando la finestra è bassa, mai la testata a sparire.
            ModuleHeader(module: module, subtitle: subtitle)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            if hasToolbar {
                // Convenzione: azione principale (.borderedProminent) per prima, poi le secondarie,
                // Spacer(), stato/avanzamento in coda. La spaziatura sta qui, non nelle singole schermate.
                HStack(spacing: DS.s3) { makeToolbar() }
                    .padding(.horizontal, DS.s5)
                    .padding(.bottom, DS.s2)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
            }
            makeContent()
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
                .clipped()
        }
        .modulePageFrame(layout)
    }
}

extension ModulePage where Toolbar == EmptyView {
    /// Pagina senza riga dei comandi.
    init(_ module: Module, subtitle: String, layout: ModulePageLayout = .column,
         @ViewBuilder content: @escaping () -> Content) {
        self.init(module: module, subtitle: subtitle, layout: layout, hasToolbar: false,
                  makeToolbar: { EmptyView() }, makeContent: content)
    }
}

extension ModulePageLayout {
    /// Larghezza massima della colonna per questo layout (.infinity = nessun limite).
    var maxWidth: CGFloat {
        switch self {
        case .column: return DS.contentMax
        case .wide:   return DS.contentWide
        case .full:   return .infinity
        }
    }
}

extension View {
    /// Da applicare alla radice di una schermata modulo che non usa ModulePage
    /// (testata propria): colonna limitata e centrata, ancorata in alto, mai centrata in verticale.
    func modulePageFrame(_ layout: ModulePageLayout = .column) -> some View {
        self
            .frame(maxWidth: layout.maxWidth, alignment: .topLeading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// Dentro una ScrollView: contenuto a colonna centrata con larghezza massima.
    func pageColumn(max width: CGFloat = DS.contentWide) -> some View {
        self
            .frame(maxWidth: width, alignment: .topLeading)
            .frame(maxWidth: .infinity)
    }
}
