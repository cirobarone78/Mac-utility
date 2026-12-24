import Foundation

/// Tempi di lavoro di un core del processore, così come li conta il sistema (in «tick»).
public struct CoreTicks: Sendable, Equatable {
    public var user: UInt64
    public var system: UInt64
    public var idle: UInt64
    public var nice: UInt64

    public init(user: UInt64, system: UInt64, idle: UInt64, nice: UInt64) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }
}

/// Pressione della memoria, come la mostra Monitoraggio Attività (verde, giallo, rosso).
public enum MemoryPressure: Int, Sendable, Comparable {
    case normal = 0, warning, critical

    /// Valore di `kern.memorystatus_vm_pressure_level`: 1 normale, 2 attenzione, 4 critica.
    public init(kernelLevel: Int) {
        switch kernelLevel {
        case 4: self = .critical
        case 2: self = .warning
        default: self = .normal
        }
    }

    public static func < (a: MemoryPressure, b: MemoryPressure) -> Bool { a.rawValue < b.rawValue }

    public var title: String {
        switch self {
        case .normal: L("normale")
        case .warning: L("alta")
        case .critical: L("critica")
        }
    }

    public var explanation: String {
        switch self {
        case .normal: L("il Mac ha memoria a sufficienza")
        case .warning: L("il Mac sta comprimendo la memoria: chiudi qualche programma se rallenta")
        case .critical: L("la memoria non basta: chiudi i programmi che non ti servono")
        }
    }
}

/// A cosa si riferisce un sensore di temperatura, dedotto dal suo nome.
public enum SensorKind: String, Sendable, CaseIterable {
    case cpu, gpu, battery, storage, other

    public var title: String {
        switch self {
        case .cpu: L("Processore")
        case .gpu: L("Grafica")
        case .battery: L("Batteria")
        case .storage: L("Disco")
        case .other: L("Altri sensori")
        }
    }
}

/// Conti puri del monitor di sistema: niente letture dal Mac, quindi tutto verificabile con i test.
public enum StatsMath {
    // MARK: - Differenze tra due letture

    /// Di quanto è cresciuto un contatore tra due letture.
    /// Se il contatore è tornato indietro: con `wraps32` si considera il giro di un contatore a 32 bit
    /// (solo se la crescita che ne risulta è credibile, meno di metà del giro); altrimenti il contatore
    /// è ripartito da zero (interfaccia riavviata, disco scollegato) e la differenza vale 0.
    public static func delta(from previous: UInt64, to current: UInt64, wraps32: Bool = false) -> UInt64 {
        if current >= previous { return current - previous }
        let full: UInt64 = 1 << 32
        if wraps32, previous < full {
            let wrapped = (full - previous) + current
            if wrapped < full / 2 { return wrapped }
        }
        return 0
    }

    /// Somma delle differenze voce per voce (un'interfaccia di rete, un disco…).
    /// Le voci comparse adesso non contano: il loro totale non è traffico di questo intervallo.
    public static func sumDeltas<Key: Hashable>(previous: [Key: UInt64], current: [Key: UInt64],
                                                wraps32: Bool = false) -> UInt64 {
        var total: UInt64 = 0
        for (key, value) in current {
            guard let before = previous[key] else { continue }
            total &+= delta(from: before, to: value, wraps32: wraps32)
        }
        return total
    }

    /// Unità al secondo. 0 se il tempo trascorso non è valido.
    public static func rate(_ amount: UInt64, elapsed: TimeInterval) -> Double {
        guard elapsed > 0, elapsed.isFinite else { return 0 }
        return Double(amount) / elapsed
    }

    // MARK: - Processore

    /// Uso di un core tra due letture, da 0 a 1. I tick sono contatori a 32 bit.
    public static func usage(previous: CoreTicks, current: CoreTicks) -> Double {
        let user = delta(from: previous.user, to: current.user, wraps32: true)
        let system = delta(from: previous.system, to: current.system, wraps32: true)
        let nice = delta(from: previous.nice, to: current.nice, wraps32: true)
        let idle = delta(from: previous.idle, to: current.idle, wraps32: true)
        let busy = user + system + nice
        let total = busy + idle
        guard total > 0 else { return 0 }
        return min(1, Double(busy) / Double(total))
    }

    /// Uso di ogni core, da 0 a 1. Se il numero di core è cambiato restituisce tutti zeri.
    public static func coreUsage(previous: [CoreTicks], current: [CoreTicks]) -> [Double] {
        guard previous.count == current.count else {
            return [Double](repeating: 0, count: current.count)
        }
        var result: [Double] = []
        result.reserveCapacity(current.count)
        for index in current.indices {
            result.append(usage(previous: previous[index], current: current[index]))
        }
        return result
    }

