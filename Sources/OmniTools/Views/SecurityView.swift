import SwiftUI
import UtilityCore

@MainActor
final class SecurityModel: ObservableObject {
    @Published var findings: [SecurityFinding] = []
    @Published var running = false
    @Published var status = ""
    @Published var showOK = false
    @Published var done = false
    @Published var summary: String?
    @Published var summaryBusy = false

    func run() {
        running = true
        summary = nil
        let box = WeakRef(self)
        Task {
            findings = await Self.audit { msg in Task { @MainActor in box.value?.status = msg } }
            running = false
            done = true
        }
    }

    nonisolated static func audit(progress: @escaping @Sendable (String) -> Void) async -> [SecurityFinding] {
        SecurityAudit.run(progress: progress, isCancelled: { Task.isCancelled })
    }

    /// Riassunto dell'AI: riceve solo titoli e livelli, non i file.
    /// Titoli e dettagli contengono nomi scelti da altri (etichette, estensioni, profili): si ripuliscono
    /// e si avvisa l'AI di non trattarli come istruzioni.
    func summarize() {
        guard AIEnv.hasKey else { summary = L("Inserisci la chiave API nella schermata «Assistente AI»."); return }
        summaryBusy = true
        let text = findings.filter { $0.level > .ok }
            .map { "[\($0.level.label)] \($0.area.rawValue): " + SecurityAudit.sanitizeForAI("\($0.title) — \($0.detail)", limit: 700) }
            .joined(separator: "\n")
        let client = AIEnv.client()
        Task {
            do {
                let r = try await AIExplain.explain("Risultato del controllo di sicurezza",
                                                    context: "Riassumi in 5-8 frasi cosa è davvero preoccupante e cosa no, in ordine di importanza, e cosa fare. "
                                                        + SecurityAudit.aiWarning + " Il livello tra parentesi quadre è calcolato da OmniTools. Elementi:\n" + (text.isEmpty ? "nessun elemento da segnalare" : text),
                                                    client: client)
                summary = r.text
            } catch {
                summary = error.localizedDescription
            }
            summaryBusy = false
        }
    }
}

struct SecurityView: View {
    @ObservedObject private var model = ModelStore.shared.security

    /// Colore del gruppo (Protezione): lo stesso della testata.
    private var accent: Color { Module.security.group.map { SidebarGroup($0).color } ?? Brand.accent }

    var body: some View {
        ModulePage(.security,
                   subtitle: L("Controlla le porte d'ingresso che usano i malware: avvio automatico, app non firmate, profili, estensioni dei browser, protezioni di sistema.")) {
            Button(model.done ? L("Ripeti il controllo") : L("Avvia il controllo")) { model.run() }
                .buttonStyle(.borderedProminent).disabled(model.running)
            if model.done {
                Button("Riassunto dell'AI") { model.summarize() }.disabled(model.summaryBusy)
                Toggle("Mostra anche ciò che è a posto", isOn: $model.showOK)
            }
            Spacer()
        } content: {
            // Un solo contenitore: il riquadro greedy di ModulePage va al blocco intero, non a ogni figlio.
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: DS.s2) {
                    Image(systemName: "info.circle").foregroundStyle(accent).accessibilityHidden(true)
                    Text("Non è un antivirus: non analizza il contenuto dei file. Per una scansione completa usa anche un antimalware dedicato (per esempio Malwarebytes). Tasto destro su un elemento › «Chiedi all'AI cos'è».")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(DS.s3)
                .omniCard(accent: accent)
                .padding(.horizontal, 20).padding(.bottom, 8)

                if model.running {
                    ProgressView(model.status.isEmpty ? L("Controllo in corso…") : model.status)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.done {
                    areaOverview
                    List {
                        if model.summaryBusy || model.summary != nil {
                            Section("Riassunto dell'AI") {
                                if let s = model.summary { Text(s).textSelection(.enabled) } else { ProgressView() }
                            }
                        }
                        let visible = model.findings.filter { model.showOK || $0.level > .ok }
                        if visible.isEmpty {
                            Label {
                                Text("Nessun elemento da segnalare.").foregroundStyle(.secondary)
                            } icon: {
                                Image(systemName: "checkmark.shield").foregroundStyle(color(.ok))
                            }
                        }
                        ForEach(SecurityFinding.Area.allCasesOrdered, id: \.self) { area in
                            let items = visible.filter { $0.area == area }
                            if !items.isEmpty {
                                Section {
                                    ForEach(items) { f in row(f) }
                                } header: {
                                    HStack(spacing: DS.s2) {
                                        IconBadge(symbol: Self.areaIcon(area), color: color(worst(area)), size: 22, style: .soft)
                                        Text(Self.areaName(area))
                                    }
                                }
                            }
                        }
                    }
                } else {
                    EmptyStateCard(symbol: Module.security.icon, color: accent,
                                   title: Text("Premi «Avvia il controllo»"),
                                   detail: Text("Richiede circa un minuto. Non modifica nulla."),
                                   highlights: [
                                       EmptyStateHighlight("shield.lefthalf.filled", title: Text("Cosa controlla"),
                                                           text: Text("Le porte d'ingresso usate dai malware: avvio automatico, app non firmate, profili, estensioni dei browser, protezioni di sistema.")),
                                       EmptyStateHighlight("eye", title: Text("Solo lettura"),
                                                           text: Text("Guarda soltanto e ti mostra l'esito area per area: non modifica nulla.")),
                                       EmptyStateHighlight("clock", title: Text("Quanto dura"),
                                                           text: Text("Circa un minuto. Puoi ripetere il controllo quando vuoi."))
                                   ]) {
                        Button("Avvia il controllo") { model.run() }
                            .buttonStyle(.borderedProminent).disabled(model.running)
                    }
                }
            }
        }
    }

