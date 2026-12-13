import SwiftUI
import AppKit
import Darwin
import UtilityCore

/// Quello che la lettura dei processi riporta al filo principale.
private struct MemoryScan: Sendable {
    var processes: [ProcessSample] = []
    var memory: LiveStats.MemoryInfo?
    var swapUsed: UInt64 = 0
    var pressure: MemoryPressure = .normal
}

/// Legge tutti i processi (memoria residente e percorso vero) e lo stato della memoria.
/// Lavoro bloccante: si chiama solo dentro `offPool`. Non tocca nessun processo, legge soltanto.
private func readMemoryScan() -> MemoryScan {
    var scan = MemoryScan()
    scan.memory = LiveStats.memory()
    scan.swapUsed = LiveStats.swap()?.used ?? 0
    scan.pressure = LiveStats.pressure() ?? .normal

    // Stesso schema di `SystemMonitor.processes`: prima il conteggio, poi l'elenco con margine.
    let count = proc_listallpids(nil, 0)
    guard count > 0 else { return scan }
    var pids = [Int32](repeating: 0, count: Int(count) + 32)
    let n = pids.withUnsafeMutableBufferPointer { buf in
        proc_listallpids(buf.baseAddress, Int32(buf.count * MemoryLayout<Int32>.size))
    }
    for pid in pids.prefix(Int(max(0, n))) where pid > 0 {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { continue }
        scan.processes.append(ProcessSample(pid: pid, path: executablePathOffMain(pid: pid),
                                            residentBytes: info.pti_resident_size))
    }
    return scan
}

/// Percorso vero dell'eseguibile, chiesto a macOS ("" se non si legge).
/// Copia di `MediaMonitor.executablePath(pid:)`, che però appartiene al filo principale
/// e non si può chiamare da qui.
private func executablePathOffMain(pid: Int32) -> String {
    guard pid > 0 else { return "" }
    var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))   // PROC_PIDPATHINFO_MAXSIZE
    let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
    guard length > 0 else { return "" }
    return String(cString: buffer)
}

/// «Libera memoria»: chi usa la memoria, app per app, e la chiusura gentile di quelle scelte.
/// Solo app con icona nel Dock; mai processi di sistema, mai chiusure forzate.
@MainActor
final class MemoryModel: ObservableObject {
    @Published var rows: [AppMemoryRow] = []
    @Published var memory: LiveStats.MemoryInfo?
    @Published var swapUsed: UInt64 = 0
    @Published var pressure: MemoryPressure = .normal
    @Published var scanning = false
    @Published var closing = false
    @Published var scannedOnce = false
    @Published var result: String?
    @Published var selection: Set<Int32> = []

    var selectedRows: [AppMemoryRow] { rows.filter { selection.contains($0.pid) } }

    func scan() async {
        guard !scanning else { return }
        scanning = true
        defer { scanning = false }

        let apps: [AppSample] = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .map { AppSample(pid: $0.processIdentifier,
                             name: $0.localizedName ?? "App",
                             bundlePath: $0.bundleURL?.path ?? "",
                             bundleID: $0.bundleIdentifier,
                             isFrontmost: $0.isActive) }
            .filter { !$0.bundlePath.isEmpty }

        let scan = await offPool { readMemoryScan() }

        rows = MemoryRelief.candidates(MemoryRelief.aggregate(apps: apps, processes: scan.processes),
                                       ownBundleID: Bundle.main.bundleIdentifier)
        memory = scan.memory
        swapUsed = scan.swapUsed
        pressure = scan.pressure
        // Le app chiuse o sparite escono dalla selezione.
        let present = Set(rows.map(\.pid))
        selection.formIntersection(present)
        scannedOnce = true
    }

    /// Chiede con gentilezza alle app selezionate di chiudersi (come «Esci» dal loro menu):
    /// ognuna può chiedere di salvare o rifiutarsi. Mai chiusure forzate.
    func closeSelected() async {
        guard !closing else { return }
        let chosen = selectedRows
        guard !chosen.isEmpty else { return }
        closing = true
        defer { closing = false }
        result = nil

        let before = LiveStats.memory()?.used ?? 0
        let own = Bundle.main.bundleIdentifier?.lowercased()
        var asked: [Int32] = []
        for row in chosen {
            guard let app = NSRunningApplication(processIdentifier: row.pid),
                  !app.isTerminated,
                  app.activationPolicy == .regular else { continue }
            let id = app.bundleIdentifier?.lowercased()
            // Il pid può essere stato riusato da un'altra app nel frattempo: deve essere la stessa.
            if let expected = row.bundleID?.lowercased(), id != expected { continue }
            if id == "com.apple.finder" || (id != nil && id == own) { continue }
            if app.terminate() { asked.append(row.pid) }
        }
        selection.removeAll()

        try? await Task.sleep(nanoseconds: 3_000_000_000)
        await scan()

        var text = MemoryRelief.freedText(before: before, after: LiveStats.memory()?.used ?? before)
        let stillOpen = asked.filter { pid in
            guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
            return !app.isTerminated
        }.count
        if stillOpen == 1 {
            text += L(" Un'app non si è ancora chiusa: forse ti sta chiedendo di salvare.")
        } else if stillOpen > 1 {
            text += L(" \(stillOpen) app non si sono ancora chiuse: forse ti stanno chiedendo di salvare.")
        }
        if asked.count < chosen.count {
            text += L(" Alcune app erano già chiuse o non hanno accettato la richiesta.")
        }
        result = text
    }
}

