import Foundation
import Darwin
import AppKit
import IOKit
import UtilityCore

/// Cosa mostrare accanto all'icona nella barra dei menu (si sceglie dall'ingranaggio del pannello).
enum MenuBarPrefs {
    static let free = "menubar.showFree"
    static let cpu = "menubar.showCPU"
    static let memory = "menubar.showMemory"
    static let network = "menubar.showNetwork"
    static let temperature = "menubar.showTemperature"

    /// true se nella barra c'è almeno un indicatore che cambia di continuo.
    static var anyLiveStat: Bool {
        let d = UserDefaults.standard
        return d.bool(forKey: cpu) || d.bool(forKey: memory) || d.bool(forKey: network) || d.bool(forKey: temperature)
    }
}

/// Tipo di core sui Mac con Apple Silicon.
enum CoreKind: Sendable {
    case efficiency, performance, unknown
}

/// Gli ultimi campioni di ogni misura, dal più vecchio al più recente.
struct StatsHistory: Sendable {
    static let capacity = 60
    var cpu: [Double] = []          // 0...1
    var memory: [Double] = []       // 0...1
    var netDown: [Double] = []      // byte al secondo
    var netUp: [Double] = []
    var diskRead: [Double] = []
    var diskWrite: [Double] = []
    var gpu: [Double] = []          // 0...1
}

/// Temperature e ventole. SPERIMENTALE: i Mac non le espongono in modo ufficiale,
/// quindi possono mancare o cambiare con un aggiornamento di macOS.
struct SensorReadings: Sendable {
    struct Temperature: Sendable, Identifiable {
        let name: String
        let celsius: Double
        var id: String { name }
    }

    struct Fan: Sendable, Identifiable {
        let id: Int
        let rpm: Double
        let minimum: Double?
        let maximum: Double?
    }

    var temperatures: [Temperature] = []
    var fans: [Fan] = []
    /// Temperatura media del processore, se disponibile.
    var cpu: Double?
    /// Quante ventole dichiara il Mac: 0 = dichiara di non averne, nil = non si sa
    /// (l'SMC non risponde o la chiave manca, come su molti Mac senza ventole).
    var fanCount: Int?

    var isEmpty: Bool { temperatures.isEmpty && fans.isEmpty }
}

/// I contatori grezzi di una lettura: servono per fare la differenza con la lettura dopo.
struct LiveCounters: Sendable {
    var at: TimeInterval
    var total: SystemMonitor.CPUTicks?
    var cores: [CoreTicks] = []
    var net: LiveStats.NetCounters?
    var disk: LiveStats.DiskCounters?
}

/// Letture dal sistema, senza programmi esterni. Tutte restituiscono nil (o un elenco vuoto)
/// se il dato non è disponibile: nessuna deve mai far chiudere l'app.
enum LiveStats {
    struct MemoryInfo: Sendable {
        var used: UInt64 = 0        // app + bloccata + compressa, come Monitoraggio Attività
        var app: UInt64 = 0
        var wired: UInt64 = 0
        var compressed: UInt64 = 0
        var cached: UInt64 = 0      // file tenuti in memoria, liberabili subito
        var free: UInt64 = 0
    }

    /// Byte ricevuti e inviati, interfaccia per interfaccia.
    struct NetCounters: Sendable {
        var rx: [String: UInt64] = [:]
        var tx: [String: UInt64] = [:]
        /// true se i contatori sono a 32 bit (si azzerano ogni 4 GB).
        var wraps32 = false
    }

    /// Byte letti e scritti, disco per disco (la chiave è l'identificativo nel registro di sistema).
    struct DiskCounters: Sendable {
        var read: [UInt64: UInt64] = [:]
        var written: [UInt64: UInt64] = [:]
    }

    // MARK: - Utilità

