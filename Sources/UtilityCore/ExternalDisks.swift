import Foundation

// «Dischi esterni»: elenco dei dischi collegati al Mac (USB, Thunderbolt, schede SD, rete),
// con salute e avvisi detti in parole semplici.
//
// Questo modulo LEGGE soltanto: non formatta, non ripara, non partiziona, non cancella e non scrive
// nulla sui dischi. L'unica azione con effetti è l'espulsione, chiesta dall'utente; il controllo del
// disco (`diskutil verifyVolume`) è in sola lettura.
//
// Tipi, lettura dei plist, classificazione e avvisi sono puri (solo Foundation, valgono anche su iOS);
// la raccolta dal sistema è più in basso, solo per macOS.

// MARK: - Tipi

/// Il formato (file system) di un disco.
public enum DiskFileSystem: Equatable, Sendable {
    case apfs, hfs, exfat, fat32, fat16, ntfs, network
    case other(String)

    public var label: String {
        switch self {
        case .apfs: "APFS"
        case .hfs: "Mac (HFS+)"
        case .exfat: "exFAT"
        case .fat32: "FAT32"
        case .fat16: "FAT16"
        case .ntfs: L("NTFS (solo lettura su Mac)")
        case .network: L("Volume di rete")
        case .other(let raw): raw == "?" || raw.isEmpty ? L("Non indicato") : raw
        }
    }
}

/// Come è collegato il disco.
public enum DiskBus: Equatable, Sendable {
    case usb, thunderbolt, sdCard, diskImage, network
    case other(String)

    public var label: String {
        switch self {
        case .usb: "USB"
        case .thunderbolt: "Thunderbolt"
        case .sdCard: L("Scheda SD")
        case .diskImage: L("Immagine disco")
        case .network: L("Rete")
        case .other(let raw): raw == "?" || raw.isEmpty ? L("Non indicato") : raw
        }
    }
}

/// Il controllo di salute interno del disco (SMART), come lo riporta il sistema.
public enum SmartStatus: Equatable, Sendable {
    case verified, failing, notSupported, unknown
}

/// Un disco (volume) esterno, montato oppure solo collegato.
public struct ExternalVolume: Identifiable, Equatable, Sendable {
    /// Il punto di montaggio se montato, altrimenti l'identificativo del dispositivo.
    public var id: String
    public var name: String
    /// nil = collegato ma non montato.
    public var mountPoint: String?
    /// Es. "disk4s1".
    public var deviceID: String?
    /// Es. "disk4" (il disco fisico che contiene il volume).
    public var wholeDiskID: String?
    public var totalBytes: Int64?
    public var freeBytes: Int64?
    public var fileSystem: DiskFileSystem
    public var bus: DiskBus
    public var isEjectable: Bool
    public var isRemovable: Bool
    public var isEncrypted: Bool
    public var isReadOnly: Bool
    public var isNetwork: Bool
    public var isTimeMachine: Bool
    public var smart: SmartStatus

    public init(id: String, name: String, mountPoint: String? = nil, deviceID: String? = nil,
                wholeDiskID: String? = nil, totalBytes: Int64? = nil, freeBytes: Int64? = nil,
                fileSystem: DiskFileSystem = .other("?"), bus: DiskBus = .other("?"),
                isEjectable: Bool = false, isRemovable: Bool = false, isEncrypted: Bool = false,
                isReadOnly: Bool = false, isNetwork: Bool = false, isTimeMachine: Bool = false,
                smart: SmartStatus = .unknown) {
        self.id = id
        self.name = name
        self.mountPoint = mountPoint
        self.deviceID = deviceID
        self.wholeDiskID = wholeDiskID
        self.totalBytes = totalBytes
        self.freeBytes = freeBytes
        self.fileSystem = fileSystem
        self.bus = bus
        self.isEjectable = isEjectable
        self.isRemovable = isRemovable
        self.isEncrypted = isEncrypted
        self.isReadOnly = isReadOnly
        self.isNetwork = isNetwork
        self.isTimeMachine = isTimeMachine
        self.smart = smart
    }
}

