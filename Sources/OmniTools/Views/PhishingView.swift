import SwiftUI
import AppKit
import UniformTypeIdentifiers
import UtilityCore

@MainActor
final class PhishingModel: ObservableObject {
    @Published var input = ""
    @Published var report: PhishingReport?
    /// Nome del file .eml controllato, se il controllo riguarda un'email.
    @Published var emailName: String?
    @Published var status = ""

    // Controlli facoltativi online (solo su richiesta, solo l'indirizzo del link).
    @Published var hasVTKey = false
    @Published var vtResult: String?
    @Published var vtLink: URL?
    @Published var vtDanger = false
    @Published var busyVT = false
    @Published var chainResult: [URL]?
    @Published var chainNote: String?
    @Published var chainFinal: AnalyzedURL?
    @Published var busyChain = false

    private var email: EmailMessage?

    func refreshKey() {
        hasVTKey = Keychain.readKey(Keychain.virusTotal)?.isEmpty == false
    }

    var canCheck: Bool {
        !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || email != nil
    }

    /// Analisi sul Mac: pura e immediata, niente rete.
    func check() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        resetOnline()
        refreshKey()
        if !text.isEmpty {
            email = nil
            emailName = nil
            report = PhishingCheck.analyze(text: text)
            status = ""
        } else if let email {
            report = PhishingCheck.analyze(email: email)
            status = ""
        }
    }

    func chooseEmail() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "eml") ?? .data]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = L("Scegli un'email salvata come file .eml")
        panel.prompt = L("Controlla")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            let data = await Self.read(url)
            loadEmail(data, name: url.lastPathComponent)
        }
    }

    /// File trascinato: si accettano solo le email (.eml).
    func dropped(_ url: URL) {
        guard url.pathExtension.lowercased() == "eml" else {
            status = L("Qui si possono trascinare solo email salvate come file .eml.")
            return
        }
        Task {
            let data = await Self.read(url)
            loadEmail(data, name: url.lastPathComponent)
        }
    }

    func loadEmail(_ data: Data?, name: String) {
        guard let data, !data.isEmpty else {
            status = L("Non riesco a leggere \(name).")
            return
        }
        email = EmailParser.parse(data)
        emailName = name
        input = ""
        check()
    }

    nonisolated static func read(_ url: URL) async -> Data? {
        // Un'email normale pesa poco; oltre 25 MB è quasi certamente piena di allegati che qui non servono.
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= 25_000_000 else { return nil }
        return try? Data(contentsOf: url)
    }

    func clear() {
        input = ""
        email = nil
        emailName = nil
        report = nil
        status = ""
        resetOnline()
    }

    private func resetOnline() {
        vtResult = nil
        vtLink = nil
        vtDanger = false
        busyVT = false
        chainResult = nil
        chainNote = nil
        chainFinal = nil
        busyChain = false
    }

    // MARK: - VirusTotal

    func askVirusTotal() {
        guard let target = report?.worstURL else { return }
        let key = Keychain.readKey(Keychain.virusTotal) ?? ""
        guard !key.isEmpty else { refreshKey(); return }
        busyVT = true
        vtResult = nil
        vtLink = nil
        let address = target.fullURL
        Task {
            let result = await Self.lookup(address, key: key)
            // Nel frattempo l'utente potrebbe aver controllato un altro messaggio.
            guard report?.worstURL?.fullURL == address else { return }
            switch result {
            case .success(let r):
                vtResult = Self.explain(r)
                vtDanger = r.verdict == .malicious || r.verdict == .suspicious
                vtLink = r.known ? r.link : nil
            case .failure(let e):
                vtResult = e.localizedDescription
                vtDanger = false
            }
            busyVT = false
        }
    }

    nonisolated static func lookup(_ address: String, key: String) async -> Result<URLReputation, Error> {
        do {
            return .success(try await VirusTotalClient(apiKey: key).lookupURL(address))
        } catch {
            return .failure(error)
        }
    }

    nonisolated static func explain(_ r: URLReputation) -> String {
        switch r.verdict {
        case .unknown:
            return L("VirusTotal non conosce questo link: nessuno l'ha ancora fatto controllare. Non vuol dire che sia sicuro: i link truffa nuovi spesso non sono ancora noti.")
        case .clean:
            return L("Nessuno dei \(r.engines) antivirus lo segnala. Non è una garanzia: i link truffa nuovi spesso non sono ancora noti.")
        case .suspicious:
            return L("\(r.malicious + r.suspicious) antivirus su \(r.engines) lo considerano sospetto. Meglio non aprirlo.")
        case .malicious:
            return L("\(r.malicious) antivirus su \(r.engines) lo considerano pericoloso. Non aprirlo.")
        }
    }

    // MARK: - Link accorciato

    /// Il link accorciato da seguire: quello peggiore se è accorciato, altrimenti il primo accorciato.
    var shortenerTarget: AnalyzedURL? {
        guard let r = report else { return nil }
        if let worst = r.worstURL, worst.isShortener { return worst }
        return r.urls.first { $0.isShortener }
    }

    func resolveChain() {
        guard let target = shortenerTarget, let url = URL(string: target.fullURL) else {
            chainNote = L("Il link non è un indirizzo web valido.")
            return
        }
        busyChain = true
        chainResult = nil
        chainNote = nil
        chainFinal = nil
        Task {
            let result = await Self.chain(url)
            guard shortenerTarget?.fullURL == target.fullURL else { return }
            switch result {
            case .success(let list):
                chainResult = list
                if list.count > 1, let last = list.last {
                    chainFinal = PhishingCheck.analyze(text: last.absoluteString).urls.first
                } else {
                    chainNote = L("Il sito non ha indicato un'altra destinazione.")
                }
            case .failure(let e):
                chainNote = e.localizedDescription
            }
            busyChain = false
        }
    }

    nonisolated static func chain(_ url: URL) async -> Result<[URL], Error> {
        do {
            return .success(try await RedirectResolver.chain(from: url))
        } catch {
            return .failure(error)
        }
    }
}