    static func sysctlInt32(_ name: String) -> Int32? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }

    static func processName(_ pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 256)
        proc_name(pid, &buffer, UInt32(buffer.count))
        return String(cString: buffer)
    }

    // MARK: - Processore

    /// I tempi di lavoro di ogni core. Vuoto se la lettura fallisce.
    static func coreTicks() -> [CoreTicks] {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        let result = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount)
        guard result == KERN_SUCCESS, let info else { return [] }
        defer {
            // La memoria con i dati la presta il sistema: va restituita.
            let size = vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)), size)
        }
        let states = 4   // CPU_STATE_MAX: utente, sistema, inattivo, bassa priorità
        let available = Int(infoCount)
        var cores: [CoreTicks] = []
        cores.reserveCapacity(Int(cpuCount))
        for cpu in 0..<Int(cpuCount) {
            let base = cpu * states
            guard base + states <= available else { break }
            let user = UInt64(UInt32(bitPattern: info[base + 0]))
            let system = UInt64(UInt32(bitPattern: info[base + 1]))
            let idle = UInt64(UInt32(bitPattern: info[base + 2]))
            let nice = UInt64(UInt32(bitPattern: info[base + 3]))
            cores.append(CoreTicks(user: user, system: system, idle: idle, nice: nice))
        }
        return cores
    }

    /// Per ogni core, se è di efficienza o di prestazioni. Tutti «unknown» sui Mac Intel.
    static let coreKinds: [CoreKind] = {
        let logical = Int(LiveStats.sysctlInt32("hw.logicalcpu") ?? Int32(ProcessInfo.processInfo.processorCount))
        let performance = Int(LiveStats.sysctlInt32("hw.perflevel0.logicalcpu") ?? 0)
        let efficiency = Int(LiveStats.sysctlInt32("hw.perflevel1.logicalcpu") ?? 0)
        guard logical > 0, performance > 0, efficiency > 0, performance + efficiency == logical else {
            return [CoreKind](repeating: .unknown, count: max(0, logical))
        }
        // Prima scelta: quello che dichiara il Mac per ogni core.
        var declared: [CoreKind] = []
        for index in 0..<logical {
            guard let kind = LiveStats.clusterType(cpu: index) else { break }
            declared.append(kind)
        }
        if declared.count == logical, declared.filter({ $0 == .performance }).count == performance {
            return declared
        }
        // Altrimenti l'ordine consueto: prima i core di efficienza, poi quelli di prestazioni.
        let first = [CoreKind](repeating: .efficiency, count: efficiency)
        let second = [CoreKind](repeating: .performance, count: performance)
        return first + second
    }()

    private static func clusterType(cpu index: Int) -> CoreKind? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus/cpu\(index)")
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        let property = IORegistryEntryCreateCFProperty(entry, "cluster-type" as CFString, kCFAllocatorDefault, 0)
        guard let value = property?.takeRetainedValue() else { return nil }
        var letter: UInt8?
        if let data = value as? Data {
            letter = data.first
        } else if let text = value as? String {
            letter = text.utf8.first
        }
        switch letter {
        case UInt8(ascii: "E"): return .efficiency
        case UInt8(ascii: "P"): return .performance
        default: return nil
        }
    }

    // MARK: - Memoria

    static func memory() -> MemoryInfo? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size
                                           / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let page = UInt64(sysconf(_SC_PAGESIZE))
        let internalPages = UInt64(stats.internal_page_count)
        let purgeable = UInt64(stats.purgeable_count)
        let appPages = internalPages > purgeable ? internalPages - purgeable : 0
        let wiredPages = UInt64(stats.wire_count)
        let compressedPages = UInt64(stats.compressor_page_count)
        let cachedPages = UInt64(stats.external_page_count) + purgeable
        var info = MemoryInfo()
        info.app = appPages * page
        info.wired = wiredPages * page
        info.compressed = compressedPages * page
        info.cached = cachedPages * page
        info.free = UInt64(stats.free_count) * page
        info.used = (appPages + wiredPages + compressedPages) * page
        return info
    }

    /// Lo spazio su disco usato come memoria di riserva («swap»).
    static func swap() -> (used: UInt64, total: UInt64)? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return (UInt64(usage.xsu_used), UInt64(usage.xsu_total))
    }

    /// La pressione della memoria secondo il sistema. nil se il Mac non la dichiara.
    static func pressure() -> MemoryPressure? {
        guard let level = sysctlInt32("kern.memorystatus_vm_pressure_level"), level > 0 else { return nil }
        return MemoryPressure(kernelLevel: Int(level))
    }

    // MARK: - Rete

    /// Solo le interfacce che portano traffico vero: Ethernet, Wi-Fi, Thunderbolt, telefono collegato.
    /// Fuori loopback, VPN (il loro traffico passa già da una di queste), AirDrop, ponti.
    static func countsAsTraffic(_ name: String) -> Bool {
        name.hasPrefix("en") || name.hasPrefix("pdp_ip") || name.hasPrefix("ppp")
    }

    static func network() -> NetCounters? {
        network64() ?? network32()
    }

    /// Contatori a 64 bit, dall'elenco delle interfacce del sistema (NET_RT_IFLIST2).
    static func network64() -> NetCounters? {
        var mib: [Int32] = [CTL_NET, AF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var needed = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &needed, nil, 0) == 0, needed > 0 else { return nil }
        // Un po' di margine: tra le due chiamate può comparire un'interfaccia.
        var buffer = [UInt8](repeating: 0, count: needed + 4096)
        var size = buffer.count
        guard sysctl(&mib, UInt32(mib.count), &buffer, &size, nil, 0) == 0 else { return nil }
        let filled = min(size, buffer.count)

        var counters = NetCounters()
        var found = false
        let headerSize = MemoryLayout<if_msghdr2>.size
        let interfaceInfo2: UInt8 = 0x12   // RTM_IFINFO2: messaggio con i contatori a 64 bit
        buffer.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Void in
            var offset = 0
            // Ogni messaggio comincia con: lunghezza (2 byte), versione (1), tipo (1).
            while offset + 4 <= filled {
                let length = Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard length >= 4, offset + length <= filled else { break }
                let type = raw[offset + 3]
                if type == interfaceInfo2, length >= headerSize {
                    let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    var nameBuffer = [CChar](repeating: 0, count: 64)
                    if if_indextoname(UInt32(message.ifm_index), &nameBuffer) != nil {
                        let name = String(cString: nameBuffer)
                        if LiveStats.countsAsTraffic(name) {
                            counters.rx[name] = UInt64(message.ifm_data.ifi_ibytes)
                            counters.tx[name] = UInt64(message.ifm_data.ifi_obytes)
                            found = true
                        }
                    }
                }
                offset += length
            }
        }
        return found ? counters : nil
    }

    /// Ripiego: contatori a 32 bit (si azzerano ogni 4 GB, se ne tiene conto nel calcolo).
    static func network32() -> NetCounters? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        var counters = NetCounters()
        counters.wraps32 = true
        var found = false
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let entry = current.pointee
            cursor = entry.ifa_next
            guard let address = entry.ifa_addr, Int32(address.pointee.sa_family) == AF_LINK,
                  let data = entry.ifa_data, let namePointer = entry.ifa_name else { continue }
            let name = String(cString: namePointer)
            guard countsAsTraffic(name) else { continue }
            let stats = data.assumingMemoryBound(to: if_data.self).pointee
            counters.rx[name] = UInt64(stats.ifi_ibytes)
            counters.tx[name] = UInt64(stats.ifi_obytes)
            found = true
        }
        return found ? counters : nil
    }

    // MARK: - Disco

    /// Byte letti e scritti da ogni disco dall'accensione (statistiche del driver dei dischi).
    static func diskIO() -> DiskCounters? {
        guard let matching = IOServiceMatching("IOBlockStorageDriver") else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var counters = DiskCounters()
        var found = false
        while true {
            let entry = IOIteratorNext(iterator)
            if entry == 0 { break }
            defer { IOObjectRelease(entry) }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(entry, &id) == KERN_SUCCESS else { continue }
            let property = IORegistryEntryCreateCFProperty(entry, "Statistics" as CFString, kCFAllocatorDefault, 0)
            guard let stats = property?.takeRetainedValue() as? [String: Any] else { continue }
            guard let read = (stats["Bytes (Read)"] as? NSNumber)?.uint64Value,
                  let written = (stats["Bytes (Write)"] as? NSNumber)?.uint64Value else { continue }
            counters.read[id] = read
            counters.written[id] = written
            found = true
        }
        return found ? counters : nil
    }

    // MARK: - Scheda grafica

    /// Uso della scheda grafica da 0 a 1 (la più impegnata, se ce n'è più d'una). nil se non dichiarato.
    static func gpuUsage() -> Double? {
        guard let matching = IOServiceMatching("IOAccelerator") else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var best: Double?
        while true {
            let entry = IOIteratorNext(iterator)
            if entry == 0 { break }
            defer { IOObjectRelease(entry) }
            let property = IORegistryEntryCreateCFProperty(entry, "PerformanceStatistics" as CFString,
                                                           kCFAllocatorDefault, 0)
            guard let stats = property?.takeRetainedValue() as? [String: Any] else { continue }
            guard let percent = (stats["Device Utilization %"] as? NSNumber)?.doubleValue else { continue }
            let value = min(1, max(0, percent / 100))
            best = max(best ?? 0, value)
        }
        return best
    }
}

