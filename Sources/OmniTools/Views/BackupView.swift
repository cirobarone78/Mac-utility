import SwiftUI
import UtilityCore

@MainActor
final class BackupModel: ObservableObject {
    @Published var report: BackupReport?
    @Published var loading = false
    @Published var message: String?

    func load() {
        loading = true
        Task {
            report = await Self.check()
            loading = false
        }
    }

    nonisolated static func check() async -> BackupReport { BackupCheck.run() }
    nonisolated static func start() async -> Bool { BackupCheck.startNow() }

    func startNow() {
        Task {
            let ok = await Self.start()
            message = ok ? L("Backup avviato: Time Machine lavora in sottofondo.") :
                L("Non è partito: controlla che il disco di backup sia collegato.")
            load()
        }
    }
}

struct BackupView: View {
    @ObservedObject private var model = ModelStore.shared.backup

    var body: some View {
        ModulePage(.backup, subtitle: L("Controlla che Time Machine stia davvero salvando i tuoi file.")) {
            Button("Controlla di nuovo") { model.load() }.disabled(model.loading)
            Button("Esegui un backup adesso") { model.startNow() }
                .buttonStyle(.borderedProminent)
                .disabled(model.report?.destinations.isEmpty ?? true || model.report?.running == true)
            Button("Impostazioni di Time Machine") {
                Finder.open("x-apple.systempreferences:com.apple.Time-Machine-Settings.extension")
            }
            Spacer()
        } content: {
          VStack(alignment: .leading, spacing: 0) {
            if let m = model.message {
                Text(m).font(.callout).padding(.horizontal, 20).padding(.bottom, 8)
            }

            if model.loading && model.report == nil {
                ProgressView("Controllo…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let r = model.report {
                ScrollView {
                    VStack(alignment: .leading, spacing: DS.s4) {
                        if r.running {
                            Label("Backup in corso in questo momento.", systemImage: "arrow.triangle.2.circlepath")
                                .font(.callout)
                                .padding(DS.s3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .omniCard(accent: .dsGreen)
                        }
                        statusCard(r)
                        ForEach(r.destinations) { d in
                            destinationCard(d)
                        }
                        InfoBanner(icon: "lock.shield",
                                   text: Text("OmniTools legge lo stato di Time Machine e avvia un backup solo quando lo chiedi tu: non modifica e non cancella mai i backup."),
                                   accent: .dsGreen)
                    }
                    .padding(.horizontal, DS.s5).padding(.bottom, DS.s5)
                }
            }
          }
        }
        .onAppear { if model.report == nil { model.load() } }
    }

    // MARK: Stato generale

    private func statusCard(_ r: BackupReport) -> some View {
        VStack(alignment: .leading, spacing: DS.s3) {
            HStack(spacing: DS.s3) {
                IconBadge(symbol: "clock.arrow.circlepath", color: overallColor(r), size: 36, style: .soft)
                Text("Stato").font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
            Divider()
            StatStrip(stats: statusStats(r), accent: .dsGreen)
            ForEach(r.findings) { f in
                findingRow(f)
            }
            if r.unreadable {
                Button("Apri Accesso completo al disco") { Finder.open(Finder.fullDiskAccessSettings) }
            }
        }
        .padding(DS.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .omniCard(accent: .dsGreen)
    }

    private func statusStats(_ r: BackupReport) -> [StatBox] {
        var stats = [
            StatBox(L("Ultimo backup"), dateText(r.lastBackup), icon: "clock"),
            StatBox(L("Dischi di backup"), "\(r.destinations.count)", icon: "externaldrive")
        ]
        if let auto = r.autoBackup {
            stats.append(StatBox(L("Backup automatico"), auto ? L("attivo") : L("spento"),
                                 icon: "arrow.triangle.2.circlepath", color: auto ? nil : .dsOrange))
        }
        return stats
    }

    private func findingRow(_ f: BackupReport.Finding) -> some View {
        HStack(alignment: .top, spacing: DS.s3) {
            IconBadge(symbol: icon(f.level), color: color(f.level), size: 30, style: .soft)
            VStack(alignment: .leading, spacing: 2) {
                Text(f.title).font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Text(f.detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    /// Il colore del problema peggiore. La nota informativa su iCloud c'è quasi sempre:
    /// da sola non deve togliere il «va tutto bene».
    private func overallColor(_ r: BackupReport) -> Color {
        let worst = r.findings.map(\.level).max() ?? .info
        if worst == .info && r.findings.contains(where: { $0.level == .ok }) { return color(.ok) }
        return color(worst)
    }

    // MARK: Un disco di backup

    private func destinationCard(_ d: BackupReport.Destination) -> some View {
        VStack(alignment: .leading, spacing: DS.s3) {
            HStack(spacing: DS.s3) {
                IconBadge(symbol: "externaldrive.badge.timemachine", color: .dsGreen, size: 36, style: .soft)
                Text(d.name).font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
            Divider()
            StatStrip(stats: destinationStats(d), accent: .dsGreen)
            usageBar(d)
        }
        .padding(DS.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .omniCard(accent: .dsGreen)
    }

    private func destinationStats(_ d: BackupReport.Destination) -> [StatBox] {
        var stats = [
            StatBox(L("Ultimo backup"), dateText(d.lastBackup)),
            StatBox(L("Liberi"), d.bytesAvailable.map { Bytes.format($0) } ?? "–", color: .dsGreen)
        ]
        if let used = d.bytesUsed {
            stats.append(StatBox(L("Spazio occupato"), Bytes.format(used)))
        }
        return stats
    }

    @ViewBuilder private func usageBar(_ d: BackupReport.Destination) -> some View {
        if let free = d.bytesAvailable, let used = d.bytesUsed, used + free > 0 {
            HStack(spacing: DS.s3) {
                Text("Spazio occupato").font(.caption).foregroundStyle(.secondary)
                    .fixedSize()
                SizeBar(fraction: Double(used) / Double(used + free), tint: .dsGreen)
                    .frame(maxWidth: 360)
            }
            // I numeri sono già letti nelle caselle qui sopra.
            .accessibilityHidden(true)
        }
    }

    private func dateText(_ date: Date?) -> String {
        date.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "–"
    }

    private func icon(_ l: BackupReport.Level) -> String {
        switch l {
        case .ok: "checkmark.circle.fill"
        case .info: "info.circle"
        case .warning: "exclamationmark.triangle.fill"
        case .critical: "xmark.octagon.fill"
        }
    }

    private func color(_ l: BackupReport.Level) -> Color {
        switch l {
        case .ok: Brand.accent
        case .info: .blue
        case .warning: .orange
        case .critical: .red
        }
    }
}
