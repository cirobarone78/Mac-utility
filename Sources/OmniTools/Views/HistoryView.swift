import SwiftUI
import UtilityCore

/// Tutto ciò che OmniTools ha fatto, con un tasto per tornare indietro.
struct HistoryView: View {
    @State private var records: [OperationRecord] = []
    @State private var confirming: OperationRecord?
    @State private var message: String?

    var body: some View {
        ModulePage(.history,
                   subtitle: L("Ogni pulizia e ogni riordino si possono annullare finché non svuoti il Cestino.")) {
            VStack(alignment: .leading, spacing: 0) {
                if let message {
                    Text(message).font(.callout)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Brand.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                        .padding(.horizontal, 20).padding(.bottom, 8)
                }
                if records.isEmpty {
                    EmptyStateCard(symbol: Module.history.icon, color: .dsSlate,
                                   title: Text("Nessuna operazione"),
                                   detail: Text("Qui compariranno pulizie, eliminazioni di duplicati e riordini, ognuno con il tasto «Ripristina»."),
                                   highlights: [
                                       EmptyStateHighlight("clock.arrow.circlepath", title: Text("Come funziona"),
                                                           text: Text("Ogni pulizia, eliminazione o riordino compare qui, con data, dettagli e il tasto «Ripristina».")),
                                       EmptyStateHighlight("trash", title: Text("Niente si perde"),
                                                           text: Text("Niente viene cancellato per sempre: tutto passa dal Cestino.")),
                                       EmptyStateHighlight("hand.raised", title: Text("Da sapere"),
                                                           text: Text("Nella pagina «Regole» trovi ciò che l'app non toccherà mai, nemmeno se glielo chiedi."))
                                   ]) {
                        Button("Apri la Pulizia intelligente") { AppState.shared.selection = .smartCare }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    StatStrip(stats: [
                        StatBox(L("Operazioni registrate"), records.count.formatted(), icon: "clock.arrow.circlepath"),
                        StatBox(L("Non ripristinate"), records.filter { !$0.restored }.count.formatted(),
                                icon: "arrow.uturn.backward", color: .dsSlate)
                    ], accent: .dsSlate)
                    .padding(.horizontal, DS.s5).padding(.bottom, DS.s2)
                    List(records) { r in
                        HistoryRow(record: r) { confirming = r }
                    }
                }
            }
        }
        .onAppear(perform: reload)
        .confirmationDialog("Ripristinare questa operazione?", isPresented: Binding(
            get: { confirming != nil }, set: { if !$0 { confirming = nil } }), presenting: confirming) { r in
            Button("Ripristina") {
                message = "\(HistoryRow.title(of: r.kind)): " + OperationLog.restore(r).message
                reload()
            }
        } message: { r in
            Text("\(r.summary). Ogni file torna dov'era: anche quelli nel Cestino, se non l'hai svuotato. Le cartelle create e rimaste vuote vengono tolte.")
        }
    }

    private func reload() { records = OperationLog.list() }
}

private struct HistoryRow: View {
    let record: OperationRecord
    let onRestore: () -> Void
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Init esplicito: le proprietà private qui sopra renderebbero privato quello sintetizzato.
    init(record: OperationRecord, onRestore: @escaping () -> Void) {
        self.record = record; self.onRestore = onRestore
    }

