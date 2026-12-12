import SwiftUI
import AppKit
import UtilityCore

@MainActor
final class AutomationsModel: ObservableObject {
    /// Regola aperta nell'editor (nuova o da modificare).
    @Published var editing: FolderRule?
    @Published var editingIsNew = false
    /// Anteprima di «Prova adesso»: prima si mostra cosa succederebbe, poi si conferma.
    @Published var previewRule: FolderRule?
    @Published var preview: [PlannedRuleAction] = []
    @Published var previewShown = false
    @Published var working = false
    /// Esito o problema da mostrare sotto i pulsanti.
    @Published var message: String?

    func newRule() {
        editingIsNew = true
        editing = FolderRule(name: "", folder: "", action: .move)
    }

    func edit(_ rule: FolderRule) {
        editingIsNew = false
        editing = rule
    }

    func tryNow(_ rule: FolderRule) {
        guard !working else { return }
        message = nil
        if let problem = FolderRules.checkProblem(rule, policy: AppState.shared.policy) {
            message = L("«\(rule.name)»: \(problem)")
            return
        }
        working = true
        let policy = AppState.shared.policy
        Task {
            preview = await Self.plan(rule, policy: policy)
            previewRule = rule
            previewShown = true
            working = false
        }
    }

    func confirmApply() {
        guard let rule = previewRule else { return }
        previewShown = false
        working = true
        let policy = AppState.shared.policy
        Task {
            let result = await Self.run(rule, policy: policy)
            AutomationService.shared.noteResult(id: rule.id, message: result.message)
            let outcome = result.message
            message = L("«\(rule.name)»: \(outcome)")
            previewRule = nil
            preview = []
            working = false
        }
    }

    func cancelPreview() {
        previewShown = false
        previewRule = nil
        preview = []
    }

    nonisolated static func plan(_ rule: FolderRule, policy: SafetyPolicy) async -> [PlannedRuleAction] {
        FolderRules.preview(rule, policy: policy)
    }

    nonisolated static func run(_ rule: FolderRule, policy: SafetyPolicy) async -> RuleRunResult {
        FolderRules.apply(rule, policy: policy)
    }
}

