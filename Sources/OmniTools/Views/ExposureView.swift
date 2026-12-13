import SwiftUI
import AppKit
import UtilityCore

@MainActor
final class ExposureModel: ObservableObject {
    static let shared = ExposureModel()

    /// I file che l'utente ha scelto di non vedere più (percorsi), ricordati tra un avvio e l'altro.
    static let ignoredKey = "exposure.ignored"
    /// I file da mettere in Cassaforte: li legge la schermata Cassaforte quando si apre.
    static let vaultPendingKey = "vault.pendingFiles"

    @Published var findings: [ExposureFinding] = []
    @Published var ignored: Set<String>
    @Published var scanning = false
    @Published var scanned = false
    @Published var status = ""
    @Published var message: String?
    private var task: Task<Void, Never>?

    init() {
        ignored = Set(UserDefaults.standard.stringArray(forKey: Self.ignoredKey) ?? [])
    }

    var visible: [ExposureFinding] { findings.filter { !ignored.contains($0.url.path) } }
    var hiddenCount: Int { findings.count - visible.count }

    func scan() {
        task?.cancel()
        scanning = true
        status = ""
        message = nil
        let box = WeakRef(self)
        task = Task {
            let found = await Self.find { place, count in
                Task { @MainActor in box.value?.status = L("\(place): \(count) file controllati…") }
            }
            if Task.isCancelled { message = L("Ricerca interrotta: l'elenco può essere incompleto.") }
            findings = found
            scanning = false
            scanned = true
        }
    }

    func cancel() { task?.cancel() }

    nonisolated static func find(progress: @escaping @Sendable (String, Int) -> Void) async -> [ExposureFinding] {
        ExposureScan.scan(progress: progress, isCancelled: { Task.isCancelled })
    }

    func ignore(_ finding: ExposureFinding) {
        ignored.insert(finding.url.path)
        UserDefaults.standard.set(Array(ignored).sorted(), forKey: Self.ignoredKey)
    }

    func showIgnoredAgain() {
        ignored = []
        UserDefaults.standard.removeObject(forKey: Self.ignoredKey)
    }

    /// Segna il file come «da mettere in Cassaforte»: lo spostamento lo fa la schermata Cassaforte.
    func queueForVault(_ finding: ExposureFinding) {
        var pending = UserDefaults.standard.stringArray(forKey: Self.vaultPendingKey) ?? []
        if !pending.contains(finding.url.path) { pending.append(finding.url.path) }
        UserDefaults.standard.set(pending, forKey: Self.vaultPendingKey)
    }
}