    private var icon: String {
        // Il tipo è un identificativo e di norma resta in italiano; qualche servizio però lo scrive già
        // tradotto: si riconoscono entrambe le forme (le chiavi tradotte stanno nella tabella dell'app).
        switch record.kind {
        case "Pulizia disco", "Pulizia rapida", L("Pulizia disco"), L("Pulizia rapida"): Module.cleanup.icon
        case "Duplicati", L("Duplicati"): Module.duplicates.icon
        case "Doppioni foto", "Riordino foto", L("Doppioni foto"), L("Riordino foto"): Module.photos.icon
        case "WhatsApp": Module.whatsapp.icon
        case "Rinomina", L("Rinomina"): Module.rename.icon
        case "Disinstallazione", L("Disinstallazione"): Module.uninstall.icon
        case "Privacy", L("Privacy"): Module.privacy.icon
        case "Cassaforte", L("Cassaforte"): Module.vault.icon
        case "Strumenti di sviluppo", L("Strumenti di sviluppo"): Module.devtools.icon
        case "Pulizia intelligente", L("Pulizia intelligente"): Module.smartCare.icon
        case "Mappa dello spazio", L("Mappa dello spazio"): Module.spaceMap.icon
        case "Elementi all'avvio", L("Elementi all'avvio"): Module.startup.icon
        case "Estensioni", L("Estensioni"): Module.extensions.icon
        case "Sorveglianza", L("Sorveglianza"): Module.guardian.icon
        case "Riordino", L("Riordino"): Module.organize.icon
        case "Assistente AI", L("Assistente AI"): Module.assistant.icon
        case "Analisi spazio", L("Analisi spazio"): Module.space.icon
        default: "trash"
        }
    }

    /// Il tipo dell'operazione da mostrare: record.kind è un identificativo italiano (usato anche per
    /// il ripristino), qui si traduce solo il testo visibile. Tipi sconosciuti o già tradotti: così come sono.
    static func title(of kind: String) -> String {
        switch kind {
        case "Pulizia disco": L("Pulizia disco")
        case "Pulizia rapida": L("Pulizia rapida")
        case "Pulizia programmata": L("Pulizia programmata")
        case "Duplicati": L("Duplicati")
        case "Doppioni foto": L("Doppioni foto")
        case "Riordino foto": L("Riordino foto")
        case "Rinomina": L("Rinomina")
        case "Disinstallazione": L("Disinstallazione")
        case "Cassaforte": L("Cassaforte")
        case "Strumenti di sviluppo": L("Strumenti di sviluppo")
        case "Pulizia intelligente": L("Pulizia intelligente")
        case "Mappa dello spazio": L("Mappa dello spazio")
        case "Elementi all'avvio": L("Elementi all'avvio")
        case "Estensioni": L("Estensioni")
        case "Sorveglianza": L("Sorveglianza")
        case "Riordino": L("Riordino")
        case "Assistente AI": L("Assistente AI")
        case "Analisi spazio": L("Analisi spazio")
        case "Controllo password": L("Controllo password")
        case "Medico del Mac": L("Medico del Mac")
        case "Allegati Mail e Messaggi": L("Allegati Mail e Messaggi")
        case "Report automatici": L("Report automatici")
        case "Aggiornamento app": L("Aggiornamento app")
        default: kind
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: DS.s3) {
                IconBadge(symbol: icon, color: .dsSlate, size: 32, style: .soft)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(Self.title(of: record.kind)).font(.headline)
                        if record.restored { Badge(text: L("ripristinata"), color: .secondary) }
                    }
                    Text(record.summary).font(.callout).foregroundStyle(.secondary)
                    Text(record.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: DS.s2)
                Button {
                    if reduceMotion { expanded.toggle() } else { withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() } }
                } label: {
                    Image(systemName: "chevron.down.circle")
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help(expanded ? L("Nascondi i dettagli") : L("Mostra i dettagli"))
                .accessibilityLabel(expanded ? Text("Nascondi i dettagli") : Text("Mostra i dettagli"))
                Button("Ripristina…", action: onRestore)
                    .buttonStyle(.bordered)
                    .disabled(record.restored)
            }
            if expanded {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(record.moves.prefix(200), id: \.self) { m in
                        HStack(spacing: 6) {
                            Text((m.from as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                            Image(systemName: "arrow.right").foregroundStyle(.tertiary)
                            Text(m.toTrash ? L("Cestino") : Finder.short(URL(fileURLWithPath: (m.to as NSString).deletingLastPathComponent)))
                                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        .font(.caption)
                    }
                    if record.moves.count > 200 {
                        Text("…e altri \(record.moves.count - 200)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, 32 + DS.s3)   // allineato al testo, dopo l'icona
            }
        }
        .padding(.vertical, 4)
    }
}