// MARK: - Temperature e ventole (SPERIMENTALE)

/// Mette insieme le due fonti: i sensori interni dei Mac con Apple Silicon e il controllore SMC
/// (ventole su tutti i Mac, temperature sui Mac Intel). Se qualcosa non c'è, semplicemente manca.
enum Sensors {
    private static let intelKeys: [(SensorKind, [String])] = [
        (.cpu, ["TC0P", "TC0D", "TC0E", "TC0F"]),
        (.gpu, ["TG0P", "TG0D"]),
        (.battery, ["TB0T", "TB1T"]),
    ]

    static func read() -> SensorReadings {
        var out = SensorReadings()
        var groups: [SensorKind: [Double]] = [:]
        for item in HIDTemperatures.shared.read() where StatsMath.plausibleTemperature(item.celsius) {
            groups[StatsMath.sensorKind(item.name), default: []].append(item.celsius)
        }
        let smc = SMCReader.shared
        if groups.isEmpty {
            for (kind, keys) in intelKeys {
                for key in keys {
                    guard let value = smc.value(key), StatsMath.plausibleTemperature(value) else { continue }
                    groups[kind, default: []].append(value)
                    break
                }
            }
        }
        let order: [SensorKind] = [.cpu, .gpu, .storage, .battery]
        for kind in order {
            guard let values = groups[kind], let mean = StatsMath.average(values) else { continue }
            out.temperatures.append(SensorReadings.Temperature(name: kind.title, celsius: mean))
            if kind == .cpu {
                out.cpu = mean
                if values.count > 1, let hottest = values.max() {
                    out.temperatures.append(SensorReadings.Temperature(name: L("Processore, punto più caldo"),
                                                                       celsius: hottest))
                }
            }
        }
        out.fans = smc.fans()
        out.fanCount = smc.fanCount()
        return out
    }
}

