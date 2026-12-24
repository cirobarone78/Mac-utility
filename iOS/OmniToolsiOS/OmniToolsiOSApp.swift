import SwiftUI
import WidgetKit

@main
struct OmniToolsiOSApp: App {
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            MainTabs()
                .tint(Theme.accent)
        }
        // Uscendo dall'app il widget mostra subito lo spazio appena liberato.
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { WidgetCenter.shared.reloadAllTimelines() }
        }
    }
}

/// Le cinque sezioni. Anche su iPad resta una TabView: sono sezioni piatte, senza
/// elenco-dettaglio, e una vista divisa lascerebbe il dettaglio vuoto.
struct MainTabs: View {
    /// Sezione aperta. Per le prove sul simulatore si sceglie all'avvio con «-omniTab 2»
    /// (vedi scripts/test-ios-sim.sh); senza, si parte dalla prima.
    @State private var selection = UserDefaults.standard.integer(forKey: "omniTab")

    var body: some View {
        // Su iPadOS 18 e successivi la barra può diventare una barra laterale; su iOS 17
        // e su iPhone resta la barra classica.
        // .sidebarAdaptable esiste solo dall'SDK di Xcode 16 (Swift 6.0): doppia guardia.
        #if compiler(>=6.0)
        if #available(iOS 18.0, *) {
            tabs.tabViewStyle(.sidebarAdaptable)
        } else {
            tabs
        }
        #else
        tabs
        #endif
    }

    private var tabs: some View {
        TabView(selection: $selection) {
            LibraryScreen()
                .tabItem { Label("Foto", systemImage: "photo.stack") }
                .tag(0)
            SpaceScreen()
                .tabItem { Label("Spazio", systemImage: "internaldrive") }
                .tag(1)
            FoldersScreen()
                .tabItem { Label("Cartelle", systemImage: "folder") }
                .tag(2)
            ContactsScreen()
                .tabItem { Label("Contatti", systemImage: "person.2") }
                .tag(3)
            InfoScreen()
                .tabItem { Label("Info", systemImage: "info.circle") }
                .tag(4)
        }
    }
}

/// Colori di OmniNeo, con variante chiara e scura.
enum Theme {
    static let accent = Color(light: 0x0F766E, dark: 0x2DD4C8)
    static let background = Color(light: 0xEEF2F6, dark: 0x04070F)
    static let card = Color(light: 0xFFFFFF, dark: 0x0C1628)
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

struct InfoScreen: View {
    var body: some View {
        NavigationStack {
            List {
                Section("Cosa fa") {
                    Text("**Foto**: trova la stessa foto salvata più volte e le foto molto simili (copie di WhatsApp, raffiche, versioni ridimensionate) nel rullino e in iCloud Foto.")
                    Text("**Spazio**: i video che occupano di più e gli screenshot mese per mese, da rivedere e togliere in pochi tocchi.")
                    Text("**Cartelle**: doppioni e riordino per anno e mese in una cartella di File o di iCloud Drive che scegli tu.")
                    Text("**Contatti**: trova le schede doppie, riunisce i dati in una sola e ne tiene una copia di sicurezza.")
                    Text("**Widget**: tieni premuto sulla schermata Home, tocca Modifica, poi Aggiungi widget e cerca OmniTools.")
                }
                Section("Sicurezza") {
                    Text("Nulla viene eliminato senza la tua conferma. Le foto eliminate restano in «Eliminati di recente» di Foto per 30 giorni; i file in «Eliminati di recente» dell'app File.")
                    Text("L'analisi usa le miniature già sul telefono: non scarica gli originali da iCloud e non invia nulla a nessuno.")
                    Text("I contatti restano sul dispositivo. iOS non ha un cestino per i contatti: prima di ogni modifica OmniTools ne salva una copia. Le note non sono comprese, perché le app non possono leggerle.")
                }
                Section("WhatsApp") {
                    Text("iOS non permette a nessuna app di leggere i file di WhatsApp. Per liberare spazio lì: WhatsApp › Impostazioni › Spazio e dati › Gestisci spazio. Le foto e i video che WhatsApp salva nel rullino invece li trova la sezione Spazio › WhatsApp (e i doppioni la sezione Foto). Per spostare foto e video sul Mac o nel cloud e poi liberare il telefono: collegalo al Mac e usa OmniTools › iPhone e iPad.")
                }
            }
            .brandBackground()
            .navigationTitle("OmniTools")
        }
    }
}

/// Etichetta colorata piccola.
struct Badge: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(.caption2.bold())
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: Capsule())
    }
}

/// Riferimento debole passabile ai thread in background (per i messaggi di avanzamento).
final class WeakRef<T: AnyObject>: @unchecked Sendable {
    weak var value: T?
    init(_ value: T) { self.value = value }
}

/// Miniatura quadrata selezionabile, comune alle due sezioni.
struct SelectableTile: View {
    let image: UIImage?
    let isBest: Bool
    let isSelected: Bool
    let caption: String

    var body: some View {
        VStack(spacing: 4) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let image {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        Rectangle().fill(.quaternary).overlay(ProgressView())
                    }
                }
                .frame(width: 104, height: 104)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(isSelected ? Color.red : (isBest ? Theme.accent : .clear), lineWidth: 3))
                .opacity(isSelected ? 0.55 : 1)

                Image(systemName: isSelected ? "trash.circle.fill" : (isBest ? "star.circle.fill" : "circle"))
                    .font(.title3)
                    .foregroundStyle(isSelected ? .red : (isBest ? Theme.accent : .white))
                    .shadow(radius: 2)
                    .padding(5)
            }
            Text(caption).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: 104)
        .contentShape(Rectangle())
    }
}

/// Contenitore di un gruppo di miniature, comune alle due sezioni. Su iPhone (larghezza
/// compatta) una riga che scorre in orizzontale; su iPad (larghezza regolare) una griglia
/// che va a capo, altrimenti le miniature restano in una sola riga persa nello schermo.
struct TileWrap<Content: View>: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    private let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        if sizeClass == .regular {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 10)], spacing: 10) {
                content()
            }
            .padding(.vertical, 4)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    content()
                }
                .padding(.vertical, 4)
            }
        }
    }
}
