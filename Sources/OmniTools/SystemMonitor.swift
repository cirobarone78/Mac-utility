import Foundation
import Darwin
import AppKit
import IOKit.ps
import UtilityCore

struct SystemSnapshot: Sendable {
    var cpuUsage: Double = 0            // 0...1
    var memoryUsed: UInt64 = 0          // 0 = non disponibile
    var memoryTotal: UInt64 = ProcessInfo.processInfo.physicalMemory
    var diskTotal: Int64 = 0            // 0 = non disponibile
    var diskFree: Int64 = 0
    var battery: Double?                // 0...1, nil se non c'è
    var charging = false
    var uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    var thermal: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    var topProcesses: [ProcessRow] = []
    var ready = false                   // false finché non arriva la prima lettura

    // Processore, core per core (0...1), nello stesso ordine di `coreKinds`.
    var cores: [Double] = []
    var coreKinds: [CoreKind] = []

    // Memoria in dettaglio.
    var memory = LiveStats.MemoryInfo()
    var swapUsed: UInt64 = 0
    var swapTotal: UInt64 = 0
    var pressure: MemoryPressure = .normal

    // Rete e disco: byte al secondo.
    var netAvailable = false
    var netDown: Double = 0
    var netUp: Double = 0
    var diskIOAvailable = false
    var diskRead: Double = 0
    var diskWrite: Double = 0

    /// Uso della scheda grafica (0...1). nil se non letto o non disponibile.
    var gpu: Double?
    /// Temperature e ventole: sperimentali, vuote se il Mac non le espone.
    var sensors = SensorReadings()
    /// Minuti di batteria rimasti secondo macOS. nil se non lo sa (o è collegato alla corrente).
    var batteryMinutes: Int?

    /// Gli ultimi campioni, per i grafici.
    var history = StatsHistory()
    /// Ogni quanti secondi arriva una lettura in questo momento.
    var interval: Double = 2
}

struct ProcessRow: Identifiable, Sendable {
    let pid: Int
    let cpu: Double
    let memoryBytes: UInt64
    let name: String
    var id: Int { pid }
}

/// Un solo monitor per tutta l'app (finestra e barra dei menu).
/// Ogni lettura avviene fuori dal thread principale, così l'interfaccia non si blocca mai.
///
/// Ritmo: ogni 2 secondi quando una finestra o il pannello della barra dei menu sono visibili,
/// ogni 5 se nella barra ci sono indicatori dal vivo, ogni 10 altrimenti: in sottofondo OmniTools consuma poco.
@MainActor
final class SystemMonitor: ObservableObject {
    static let shared = SystemMonitor()
    @Published private(set) var snapshot = SystemSnapshot()
    private var loop: Task<Void, Never>?
    private var refreshing = false
    private var lastSampleAt: TimeInterval = 0
    private var fastInterval: Double = 2

    private var counters: LiveCounters?
    private var history = StatsHistory()
    private var diskCache: (total: Int64, free: Int64, at: TimeInterval)?
    private var sensors = SensorReadings()
    private var sensorsAt: TimeInterval?
    private var pressureSource: DispatchSourceMemoryPressure?
    private var pressureEvent: MemoryPressure?

    /// Quante schermate vogliono l'elenco dei processi in questo momento.
    private var processWatchers = 0
    /// I processi si leggono solo mentre una schermata che li mostra è aperta.
    /// Ogni schermata lo mette a true quando compare e a false quando scompare: qui si contano,
    /// così due schermate che si danno il cambio non se li spengono a vicenda.
    var wantsProcesses: Bool {
        get { processWatchers > 0 }
        set {
            processWatchers = max(0, processWatchers + (newValue ? 1 : -1))
            if newValue { wake() }
        }
    }
    private var lastCPU: [Int32: UInt64] = [:]
    private var lastCPUAt: TimeInterval?