/// Sensori di temperatura dei Mac con Apple Silicon, letti dal sistema dei dispositivi di input (HID).
/// Usa funzioni di sistema non documentate: si cercano per nome all'avvio e, se anche una sola manca,
/// la lettura resta vuota senza errori.
final class HIDTemperatures: @unchecked Sendable {
    static let shared = HIDTemperatures()

    private typealias CreateFn = @convention(c) (UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer?
    private typealias SetMatchingFn = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void
    private typealias CopyServicesFn = @convention(c) (UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer?
    private typealias CopyPropertyFn = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer?
    private typealias CopyEventFn = @convention(c) (UnsafeMutableRawPointer?, Int64, Int32, Int64) -> UnsafeMutableRawPointer?
    private typealias FloatValueFn = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Double

    private struct API {
        let client: UnsafeMutableRawPointer
        let copyServices: CopyServicesFn
        let copyProperty: CopyPropertyFn
        let copyEvent: CopyEventFn
        let floatValue: FloatValueFn
    }

    private let api: API?
    private let lock = NSLock()

    /// Tipo di evento «temperatura» e campo con il valore in gradi.
    private static let temperatureEvent: Int64 = 15
    private static let temperatureField: Int32 = 15 << 16

    private init() {
        api = HIDTemperatures.load()
    }

    private static func load() -> API? {
        #if arch(arm64)
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else { return nil }
        guard let createSymbol = dlsym(handle, "IOHIDEventSystemClientCreate"),
              let matchingSymbol = dlsym(handle, "IOHIDEventSystemClientSetMatching"),
              let servicesSymbol = dlsym(handle, "IOHIDEventSystemClientCopyServices"),
              let propertySymbol = dlsym(handle, "IOHIDServiceClientCopyProperty"),
              let eventSymbol = dlsym(handle, "IOHIDServiceClientCopyEvent"),
              let floatSymbol = dlsym(handle, "IOHIDEventGetFloatValue") else { return nil }
        let create = unsafeBitCast(createSymbol, to: CreateFn.self)
        let setMatching = unsafeBitCast(matchingSymbol, to: SetMatchingFn.self)
        guard let client = create(nil) else { return nil }
        // Solo i sensori di temperatura (pagina d'uso 0xFF00, uso 5).
        let wanted: [String: Int] = ["PrimaryUsagePage": 0xFF00, "PrimaryUsage": 5]
        let matching = wanted as CFDictionary
        withExtendedLifetime(matching) {
            setMatching(client, Unmanaged.passUnretained(matching).toOpaque())
        }
        return API(client: client,
                   copyServices: unsafeBitCast(servicesSymbol, to: CopyServicesFn.self),
                   copyProperty: unsafeBitCast(propertySymbol, to: CopyPropertyFn.self),
                   copyEvent: unsafeBitCast(eventSymbol, to: CopyEventFn.self),
                   floatValue: unsafeBitCast(floatSymbol, to: FloatValueFn.self))
        #else
        return nil
        #endif
    }

    /// Nome e gradi di ogni sensore che risponde. Vuoto se non disponibile.
    func read() -> [(name: String, celsius: Double)] {
        guard let api else { return [] }
        lock.lock()
        defer { lock.unlock() }
        guard let rawList = api.copyServices(api.client) else { return [] }
        let services = Unmanaged<CFArray>.fromOpaque(UnsafeRawPointer(rawList)).takeRetainedValue()
        let productKey = "Product" as CFString
        var result: [(name: String, celsius: Double)] = []
        let count = CFArrayGetCount(services)
        guard count > 0 else { return [] }
        for index in 0..<count {
            guard let rawService = CFArrayGetValueAtIndex(services, index) else { continue }
            let service = UnsafeMutableRawPointer(mutating: rawService)
            guard let event = api.copyEvent(service, HIDTemperatures.temperatureEvent, 0, 0) else { continue }
            let celsius = api.floatValue(event, HIDTemperatures.temperatureField)
            Unmanaged<AnyObject>.fromOpaque(UnsafeRawPointer(event)).release()
            let number = index + 1
            var name = L("Sensore \(number)")
            let rawName = withExtendedLifetime(productKey) {
                api.copyProperty(service, Unmanaged.passUnretained(productKey).toOpaque())
            }
            if let rawName {
                let object = Unmanaged<AnyObject>.fromOpaque(UnsafeRawPointer(rawName)).takeRetainedValue()
                if let text = object as? String, !text.isEmpty { name = text }
            }
            result.append((name: name, celsius: celsius))
        }
        return result
    }
}

/// Lettura del controllore di sistema (SMC): ventole su tutti i Mac, temperature sui Mac Intel.
/// Il messaggio scambiato con il driver è un blocco di 80 byte: qui si scrive e si legge byte per byte,
/// così non dipende da come il compilatore dispone una struttura.
final class SMCReader: @unchecked Sendable {
    static let shared = SMCReader()

    private static let structSize = 80
    private static let keyOffset = 0
    private static let dataSizeOffset = 28
    private static let dataTypeOffset = 32
    private static let resultOffset = 40
    private static let commandOffset = 42
    private static let bytesOffset = 48
    private static let commandReadKey: UInt8 = 5
    private static let commandKeyInfo: UInt8 = 9
    private static let handleEvent: UInt32 = 2

    private let lock = NSLock()
    private var connection: io_connect_t = 0
    private var failed = false
    private var keyInfo: [UInt32: (size: UInt32, type: UInt32)] = [:]
    private var missing = Set<UInt32>()

    private init() {}

    /// Il valore di una chiave (es. «TC0P», «F0Ac»). nil se la chiave non esiste su questo Mac.
    func value(_ key: String) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        return read(key)
    }

    /// Giri al minuto di ogni ventola. Vuoto se il Mac non ha ventole o non le dichiara.
    func fans() -> [SensorReadings.Fan] {
        lock.lock()
        defer { lock.unlock() }
        guard let declared = read("FNum"), declared.isFinite, declared >= 0, declared < 1e6 else { return [] }
        let count = min(6, max(0, Int(declared)))
        var result: [SensorReadings.Fan] = []
        for index in 0..<count {
            guard let rpm = read("F\(index)Ac"), rpm.isFinite, rpm >= 0, rpm < 20_000 else { continue }
            result.append(SensorReadings.Fan(id: index, rpm: rpm,
                                             minimum: read("F\(index)Mn"), maximum: read("F\(index)Mx")))
        }
        return result
    }

    /// Quante ventole dichiara il Mac. 0 = il Mac dichiara di non averne (es. portatili fanless);
    /// nil = l'SMC non risponde o la chiave manca: non si sa.
    func fanCount() -> Int? {
        lock.lock()
        defer { lock.unlock() }
        guard let declared = read("FNum"), declared.isFinite, declared >= 0, declared < 1e6 else { return nil }
        return min(6, max(0, Int(declared)))
    }

    private func open() -> Bool {
        if connection != 0 { return true }
        if failed { return false }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else {
            failed = true
            return false
        }
        defer { IOObjectRelease(service) }
        var opened: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &opened) == KERN_SUCCESS, opened != 0 else {
            failed = true
            return false
        }
        connection = opened
        return true
    }

