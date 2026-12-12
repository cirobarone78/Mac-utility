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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Wave2Header(title: L("Dati personali esposti"), icon: "eye.trianglebadge.exclamationmark",
                        subtitle: L("File in Download, Scrivania, Documenti e iCloud Drive con codici fiscali, IBAN, numeri di carta o chiavi d'accesso leggibili da chiunque apra il Mac."))
            privacyNote
            HStack {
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
            }
            .padding(.horizontal, 20).padding(.bottom, 8)

            if let m = model.message {
                Text(m).font(.callout).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10).background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    .padding(.horizontal, 20).padding(.bottom, 8)
            }
            content
        }
    }

    private var privacyNote: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lock.shield").foregroundStyle(Brand.accent)
            Text("Nulla lascia il Mac. La ricerca avviene tutta qui: i file non vengono inviati in rete né all'intelligenza artificiale. Dei dati trovati OmniTools mostra solo il tipo e, al massimo, le ultime 4 cifre.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
        .padding(10).background(Brand.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 20).padding(.bottom, 8)
    }

    @ViewBuilder
    private var content: some View {
        if model.scanning {
            ProgressView(model.status.isEmpty ? L("Ricerca in corso…") : model.status)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !model.scanned {
            ContentUnavailableView("Premi «Cerca»", systemImage: "eye.trianglebadge.exclamationmark",
                                   description: Text("Legge i file di testo e i PDF piccoli già presenti sul Mac. Può richiedere qualche minuto. Non sposta e non modifica nulla."))
        } else if model.visible.isEmpty {
            ContentUnavailableView("Nessun dato esposto trovato", systemImage: "checkmark.shield",
                                   description: Text("Sono stati controllati i nomi dei file, i testi e le prime pagine dei PDF. Le immagini e le scansioni senza testo non si possono leggere."))
        } else {
            List {
                ForEach(ExposureFinding.Kind.allCases.sorted { $0.severity < $1.severity }, id: \.self) { kind in
                    let list = model.visible.filter { $0.worst == kind }
                    if !list.isEmpty { section(kind, list) }
                }
            }
        }
    }

    private func section(_ kind: ExposureFinding.Kind, _ list: [ExposureFinding]) -> some View {
        Section {
            Text(kind.advice).font(.caption).foregroundStyle(.secondary)
            ForEach(list) { finding in row(finding) }
        } header: {
            HStack {
                Text(Self.name(kind)).font(.callout.bold())
                Spacer()
                Text("\(list.count)").font(.caption.monospacedDigit())
            }
        }
    }

    private func row(_ finding: ExposureFinding) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(finding.url.lastPathComponent).lineLimit(1)
                Badge(text: finding.place, color: .secondary)
                Spacer()
                Text(Bytes.format(finding.bytes)).font(.callout.monospacedDigit())
            }
            Text(Finder.short(finding.url.deletingLastPathComponent())).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            ForEach(finding.hits, id: \.self) { hit in
                Text(describe(hit)).font(.caption).foregroundStyle(color(hit.kind))
            }
            HStack {
                Button("Sposta nella Cassaforte") {
                    model.queueForVault(finding)
                    state.selection = .vault
                }
                .help("Apre la Cassaforte con questo file già scelto: lo spostamento lo confermi lì.")
                Button("Mostra nel Finder") { Finder.reveal(finding.url) }
                Button("Ignora") { model.ignore(finding) }
                    .help("Non mostrare più questo file. Il file non viene toccato.")
            }
            .buttonStyle(.bordered).controlSize(.small)
        }
        .padding(.vertical, 2)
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
    private static func name(_ kind: ExposureFinding.Kind) -> String {
        switch kind {
        case .privateKey: L("Chiave privata")
        case .token: L("Chiave d'accesso a un servizio")
        case .card: L("Numero di carta")
        case .iban: L("IBAN")
        case .fiscalCode: L("Codice fiscale")
        case .envFile: L("File .env (password dei programmi)")
        case .keystore: L("Archivio di certificati e chiavi")
        }
    }

    private func color(_ kind: ExposureFinding.Kind) -> Color {
        kind.severity <= 2 ? .red : kind.severity <= 4 ? .orange : .secondary
    }
}