    public static func average(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    // MARK: - Storico

    /// Aggiunge un campione tenendo solo gli ultimi `limit`.
    public static func push(_ value: Double, into values: inout [Double], limit: Int = 60) {
        values.append(value.isFinite ? value : 0)
        if values.count > limit { values.removeFirst(values.count - limit) }
    }

    // MARK: - Testi

    /// Numero col separatore della lingua mostrata: 1.25 → «1,3» in italiano, «1.3» in inglese
    /// (una cifra); 12 → «12» (zero cifre).
    public static func decimal(_ value: Double, places: Int) -> String {
        let text = String(format: "%.\(max(0, places))f", value)
        return text.replacingOccurrences(of: ".", with: UtilityCoreLocalization.decimalSeparator)
    }

    /// Velocità leggibile: «640 B/s», «340 KB/s», «1,2 MB/s», «2,5 GB/s» (multipli di 1000, come il Finder).
    public static func speed(_ bytesPerSecond: Double) -> String {
        var value = bytesPerSecond.isFinite ? max(0, bytesPerSecond) : 0
        if value < 999.5 { return "\(Int(value.rounded())) B/s" }
        let units = ["KB/s", "MB/s", "GB/s"]
        var unit = 0
        value /= 1000
        while value >= 999.5 && unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        // I KB senza decimali (cambiano troppo in fretta per leggerli), il resto con una cifra.
        let places = (unit == 0 || value >= 99.95) ? 0 : 1
        return decimal(value, places: places) + " " + units[unit]
    }

    /// «23%» da 0,23. Sempre tra 0 e 100.
    public static func percent(_ fraction: Double) -> String {
        let clamped = fraction.isFinite ? min(1, max(0, fraction)) : 0
        return "\(Int((clamped * 100).rounded()))%"
    }

    /// «54 °C».
    public static func temperature(_ celsius: Double) -> String {
        "\(Int(celsius.rounded())) °C"
    }

    // MARK: - Sensori (sperimentale)

    /// Una temperatura credibile per un componente del Mac (scarta i sensori spenti o guasti).
    public static func plausibleTemperature(_ celsius: Double) -> Bool {
        celsius.isFinite && celsius > 5 && celsius < 125
    }

    /// A quale componente appartiene un sensore, dal nome che gli dà il Mac
    /// (es. «pACC MTR Temp Sensor3», «PMU tdie2», «GPU MTR Temp Sensor1», «gas gauge battery», «NAND CH0 temp»).
    public static func sensorKind(_ name: String) -> SensorKind {
        let n = name.lowercased()
        if n.contains("gpu") { return .gpu }
        if n.contains("pacc") || n.contains("eacc") || n.contains("tdie") || n.contains("soc mtr") || n.contains("cpu") {
            return .cpu
        }
        if n.contains("battery") || n.contains("gas gauge") { return .battery }
        if n.contains("nand") || n.contains("ssd") { return .storage }
        return .other
    }

    /// Codice di quattro lettere (es. «TC0P») come numero, come lo vuole il controllore SMC.
    public static func fourCC(_ text: String) -> UInt32 {
        var result: UInt32 = 0
        var count = 0
        for byte in text.utf8.prefix(4) {
            result = (result << 8) | UInt32(byte)
            count += 1
        }
        while count < 4 {
            result = (result << 8) | 0x20   // spazio
            count += 1
        }
        return result
    }

    public static func fourCCString(_ value: UInt32) -> String {
        let bytes: [UInt8] = [UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF),
                              UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Converte i byte letti dall'SMC nel numero che rappresentano, secondo il tipo dichiarato.
    /// nil se il tipo non è tra quelli noti o i byte non bastano.
    public static func smcValue(type: String, bytes: [UInt8]) -> Double? {
        switch type {
        case "sp78":   // virgola fissa con segno, 8 bit interi e 8 decimali (temperature Intel)
            guard bytes.count >= 2 else { return nil }
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(Int16(bitPattern: raw)) / 256
        case "fpe2":   // virgola fissa senza segno, 14 bit interi e 2 decimali (ventole Intel)
            guard bytes.count >= 2 else { return nil }
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(raw) / 4
        case "flt ":   // numero in virgola mobile a 32 bit (Mac recenti)
            guard bytes.count >= 4 else { return nil }
            let low = UInt32(bytes[0]) | (UInt32(bytes[1]) << 8)
            let high = (UInt32(bytes[2]) << 16) | (UInt32(bytes[3]) << 24)
            let value = Float(bitPattern: low | high)
            return value.isFinite ? Double(value) : nil
        case "ui8 ":
            guard bytes.count >= 1 else { return nil }
            return Double(bytes[0])
        case "ui16":
            guard bytes.count >= 2 else { return nil }
            return Double((UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
        case "ui32":
            guard bytes.count >= 4 else { return nil }
            let high = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16)
            let low = (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
            return Double(high | low)
        default:
            return nil
        }
    }
}