    private func read(_ key: String) -> Double? {
        guard open() else { return nil }
        let code = StatsMath.fourCC(key)
        if missing.contains(code) { return nil }

        let info: (size: UInt32, type: UInt32)
        if let known = keyInfo[code] {
            info = known
        } else {
            var request = [UInt8](repeating: 0, count: SMCReader.structSize)
            SMCReader.put(code, at: SMCReader.keyOffset, in: &request)
            request[SMCReader.commandOffset] = SMCReader.commandKeyInfo
            guard let reply = call(request) else {
                missing.insert(code)
                return nil
            }
            info = (size: SMCReader.get(reply, at: SMCReader.dataSizeOffset),
                    type: SMCReader.get(reply, at: SMCReader.dataTypeOffset))
            keyInfo[code] = info
        }
        guard info.size > 0, info.size <= 32 else { return nil }

        var request = [UInt8](repeating: 0, count: SMCReader.structSize)
        SMCReader.put(code, at: SMCReader.keyOffset, in: &request)
        SMCReader.put(info.size, at: SMCReader.dataSizeOffset, in: &request)
        request[SMCReader.commandOffset] = SMCReader.commandReadKey
        guard let reply = call(request) else { return nil }
        let start = SMCReader.bytesOffset
        let bytes = Array(reply[start ..< start + Int(info.size)])
        return StatsMath.smcValue(type: StatsMath.fourCCString(info.type), bytes: bytes)
    }

