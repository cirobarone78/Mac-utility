#if os(macOS)
import Foundation
import CoreAudio
import CoreMediaIO

/// Stato di fotocamera e microfono in questo momento.
public struct MediaState: Equatable, Sendable {
    public var cameraOn = false
    public var micOn = false
    /// Identificativi (o PID) dei programmi che stanno usando il microfono (macOS 14.2 e successivi).
    public var micClients: [MediaClient] = []

    public init() {}
}

public struct MediaClient: Hashable, Sendable {
    public let pid: Int32
    public let bundleID: String?
}

/// Un evento registrato: «Zoom ha acceso la fotocamera alle 10:32».
public struct MediaEvent: Codable, Identifiable, Hashable, Sendable {
    public enum Device: String, Codable, Sendable {
        case camera = "Fotocamera", microphone = "Microfono"

        /// Titolo della notifica, con l'accordo giusto («Fotocamera accesa», «Microfono acceso»).
        public var turnedOnTitle: String {
            switch self {
            case .camera: L("Fotocamera accesa")
            case .microphone: L("Microfono acceso")
            }
        }

        /// Testo della notifica quando non si sa quale app sta usando il dispositivo.
        public var inUseText: String {
            switch self {
            case .camera: L("Un'app sta usando la fotocamera.")
            case .microphone: L("Un'app sta usando il microfono.")
            }
        }
    }
    public let date: Date
    public let device: Device
    public let on: Bool
    public let apps: [String]
    public var id: String { "\(date.timeIntervalSince1970)-\(device.rawValue)-\(on)" }

    public init(date: Date = Date(), device: Device, on: Bool, apps: [String]) {
        self.date = date
        self.device = device
        self.on = on
        self.apps = apps
    }
}

public enum MediaDevices {
    public static func state() -> MediaState {
        var s = MediaState()
        s.cameraOn = cameraRunning()
        if #available(macOS 14.2, *) {
            // Elenco preciso dei processi che registrano: evita i falsi allarmi delle cuffie
            // (es. AirPods) che risultano «in uso» anche quando suonano soltanto.
            s.micClients = micProcesses()
            s.micOn = !s.micClients.isEmpty
        } else {
            s.micOn = micRunning()
        }
        return s
    }

    // MARK: Fotocamera (CoreMediaIO)

    /// Indirizzo dell'elenco dei dispositivi video.
    static func cameraListAddress() -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    /// Indirizzo di «questo dispositivo video è in uso da qualche programma».
    static func cameraRunningAddress() -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeWildcard),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementWildcard))
    }

    /// Tutti i dispositivi video (fotocamere integrate, esterne, virtuali).
    static func cameraDevices() -> [CMIOObjectID] {
        var addr = cameraListAddress()
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == 0, size > 0 else { return [] }
        var devices = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &addr, 0, nil, size, &used, &devices) == 0 else { return [] }
        return Array(devices.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size))
    }

    static func cameraRunning() -> Bool {
        for device in cameraDevices() {
            var a = cameraRunningAddress()
            var running: UInt32 = 0
            let len = UInt32(MemoryLayout<UInt32>.size)
            var got: UInt32 = 0
            if CMIOObjectGetPropertyData(device, &a, 0, nil, len, &got, &running) == 0, running != 0 { return true }
        }
        return false
    }

    // MARK: Microfono (CoreAudio)

    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func objects(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var addr = address(selector)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var addr = address(selector, scope: scope)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    static func micRunning() -> Bool {
        for device in objects(kAudioHardwarePropertyDevices) {
            // Solo i dispositivi con canali di ingresso.
            var addr = address(kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput)
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { continue }
            if uint32(device, kAudioDevicePropertyDeviceIsRunningSomewhere) == 1 { return true }
        }
        return false
    }

    /// Chi sta registrando dal microfono (disponibile da macOS 14.2).
    static func micProcesses() -> [MediaClient] {
        guard #available(macOS 14.2, *) else { return [] }
        var out: [MediaClient] = []
        for process in objects(kAudioHardwarePropertyProcessObjectList) {
            guard uint32(process, kAudioProcessPropertyIsRunningInput) == 1 else { continue }
            var pidAddr = address(kAudioProcessPropertyPID)
            var pid: pid_t = 0
            var size = UInt32(MemoryLayout<pid_t>.size)
            AudioObjectGetPropertyData(process, &pidAddr, 0, nil, &size, &pid)
            var idAddr = address(kAudioProcessPropertyBundleID)
            var ref: Unmanaged<CFString>?
            var refSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            var bundle: String?
            if AudioObjectGetPropertyData(process, &idAddr, 0, nil, &refSize, &ref) == noErr, let ref {
                bundle = ref.takeRetainedValue() as String
            }
            out.append(MediaClient(pid: pid, bundleID: (bundle?.isEmpty ?? true) ? nil : bundle))
        }
        return out
    }
}

/// Sorveglia fotocamera e microfono senza controllare di continuo: chiede a macOS di essere avvisata
/// quando un dispositivo si accende o si spegne, o quando ne compare uno nuovo. A ogni avviso rilegge
/// lo stato completo e lo passa a `onChange`. Per sicurezza ricontrolla comunque ogni 30 secondi.
public final class MediaWatcher: @unchecked Sendable {
    /// Tutto il lavoro (avvisi di macOS, riletture, timer) passa da questa coda, uno alla volta.
    private let queue = DispatchQueue(label: "app.omnitools.media-watcher", qos: .utility)
    private let onChange: @Sendable (MediaState) -> Void
    private var started = false
    private var pending = false
    private var timer: DispatchSourceTimer?
    private var watchedCameras: Set<CMIOObjectID> = []
    private var watchedAudioDevices: Set<AudioObjectID> = []
    private var watchedAudioProcesses: Set<AudioObjectID> = []

