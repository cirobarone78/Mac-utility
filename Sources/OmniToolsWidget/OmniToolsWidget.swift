import SwiftUI
import WidgetKit

// Widget «Salute del Mac» per la scrivania e il Centro Notifiche.
//
// Compilato SOLO dal progetto Xcode (macOS/project.yml, target OmniToolsWidget), insieme a
// Sources/UtilityCore/WidgetSnapshot.swift. Non è un target del pacchetto Swift: `swift build`
// non lo vede. Il widget non analizza nulla: mostra il riassunto che l'app scrive dopo ogni analisi
// completa (nel contenitore del gruppo di app) e legge da sé solo lo spazio libero, che cambia spesso.
// Toccandolo si apre OmniTools (comportamento di serie dei widget).

@main
struct OmniToolsWidgets: WidgetBundle {
    var body: some Widget {
        HealthWidget()
    }
}

struct HealthWidget: Widget {
    /// Identificativo del widget: non cambiarlo, o i widget già sulla scrivania smettono di funzionare.
    let kind = "OmniToolsHealth"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: HealthProvider()) { entry in
            HealthWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    LinearGradient(colors: [OmniColors.deep, OmniColors.night],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
        }
        .configurationDisplayName("Salute del Mac")
        .description("Il punteggio di salute dell'ultima analisi di OmniTools, lo spazio, le pulizie e i backup.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

// MARK: - Dati

struct HealthEntry: TimelineEntry {
    let date: Date
    /// Il riassunto dell'ultima analisi; nil = nessuna analisi ancora (o gruppo di app non disponibile).
    let snapshot: WidgetSnapshot?
    /// Spazio del disco letto adesso dal widget; nil = non leggibile (si usa quello dell'analisi).
    let liveDisk: DiskSpace?

    var freeBytes: Int64? { liveDisk?.free ?? snapshot?.freeBytes }
    var totalBytes: Int64? { liveDisk?.total ?? snapshot?.totalBytes }

    /// «182 GB liberi su 494 GB» (riga dello spazio, uguale nel medio e nel grande).
    var freeText: String {
        guard let free = freeBytes else { return L("Spazio libero: non disponibile") }
        let freeString = ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
        if let total = totalBytes, total > 0 {
            let totalString = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
            return L("\(freeString) liberi su \(totalString)")
        }
        return L("\(freeString) liberi")
    }
}

struct DiskSpace: Sendable {
    let free: Int64
    let total: Int64
}

struct HealthProvider: TimelineProvider {
    func placeholder(in context: Context) -> HealthEntry {
        HealthEntry(date: Date(), snapshot: Self.sample, liveDisk: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (HealthEntry) -> Void) {
        // Nella galleria dei widget, prima di qualsiasi analisi, un esempio rende l'idea meglio del vuoto.
        if context.isPreview, Self.readSnapshot() == nil {
            completion(HealthEntry(date: Date(), snapshot: Self.sample, liveDisk: nil))
            return
        }
        completion(Self.currentEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<HealthEntry>) -> Void) {
        let entry = Self.currentEntry()
        // Ogni ora: spazio libero e «giorni dall'ultimo backup» cambiano anche senza nuove analisi.
        // Dopo ogni analisi l'app chiede comunque l'aggiornamento subito (reloadAllTimelines).
        let next = Calendar.current.date(byAdding: .hour, value: 1, to: entry.date)
            ?? entry.date.addingTimeInterval(3600)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }

    // MARK: Lettura

    static func currentEntry() -> HealthEntry {
        HealthEntry(date: Date(), snapshot: readSnapshot(), liveDisk: readDisk())
    }

    static func readSnapshot() -> WidgetSnapshot? {
        guard let group = WidgetSnapshot.groupID(in: .main) else { return nil }
        return WidgetSnapshot.read(groupID: group)
    }

    /// Lo spazio libero come lo misura l'app («disponibile per usi importanti», che conta anche lo
    /// spazio che macOS può liberare da solo). Il widget è in sandbox: si interroga una cartella sua
    /// (il contenitore del gruppo o la sua cartella Inizio), che sta sullo stesso disco dei dati
    /// dell'utente; «/» è il volume di sistema, che condivide lo spazio ma è l'ultima scelta.
    static func readDisk() -> DiskSpace? {
        var candidates: [URL] = []
        if let group = WidgetSnapshot.groupID(in: .main),
           let container = WidgetSnapshot.containerURL(groupID: group) {
            candidates.append(container)
        }
        candidates.append(URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true))
        candidates.append(URL(fileURLWithPath: "/", isDirectory: true))
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey,
                                         .volumeAvailableCapacityForImportantUsageKey,
                                         .volumeAvailableCapacityKey]
        for url in candidates {
            guard let values = try? url.resourceValues(forKeys: keys),
                  let total = values.volumeTotalCapacity, total > 0 else { continue }
            let free = values.volumeAvailableCapacityForImportantUsage
                ?? values.volumeAvailableCapacity.map { Int64($0) }
            guard let free, free >= 0 else { continue }
            return DiskSpace(free: free, total: Int64(total))
        }
        return nil
    }

    /// Esempio per la galleria dei widget (mai mostrato come dato vero sulla scrivania).
    static let sample = WidgetSnapshot(date: Date(), score: 86, label: L("Buono"),
                                       freeBytes: 182_000_000_000, totalBytes: 494_000_000_000,
                                       lastBackupDate: Date().addingTimeInterval(-86_400),
                                       backupConfigured: true,
                                       freedBytesThisMonth: 3_200_000_000,
                                       freedMonthStart: Calendar.current.dateInterval(of: .month, for: Date())?.start
                                           ?? Date(),
                                       cleanupFrequencyDays: 7,
                                       nextCleanupDate: Date().addingTimeInterval(2 * 86_400),
                                       externalDisksCount: 2,
                                       diskAlert: nil)
}

// MARK: - Aspetto

enum OmniColors {
    /// Verde acqua di OmniTools (#2dd4c8) e la sua versione scura (#0f766e).
    static let teal = Color(red: 0x2d / 255, green: 0xd4 / 255, blue: 0xc8 / 255)
    static let deep = Color(red: 0x0f / 255, green: 0x76 / 255, blue: 0x6e / 255)
    /// Fondo più scuro per il gradiente (#0b3b38).
    static let night = Color(red: 0x0b / 255, green: 0x3b / 255, blue: 0x38 / 255)
    /// Arancio tenue per gli avvisi (backup vecchio, punteggio basso), leggibile sul fondo scuro.
    static let warning = Color(red: 0xfb / 255, green: 0xbf / 255, blue: 0x24 / 255)
}

struct HealthWidgetView: View {
    let entry: HealthEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if let snapshot = entry.snapshot {
            switch family {
            case .systemMedium:
                MediumHealthView(entry: entry, snapshot: snapshot)
            case .systemLarge:
                LargeHealthView(entry: entry, snapshot: snapshot)
            default:
                SmallHealthView(entry: entry, snapshot: snapshot)
            }
        } else {
            EmptyHealthView()
        }
    }
}