    /// - Parameter seconds: il ritmo quando qualcuno sta guardando (finestra o pannello visibili).
    func start(every seconds: Double = 2) {
        guard loop == nil else { return }
        fastInterval = max(1, seconds)
        startPressureSource()
        loop = Task {
            while !Task.isCancelled {
                if isDue { await refresh() }
                // Un controllo al secondo costa quasi nulla e fa ripartire subito il ritmo veloce
                // quando si apre una finestra.
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    /// Chiede una lettura subito (es. quando si apre il pannello), senza aspettare il prossimo giro.
    func wake() {
        guard loop != nil, !refreshing else { return }
        guard ProcessInfo.processInfo.systemUptime - lastSampleAt >= 0.5 else { return }
        Task { await refresh() }
    }

    /// true se una finestra dell'app o il pannello della barra dei menu sono davvero visibili.
    /// (La finestrella dell'icona nella barra dei menu è sempre visibile: non conta.)
    private var someoneIsWatching: Bool {
        NSApplication.shared.windows.contains { window in
            window.isVisible && !window.isMiniaturized
                && window.occlusionState.contains(.visible)
                && window.frame.height > 60
                && !window.className.contains("StatusBar")
        }
    }

    private var currentInterval: Double {
        if someoneIsWatching { return fastInterval }
        return MenuBarPrefs.anyLiveStat ? max(5, fastInterval) : max(10, fastInterval)
    }

    private var isDue: Bool {
        ProcessInfo.processInfo.systemUptime - lastSampleAt >= currentInterval - 0.2
    }

    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }

        let now = ProcessInfo.processInfo.systemUptime
        lastSampleAt = now
        let watching = someoneIsWatching

        // Lo spazio su disco cambia piano e la sua lettura può essere lenta: ogni 30 secondi basta.
        let needDisk = diskCache.map { now - $0.at > 30 } ?? true
        // I processi solo se una schermata li mostra ed è davvero visibile.
        let readProcesses = wantsProcesses && watching
        let previousCPU = readProcesses ? lastCPU : nil
        let elapsed = lastCPUAt.map { now - $0 } ?? 0
        // Temperature e ventole: solo se qualcuno le guarda, e non più spesso di ogni 4 secondi.
        let wantSensors = watching || UserDefaults.standard.bool(forKey: MenuBarPrefs.temperature)
        let readSensors = wantSensors && (sensorsAt.map { now - $0 >= 4 } ?? true)
        let hadPrevious = counters != nil

        let sample = await Self.sample(previous: counters, readDisk: needDisk,
                                       previousCPU: previousCPU, elapsed: elapsed,
                                       readSensors: readSensors, readGPU: watching)
        counters = sample.counters
        if let d = sample.disk { diskCache = (d.total, d.free, now) }
        if let cpu = sample.cpuTimes {
            lastCPU = cpu
            lastCPUAt = now
        } else {
            lastCPU = [:]
            lastCPUAt = nil
        }
        if let read = sample.sensors {
            sensors = read
            sensorsAt = now
        } else if !wantSensors {
            sensors = SensorReadings()
            sensorsAt = nil
        }

        var s = sample.snapshot
        s.diskTotal = diskCache?.total ?? 0
        s.diskFree = diskCache?.free ?? 0
        s.pressure = sample.pressure ?? pressureEvent ?? .normal
        s.sensors = sensors
        s.interval = watching ? fastInterval : currentInterval

        let limit = StatsHistory.capacity
        if hadPrevious {
            // Le velocità hanno senso solo dalla seconda lettura in poi.
            StatsMath.push(s.cpuUsage, into: &history.cpu, limit: limit)
            StatsMath.push(s.netDown, into: &history.netDown, limit: limit)
            StatsMath.push(s.netUp, into: &history.netUp, limit: limit)
            StatsMath.push(s.diskRead, into: &history.diskRead, limit: limit)
            StatsMath.push(s.diskWrite, into: &history.diskWrite, limit: limit)
        }
        if s.memoryUsed > 0 {
            StatsMath.push(Double(s.memoryUsed) / Double(max(1, s.memoryTotal)), into: &history.memory, limit: limit)
        }
        if let gpu = s.gpu { StatsMath.push(gpu, into: &history.gpu, limit: limit) }
        s.history = history
        s.ready = true
        snapshot = s
    }

    /// macOS avvisa quando la pressione della memoria cambia: si aggiorna subito, senza aspettare il giro.
    private func startPressureSource() {
        guard pressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler {
            let event = source.data
            let level: MemoryPressure = event.contains(.critical) ? .critical
                : event.contains(.warning) ? .warning : .normal
            Task { @MainActor in
                SystemMonitor.shared.pressureChanged(level)
            }
        }
        source.resume()
        pressureSource = source
    }

    private func pressureChanged(_ level: MemoryPressure) {
        pressureEvent = level
        wake()
    }

    // MARK: - Letture (fuori dal thread principale)

    struct CPUTicks: Sendable { let busy: UInt64; let total: UInt64 }

    struct Sample: Sendable {
        var snapshot: SystemSnapshot
        var counters: LiveCounters
        var disk: (total: Int64, free: Int64)?
        var cpuTimes: [Int32: UInt64]?
        var sensors: SensorReadings?
        var pressure: MemoryPressure?
    }

    nonisolated static func sample(previous: LiveCounters?, readDisk: Bool,
                                   previousCPU: [Int32: UInt64]?, elapsed: TimeInterval,
                                   readSensors: Bool, readGPU: Bool) async -> Sample {
        var s = SystemSnapshot()
        let startedAt = ProcessInfo.processInfo.systemUptime
        var now = LiveCounters(at: startedAt)
        now.total = cpuTicks()
        now.cores = LiveStats.coreTicks()
        now.net = LiveStats.network()
        now.disk = LiveStats.diskIO()
        let dt: TimeInterval = previous.map { startedAt - $0.at } ?? 0

        // Processore: totale e core per core.
        if let t = now.total, let p = previous?.total, t.total > p.total, t.busy >= p.busy {
            s.cpuUsage = min(1, Double(t.busy - p.busy) / Double(t.total - p.total))
        }
        if let p = previous, !now.cores.isEmpty {
            s.cores = StatsMath.coreUsage(previous: p.cores, current: now.cores)
        } else {
            s.cores = [Double](repeating: 0, count: now.cores.count)
        }
        let kinds = LiveStats.coreKinds
        s.coreKinds = kinds.count == now.cores.count
            ? kinds : [CoreKind](repeating: .unknown, count: now.cores.count)

        // Memoria.
        if let m = LiveStats.memory() {
            s.memory = m
            s.memoryUsed = m.used
        }
        if let swap = LiveStats.swap() {
            s.swapUsed = swap.used
            s.swapTotal = swap.total
        }
        let pressure = LiveStats.pressure()

        // Rete e disco: differenza tra due letture, divisa per il tempo trascorso.
        if let c = now.net {
            s.netAvailable = true
            if let p = previous?.net, dt > 0 {
                let down = StatsMath.sumDeltas(previous: p.rx, current: c.rx, wraps32: c.wraps32)
                let up = StatsMath.sumDeltas(previous: p.tx, current: c.tx, wraps32: c.wraps32)
                s.netDown = StatsMath.rate(down, elapsed: dt)
                s.netUp = StatsMath.rate(up, elapsed: dt)
            }
        }
        if let c = now.disk {
            s.diskIOAvailable = true
            if let p = previous?.disk, dt > 0 {
                let read = StatsMath.sumDeltas(previous: p.read, current: c.read)
                let written = StatsMath.sumDeltas(previous: p.written, current: c.written)
                s.diskRead = StatsMath.rate(read, elapsed: dt)
                s.diskWrite = StatsMath.rate(written, elapsed: dt)
            }
        }

        if readGPU { s.gpu = LiveStats.gpuUsage() }
        (s.battery, s.charging) = battery()
        if s.battery != nil { s.batteryMinutes = batteryMinutes() }

        var cpuTimes: [Int32: UInt64]?
        if let previousCPU {
            let (rows, times) = processes(previous: previousCPU, elapsed: elapsed)
            s.topProcesses = rows
            cpuTimes = times
        }
        return Sample(snapshot: s, counters: now, disk: readDisk ? disk() : nil, cpuTimes: cpuTimes,
                      sensors: readSensors ? Sensors.read() : nil, pressure: pressure)
    }

    nonisolated static func cpuTicks() -> CPUTicks? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride
                                           / MemoryLayout<integer_t>.stride)
        let host = mach_host_self()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let t = info.cpu_ticks   // user, system, idle, nice
        let busy = UInt64(t.0) + UInt64(t.1) + UInt64(t.3)
        return CPUTicks(busy: busy, total: busy + UInt64(t.2))
    }

    /// Come "Memoria usata" in Monitoraggio Attività: memoria delle app + wired + compressa.
    nonisolated static func memoryUsed() -> UInt64 {
        LiveStats.memory()?.used ?? 0
    }

    /// Spazio del volume dati (quello della home), non del volume di sistema in sola lettura.
    nonisolated static func disk() -> (total: Int64, free: Int64)? {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        guard let v = try? home.resourceValues(forKeys: [.volumeTotalCapacityKey,
                                                         .volumeAvailableCapacityForImportantUsageKey,
                                                         .volumeAvailableCapacityKey]),
              let total = v.volumeTotalCapacity else { return nil }
        let free = v.volumeAvailableCapacityForImportantUsage ?? Int64(v.volumeAvailableCapacity ?? 0)
        return (Int64(total), free)
    }

    nonisolated static func battery() -> (Double?, Bool) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            return (nil, false)
        }
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue()
                    as? [String: Any],
                  let cur = d["Current Capacity"] as? Int,
                  let max = d["Max Capacity"] as? Int, max > 0 else { continue }
            let onAC = (d["Power Source State"] as? String) == "AC Power"
            return (Double(cur) / Double(max), (d["Is Charging"] as? Bool ?? false) || onAC)
        }
        return (nil, false)
    }

    /// Minuti di batteria rimasti secondo macOS. nil se sta ancora calcolando o è collegato alla corrente.
    nonisolated static func batteryMinutes() -> Int? {
        let seconds: Double = IOPSGetTimeRemainingEstimate()   // -1 non lo sa ancora, -2 collegato alla corrente
        return seconds > 0 ? Int(seconds / 60) : nil
    }

    /// I processi che usano più CPU e più memoria adesso, letti con libproc (niente programmi esterni).
    /// La CPU è la differenza di tempo di calcolo tra due letture, come in Monitoraggio Attività.
    /// L'elenco è ordinato per CPU; contiene i primi `limit` per CPU e i primi `limit` per memoria.
    nonisolated static func processes(previous: [Int32: UInt64], elapsed: TimeInterval,
                                      limit: Int = 25) -> ([ProcessRow], [Int32: UInt64]) {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return ([], [:]) }
        var pids = [Int32](repeating: 0, count: Int(count) + 32)
        let n = pids.withUnsafeMutableBufferPointer { buf in
            proc_listallpids(buf.baseAddress, Int32(buf.count * MemoryLayout<Int32>.size))
        }
        var times: [Int32: UInt64] = [:]
        var rows: [ProcessRow] = []
        for pid in pids.prefix(Int(max(0, n))) where pid > 0 {
            var info = proc_taskinfo()
            let size = Int32(MemoryLayout<proc_taskinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { continue }
            let total = info.pti_total_user + info.pti_total_system   // nanosecondi (Apple Silicon: tick da convertire)
            times[pid] = total
            guard elapsed > 0, let before = previous[pid], total >= before else { continue }
            let cpu = Double(total - before) * timebaseRatio / (elapsed * 1_000_000_000) * 100
            let name = LiveStats.processName(pid)
            rows.append(ProcessRow(pid: Int(pid), cpu: cpu, memoryBytes: info.pti_resident_size,
                                   name: name.isEmpty ? "PID \(pid)" : name))
        }
        let byCPU = rows.sorted { $0.cpu > $1.cpu }
        var keep = Set<Int>()
        for row in byCPU.prefix(limit) { keep.insert(row.pid) }
        let byMemory = rows.sorted { $0.memoryBytes > $1.memoryBytes }
        for row in byMemory.prefix(limit) { keep.insert(row.pid) }
        return (byCPU.filter { keep.contains($0.pid) }, times)
    }

    /// Su Apple Silicon i tempi di libproc sono in tick della CPU: qui il fattore per i nanosecondi.
    nonisolated static let timebaseRatio: Double = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return tb.denom == 0 ? 1 : Double(tb.numer) / Double(tb.denom)
    }()
}