struct ExposureView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject private var model = ExposureModel.shared

    /// Colore del gruppo (Protezione): lo stesso della testata.
    private var accent: Color { Module.exposure.group.map { SidebarGroup($0).color } ?? Brand.accent }

    var body: some View {
        ModulePage(.exposure,
                   subtitle: L("File in Download, Scrivania, Documenti e iCloud Drive con codici fiscali, IBAN, numeri di carta o chiavi d'accesso leggibili da chiunque apra il Mac.")) {
            Button(model.scanned ? L("Cerca di nuovo") : L("Cerca")) { model.scan() }
                .buttonStyle(.borderedProminent).disabled(model.scanning)
            if model.scanning { Button("Interrompi") { model.cancel() } }
            if model.hiddenCount > 0 {
                Button("Mostra di nuovo i \(model.hiddenCount) ignorati") { model.showIgnoredAgain() }
            }
            Spacer()
            if model.scanned && !model.scanning {
                Text("\(model.visible.count) file").font(.caption).foregroundStyle(.secondary)
            }
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                privacyNote

                if let m = model.message {
                    Text(m).font(.callout).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(DS.s3)
                        .background(Color.dsOrange.opacity(0.1), in: RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous))
                        .padding(.horizontal, 20).padding(.bottom, 8)
                }
                content
            }
        }
    }

    private var privacyNote: some View {
        HStack(alignment: .top, spacing: DS.s3) {
            IconBadge(symbol: "lock.shield", color: accent, size: 28, style: .soft)
            Text("Nulla lascia il Mac. La ricerca avviene tutta qui: i file non vengono inviati in rete né all'intelligenza artificiale. Dei dati trovati OmniTools mostra solo il tipo e, al massimo, le ultime 4 cifre.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(DS.s3)
        .omniCard(accent: accent)
        .padding(.horizontal, 20).padding(.bottom, 8)
    }

    @ViewBuilder
    private var content: some View {
        if model.scanning {
            ProgressView(model.status.isEmpty ? L("Ricerca in corso…") : model.status)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !model.scanned {
            EmptyStateCard(symbol: "eye.trianglebadge.exclamationmark", color: accent,
                           title: Text("Premi «Cerca»"),
                           detail: Text("Legge i file di testo e i PDF piccoli già presenti sul Mac. Può richiedere qualche minuto. Non sposta e non modifica nulla."),
                           highlights: [
                               EmptyStateHighlight("doc.text.magnifyingglass", title: Text("Cosa controlla"),
                                                   text: Text("Codici fiscali, IBAN, numeri di carta e chiavi d'accesso scritti in chiaro nei file.")),
                               EmptyStateHighlight("folder", title: Text("Dove guarda"),
                                                   text: Text("Download, Scrivania, Documenti e iCloud Drive: nomi dei file, testi e prime pagine dei PDF.")),
                               EmptyStateHighlight("lock", title: Text("Sul tuo Mac"),
                                                   text: Text("Legge solo ciò che è già sul Mac: non sposta e non modifica nulla."))
                           ]) {
                Button("Cerca") { model.scan() }
                    .buttonStyle(.borderedProminent).disabled(model.scanning)
            }
        } else if model.visible.isEmpty {
            EmptyStateCard(symbol: "checkmark.shield", color: accent,
                           title: Text("Nessun dato esposto trovato"),
                           detail: Text("Sono stati controllati i nomi dei file, i testi e le prime pagine dei PDF. Le immagini e le scansioni senza testo non si possono leggere."))
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DS.s3) {
                    ForEach(ExposureFinding.Kind.allCases.sorted { $0.severity < $1.severity }, id: \.self) { kind in
                        let list = model.visible.filter { $0.worst == kind }
                        if !list.isEmpty { section(kind, list) }
                    }
                }
                .padding(.horizontal, 20).padding(.bottom, 20)
            }
        }
    }

    /// Riquadro di un tipo di dato: il consiglio UNA volta in testa, poi i file.
    /// Il numero di file sta nel titolo (nessuna etichetta da tradurre al plurale).
    private func section(_ kind: ExposureFinding.Kind, _ list: [ExposureFinding]) -> some View {
        ResultSectionCard(icon: "exclamationmark.triangle",
                          title: "\(Self.name(kind)) · \(list.count)",
                          accent: color(kind)) {
            Text(kind.advice).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, DS.s2)
            ForEach(list) { finding in
                Divider().padding(.leading, finding.id == list.first?.id ? 0 : 44)
                row(finding)
            }
        }
    }

    /// Nome, cartella di partenza e tipi di dato trovati; percorso dietro il chevron.
    /// Le azioni restano quelle di prima (Cassaforte con conferma lì, Ignora); il Finder è nel cluster della riga.
    private func row(_ finding: ExposureFinding) -> some View {
        ResultRow(title: finding.url.lastPathComponent,
                  badges: [(text: finding.place, color: Color.secondary)],
                  reason: finding.hits.map { describe($0) }.joined(separator: " · "),
                  metric: Bytes.format(finding.bytes),
                  path: finding.url.path,
                  fallbackSymbol: "doc.text",
                  accent: color(finding.worst)) {
            // Stile sul gruppo: il cluster di ResultRow è borderless, qui servono bottoni con il testo.
            Group {
                Button("Sposta nella Cassaforte") {
                    model.queueForVault(finding)
                    state.selection = .vault
                }
                .help("Apre la Cassaforte con questo file già scelto: lo spostamento lo confermi lì.")
                Button("Ignora") { model.ignore(finding) }
                    .help("Non mostrare più questo file. Il file non viene toccato.")
            }
            .buttonStyle(.bordered).controlSize(.small).foregroundStyle(.primary)
        }
    }

    /// «Codice fiscale ×2 nel contenuto (••••)»: mai il valore intero.
    private func describe(_ hit: ExposureFinding.Hit) -> String {
        var text = Self.name(hit.kind)
        if hit.count > 1 { text += " ×\(hit.count)" }
        switch hit.kind {
        case .envFile, .keystore: break
        default: text += hit.inName ? L(" nel nome del file") : L(" nel contenuto")
        }
        if !hit.masked.isEmpty { text += " (\(hit.masked))" }
        return text
    }

    /// Nome del tipo di dato nella lingua del Mac (il rawValue di UtilityCore resta l'identificativo).
    private static func name(_ kind: ExposureFinding.Kind) -> String { kind.localizedName }

    private func color(_ kind: ExposureFinding.Kind) -> Color {
        kind.severity <= 2 ? .red : kind.severity <= 4 ? .dsOrange : .secondary
    }
}