/// Un avviso su un disco, in parole semplici.
public struct DiskWarning: Identifiable, Equatable, Sendable {
    public enum Level: Int, Comparable, Sendable {
        case info, warning, critical
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    /// Stabile per tipo di avviso ("full", "fat32", "ntfs", "smart", "tm", "crypt", "eject").
    public let id: String
    public let level: Level
    public let title: String
    public let detail: String

    public init(id: String, level: Level, title: String, detail: String) {
        self.id = id
        self.level = level
        self.title = title
        self.detail = detail
    }
}

// MARK: - Lettura dei dati di diskutil, tmutil e lsof

/// I campi di `diskutil info -plist`, così come arrivano (grezzi).
public struct DiskutilInfo: Equatable, Sendable {
    public var volumeName: String?
    public var mountPoint: String?
    public var deviceIdentifier: String?
    public var parentWholeDisk: String?
    public var busProtocol: String?
    public var smartStatus: String?
    public var filesystemType: String?
    public var filesystemName: String?
    public var totalSize: Int64?
    /// FreeSpace.
    public var freeSpace: Int64?
    /// APFSContainerFree.
    public var containerFree: Int64?
    /// Ejectable.
    public var ejectable: Bool
    /// Removable oppure RemovableMedia.
    public var removableMedia: Bool
    /// Internal.
    public var internalDisk: Bool
    /// Encrypted, Encryption oppure FileVault.
    public var encrypted: Bool
    /// WritableVolume (se manca: true).
    public var writableVolume: Bool
    public var wholeDisk: Bool

    public init(volumeName: String? = nil, mountPoint: String? = nil, deviceIdentifier: String? = nil,
                parentWholeDisk: String? = nil, busProtocol: String? = nil, smartStatus: String? = nil,
                filesystemType: String? = nil, filesystemName: String? = nil, totalSize: Int64? = nil,
                freeSpace: Int64? = nil, containerFree: Int64? = nil, ejectable: Bool = false,
                removableMedia: Bool = false, internalDisk: Bool = false, encrypted: Bool = false,
                writableVolume: Bool = true, wholeDisk: Bool = false) {
        self.volumeName = volumeName
        self.mountPoint = mountPoint
        self.deviceIdentifier = deviceIdentifier
        self.parentWholeDisk = parentWholeDisk
        self.busProtocol = busProtocol
        self.smartStatus = smartStatus
        self.filesystemType = filesystemType
        self.filesystemName = filesystemName
        self.totalSize = totalSize
        self.freeSpace = freeSpace
        self.containerFree = containerFree
        self.ejectable = ejectable
        self.removableMedia = removableMedia
        self.internalDisk = internalDisk
        self.encrypted = encrypted
        self.writableVolume = writableVolume
        self.wholeDisk = wholeDisk
    }
}

/// Una voce di `diskutil list -plist external` (partizione o volume APFS).
public struct ExternalListEntry: Equatable, Sendable {
    public var deviceID: String
    public var volumeName: String?
    public var mountPoint: String?
    public var sizeBytes: Int64
    public var content: String?

    public init(deviceID: String, volumeName: String? = nil, mountPoint: String? = nil,
                sizeBytes: Int64 = 0, content: String? = nil) {
        self.deviceID = deviceID
        self.volumeName = volumeName
        self.mountPoint = mountPoint
        self.sizeBytes = sizeBytes
        self.content = content
    }
}

public enum DiskutilParse {
    /// Parti di un disco che non sono «dischi» per l'utente: la partizione di avvio EFI, i contenitori
    /// APFS (il loro contenuto compare come volumi APFS a parte) e le partizioni di servizio di Apple.
    static let hiddenContents: Set<String> = [
        "efi", "apple_apfs", "apple_apfs_isc", "apple_apfs_recovery", "apple_boot",
        "apple_kernelcoredump", "apple_partition_map", "apple_free",
    ]

    /// Volumi APFS di servizio di un disco di avvio esterno: non montati per scelta del sistema.
    static let serviceVolumeNames: Set<String> = ["preboot", "recovery", "vm", "update", "xart", "hardware", "iscpreboot"]

