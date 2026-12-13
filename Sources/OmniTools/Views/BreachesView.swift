import SwiftUI
import AppKit
import UniformTypeIdentifiers
import UtilityCore

@MainActor
final class BreachesModel: ObservableObject {
    @Published var password = ""
    @Published var passwordResult: String?
    @Published var passwordFound = false
    @Published var checkingPassword = false

    /// L'indirizzo resta solo qui, in memoria: non viene salvato da nessuna parte.
    @Published var email = ""

    init() {
        // Le versioni precedenti lo salvavano in chiaro nelle preferenze: si toglie.
        UserDefaults.standard.removeObject(forKey: "breaches.email")
    }

    @Published var hasKey = Keychain.readKey(Keychain.hibp)?.isEmpty == false
    @Published var breaches: [Breach]?
    @Published var emailError: String?
    @Published var checkingEmail = false

    func checkPassword() {
        let pwd = password
        guard !pwd.isEmpty else { return }
        checkingPassword = true
        Task {
            do {
                let n = try await BreachCheck.passwordCount(pwd)
                passwordFound = n > 0
                let times = n.formatted()
                passwordResult = n > 0
                    ? L("Questa password compare \(times) volte nei furti di dati noti. Non usarla più: cambiala ovunque l'hai usata.")
                    : L("Questa password non compare nei furti di dati noti. Bene, ma usala su un solo sito.")
            } catch {
                passwordFound = false
                passwordResult = error.localizedDescription
            }
            password = ""
            checkingPassword = false
        }
    }

    func saveKey(_ key: String) {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return }
        hasKey = Keychain.saveKey(k, account: Keychain.hibp)
    }

    func forgetKey() {
        Keychain.deleteKey(Keychain.hibp)
        hasKey = false
    }

    // MARK: - Controllo delle password esportate (CSV)

    @Published var auditReport: PasswordAudit.Report?
    @Published var auditing = false
    @Published var auditError: String?
    @Published var auditProgress = ""
    /// Il file controllato, finché l'utente non lo sposta nel Cestino.
    @Published var auditedFile: URL?
    @Published var auditFileTrashed = false

    func pickCSV() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .plainText, .text]
        panel.message = L("Scegli il file CSV esportato dal browser o dal gestore di password")
        panel.prompt = L("Controlla")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        runAudit(on: url)
    }

    func runAudit(on url: URL) {
        auditing = true
        auditError = nil
        auditReport = nil
        auditFileTrashed = false
        auditedFile = url
        auditProgress = L("Leggo il file…")
        let ref = WeakRef(self)
        Task {
            let result = await Self.audit(url: url) { done, total in
                Task { @MainActor in ref.value?.auditProgress = L("Confronto con i furti di dati: \(done) di \(total)…") }
            }
            switch result {
            case .success(let report):
                auditReport = report
            case .failure(let e):
                auditError = e.localizedDescription
                auditedFile = nil
            }
            auditProgress = ""
            auditing = false
        }
    }

    /// Lettura e analisi fuori dal filo principale. Le password non escono da UtilityCore.
    nonisolated static func audit(url: URL, progress: @escaping @Sendable (Int, Int) -> Void) async
        -> Result<PasswordAudit.Report, PasswordAudit.AuditError> {
        guard let text = PasswordAudit.readCSV(at: url) else { return .failure(.unreadable) }
        return await PasswordAudit.audit(csvText: text, progress: progress)
    }

    /// Il CSV contiene tutte le password in chiaro: meglio toglierlo di mezzo (nel Cestino, mai cancellato).
    func trashCSV() {
        guard let url = auditedFile else { return }
        Task {
            let item = DiskItem(url: url, bytes: 0, isDirectory: false)
            let r = await Trash.move([item], policy: SafetyPolicy.load(), kind: "Controllo password")
            if r.moved.isEmpty {
                auditError = L("Non sono riuscito a spostare il file nel Cestino")
                    + (r.skipped.first.map { ": \($0.reason)." } ?? ".")
            } else {
                auditError = nil
                auditFileTrashed = true
                auditedFile = nil
            }
        }
    }

    func checkEmail() {
        let address = email.trimmingCharacters(in: .whitespaces)
        guard address.contains("@") else { emailError = L("Scrivi un indirizzo email completo."); return }
        checkingEmail = true
        emailError = nil
        let key = Keychain.readKey(Keychain.hibp) ?? ""
        Task {
            do {
                breaches = try await BreachCheck.breaches(email: address, apiKey: key)
            } catch {
                breaches = nil
                emailError = error.localizedDescription
            }
            checkingEmail = false
        }
    }
}