    // Gli stessi blocchi per tutte le registrazioni: servono identici anche per toglierle.
    private lazy var cameraListener: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.somethingChanged()
    }
    private lazy var audioListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.somethingChanged()
    }

    /// `onChange` viene chiamata su una coda di servizio, non sul filo principale.
    public init(onChange: @escaping @Sendable (MediaState) -> Void) {
        self.onChange = onChange
    }

    deinit { timer?.cancel() }

    public func start() {
        queue.async { [self] in
            guard !started else { return }
            started = true
            // Dispositivi che compaiono o spariscono.
            var cameras = MediaDevices.cameraListAddress()
            _ = CMIOObjectAddPropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &cameras, queue, cameraListener)
            var devices = MediaDevices.address(kAudioHardwarePropertyDevices)
            _ = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &devices, queue, audioListener)
            if #available(macOS 14.2, *) {
                var processes = MediaDevices.address(kAudioHardwarePropertyProcessObjectList)
                _ = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &processes, queue, audioListener)
            }
            syncListeners()
            onChange(MediaDevices.state())

            // Controllo di sicurezza: se un avviso si perde, entro 30 secondi lo stato torna giusto.
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 30, repeating: 30, leeway: .seconds(3))
            t.setEventHandler { [weak self] in self?.refresh() }
            t.resume()
            timer = t
        }
    }

    public func stop() {
        queue.async { [self] in
            guard started else { return }
            started = false
            timer?.cancel()
            timer = nil
            var cameras = MediaDevices.cameraListAddress()
            _ = CMIOObjectRemovePropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &cameras, queue, cameraListener)
            var devices = MediaDevices.address(kAudioHardwarePropertyDevices)
            _ = AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &devices, queue, audioListener)
            if #available(macOS 14.2, *) {
                var processes = MediaDevices.address(kAudioHardwarePropertyProcessObjectList)
                _ = AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &processes, queue, audioListener)
                for p in watchedAudioProcesses {
                    var a = MediaDevices.address(kAudioProcessPropertyIsRunningInput)
                    _ = AudioObjectRemovePropertyListenerBlock(p, &a, queue, audioListener)
                }
            }
            for c in watchedCameras {
                var a = MediaDevices.cameraRunningAddress()
                _ = CMIOObjectRemovePropertyListenerBlock(c, &a, queue, cameraListener)
            }
            for d in watchedAudioDevices {
                var a = MediaDevices.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
                _ = AudioObjectRemovePropertyListenerBlock(d, &a, queue, audioListener)
            }
            watchedCameras = []
            watchedAudioDevices = []
            watchedAudioProcesses = []
        }
    }

    /// Chiamata (sulla coda) a ogni avviso di macOS. Gli avvisi arrivano spesso a raffica:
    /// si aspetta un attimo e si rilegge una volta sola.
    private func somethingChanged() {
        guard started, !pending else { return }
        pending = true
        queue.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self else { return }
            self.pending = false
            self.refresh()
        }
    }

    private func refresh() {
        guard started else { return }
        syncListeners()
        onChange(MediaDevices.state())
    }

    /// Si mette in ascolto sui dispositivi (e sui programmi che registrano) comparsi dall'ultima volta.
    private func syncListeners() {
        let cameras = Set(MediaDevices.cameraDevices())
        for c in cameras.subtracting(watchedCameras) {
            var a = MediaDevices.cameraRunningAddress()
            _ = CMIOObjectAddPropertyListenerBlock(c, &a, queue, cameraListener)
        }
        watchedCameras = cameras   // quelli spariti si dimenticano: macOS ha già tolto l'ascolto

        let devices = Set(MediaDevices.objects(kAudioHardwarePropertyDevices))
        for d in devices.subtracting(watchedAudioDevices) {
            var a = MediaDevices.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
            _ = AudioObjectAddPropertyListenerBlock(d, &a, queue, audioListener)
        }
        watchedAudioDevices = devices

        if #available(macOS 14.2, *) {
            // Così ci si accorge anche di una seconda app che comincia a registrare a microfono già acceso.
            let processes = Set(MediaDevices.objects(kAudioHardwarePropertyProcessObjectList))
            for p in processes.subtracting(watchedAudioProcesses) {
                var a = MediaDevices.address(kAudioProcessPropertyIsRunningInput)
                _ = AudioObjectAddPropertyListenerBlock(p, &a, queue, audioListener)
            }
            watchedAudioProcesses = processes
        }
    }
}

/// Registro degli eventi: ~/Library/Application Support/OmniTools/fotocamera-microfono.json
public enum MediaLog {
    static var url: URL {
        SafetyPolicy.defaultFileURL.deletingLastPathComponent().appendingPathComponent("fotocamera-microfono.json")
    }

    public static func load() -> [MediaEvent] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return (try? d.decode([MediaEvent].self, from: data)) ?? []
    }

    public static func append(_ e: MediaEvent) {
        var list = load()
        list.insert(e, at: 0)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? enc.encode(Array(list.prefix(500))).write(to: url, options: .atomic)
    }

    public static func clear() { try? FileManager.default.removeItem(at: url) }
}
#endif