struct AutomationsView: View {
    @ObservedObject private var service = AutomationService.shared
    @ObservedObject private var model = ModelStore.shared.automations
    @State private var deleting: FolderRule?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ModuleHeader(module: .automations,
                         subtitle: L("Regole che tengono in ordine le cartelle da sole: «i download vecchi nel Cestino», «gli screenshot in Immagini». Niente viene cancellato: ogni spostamento si annulla dalla Cronologia."))
            toolbar
            content
        }
        .sheet(item: $model.editing) { rule in
            RuleEditorSheet(rule: rule, isNew: model.editingIsNew) { saved in
                if model.editingIsNew { service.add(saved) } else { service.update(saved) }
            }
        }
        .sheet(isPresented: $model.previewShown) { previewSheet }
        .alert("Eliminare «\(deleting?.name ?? "")»?",
               isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { rule in
            Button("Elimina", role: .destructive) { service.remove(rule.id) }
            Button("Annulla", role: .cancel) {}
        } message: { _ in
            Text("Si elimina solo la regola: i file già spostati restano dove sono.")
        }
    }

    // MARK: - Pezzi della schermata

    private var toolbar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button("Nuova regola") { model.newRule() }.buttonStyle(.borderedProminent)
                if model.working { ProgressView().controlSize(.small) }
                Spacer()
            }
            if let m = model.message {
                Text(m).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 8)
    }

    private var content: some View {
        List {
            if service.rules.isEmpty {
                Section {
                    Text("Nessuna regola. Creane una nuova o parti da una di quelle pronte qui sotto.")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section("Le tue regole") {
                    ForEach(service.rules) { rule in ruleRow(rule) }
                }
            }
            templatesSection
        }
    }

    private func ruleRow(_ rule: FolderRule) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: enabledBinding(rule)).labelsHidden().toggleStyle(.switch)
            VStack(alignment: .leading, spacing: 2) {
                Text(rule.name.isEmpty ? L("Senza nome") : rule.name)
                    .foregroundStyle(rule.enabled ? .primary : .secondary)
                Text(summary(rule)).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let date = rule.lastRun, let result = rule.lastResult {
                    Text("Ultima esecuzione \(date.formatted(date: .abbreviated, time: .shortened)): \(result)")
                        .font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            Button("Prova adesso") { model.tryNow(rule) }
                .disabled(model.working)
                .help("Mostra prima l'elenco di cosa verrebbe spostato; esegue solo dopo la conferma.")
            Button("Modifica") { model.edit(rule) }
            Button(role: .destructive) { deleting = rule } label: { Image(systemName: "trash") }
        }
        .padding(.vertical, 2)
    }

    private var templatesSection: some View {
        Section("Regole pronte") {
            ForEach(FolderRules.templates(), id: \.name) { template in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(template.name)
                        Text(summary(template) + (template.enabled ? "" : L(" · si aggiunge spenta")))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Aggiungi") { AutomationService.shared.add(template) }
                }
            }
        }
    }

    private var previewSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Anteprima — «\(model.previewRule?.name ?? "")»").font(.headline)
            if model.preview.isEmpty {
                Text("In questo momento nessun file corrisponde alle condizioni della regola.")
                    .foregroundStyle(.secondary)
            } else {
                Text("\(model.preview.count) file verrebbero spostati:")
                List(model.preview) { planned in
                    HStack {
                        Text(planned.url.lastPathComponent)
                        Spacer()
                        Text(destinationText(planned)).foregroundStyle(.secondary)
                    }
                    .font(.caption)
                }
                .frame(minHeight: 180)
            }
            HStack {
                Spacer()
                Button("Annulla") { model.cancelPreview() }
                Button("Esegui") { model.confirmApply() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.preview.isEmpty)
            }
        }
        .padding(20)
        .frame(minWidth: 500, minHeight: 280)
    }

    // MARK: - Aiuti

    private func enabledBinding(_ rule: FolderRule) -> Binding<Bool> {
        Binding(get: { AutomationService.shared.rules.first(where: { $0.id == rule.id })?.enabled ?? false },
                set: { AutomationService.shared.setEnabled(rule.id, $0) })
    }

    /// "~/Download · .dmg, .pkg · più vecchi di 7 giorni → Cestino"
    private func summary(_ rule: FolderRule) -> String {
        let home = NSHomeDirectory()
        let folder = Finder.short(URL(fileURLWithPath: SafetyPolicy.expand(rule.folder, home: home)))
        let destination: String
        switch rule.action {
        case .trash:
            destination = L("Cestino")
        case .move:
            let target = Finder.short(URL(fileURLWithPath: SafetyPolicy.expand(rule.target ?? "?", home: home)))
            destination = target + (rule.monthlySubfolder ? L("/anno-mese") : "")
        }
        return folder + " · " + rule.conditionsText + " → " + destination
    }

    private func destinationText(_ planned: PlannedRuleAction) -> String {
        planned.destination.map { "→ " + Finder.short($0) } ?? L("→ Cestino")
    }
}

// MARK: - Editor di una regola

private struct RuleEditorSheet: View {
    @State var rule: FolderRule
    let isNew: Bool
    let onSave: (FolderRule) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var ageText: String
    @State private var sizeText: String
    @State private var extensionsText: String
    @State private var problem: String?