    /// Da `diskutil info -plist <mountPoint|diskX>`: nil se il plist non si legge.
    public static func info(_ data: Data) -> DiskutilInfo? {
        guard let dict = dictionary(data) else { return nil }
        var i = DiskutilInfo()
        i.volumeName = string(dict, "VolumeName")
        i.mountPoint = string(dict, "MountPoint")
        i.deviceIdentifier = string(dict, "DeviceIdentifier")
        i.parentWholeDisk = string(dict, "ParentWholeDisk")
        i.busProtocol = string(dict, "BusProtocol")
        i.smartStatus = string(dict, "SMARTStatus")
        i.filesystemType = string(dict, "FilesystemType")
        i.filesystemName = string(dict, "FilesystemName")
        i.totalSize = int64(dict, "TotalSize") ?? int64(dict, "Size")
        i.freeSpace = int64(dict, "FreeSpace")
        i.containerFree = int64(dict, "APFSContainerFree")
        i.ejectable = bool(dict, "Ejectable") ?? false
        i.removableMedia = (bool(dict, "Removable") ?? false) || (bool(dict, "RemovableMedia") ?? false)
        i.internalDisk = bool(dict, "Internal") ?? false
        i.encrypted = (bool(dict, "Encrypted") ?? false) || (bool(dict, "Encryption") ?? false)
            || (bool(dict, "FileVault") ?? false)
        i.writableVolume = bool(dict, "WritableVolume") ?? true
        i.wholeDisk = bool(dict, "WholeDisk") ?? false
        return i
    }

    /// Da `diskutil list -plist external`: partizioni e volumi APFS in un solo elenco,
    /// senza le parti di servizio (EFI, contenitori APFS…).
    public static func externalList(_ data: Data) -> [ExternalListEntry] {
        guard let dict = dictionary(data),
              let disks = dict["AllDisksAndPartitions"] as? [[String: Any]] else { return [] }
        var result: [ExternalListEntry] = []
        for disk in disks {
            let partitions = (disk["Partitions"] as? [[String: Any]]) ?? []
            let apfsVolumes = (disk["APFSVolumes"] as? [[String: Any]]) ?? []
            // Un disco senza partizioni (es. una chiavetta formattata «intera») conta come voce a sé.
            let items = partitions.isEmpty && apfsVolumes.isEmpty ? [disk] : partitions + apfsVolumes
            for item in items {
                guard let parsed = listEntry(item) else { continue }
                if let content = parsed.content, hiddenContents.contains(content.lowercased()) { continue }
                if parsed.mountPoint == nil, let name = parsed.volumeName,
                   serviceVolumeNames.contains(name.lowercased()) { continue }
                result.append(parsed)
            }
        }
        return result
    }