    /// Manda il blocco al driver e restituisce la risposta. nil se il driver rifiuta o la chiave non esiste.
    private func call(_ request: [UInt8]) -> [UInt8]? {
        let size = SMCReader.structSize
        guard request.count == size else { return nil }
        var reply = [UInt8](repeating: 0, count: size)
        var replySize = size
        let port = connection
        let status: kern_return_t = request.withUnsafeBytes { (input: UnsafeRawBufferPointer) -> kern_return_t in
            reply.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) -> kern_return_t in
                IOConnectCallStructMethod(port, SMCReader.handleEvent, input.baseAddress, size,
                                          output.baseAddress, &replySize)
            }
        }
        guard status == KERN_SUCCESS, reply[SMCReader.resultOffset] == 0 else { return nil }
        return reply
    }

    /// I numeri a 32 bit stanno nel blocco con il byte meno significativo per primo.
    private static func put(_ value: UInt32, at offset: Int, in buffer: inout [UInt8]) {
        buffer[offset] = UInt8(value & 0xFF)
        buffer[offset + 1] = UInt8((value >> 8) & 0xFF)
        buffer[offset + 2] = UInt8((value >> 16) & 0xFF)
        buffer[offset + 3] = UInt8((value >> 24) & 0xFF)
    }

    private static func get(_ buffer: [UInt8], at offset: Int) -> UInt32 {
        let low = UInt32(buffer[offset]) | (UInt32(buffer[offset + 1]) << 8)
        let high = (UInt32(buffer[offset + 2]) << 16) | (UInt32(buffer[offset + 3]) << 24)
        return low | high
    }
}

