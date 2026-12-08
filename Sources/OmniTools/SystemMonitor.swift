import Foundation
import Darwin
import IOKit.ps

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
@MainActor
final class SystemMonitor: ObservableObject {
    static let shared = SystemMonitor()
    @Published private(set) var snapshot = SystemSnapshot()
    private var loop: Task<Void, Never>?
    private var lastTicks: CPUTicks?
    private var diskCache: (total: Int64, free: Int64, at: Date)?
    /// I processi si leggono solo mentre la schermata «Stato del sistema» è aperta.
    var wantsProcesses = false
    private var lastCPU: [Int32: UInt64] = [:]
    private var lastCPUAt: Date?

    func start(every seconds: Double = 3) {
        guard loop == nil else { return }
        loop = Task {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    func refresh() async {
        // Lo spazio su disco cambia piano e la sua lettura può essere lenta: ogni 30 secondi basta.
        let needDisk = diskCache.map { Date().timeIntervalSince($0.at) > 30 } ?? true
        let previousCPU = wantsProcesses ? lastCPU : nil
        let elapsed = lastCPUAt.map { Date().timeIntervalSince($0) } ?? 0
        let sample = await Self.sample(previous: lastTicks, readDisk: needDisk,
                                       previousCPU: previousCPU, elapsed: elapsed)
        lastTicks = sample.ticks
        if let d = sample.disk { diskCache = (d.total, d.free, Date()) }
        if let cpu = sample.cpuTimes { lastCPU = cpu; lastCPUAt = Date() } else { lastCPU = [:]; lastCPUAt = nil }

        var s = sample.snapshot
        s.diskTotal = diskCache?.total ?? 0
        s.diskFree = diskCache?.free ?? 0
        s.ready = true
        snapshot = s
    }

    // MARK: - Letture (fuori dal thread principale)

    struct CPUTicks: Sendable { let busy: UInt64; let total: UInt64 }

    struct Sample: Sendable {
        var snapshot: SystemSnapshot
        var ticks: CPUTicks?
        var disk: (total: Int64, free: Int64)?
        var cpuTimes: [Int32: UInt64]?
    }

    nonisolated static func sample(previous: CPUTicks?, readDisk: Bool,
                                   previousCPU: [Int32: UInt64]?, elapsed: TimeInterval) async -> Sample {
        var s = SystemSnapshot()
        let ticks = cpuTicks()
        if let t = ticks, let p = previous, t.total > p.total {
            s.cpuUsage = Double(t.busy - p.busy) / Double(t.total - p.total)
        }
        s.memoryUsed = memoryUsed()
        (s.battery, s.charging) = battery()
        var cpuTimes: [Int32: UInt64]?
        if let previousCPU {
            let (rows, times) = processes(previous: previousCPU, elapsed: elapsed)
            s.topProcesses = rows
            cpuTimes = times
        }
        return Sample(snapshot: s, ticks: ticks, disk: readDisk ? disk() : nil, cpuTimes: cpuTimes)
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
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size
                                           / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let page = UInt64(sysconf(_SC_PAGESIZE))
        let internalPages = UInt64(stats.internal_page_count)
        let purgeable = UInt64(stats.purgeable_count)
        let app = internalPages > purgeable ? internalPages - purgeable : 0
        return (app + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)) * page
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

    /// I processi che usano più CPU adesso, letti con libproc (niente programmi esterni).
    /// La CPU è la differenza di tempo di calcolo tra due letture, come in Monitoraggio Attività.
    nonisolated static func processes(previous: [Int32: UInt64], elapsed: TimeInterval,
                                      limit: Int = 8) -> ([ProcessRow], [Int32: UInt64]) {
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
            var nameBuf = [CChar](repeating: 0, count: 256)
            proc_name(pid, &nameBuf, UInt32(nameBuf.count))
            let name = String(cString: nameBuf)
            rows.append(ProcessRow(pid: Int(pid), cpu: cpu, memoryBytes: info.pti_resident_size,
                                   name: name.isEmpty ? "PID \(pid)" : name))
        }
        return (Array(rows.sorted { $0.cpu > $1.cpu }.prefix(limit)), times)
    }

    /// Su Apple Silicon i tempi di libproc sono in tick della CPU: qui il fattore per i nanosecondi.
    nonisolated static let timebaseRatio: Double = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return tb.denom == 0 ? 1 : Double(tb.numer) / Double(tb.denom)
    }()
}