    /// Da `tmutil destinationinfo` (testo): nome e punto di montaggio di ogni disco di Time Machine.
    public static func timeMachineDestinations(_ text: String) -> [(name: String, mountPoint: String?)] {
        var result: [(name: String, mountPoint: String?)] = []
        var name: String?
        var mount: String?
        func flush() {
            if let n = name { result.append((name: n, mountPoint: mount)) }
            name = nil
            mount = nil
        }
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("====") || line.hasPrefix("----") || line.hasPrefix(">>>") {
                flush()
                continue
            }
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespaces)
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            if key == "Name" {
                if name != nil { flush() }   // nuova destinazione senza separatore
                name = value
            } else if key == "Mount Point" {
                mount = value.isEmpty ? nil : value
            }
        }
        flush()
        return result
    }

    /// Da `lsof +f -- <mountPoint>`: i nomi dei programmi (colonna COMMAND), senza ripetizioni,
    /// nell'ordine in cui compaiono, al massimo 5.
    public static func lsofProcessNames(_ text: String) -> [String] {
        var names: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            // Intestazione e avvisi di lsof stesso non sono programmi.
            if line.isEmpty || line.hasPrefix("COMMAND") || line.hasPrefix("lsof:") { continue }
            guard let first = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).first else { continue }
            // lsof scrive gli spazi nei nomi come «\x20».
            let name = String(first).replacingOccurrences(of: "\\x20", with: " ")
            if !names.contains(name) { names.append(name) }
            if names.count == 5 { break }
        }
        return names
    }

    // MARK: Aiuti

    /// Il plist come dizionario. Accetta anche testo prima o dopo il plist (avvisi di diskutil).
    static func dictionary(_ data: Data) -> [String: Any]? {
        if let d = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] {
            return d
        }
        let text = String(decoding: data, as: UTF8.self)
        guard let start = text.range(of: "<?xml") ?? text.range(of: "<plist"),
              let end = text.range(of: "</plist>", options: .backwards),
              start.lowerBound < end.upperBound else { return nil }
        let trimmed = Data(text[start.lowerBound..<end.upperBound].utf8)
        return (try? PropertyListSerialization.propertyList(from: trimmed, options: [], format: nil)) as? [String: Any]
    }

    static func listEntry(_ d: [String: Any]) -> ExternalListEntry? {
        guard let id = string(d, "DeviceIdentifier") else { return nil }
        return ExternalListEntry(deviceID: id, volumeName: string(d, "VolumeName"), mountPoint: string(d, "MountPoint"),
                                 sizeBytes: int64(d, "Size") ?? 0, content: string(d, "Content"))
    }

    /// Stringa non vuota.
    static func string(_ d: [String: Any], _ key: String) -> String? {
        guard let s = d[key] as? String, !s.isEmpty else { return nil }
        return s
    }

    static func int64(_ d: [String: Any], _ key: String) -> Int64? {
        guard let v = d[key] else { return nil }
        if let n = v as? NSNumber { return n.int64Value }
        if let i = v as? Int { return Int64(i) }
        if let i = v as? Int64 { return i }
        return nil
    }

    static func bool(_ d: [String: Any], _ key: String) -> Bool? {
        guard let v = d[key] else { return nil }
        if let b = v as? Bool { return b }
        if let n = v as? NSNumber { return n.boolValue }
        return nil
    }
}

// MARK: - Classificazione

public enum DiskClassify {
    public static func fileSystem(type: String?, name: String?) -> DiskFileSystem {
        let t = (type ?? "").lowercased()
        switch t {
        case "apfs": return .apfs
        case "hfs": return .hfs
        case "exfat": return .exfat
        case "ntfs": return .ntfs
        case "msdos":
            let n = (name ?? "").lowercased()
            if n.contains("32") { return .fat32 }
            if n.contains("16") { return .fat16 }
            return .fat32
        case "smbfs", "afpfs", "nfs", "webdav", "cifs": return .network
        default:
            if t.hasPrefix("ufsd") { return .ntfs }   // driver NTFS di terze parti
            return .other(name ?? type ?? "?")
        }
    }

    public static func bus(_ raw: String?) -> DiskBus {
        guard let raw else { return .other("?") }
        switch raw.lowercased() {
        case "usb": return .usb
        case "thunderbolt": return .thunderbolt
        case "secure digital": return .sdCard
        case "disk image": return .diskImage
        default: return .other(raw)
        }
    }

    public static func smart(_ raw: String?) -> SmartStatus {
        guard let raw else { return .unknown }
        if raw == "Verified" { return .verified }
        if raw.hasPrefix("Fail") { return .failing }
        if raw == "Not Supported" { return .notSupported }
        return .unknown
    }

    public static func volume(from info: DiskutilInfo, timeMachineMounts: Set<String>,
                              smartOfWholeDisk: SmartStatus?) -> ExternalVolume {
        let fs = fileSystem(type: info.filesystemType, name: info.filesystemName)
        let own = smart(info.smartStatus)
        let name = info.volumeName ?? L("Disco senza nome")
        let id = info.mountPoint ?? info.deviceIdentifier ?? name
        return ExternalVolume(
            id: id, name: name, mountPoint: info.mountPoint, deviceID: info.deviceIdentifier,
            wholeDiskID: info.parentWholeDisk, totalBytes: info.totalSize,
            freeBytes: info.containerFree ?? info.freeSpace,
            fileSystem: fs, bus: bus(info.busProtocol),
            isEjectable: info.ejectable, isRemovable: info.removableMedia, isEncrypted: info.encrypted,
            isReadOnly: !info.writableVolume, isNetwork: fs == .network,
            isTimeMachine: info.mountPoint.map { timeMachineMounts.contains($0) } ?? false,
            smart: own != .unknown ? own : (smartOfWholeDisk ?? .unknown))
    }
}