/// Nessuna analisi ancora: spiega cosa fare.
struct EmptyHealthView: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "wand.and.stars")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(OmniColors.teal)
            Text("Apri OmniTools e fai un'analisi")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .multilineTextAlignment(.center)
                .foregroundStyle(.white)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// L'anello del punteggio con il numero al centro.
struct ScoreRing: View {
    let snapshot: WidgetSnapshot
    let lineWidth: CGFloat
    let numberSize: CGFloat

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.18), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: snapshot.ringFraction)
                .stroke(ringColor, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(snapshot.score)")
                .font(.system(size: numberSize, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .padding(.horizontal, lineWidth)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Salute del Mac: \(snapshot.score) su 100, \(snapshot.label)")
    }

    private var ringColor: Color {
        snapshot.score >= 75 ? OmniColors.teal : OmniColors.warning
    }
}

struct SmallHealthView: View {
    let entry: HealthEntry
    let snapshot: WidgetSnapshot

    var body: some View {
        VStack(spacing: 6) {
            ScoreRing(snapshot: snapshot, lineWidth: 9, numberSize: 30)
                .frame(maxWidth: 92, maxHeight: 92)
            Text(snapshot.label)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(snapshot.analysisText(now: entry.date))
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct MediumHealthView: View {
    let entry: HealthEntry
    let snapshot: WidgetSnapshot

    var body: some View {
        HStack(spacing: 16) {
            VStack(spacing: 6) {
                ScoreRing(snapshot: snapshot, lineWidth: 10, numberSize: 32)
                    .frame(width: 96, height: 96)
                Text(snapshot.label)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Salute del Mac")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(OmniColors.teal)
                InfoRow(symbol: "internaldrive", text: entry.freeText, warning: false)
                if let freed = snapshot.freedText(now: entry.date, calendar: .current) {
                    InfoRow(symbol: "trash", text: freed, warning: false)
                }
                InfoRow(symbol: "clock.arrow.circlepath",
                        text: snapshot.backupText(now: entry.date),
                        warning: snapshot.backupNeedsAttention(now: entry.date))
                Text(snapshot.analysisText(now: entry.date))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Grande: anello e titolo in alto, sotto tutte le righe del riepilogo (ognuna solo se il dato c'è).
struct LargeHealthView: View {
    let entry: HealthEntry
    let snapshot: WidgetSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                VStack(spacing: 6) {
                    ScoreRing(snapshot: snapshot, lineWidth: 10, numberSize: 32)
                        .frame(width: 96, height: 96)
                    Text(snapshot.label)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Text("Salute del Mac")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(OmniColors.teal)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 10) {
                InfoRow(symbol: "internaldrive", text: entry.freeText, warning: false)
                if let freed = snapshot.freedText(now: entry.date, calendar: .current) {
                    InfoRow(symbol: "trash", text: freed, warning: false)
                }
                if let cleanup = snapshot.cleanupText(now: entry.date, calendar: .current) {
                    InfoRow(symbol: "calendar.badge.clock", text: cleanup, warning: false)
                }
                if let disks = snapshot.disksText() {
                    InfoRow(symbol: "externaldrive", text: disks, warning: false)
                }
                if let alert = snapshot.diskAlertText() {
                    InfoRow(symbol: "externaldrive.badge.exclamationmark", text: alert, warning: true)
                }
                InfoRow(symbol: "clock.arrow.circlepath",
                        text: snapshot.backupText(now: entry.date),
                        warning: snapshot.backupNeedsAttention(now: entry.date))
            }
            Spacer(minLength: 0)
            Text(snapshot.analysisText(now: entry.date))
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.65))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct InfoRow: View {
    let symbol: String
    let text: String
    let warning: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(warning ? OmniColors.warning : OmniColors.teal)
                .frame(width: 16)
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
    }
}
