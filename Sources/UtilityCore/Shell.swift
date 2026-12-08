#if os(macOS)
import Foundation

/// Esegue un programma di sistema e ne restituisce l'output (stdout + stderr).
///
/// OmniTools ha l'Accesso completo al disco e i programmi che avvia lo ereditano: per questo
/// ogni programma parte con un ambiente pulito (niente variabili ereditate che ne cambino il
/// comportamento) e con un tempo massimo, così un programma bloccato non blocca l'app.
public enum Shell {
    public struct Result: Sendable {
        public let output: String
        /// 0 = riuscito, -1 = non avviato, -2 = fermato perché ha superato il tempo massimo.
        public let status: Int32
        public var ok: Bool { status == 0 }
        public var timedOut: Bool { status == Shell.timeoutStatus }
    }

    /// Stato restituito quando il programma viene fermato per tempo scaduto.
    public static let timeoutStatus: Int32 = -2

    /// L'ambiente dato a ogni programma: solo questi valori, più quelli chiesti da chi chiama.
    static func cleanEnvironment(adding extra: [String: String] = [:]) -> [String: String] {
        let base = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": NSHomeDirectory(),
            "LANG": "en_US.UTF-8",
        ]
        return base.merging(extra) { _, new in new }
    }

    /// Scrivere sullo stdin di un programma già chiuso manderebbe SIGPIPE e chiuderebbe OmniTools:
    /// lo si ignora una volta sola (la scrittura fallisce con un errore, che gestiamo).
    private static let sigpipeIgnored: Bool = {
        _ = signal(SIGPIPE, SIG_IGN)
        return true
    }()

    /// Raccoglie l'output mentre arriva, da più thread.
    private final class OutputBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()

        func append(_ chunk: Data) {
            lock.lock()
            data.append(chunk)
            lock.unlock()
        }

        func snapshot() -> Data {
            lock.lock()
            defer { lock.unlock() }
            return data
        }
    }

    @discardableResult
    public static func run(_ path: String, _ args: [String], environment: [String: String] = [:],
                           input: Data? = nil, timeout: TimeInterval = 120) -> Result {
        _ = sigpipeIgnored

        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.environment = cleanEnvironment(adding: environment)

        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        let stdin: Pipe? = input == nil ? nil : Pipe()
        if let stdin {
            p.standardInput = stdin
        } else {
            // Niente tastiera: un programma che chiede qualcosa riceve subito «fine dei dati».
            p.standardInput = FileHandle.nullDevice
        }

        // L'output si legge mentre arriva: così un programma che scrive molto non si blocca
        // e, se va fermato, resta quello raccolto fino a quel momento.
        let buffer = OutputBuffer()
        let outputEnded = DispatchSemaphore(value: 0)
        let reader = pipe.fileHandleForReading
        reader.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                outputEnded.signal()
            } else {
                buffer.append(chunk)
            }
        }

        let finished = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in finished.signal() }

        do {
            try p.run()
        } catch {
            reader.readabilityHandler = nil
            return Result(output: "", status: -1)
        }

        if let stdin, let input {
            // Es. una password per hdiutil: passa solo dalla memoria al programma, mai su disco.
            // In un thread a parte: se il programma non legge, la scrittura non blocca l'attesa.
            let writer = stdin.fileHandleForWriting
            DispatchQueue.global(qos: .userInitiated).async {
                try? writer.write(contentsOf: input)
                try? writer.close()
            }
        }

        var timedOut = false
        if finished.wait(timeout: .now() + max(0.1, timeout)) == .timedOut {
            timedOut = true
            p.terminate()
            if finished.wait(timeout: .now() + 2) == .timedOut {
                kill(p.processIdentifier, SIGKILL)
                _ = finished.wait(timeout: .now() + 2)
            }
        }

        // Dopo la fine si aspetta ancora un attimo l'ultimo pezzo di output. Non all'infinito:
        // un processo figlio rimasto vivo potrebbe tenere aperto il canale.
        _ = outputEnded.wait(timeout: .now() + (timedOut ? 0.3 : 5))
        reader.readabilityHandler = nil

        let output = String(decoding: buffer.snapshot(), as: UTF8.self)
        if timedOut || p.isRunning {
            return Result(output: output, status: timeoutStatus)
        }
        return Result(output: output, status: p.terminationStatus)
    }
}
#endif