// MARK: - Avvisi

public enum DiskAdvice {
    /// Gli avvisi per un disco, dal più grave al meno grave.
    public static func warnings(for v: ExternalVolume) -> [DiskWarning] {
        var list: [DiskWarning] = []

        if let total = v.totalBytes, total > 0, let free = v.freeBytes {
            let share = Double(max(0, free)) / Double(total)
            let detail = L("Restano \(Bytes.format(free)). Un disco pieno può rallentare o dare errori di copia: sposta o elimina qualcosa.")
            if share < 0.05 {
                list.append(DiskWarning(id: "full", level: .critical, title: L("Il disco è quasi pieno"), detail: detail))
            } else if share < 0.10 {
                list.append(DiskWarning(id: "full", level: .warning, title: L("Il disco è quasi pieno"), detail: detail))
            }
        }
        if v.fileSystem == .fat32 {
            list.append(DiskWarning(
                id: "fat32", level: .info, title: L("Questo disco non accetta file sopra i 4 GB"),
                detail: L("È formattato FAT32, un formato vecchio ma compatibile con tutto. Un video lungo o un file più grande di 4 GB non ci entra: non è un guasto.")))
        }
        if v.fileSystem == .ntfs {
            list.append(DiskWarning(
                id: "ntfs", level: .info, title: L("Puoi solo leggere questo disco"),
                detail: L("È formattato NTFS (il formato di Windows): il Mac lo legge ma non ci scrive. Per copiarci sopra dei file serve un disco in formato exFAT (va bene anche per Windows) o APFS (il formato dei Mac).")))
        }
        if v.smart == .failing {
            let t = smartText(.failing)
            list.append(DiskWarning(id: "smart", level: .critical, title: t.title, detail: t.detail))
        }
        if v.isTimeMachine {
            list.append(DiskWarning(
                id: "tm", level: .info, title: L("È il disco dei backup di Time Machine"),
                detail: L("OmniTools non tocca mai questo disco. Tienilo collegato spesso, così i backup restano aggiornati.")))
        }
        if !v.isEncrypted && !v.isNetwork && v.mountPoint != nil {
            list.append(DiskWarning(
                id: "crypt", level: .info, title: L("Il disco non è cifrato"),
                detail: L("Se lo perdi, chiunque può leggerne i file. Per i dati dei pazienti valuta un disco cifrato (tasto destro sul disco nel Finder › Codifica…).")))
        }
        list.append(DiskWarning(
            id: "eject", level: .info, title: L("Non scollegarlo senza espellerlo"),
            detail: L("Staccare il cavo mentre il Mac sta scrivendo può rovinare i file. Usa prima «Espelli in sicurezza» qui sotto o il simbolo ⏏ del Finder.")))

        // Dal più grave; a parità di gravità resta l'ordine sopra (l'avviso sull'espulsione per ultimo).
        return list.enumerated()
            .sorted { a, b in a.element.level != b.element.level ? a.element.level > b.element.level : a.offset < b.offset }
            .map(\.element)
    }

    public static func smartText(_ s: SmartStatus) -> (title: String, detail: String) {
        switch s {
        case .verified:
            return (L("Il disco si dichiara in buona salute"),
                    L("Il controllo interno del disco (SMART) non segnala problemi. Non è una garanzia assoluta: i backup servono comunque."))
        case .notSupported:
            return (L("Salute non leggibile"),
                    L("Il contenitore USB di questo disco non lascia passare i dati di salute (SMART): è normalissimo per i dischi esterni, non è un difetto."))
        case .failing:
            return (L("Il disco sta per guastarsi"),
                    L("Il controllo interno del disco (SMART) segnala un guasto imminente. Copia subito i file importanti su un altro disco e non fidarti più di questo."))
        case .unknown:
            return (L("Salute sconosciuta"), L("Il sistema non ha fornito informazioni sulla salute di questo disco."))
        }
    }
}