struct PhishingView: View {
    @ObservedObject private var model = ModelStore.shared.phishing
    @State private var dropping = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ModuleHeader(module: .phishing,
                         subtitle: L("Incolla un link o il testo di un messaggio: ti dico se sembra una truffa, senza aprire niente."))
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    inputArea
                    buttons
                    Text("Tutto il controllo avviene sul Mac: non si apre nessun link e non si invia niente.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Suggerimento: in Safari, Mail, Messaggi o Note seleziona il testo o fai clic destro su un link, poi Servizi › «Controlla con OmniTools»: arriva qui già analizzato. Se la voce non compare, apri OmniTools una volta dalla cartella Applicazioni; se ancora manca, esci e rientra dal tuo account.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !model.status.isEmpty {
                        Text(model.status).font(.callout).foregroundStyle(.orange)
                    }
                    if let r = model.report { results(r) }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
        }
        .onAppear { model.refreshKey() }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { Task { @MainActor in model.dropped(url) } }
                }
            }
            return true
        }
    }

    // MARK: - Inserimento

    private var inputArea: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $model.input)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(minHeight: 120, maxHeight: 220)
                .background(Brand.card, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(dropping ? Brand.accent : Color.secondary.opacity(0.3)))
            if model.input.isEmpty {
                Text(placeholder)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 11).padding(.vertical, 6)
                    .allowsHitTesting(false)
            }
        }
    }

    private var placeholder: String {
        if let name = model.emailName { return L("Email controllata: \(name). Oppure incolla qui un altro link o messaggio.") }
        return L("Incolla qui il link o il testo del messaggio, oppure trascina un'email (.eml)")
    }

    private var buttons: some View {
        HStack {
            Button("Controlla") { model.check() }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canCheck)
                .keyboardShortcut(.return, modifiers: .command)
            Button("Scegli un'email (.eml)…") { model.chooseEmail() }
            Spacer()
            if model.report != nil || !model.input.isEmpty || model.emailName != nil {
                Button("Pulisci") { model.clear() }
            }
        }
    }

    // MARK: - Risultato

    @ViewBuilder
    private func results(_ r: PhishingReport) -> some View {
        verdictBanner(r)
        if !r.allSignals.isEmpty { reasons(r) }
        if !r.urls.isEmpty { links(r) }
        if r.worstURL != nil { onlineChecks }
        adviceSection(r)
    }

    private func verdictStyle(_ v: PhishingVerdict) -> (icon: String, color: Color) {
        switch v {
        case .looksSafe: return ("checkmark.shield", Brand.accent)
        case .suspicious: return ("exclamationmark.triangle.fill", Color.orange)
        case .likelyScam: return ("xmark.octagon.fill", Color.red)
        }
    }

    private func verdictBanner(_ r: PhishingReport) -> some View {
        let style = verdictStyle(r.verdict)
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: style.icon)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(style.color)
            VStack(alignment: .leading, spacing: 6) {
                Badge(text: r.verdict.title, color: style.color)
                Text(r.verdict.summary).font(.callout)
                if let name = model.emailName {
                    Text("Email controllata: \(name)").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(style.color.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private func reasons(_ r: PhishingReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Perché").font(.headline)
            ForEach(r.allSignals.indices, id: \.self) { i in
                signalRow(r.allSignals[i])
            }
        }
    }

    private func signalColor(_ weight: Int) -> Color {
        if weight >= 4 { return .red }
        if weight >= 2 { return .orange }
        return .secondary
    }

    private func signalRow(_ s: PhishingSignal) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle().fill(signalColor(s.weight)).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.title).font(.body.bold())
                Text(s.detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func links(_ r: PhishingReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(r.urls.count == 1 ? L("Il link trovato") : L("I link trovati")).font(.headline)
            if r.urls.count > 1 {
                Text("Per il giudizio conta il link più sospetto: un'email normale ne contiene tanti.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(r.urls, id: \.self) { u in urlRow(u) }
            Text("Il «dominio vero» è calcolato con un elenco ridotto di desinenze: su nomi insoliti può sbagliare di un livello.")
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }

    private func urlRow(_ u: AnalyzedURL) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(signalColor(u.signals.map(\.weight).max() ?? 0)).frame(width: 8, height: 8).padding(.top, 5)
            VStack(alignment: .leading, spacing: 3) {
                // Testo semplice, mai cliccabile: il link non si apre.
                Text(verbatim: u.raw).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                (Text("Dominio vero: ") + Text(verbatim: u.registrableDomain.isEmpty ? "?" : u.registrableDomain).bold())
                    .font(.caption)
                if let decoded = u.decodedHost {
                    (Text("Si legge come: ") + Text(verbatim: decoded).bold()).font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 0)
            Button("Copia il dominio vero") { copy(u.registrableDomain) }
                .controlSize(.small)
                .disabled(u.registrableDomain.isEmpty)
        }
        .padding(10)
        .background(Brand.card, in: RoundedRectangle(cornerRadius: 8))
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    // MARK: - Controlli facoltativi

    private var onlineChecks: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Controlli in più (facoltativi)").font(.headline)
            Text("Partono solo se premi il pulsante. Si invia soltanto l'indirizzo del link più sospetto, mai il testo del messaggio.")
                .font(.caption).foregroundStyle(.secondary)
            virusTotalBlock
            if model.shortenerTarget != nil { chainBlock }
        }
    }

    @ViewBuilder
    private var virusTotalBlock: some View {
        if model.hasVTKey {
            HStack {
                Button("Chiedi a VirusTotal — invio solo l'indirizzo del link") { model.askVirusTotal() }
                    .disabled(model.busyVT)
                if model.busyVT { ProgressView().controlSize(.small) }
            }
            if let text = model.vtResult {
                Text(text).font(.callout).foregroundStyle(model.vtDanger ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let link = model.vtLink {
                Button("Vedi i dettagli su VirusTotal") { NSWorkspace.shared.open(link) }.buttonStyle(.link)
            }
        } else {
            Text("Per chiedere a VirusTotal serve la sua chiave: la imposti in \u{201C}Controlla un file sospetto\u{201D}.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var chainBlock: some View {
        HStack {
            Button("Scopri dove porta (qualche richiesta tecnica, senza mai aprire la pagina)") { model.resolveChain() }
                .disabled(model.busyChain)
            if model.busyChain { ProgressView().controlSize(.small) }
        }
        if let list = model.chainResult, list.count > 1, let last = list.last {
            (Text("Il link porta in realtà a: ") + Text(verbatim: last.absoluteString).bold())
                .font(.callout).lineLimit(2).truncationMode(.middle)
            if list.count > 2 {
                Text("Passaggi intermedi: \(list.count - 2).").font(.caption).foregroundStyle(.secondary)
            }
        }
        if let destination = model.chainFinal { chainVerdict(destination) }
        if let note = model.chainNote {
            Text(note).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func chainVerdict(_ u: AnalyzedURL) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            (Text("Dominio vero della destinazione: ") + Text(verbatim: u.registrableDomain).bold()).font(.caption)
            if u.signals.isEmpty {
                Text("Sulla destinazione non vedo altri segnali sospetti. Non è una garanzia.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(u.signals) { s in signalRow(s) }
            }
        }
    }

    private func adviceSection(_ r: PhishingReport) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Che cosa fare").font(.headline)
            ForEach(r.advice, id: \.self) { a in
                Label(a, systemImage: "hand.point.right").font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