    init(rule: FolderRule, isNew: Bool, onSave: @escaping (FolderRule) -> Void) {
        _rule = State(initialValue: rule)
        self.isNew = isNew
        self.onSave = onSave
        _ageText = State(initialValue: rule.minAgeDays.map(String.init) ?? "")
        _sizeText = State(initialValue: rule.minSizeMB.map(String.init) ?? "")
        _extensionsText = State(initialValue: rule.extensions.joined(separator: ", "))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(isNew ? L("Nuova regola") : L("Modifica regola")).font(.headline)
                .padding([.horizontal, .top], 20)
            Form {
                generalSection
                conditionsSection
                actionSection
            }
            .formStyle(.grouped)
            footer
        }
        .frame(minWidth: 520, minHeight: 480)
    }

    private var generalSection: some View {
        Section("Regola") {
            TextField("Nome", text: $rule.name, prompt: Text("Es. Screenshot in ordine"))
            HStack {
                Text("Cartella sorvegliata")
                Spacer()
                Text(rule.folder.isEmpty ? L("nessuna")
                     : Finder.short(URL(fileURLWithPath: SafetyPolicy.expand(rule.folder, home: NSHomeDirectory()))))
                    .foregroundStyle(.secondary)
                Button("Scegli…") {
                    if let url = Finder.chooseFolder() { rule.folder = url.path }
                }
            }
            Text("La regola guarda solo i file al primo livello della cartella, non le sottocartelle.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var conditionsSection: some View {
        Section("Condizioni (devono valere tutte)") {
            Picker("Tipo di file", selection: $rule.kind) {
                Text("Qualsiasi").tag(FileKind?.none)
                ForEach(FileKind.allCases, id: \.self) { kind in
                    Text(fileKindName(kind)).tag(FileKind?.some(kind))
                }
            }
            TextField("Il nome contiene", text: nameContainsBinding,
                      prompt: Text("parole separate da virgola, ne basta una"))
            TextField("Estensioni", text: $extensionsText, prompt: Text("es. dmg, pkg (vuoto = tutte)"))
            TextField("Più vecchio di (giorni)", text: $ageText, prompt: Text("vuoto = qualsiasi età"))
            TextField("Più grande di (MB)", text: $sizeText, prompt: Text("vuoto = qualsiasi dimensione"))
        }
    }

    private var actionSection: some View {
        Section("Azione") {
            Picker("Cosa fare", selection: $rule.action) {
                ForEach(FolderRule.RuleAction.allCases, id: \.self) { action in
                    Text(action.label).tag(action)
                }
            }
            if rule.action == .move {
                HStack {
                    Text("Destinazione")
                    Spacer()
                    Text((rule.target ?? "").isEmpty ? L("nessuna")
                         : Finder.short(URL(fileURLWithPath: SafetyPolicy.expand(rule.target ?? "", home: NSHomeDirectory()))))
                        .foregroundStyle(.secondary)
                    Button("Scegli…") {
                        if let url = Finder.chooseFolder() { rule.target = url.path }
                    }
                }
                Toggle("Una sottocartella per mese (es. «2026-12»)", isOn: $rule.monthlySubfolder)
            } else {
                Text("I file vanno nel Cestino, mai cancellati: si ripristinano dalla Cronologia o dal Finder.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// Nome della famiglia di file nella lingua del Mac (il rawValue resta l'identificatore italiano).
    private func fileKindName(_ kind: FileKind) -> String {
        switch kind {
        case .pdf: L("PDF")
        case .images: L("Immagini")
        case .video: L("Video")
        case .audio: L("Audio")
        case .documents: L("Documenti")
        case .spreadsheets: L("Fogli di calcolo")
        case .presentations: L("Presentazioni")
        case .ebooks: L("Libri")
        case .archives: L("Archivi")
        case .installers: L("Installer")
        case .code: L("Codice")
        case .other: L("Altro")
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let problem {
                Text(problem).font(.caption).foregroundStyle(Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Annulla") { dismiss() }
                Button("Salva") { save() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
    }

    private var nameContainsBinding: Binding<String> {
        Binding(get: { rule.nameContains ?? "" },
                set: { rule.nameContains = $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 })
    }

    /// Da testo a numero: vuoto = nessuna condizione; altro testo non numerico = errore.
    private func parse(_ text: String, _ label: String) -> (value: Int?, error: String?) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return (nil, nil) }
        guard let n = Int(trimmed), n > 0 else { return (nil, L("\(label): inserisci un numero intero positivo.")) }
        return (n, nil)
    }

    private func save() {
        if rule.name.trimmingCharacters(in: .whitespaces).isEmpty {
            problem = L("Dai un nome alla regola.")
            return
        }
        let age = parse(ageText, L("Giorni"))
        if let e = age.error { problem = e; return }
        let size = parse(sizeText, "MB")
        if let e = size.error { problem = e; return }
        rule.minAgeDays = age.value
        rule.minSizeMB = size.value
        rule.extensions = extensionsText.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if let found = FolderRules.checkProblem(rule, policy: AppState.shared.policy) {
            problem = found
            return
        }
        onSave(rule)
        dismiss()
    }
}