// MARK: - Raccolta dal sistema (solo macOS)

#if os(macOS)
public enum ExternalDiskCollector {
    /// Premessa dell'esito quando il controllo del disco non è arrivato alla fine (tempo scaduto o
    /// programma non partito): non è un problema del disco.
    public static let verifyIncompleteNote =
        L("Il controllo non è arrivato alla fine (il disco non ha risposto in tempo o il controllo non è partito): non vuol dire che il disco sia guasto. Riprova più tardi.")

    /// Lento (diskutil può svegliare un disco addormentato): MAI dal thread principale.
    public static func collect() -> [ExternalVolume] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsInternalKey, .volumeIsLocalKey, .volumeIsEjectableKey,
                                      .volumeIsRemovableKey, .volumeIsReadOnlyKey, .volumeTotalCapacityKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                          options: [.skipHiddenVolumes]) ?? []

        // Dischi di Time Machine (per riconoscerli e non toccarli).
        var timeMachineMounts = Set<String>()
        let tm = Shell.run("/usr/bin/tmutil", ["destinationinfo"], timeout: 10)
        if !tm.timedOut {
            for d in DiskutilParse.timeMachineDestinations(tm.output) {
                if let m = d.mountPoint { timeMachineMounts.insert(m) }
            }
        }

        var volumes: [ExternalVolume] = []
        var smartCache: [String: SmartStatus] = [:]

        for url in urls {
            let path = url.standardizedFileURL.path
            if path == "/" { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.volumeIsInternal == true { continue }
            // Se il sistema non dice se è interno, si tengono solo i volumi in /Volumes.
            if values?.volumeIsInternal == nil && !path.hasPrefix("/Volumes/") { continue }

            let usage = SpaceScanner.volumeUsage(of: url)
            let usageTotal = usage?.total
            let usageFree = usage.map { $0.total - $0.used }
            let fallbackName = values?.volumeName ?? url.lastPathComponent

            // Volumi di rete: niente diskutil (non sono dischi di questo Mac).
            if values?.volumeIsLocal == false {
                volumes.append(ExternalVolume(
                    id: path, name: fallbackName, mountPoint: path,
                    totalBytes: usageTotal ?? (values?.volumeTotalCapacity).map { Int64($0) },
                    freeBytes: usageFree, fileSystem: .network, bus: .network,
                    isEjectable: values?.volumeIsEjectable ?? false,
                    isRemovable: values?.volumeIsRemovable ?? false,
                    isReadOnly: values?.volumeIsReadOnly ?? false, isNetwork: true,
                    isTimeMachine: timeMachineMounts.contains(path)))
                continue
            }

            let r = Shell.run("/usr/sbin/diskutil", ["info", "-plist", path], timeout: 20)
            guard r.ok, let info = DiskutilParse.info(Data(r.output.utf8)) else {
                // diskutil non ha risposto: voce minima con quello che sa il Finder.
                volumes.append(ExternalVolume(
                    id: path, name: fallbackName, mountPoint: path,
                    totalBytes: usageTotal ?? (values?.volumeTotalCapacity).map { Int64($0) },
                    freeBytes: usageFree,
                    isEjectable: values?.volumeIsEjectable ?? false,
                    isRemovable: values?.volumeIsRemovable ?? false,
                    isReadOnly: values?.volumeIsReadOnly ?? false,
                    isTimeMachine: timeMachineMounts.contains(path)))
                continue
            }

            // Salute del disco fisico, chiesta una volta sola per disco.
            var wholeSmart: SmartStatus?
            if DiskClassify.smart(info.smartStatus) == .unknown, let whole = info.parentWholeDisk {
                if let cached = smartCache[whole] {
                    wholeSmart = cached
                } else {
                    let w = Shell.run("/usr/sbin/diskutil", ["info", "-plist", whole], timeout: 20)
                    let status = w.ok ? DiskClassify.smart(DiskutilParse.info(Data(w.output.utf8))?.smartStatus) : .unknown
                    smartCache[whole] = status
                    wholeSmart = status
                }
            }

            var v = DiskClassify.volume(from: info, timeMachineMounts: timeMachineMounts, smartOfWholeDisk: wholeSmart)
            v.id = path
            v.mountPoint = path
            if info.volumeName == nil { v.name = fallbackName }
            v.isTimeMachine = timeMachineMounts.contains(path)
            v.isEjectable = info.ejectable || (values?.volumeIsEjectable ?? false)
            v.isRemovable = info.removableMedia || (values?.volumeIsRemovable ?? false)
            if values?.volumeIsReadOnly == true { v.isReadOnly = true }
            if let total = usageTotal, total > 0 {
                v.totalBytes = total
                v.freeBytes = usageFree
            }
            volumes.append(v)
        }

        // Dischi collegati ma non montati. Se diskutil non risponde in tempo, si salta: l'elenco
        // dei dischi montati vale comunque.
        let list = Shell.run("/usr/sbin/diskutil", ["list", "-plist", "external"], timeout: 20)
        if list.ok {
            let known = Set(volumes.compactMap(\.deviceID))
            for e in DiskutilParse.externalList(Data(list.output.utf8))
            where e.mountPoint == nil && !known.contains(e.deviceID) {
                volumes.append(ExternalVolume(id: e.deviceID, name: e.volumeName ?? e.deviceID, deviceID: e.deviceID,
                                              totalBytes: e.sizeBytes > 0 ? e.sizeBytes : nil))
            }
        }

        return volumes.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Controllo della struttura del disco in sola lettura (`diskutil verifyVolume`): non ripara nulla.
    public static func verify(mountPoint: String) -> (ok: Bool, output: String) {
        let r = Shell.run("/usr/sbin/diskutil", ["verifyVolume", mountPoint], timeout: 1800)
        if r.timedOut || r.status == -1 {
            return (false, verifyIncompleteNote + (r.output.isEmpty ? "" : "\n\n" + r.output))
        }
        return (r.ok, r.output)
    }

    /// I programmi che tengono aperti file sul disco (al massimo 5).
    public static func blockingProcesses(mountPoint: String) -> [String] {
        let r = Shell.run("/usr/sbin/lsof", ["+f", "--", mountPoint], timeout: 10)
        return DiskutilParse.lsofProcessNames(r.output)
    }

    /// true se Time Machine sta facendo un backup adesso.
    public static func timeMachineRunning() -> Bool {
        let r = Shell.run("/usr/bin/tmutil", ["status"], timeout: 10)
        return r.output.contains("Running = 1")
    }

    /// Velocità di lettura indicativa in MB/s, leggendo i file più grandi vicini alla radice del disco.
    /// nil se sul disco ci sono meno di 8 MB da leggere (la misura non direbbe niente).
    /// Solo lettura: non crea né modifica file.
    public static func readSpeed(root: URL, maxBytes: Int64 = 64_000_000, deadline: TimeInterval = 15) -> Double? {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                    options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                    errorHandler: { _, _ in true }) else { return nil }
        // Elenco dei file fino a due livelli di profondità, con un tetto di tempo e di quantità.
        var files: [(url: URL, size: Int64)] = []
        let listingStart = Date()
        var seen = 0
        while let item = e.nextObject() as? URL {
            seen += 1
            if seen > 20_000 || Date().timeIntervalSince(listingStart) > 5 { break }
            let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if values?.isRegularFile == true {
                if let size = values?.fileSize, size > 0 { files.append((url: item, size: Int64(size))) }
            } else if e.level >= 2 {
                e.skipDescendants()
            }
        }
        files.sort { $0.size > $1.size }

        let chunk = 4 * 1024 * 1024
        var total: Int64 = 0
        let start = Date()
        outer: for file in files {
            guard let handle = try? FileHandle(forReadingFrom: file.url) else { continue }
            defer { try? handle.close() }
            while true {
                guard let data = try? handle.read(upToCount: chunk), !data.isEmpty else { break }
                total += Int64(data.count)
                if total >= maxBytes || Date().timeIntervalSince(start) >= deadline { break outer }
            }
        }
        let elapsed = Date().timeIntervalSince(start)
        guard total >= 8_000_000, elapsed > 0 else { return nil }
        return Double(total) / 1_000_000 / elapsed
    }
}
#endif
