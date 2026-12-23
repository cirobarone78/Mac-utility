import SwiftUI
import WidgetKit

// Widget «Spazio libero» per la schermata Home e la schermata di blocco di iPhone e iPad.
//
// Compilato dal target OmniToolsWidgetiOS (iOS/project.yml). Legge da sé lo spazio del dispositivo:
// nessun dato condiviso con l'app, quindi nessun gruppo di app, e nessun uso di UtilityCore.
// Traduzioni: Localization/<lingua>.lproj/Localizable.strings (Bundle.main = il widget); le chiavi
// sono le frasi italiane esatte. Toccandolo si apre OmniTools (comportamento di serie dei widget).

@main
struct OmniToolsWidgetsiOS: WidgetBundle {
    var body: some Widget {
        SpazioLiberoWidget()
    }
}

struct SpazioLiberoWidget: Widget {
    /// Identificativo del widget: non cambiarlo, o i widget già sulla schermata Home smettono di funzionare.
    let kind = "SpazioLibero"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: SpazioProvider()) { entry in
            SpazioWidgetView(entry: entry)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName(String(localized: "Spazio libero"))
        .description(String(localized: "Quanto spazio resta sul dispositivo."))
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryInline])
    }
}

// MARK: - Dati

struct SpazioEntry: TimelineEntry {
    let date: Date
    /// Byte liberi e capienza del dispositivo; nil = non leggibili.
    let free: Int64?
    let total: Int64?

    /// Quota libera tra 0 e 1; nil se manca uno dei due dati.
    var freeFraction: Double? {
        guard let free, let total, total > 0 else { return nil }
        return min(max(Double(free) / Double(total), 0), 1)
    }

    var freeText: String? { free.map(Self.bytes) }
    var totalText: String? { total.map(Self.bytes) }

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    static func percent(_ fraction: Double) -> String {
        fraction.formatted(.percent.precision(.fractionLength(0)))
    }

    /// Frase completa per VoiceOver.
    var spokenText: String {
        guard let freeText else { return String(localized: "Spazio libero: non disponibile") }
        if let totalText { return String(localized: "\(freeText) liberi su \(totalText)") }
        return String(localized: "\(freeText) liberi")
    }
}

struct SpazioProvider: TimelineProvider {
    func placeholder(in context: Context) -> SpazioEntry { Self.sample }

    func getSnapshot(in context: Context, completion: @escaping (SpazioEntry) -> Void) {
        let entry = Self.currentEntry()
        // Nella galleria dei widget un esempio rende l'idea meglio di un trattino.
        completion(context.isPreview && entry.free == nil ? Self.sample : entry)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SpazioEntry>) -> Void) {
        let entry = Self.currentEntry()
        // Ogni 6 ore circa; l'app chiede comunque l'aggiornamento quando si apre.
        completion(Timeline(entries: [entry], policy: .after(entry.date.addingTimeInterval(6 * 3600))))
    }

    /// Lo spazio libero comprende ciò che iOS può liberare da solo; se quel valore manca o è zero
    /// si usa quello semplice (stessa regola di SpaceTree.volumeUsage in UtilityCore).
    static func currentEntry() -> SpazioEntry {
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey,
                                         .volumeAvailableCapacityForImportantUsageKey,
                                         .volumeAvailableCapacityKey]
        guard let values = try? home.resourceValues(forKeys: keys) else {
            return SpazioEntry(date: Date(), free: nil, total: nil)
        }
        let total = values.volumeTotalCapacity.map { Int64($0) }.flatMap { $0 > 0 ? $0 : nil }
        var free = values.volumeAvailableCapacityForImportantUsage
        if (free ?? 0) <= 0 { free = values.volumeAvailableCapacity.map { Int64($0) } }
        return SpazioEntry(date: Date(), free: free.flatMap { $0 >= 0 ? $0 : nil }, total: total)
    }

    /// Esempio per la galleria e il segnaposto (mai mostrato come dato vero).
    static let sample = SpazioEntry(date: Date(), free: 82_000_000_000, total: 256_000_000_000)
}

// MARK: - Aspetto

struct SpazioWidgetView: View {
    let entry: SpazioEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryInline:
            InlineSpazioView(entry: entry)
        case .accessoryCircular:
            CircularSpazioView(entry: entry)
        case .systemMedium:
            HomeSpazioView(entry: entry, wide: true)
        default:
            HomeSpazioView(entry: entry, wide: false)
        }
    }
}

/// Schermata Home: titolo, spazio libero in grande, barra dello spazio usato.
struct HomeSpazioView: View {
    let entry: SpazioEntry
    /// true = formato medio: c'è posto anche per la capienza e l'ora dell'ultimo aggiornamento.
    let wide: Bool
    @Environment(\.colorScheme) private var colorScheme

    /// Verde acqua di OmniTools: #0f766e sul chiaro, #2dd4c8 sullo scuro.
    private var accent: Color {
        colorScheme == .dark
            ? Color(red: 0x2d / 255, green: 0xd4 / 255, blue: 0xc8 / 255)
            : Color(red: 0x0f / 255, green: 0x76 / 255, blue: 0x6e / 255)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Spazio libero", systemImage: "internaldrive")
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .widgetAccentable()
            Spacer(minLength: 0)
            if let freeText = entry.freeText {
                available(freeText)
            } else {
                Text(verbatim: "—")
                    .font(.system(.title, design: .rounded).bold())
                Text("Apri l'app per aggiornare")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
    }

    private var spoken: String {
        guard entry.free == nil else { return entry.spokenText }
        return entry.spokenText + ". " + String(localized: "Apri l'app per aggiornare")
    }

    @ViewBuilder
    private func available(_ freeText: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: freeText)
                .font(.system(.title, design: .rounded).bold())
                .monospacedDigit()
                .layoutPriority(1)
            if wide, let totalText = entry.totalText {
                Text("di \(totalText)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        if let fraction = entry.freeFraction {
            let used = 1 - fraction
            Gauge(value: used) { EmptyView() }
                .gaugeStyle(.linearCapacity)
                .tint(accent)
                .widgetAccentable()
            HStack(spacing: 8) {
                Text("Usato: \(SpazioEntry.percent(used))")
                if wide {
                    Spacer(minLength: 0)
                    updated
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        } else if wide {
            updated
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    /// Giorno e ora: l'aggiornamento può essere di ieri, la sola ora ingannerebbe.
    private var updated: Text {
        let when = entry.date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
        return Text("Aggiornato: \(when)")
    }
}

/// Schermata di blocco, tondo: percentuale di spazio libero.
struct CircularSpazioView: View {
    let entry: SpazioEntry

    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            if let fraction = entry.freeFraction {
                Gauge(value: fraction) {
                    EmptyView()
                } currentValueLabel: {
                    VStack(spacing: 0) {
                        Image(systemName: "internaldrive")
                            .font(.caption2)
                        Text(verbatim: SpazioEntry.percent(fraction))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                    }
                }
                .gaugeStyle(.accessoryCircularCapacity)
                .widgetAccentable()
            } else {
                VStack(spacing: 0) {
                    Image(systemName: "internaldrive")
                        .font(.caption2)
                    Text(verbatim: "—")
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: entry.spokenText))
    }
}

/// Schermata di blocco, riga sopra l'orologio.
struct InlineSpazioView: View {
    let entry: SpazioEntry

    var body: some View {
        if let freeText = entry.freeText {
            Label("\(freeText) liberi", systemImage: "internaldrive")
        } else {
            Label("Spazio libero: non disponibile", systemImage: "internaldrive")
        }
    }
}