struct BreachesView: View {
    @ObservedObject private var model = ModelStore.shared.breaches
    @State private var keyField = ""

    var body: some View {
        ModulePage(.breaches,
                   subtitle: L("Le tue password o il tuo indirizzo email sono finiti in un furto di dati?")) {
            List {
                Section("Password (gratis)") {
                    HStack {
                        SecureField("Scrivi una password da controllare", text: $model.password)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { model.checkPassword() }
                        Button("Controlla") { model.checkPassword() }
                            .disabled(model.password.isEmpty || model.checkingPassword)
                    }
                    if let r = model.passwordResult {
                        Label(r, systemImage: model.passwordFound ? "exclamationmark.triangle.fill" : "checkmark.circle")
                            .foregroundStyle(model.passwordFound ? Color.red : Brand.accent)
                    }
                    Text("La password non lascia il Mac: si inviano solo i primi 5 caratteri della sua impronta, e il confronto si fa qui. Non viene salvata da nessuna parte. Le password salvate nell'app Password di Apple hanno già questo controllo in «Avvisi di sicurezza».")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section("Controlla le password esportate (CSV)") {
                    Text("Esporta le password da Chrome, Safari, Firefox, 1Password o Bitwarden in un file CSV e controllale tutte insieme: riutilizzate, deboli o comparse nei furti di dati.")
                        .font(.callout)
                    HStack {
                        Button("Scegli il file CSV…") { model.pickCSV() }.disabled(model.auditing)
                        if model.auditing {
                            ProgressView().controlSize(.small)
                            Text(model.auditProgress).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let e = model.auditError { Text(e).foregroundStyle(.orange) }
                    if let r = model.auditReport { auditResults(r) }
                    Text("Le password non si salvano, non si registrano e non lasciano il Mac: online vanno solo i primi 5 caratteri dell'impronta, come per il controllo qui sopra. Nell'elenco compaiono solo sito e nome utente, mai le password.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section("Indirizzo email") {
                    if model.hasKey {
                        HStack {
                            TextField("nome@esempio.it", text: $model.email).textFieldStyle(.roundedBorder)
                                .onSubmit { model.checkEmail() }
                            Button("Controlla") { model.checkEmail() }.disabled(model.checkingEmail)
                            Menu("Chiave") {
                                Button("Dimentica la chiave", role: .destructive) { model.forgetKey() }
                            }
                            .frame(width: 80)
                        }
                        if model.checkingEmail { ProgressView().controlSize(.small) }
                        if let e = model.emailError { Text(e).foregroundStyle(.orange) }
                        if let list = model.breaches {
                            if list.isEmpty {
                                Label("L'indirizzo non compare nei furti di dati noti.", systemImage: "checkmark.circle")
                                    .foregroundStyle(Brand.accent)
                            } else {
                                Text("Compare in \(list.count) furti di dati. Per ciascuno: cambia la password di quel sito e di ogni sito dove usavi la stessa.")
                                    .font(.callout.bold())
                                ForEach(list) { b in breachRow(b) }
                            }
                        }
                    } else {
                        Text("Il controllo per indirizzo email usa Have I Been Pwned, che chiede una chiave a pagamento (circa 4 dollari al mese, si può disdire quando vuoi). Senza chiave puoi controllare gratis dal sito, una ricerca alla volta.")
                            .font(.callout)
                        HStack {
                            Button("Cerca gratis sul sito") { Finder.open("https://haveibeenpwned.com") }
                            Button("Prendi una chiave") { Finder.open("https://haveibeenpwned.com/API/Key") }
                        }
                        HStack {
                            SecureField("Chiave di Have I Been Pwned", text: $keyField).textFieldStyle(.roundedBorder)
                            Button("Salva") { model.saveKey(keyField); keyField = "" }.disabled(keyField.isEmpty)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Risultati del controllo CSV

    @ViewBuilder
    private func auditResults(_ r: PasswordAudit.Report) -> some View {
        Text(auditSummary(r)).font(.callout.bold())
        if let note = r.networkNote {
            InfoBanner(icon: "exclamationmark.triangle", text: Text(note), accent: .orange)
        }
        ForEach(r.findings) { f in findingRow(f) }
        if model.auditedFile != nil {
            HStack(alignment: .firstTextBaseline) {
                Button("Sposta il file CSV nel Cestino") { model.trashCSV() }
                Text("Il file contiene tutte le tue password in chiaro: meglio non lasciarlo in giro. Poi svuota il Cestino.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        if model.auditFileTrashed {
            Label("File CSV spostato nel Cestino (ripristinabile dalla Cronologia). Ricordati di svuotare il Cestino.",
                  systemImage: "checkmark.circle")
                .foregroundStyle(Brand.accent)
        }
    }

    private func auditSummary(_ r: PasswordAudit.Report) -> String {
        let base: String = r.findings.isEmpty
            ? L("Tutte le \(r.total) password sembrano a posto.")
            : L("\(r.total) password controllate: \(r.findings.count) da sistemare, \(r.fine) a posto.")
        return r.checkedOnline ? base : base + L(" (Confronto con i furti di dati non eseguito.)")
    }

    private func findingIcon(_ severity: Int) -> (name: String, color: Color) {
        switch severity {
        case 3: return ("exclamationmark.triangle.fill", .red)
        case 2: return ("exclamationmark.circle.fill", .orange)
        default: return ("minus.circle", .orange)
        }
    }

    private func findingRow(_ f: PasswordAudit.Finding) -> some View {
        let icon = findingIcon(f.severity)
        // Ogni problema diventa una chip accanto al sito (rossa se la password è comparsa nei furti);
        // il consiglio è il motivo, in parole semplici. Il nome utente sta a destra.
        let chips: [(text: String, color: Color)] = f.issues.map { issue -> (text: String, color: Color) in
            if case .compromised = issue { return (text: issue.text, color: Color.red) }
            return (text: issue.text, color: Color.orange)
        }
        return ResultRow(title: f.site.isEmpty ? L("(sito non indicato)") : f.site,
                         badges: chips,
                         reason: f.advice,
                         metric: f.username.isEmpty ? nil : f.username,
                         fallbackSymbol: icon.name,
                         accent: icon.color) {
            // La password non c'è nemmeno in memoria, qui: solo il segnaposto.
            Text(verbatim: "••••••••").foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
    }

    /// Dati remoti (Have I Been Pwned): niente percorso, niente icona vera. Il furto con password
    /// rubate prende il colore rosso; la descrizione originale sta nei dettagli.
    private func breachRow(_ b: Breach) -> some View {
        var details: [String] = []
        if !b.description.isEmpty {
            details = [b.description, L("(descrizione originale in inglese)")]
        }
        return ResultRow(title: b.title,
                         badges: b.domain.isEmpty ? [] : [(text: b.domain, color: Color.secondary)],
                         reason: L("Dati rubati: \(b.data.joined(separator: ", "))"),
                         metric: b.date,
                         details: details,
                         fallbackSymbol: b.includesPasswords ? "key.fill" : "envelope",
                         accent: b.includesPasswords ? Color.red : Color.orange)
    }
}