// MARK: - Chiudere un processo

enum ProcessControl {
    /// Processi che non si chiudono da qui: senza di loro la sessione si interrompe.
    static let untouchable: Set<String> = ["kernel_task", "launchd", "loginwindow", "WindowServer"]

    /// true se il processo appartiene all'utente che sta usando il Mac.
    static func ownedByCurrentUser(_ pid: Int32) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
        return info.pbi_uid == getuid()
    }

    /// Chiede al processo di chiudersi. Restituisce la frase da mostrare all'utente.
    /// Le app ricevono la normale richiesta di uscita (possono chiedere di salvare);
    /// gli altri processi ricevono il segnale di chiusura, ma solo se sono dell'utente.
    @MainActor
    static func close(_ row: ProcessRow) -> String {
        let pid = Int32(truncatingIfNeeded: row.pid)
        guard row.pid > 1, pid != getpid() else { return L("Questo processo non si può chiudere da qui.") }
        guard !untouchable.contains(row.name) else {
            return L("«\(row.name)» serve a macOS per funzionare: non lo chiudo.")
        }
        // Nel frattempo il processo può essere finito e il numero riusato da un altro.
        let current = LiveStats.processName(pid)
        guard !current.isEmpty, current == row.name else { return L("«\(row.name)» non è più in esecuzione.") }

        if let app = NSRunningApplication(processIdentifier: pid),
           app.activationPolicy == .regular || app.activationPolicy == .accessory {
            if app.terminate() { let shown = app.localizedName ?? row.name; return L("Ho chiesto a «\(shown)» di chiudersi.") }
        }
        guard ownedByCurrentUser(pid) else {
            return L("«\(row.name)» non è un tuo processo (è del sistema o di un altro utente): non lo chiudo.")
        }
        if kill(pid, SIGTERM) == 0 { return L("Ho chiesto a «\(row.name)» di chiudersi.") }
        return L("Non sono riuscito a chiudere «\(row.name)».")
    }
}
