import Foundation
import Photos
import AVFoundation

/// Dimensioni degli elementi di Foto, solo con API documentate: esatte per i video il cui file
/// è sul dispositivo, stimate da risoluzione e durata per tutto il resto.
enum AssetSizer {
    /// Dimensione esatta di un video, senza mai scaricare da iCloud. `nil` (= resta la stima) se:
    /// - il video è solo su iCloud, o sul telefono c'è soltanto una versione ridotta;
    /// - è stato modificato: iOS conserva anche l'originale, e il file corrente direbbe meno del vero;
    /// - iOS lo ricompone al volo (rallentatore: AVComposition, nessun file unico da misurare).
    static func exactVideoBytes(_ asset: PHAsset) async -> Int64? {
        guard asset.mediaType == .video, !asset.hasAdjustments, !Task.isCancelled else { return nil }
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = false
        options.version = .current
        // Con .automatic, senza rete, potrebbe arrivare la copia a bassa qualità.
        options.deliveryMode = .highQualityFormat
        return await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, info in
                // Il file si legge qui dentro: il permesso di accesso dura quanto l'AVURLAsset.
                let inCloud = (info?[PHImageResultIsInCloudKey] as? NSNumber)?.boolValue ?? false
                let degraded = (info?[PHImageResultIsDegradedKey] as? NSNumber)?.boolValue ?? false
                guard !inCloud, !degraded, let url = (avAsset as? AVURLAsset)?.url, url.isFileURL,
                      let values = try? url.resourceValues(forKeys: [.totalFileSizeKey, .fileSizeKey]),
                      let bytes = values.totalFileSize ?? values.fileSize, bytes > 0 else {
                    once.resume(nil)
                    return
                }
                once.resume(Int64(bytes))
            }
        }
    }

    /// Stima prudente: video HEVC ~ 0,12 bit per pixel per fotogramma a 30 fps; foto HEIC ~ 0,25 byte per pixel.
    static func estimatedBytes(_ asset: PHAsset) -> Int64 {
        let pixels = Double(asset.pixelWidth) * Double(asset.pixelHeight)
        guard pixels > 0 else { return 0 }
        if asset.mediaType == .video {
            return Int64(pixels * 30 * 0.12 / 8 * max(asset.duration, 1))
        }
        return Int64(pixels * 0.25)
    }
}

/// Riprende l'attesa una volta sola, anche se PhotoKit richiamasse più volte o da thread diversi.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Int64?, Never>?

    init(_ continuation: CheckedContinuation<Int64?, Never>) { self.continuation = continuation }

    func resume(_ value: Int64?) {
        lock.lock()
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(returning: value)
    }
}
