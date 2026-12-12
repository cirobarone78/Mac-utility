import SwiftUI
import UtilityCore

struct RulesView: View {
    @EnvironmentObject var state: AppState
    @State private var newName = ""
    @AppStorage("menubar.showFree") private var showFree = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ModuleHeader(module: .rules, subtitle: L("Ciò che l'app non toccherà mai, nemmeno se glielo chiedi."))
            Form {
                if let problem = SafetyPolicy.loadProblem {
                    Section {
                        Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                }
                Section {
                    ForEach(state.policy.neverTouchPaths, id: \.self) { p in
                        HStack {
                            Text(p)
                            Spacer()
                            Button(role: .destructive) {
                                state.policy.neverTouchPaths.removeAll { $0 == p }
                                state.savePolicy()
                            } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                        }
                    }
                    Button("Aggiungi cartella protetta…") {
                        if let url = Finder.chooseFolder() {
                            state.policy.neverTouchPaths.append(Finder.short(url))
                            state.savePolicy()
                        }
                    }
                } header: {
                    Text("Cartelle protette")
                } footer: {
                    Text("Sono sempre protette anche la home, le sue cartelle principali (Documenti, Scrivania…), /Applications, il sistema, le cartelle con le chiavi (.ssh, .aws, profili di firma) e, ovunque, repository git, chiavi di firma (.jks, .keystore, .p12), file .env e configurazioni di Firebase. Una cartella che contiene uno di questi non viene mai cestinata intera.")
                }

                Section("Nomi protetti ovunque") {
                    ForEach(state.policy.neverTouchNames, id: \.self) { n in
                        HStack {
                            Text(n).monospaced()
                            Spacer()
                            Button(role: .destructive) {
                                state.policy.neverTouchNames.removeAll { $0 == n }
                                state.savePolicy()
                            } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                        }
                    }
                    HStack {
                        TextField("es. .git oppure Libri", text: $newName)
                        Button("Aggiungi") {
                            let n = newName.trimmingCharacters(in: .whitespaces)
                            guard !n.isEmpty else { return }
                            state.policy.neverTouchNames.append(n)
                            state.savePolicy()
                            newName = ""
                        }
                    }
                }

                Section("Barra dei menu") {
                    Toggle("Mostra lo spazio libero accanto all'icona", isOn: $showFree)
                }

                Section("File") {
                    Button("Apri il file delle regole") { Finder.reveal(SafetyPolicy.defaultFileURL) }
                    Button("Apri il registro delle operazioni") { Finder.reveal(Journal.fileURL) }
                }
            }
            .formStyle(.grouped)
        }
    }
}
