import SwiftUI
import AppKit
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
    /// Area scelta toccando una casella di riepilogo (nil = tutte).
    @State private var areaFilter: SecurityFinding.Area? = nil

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
                InfoBanner(text: Text("Non è un antivirus: controlla le porte d'ingresso, non il contenuto dei file."),
                           more: Text("Non analizza il contenuto dei file: per una scansione completa usa anche un antimalware dedicato (per esempio Malwarebytes). Su ogni riga trovi «Mostra nel Finder» e «Chiedi all'AI cos'è», anche col tasto destro."),
                           accent: accent)
                    .padding(.horizontal, 20).padding(.bottom, 8)

                if model.running {
                    ProgressView(model.status.isEmpty ? L("Controllo in corso…") : model.status)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.done {
                    areaOverview
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: DS.s3) {
                            if model.summaryBusy || model.summary != nil {
                                summaryCard
                            }
                            let visible = model.findings.filter {
                                (model.showOK || $0.level > .ok) && (areaFilter == nil || $0.area == areaFilter)
                            }
                            if visible.isEmpty {
                                Label {
                                    Text("Nessun elemento da segnalare.").foregroundStyle(.secondary)
                                } icon: {
                                    Image(systemName: "checkmark.shield").foregroundStyle(color(.ok))
                                }
                                .padding(DS.s4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .omniCard(accent: color(.ok))
                            }
                            ForEach(SecurityFinding.Area.allCasesOrdered, id: \.self) { area in
                                let items = visible.filter { $0.area == area }
                                if !items.isEmpty {
                                    areaCard(area, items: items)
                                }
                            }
                        }
                        .padding(.horizontal, 20).padding(.bottom, 20)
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
    /// Toccare una casella mostra solo quell'area; toccarla di nuovo toglie il filtro.
    private var areaOverview: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: DS.s3)], spacing: DS.s3) {
            ForEach(SecurityFinding.Area.allCasesOrdered, id: \.self) { area in
                let level = worst(area)
                SummaryFilterTile(icon: Self.areaIcon(area), title: Self.areaName(area),
                                  level: (label: level.label, color: color(level)),
                                  count: model.findings.filter { $0.area == area && $0.level > .ok }.count,
                                  selected: areaFilter == area) {
                    areaFilter = (areaFilter == area) ? nil : area
                }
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

    /// Riassunto dell'AI in un riquadro proprio, sopra le aree.
    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: DS.s2) {
            HStack(spacing: DS.s3) {
                IconBadge(symbol: "sparkles", color: accent, size: 36, style: .soft)
                Text("Riassunto dell'AI").font(.headline)
            }
            if let s = model.summary {
                Text(s).font(.callout).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ProgressView()
            }
        }
        .padding(DS.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .omniCard(accent: accent)
    }

    /// Riquadro di un'area: prima i gruppi con lo stesso motivo (scritto una volta sola),
    /// poi gli elementi singoli. Divisore PRIMA di ogni blocco tranne il primo.
    private func areaCard(_ area: SecurityFinding.Area, items: [SecurityFinding]) -> some View {
        let split = Self.splitByReason(items)
        let hasGroups = !split.groups.isEmpty
        return ResultSectionCard(icon: Self.areaIcon(area), title: Self.areaName(area),
                                 accent: color(worst(area)), counts: countsByLevel(items)) {
            ForEach(Array(split.groups.enumerated()), id: \.element.id) { i, g in
                if i > 0 { Divider() }
                ReasonGroup(reason: g.detail, severity: (label: g.level.label, color: color(g.level)),
                            items: g.items) { f in
                    ResultChip(title: f.title, path: f.path,
                               fallbackSymbol: Self.areaIcon(f.area), accent: color(f.level),
                               askAI: { askAI(f) })
                }
            }
            ForEach(Array(split.singles.enumerated()), id: \.element.id) { i, f in
                if i > 0 { Divider().padding(.leading, 44) } else if hasGroups { Divider() }
                ResultRow(title: f.title, severity: (label: f.level.label, color: color(f.level)),
                          reason: f.detail, path: f.path, details: f.facts,
                          fallbackSymbol: Self.areaIcon(f.area), accent: color(f.level),
                          askAI: { askAI(f) })
            }
        }
    }

    /// «Chiedi all'AI cos'è»: prima i fatti calcolati in locale, poi i dati scelti da chi ha creato
    /// l'elemento (tra <<< e >>>), come faceva il vecchio menu contestuale.
    private func askAI(_ f: SecurityFinding) {
        ExplainCenter.shared.ask(SecurityAudit.sanitizeForAI(f.title, limit: 120),
                                 context: SecurityAudit.aiContext(for: f))
    }

    /// Conteggi per livello mostrati nella testata del riquadro (dal più grave).
    private func countsByLevel(_ items: [SecurityFinding]) -> [(label: String, color: Color, count: Int)] {
        let levels: [SecurityFinding.Level] = [.suspicious, .warning, .info, .ok]
        return levels.map { lvl -> (label: String, color: Color, count: Int) in
            (label: lvl.label, color: color(lvl), count: items.filter { $0.level == lvl }.count)
        }
    }

    /// Elementi che condividono lo stesso motivo (almeno 3, stessa area).
    private struct DetailGroup: Identifiable {
        let id: String
        let detail: String
        let level: SecurityFinding.Level
        let items: [SecurityFinding]
    }

    /// Divide gli elementi di un'area: motivi ripetuti 3+ volte diventano gruppi, il resto righe singole.
    /// Ordine deterministico (Dictionary non ne ha uno): gruppi per livello decrescente, poi numero di
    /// elementi decrescente, poi motivo; singoli per livello decrescente, poi titolo, motivo, percorso.
    private static func splitByReason(_ items: [SecurityFinding])
        -> (groups: [DetailGroup], singles: [SecurityFinding]) {
        var groups: [DetailGroup] = []
        var singles: [SecurityFinding] = []
        let byDetail = Dictionary(grouping: items, by: { (f: SecurityFinding) -> String in f.detail })
        for (detail, list) in byDetail {
            if list.count >= 3, !detail.isEmpty {
                let level = list.map { $0.level }.max() ?? .ok
                let sorted = list.sorted { (a: SecurityFinding, b: SecurityFinding) -> Bool in
                    a.title.localizedStandardCompare(b.title) == .orderedAscending
                }
                groups.append(DetailGroup(id: (list.first?.area.rawValue ?? "") + "|" + detail,
                                          detail: detail, level: level, items: sorted))
            } else {
                singles.append(contentsOf: list)
            }
        }
        groups.sort { (a: DetailGroup, b: DetailGroup) -> Bool in
            if a.level != b.level { return a.level > b.level }
            if a.items.count != b.items.count { return a.items.count > b.items.count }
            return a.detail < b.detail
        }
        singles.sort { (a: SecurityFinding, b: SecurityFinding) -> Bool in
            if a.level != b.level { return a.level > b.level }
            let byTitle = a.title.localizedStandardCompare(b.title)
            if byTitle != .orderedSame { return byTitle == .orderedAscending }
            if a.detail != b.detail { return a.detail < b.detail }
            return (a.path ?? "") < (b.path ?? "")
        }
        return (groups, singles)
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