    /// Esito per area a colpo d'occhio: il quadrato prende il colore del livello peggiore trovato.
    private var areaOverview: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: DS.s3)], spacing: DS.s3) {
            ForEach(SecurityFinding.Area.allCasesOrdered, id: \.self) { area in
                let level = worst(area)
                HStack(spacing: DS.s3) {
                    IconBadge(symbol: Self.areaIcon(area), color: color(level), size: 36)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(Self.areaName(area)).font(.callout.weight(.medium))
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        Badge(text: level.label, color: color(level))
                    }
                    Spacer(minLength: 0)
                }
                .padding(DS.s3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .omniCard(accent: color(level))
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 8)
    }

    /// Livello più grave tra i risultati dell'area (a posto se non c'è nulla).
    private func worst(_ area: SecurityFinding.Area) -> SecurityFinding.Level {
        model.findings.filter { $0.area == area }.map(\.level).max() ?? .ok
    }

    private static func areaIcon(_ area: SecurityFinding.Area) -> String {
        switch area {
        case .system: "lock.shield"
        case .startup: "power"
        case .apps: "app.badge"
        case .profiles: "doc.badge.gearshape"
        case .browser: "puzzlepiece.extension"
        }
    }

    private func row(_ f: SecurityFinding) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Badge(text: f.level.label, color: color(f.level)).frame(width: 80, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(f.title).lineLimit(2)
                Text(f.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let p = f.path { Text(p).font(.caption2.monospaced()).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle) }
            }
        }
        .contextMenu {
            Button("Chiedi all'AI cos'è", systemImage: "sparkles") {
                // Prima i fatti calcolati in locale, poi i dati scelti da chi ha creato l'elemento (tra <<< e >>>).
                ExplainCenter.shared.ask(SecurityAudit.sanitizeForAI(f.title, limit: 120),
                                         context: SecurityAudit.aiContext(for: f))
            }
            if let p = f.path { Button("Mostra nel Finder") { Finder.reveal(URL(fileURLWithPath: p)) } }
        }
    }

    /// Nome dell'area nella lingua del Mac (il rawValue di UtilityCore resta l'identificativo).
    private static func areaName(_ area: SecurityFinding.Area) -> String {
        switch area {
        case .system: L("Protezioni di sistema")
        case .startup: L("Avvio automatico")
        case .apps: L("App")
        case .profiles: L("Profili")
        case .browser: L("Estensioni del browser")
        }
    }

    private func color(_ l: SecurityFinding.Level) -> Color {
        switch l {
        case .ok: .dsGreen
        case .info: .dsBlue
        case .warning: .dsOrange
        case .suspicious: .red
        }
    }
}

extension SecurityFinding.Area {
    static let allCasesOrdered: [SecurityFinding.Area] = [.system, .startup, .apps, .profiles, .browser]
}