/// Icone delle app, tenute da parte per non richiederle a ogni aggiornamento.
@MainActor
private enum MemoryAppIcons {
    private static var cache: [Int32: NSImage] = [:]

    static func icon(for pid: Int32) -> NSImage? {
        if let hit = cache[pid] { return hit }
        if cache.count > 200 { cache.removeAll() }
        guard let image = NSRunningApplication(processIdentifier: pid)?.icon else { return nil }
        cache[pid] = image
        return image
    }
}

struct MemoryView: View {
    @StateObject private var model = MemoryModel()
    @State private var confirming = false

    var body: some View {
        ModulePage(.freeMemory,
                   subtitle: L("Chi usa la memoria, app per app. Chiudi quelle pesanti: ognuna chiede di salvare prima di uscire."),
                   layout: .wide) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    pressureBox
                    appsBox
                    if let result = model.result {
                        Label(result, systemImage: "info.circle")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    footer
                }
                .padding(20)
            }
        }
        .task { await model.scan() }
        .confirmationDialog("Chiudere le app selezionate?", isPresented: $confirming) {
            Button("Chiudi le app", role: .destructive) {
                Task { await model.closeSelected() }
            }
            Button("Annulla", role: .cancel) {}
        } message: {
            Text(MemoryRelief.selectionText(model.selectedRows))
        }
    }

    // MARK: Pressione della memoria

    private var pressureBox: some View {
        VStack(alignment: .leading, spacing: DS.s3) {
            Label {
                Text("Come sta la memoria")
            } icon: {
                Image(systemName: "memorychip").foregroundStyle(Color.dsOrange)
            }
            .font(.headline)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Circle().fill(Self.color(model.pressure)).frame(width: 12, height: 12)
                    Text("Pressione della memoria: \(model.pressure.title)")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Self.color(model.pressure))
                }
                Text(MemoryRelief.headline(pressure: model.pressure, swapUsed: model.swapUsed,
                                           cached: model.memory?.cached ?? 0))
                    .fixedSize(horizontal: false, vertical: true)
                let total = ProcessInfo.processInfo.physicalMemory
                if let used = model.memory?.used, total > 0 {
                    ProgressView(value: Double(min(used, total)), total: Double(total))
                        .tint(Self.color(model.pressure))
                    Text("Memoria usata: \(Self.format(used)) su \(Self.format(total))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(DS.s4)
        .omniCard(accent: .dsOrange)
    }

    // MARK: Elenco delle app

    private var appsBox: some View {
        VStack(alignment: .leading, spacing: DS.s3) {
            Label {
                Text("Le app che usano più memoria")
            } icon: {
                Image(systemName: "square.stack.3d.up").foregroundStyle(Color.dsOrange)
            }
            .font(.headline)
            VStack(alignment: .leading, spacing: 10) {
                if model.rows.isEmpty {
                    if model.scanning || !model.scannedOnce {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Controllo la memoria delle app aperte…").foregroundStyle(.secondary)
                        }
                    } else {
                        Text("Nessuna app aperta sta usando molta memoria. Non serve chiudere niente.")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(model.rows) { row in
                        appLine(row)
                        if row.id != model.rows.last?.id { Divider() }
                    }
                }
                HStack {
                    Button {
                        Task { await model.scan() }
                    } label: {
                        Label("Aggiorna", systemImage: "arrow.clockwise")
                    }
                    .disabled(model.scanning || model.closing)
                    Spacer()
                    if model.closing {
                        ProgressView().controlSize(.small)
                        Text("Aspetto che le app si chiudano…").foregroundStyle(.secondary)
                    }
                    Button("Chiudi le app selezionate…") { confirming = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.selection.isEmpty || model.closing || model.scanning)
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(DS.s4)
        .omniCard(accent: .dsOrange)
    }

    private func appLine(_ row: AppMemoryRow) -> some View {
        HStack(spacing: 10) {
            Toggle("Seleziona \(row.name)", isOn: Binding(
                get: { model.selection.contains(row.pid) },
                set: { on in
                    if on { model.selection.insert(row.pid) } else { model.selection.remove(row.pid) }
                }))
                .toggleStyle(.checkbox)
                .labelsHidden()
            if let icon = MemoryAppIcons.icon(for: row.pid) {
                Image(nsImage: icon).resizable().frame(width: 24, height: 24)
            } else {
                Image(systemName: "app").frame(width: 24, height: 24)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(row.name).fontWeight(.medium)
                    if row.isFrontmost {
                        Text("in uso adesso")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Brand.accent.opacity(0.15), in: Capsule())
                            .foregroundStyle(Brand.accent)
                            .help("È l'app che stai usando: chiudila solo se non ti serve.")
                    }
                }
                Text(row.processCount == 1 ? L("1 processo") : L("\(row.processCount) processi"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("circa \(Self.format(row.bytes))")
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Nota finale

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Si vedono solo le app con un'icona, non i processi di macOS. I numeri sono una stima: parte della memoria è condivisa tra più app. Per i processi uno per uno apri «Stato del sistema».")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Apri Stato del sistema") { AppState.shared.selection = .system }
                .buttonStyle(.link)
        }
    }

    // MARK: Aiuti

    private static func format(_ bytes: UInt64) -> String {
        Bytes.format(Int64(clamping: bytes))
    }

    private static func color(_ pressure: MemoryPressure) -> Color {
        switch pressure {
        case .normal: .green
        case .warning: .yellow
        case .critical: .red
        }
    }
}
