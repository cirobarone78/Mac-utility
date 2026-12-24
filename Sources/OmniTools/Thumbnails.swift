import AppKit
import QuickLookThumbnailing

/// Miniature dei file generate da Quick Look (foto, video, PDF…), condivise dalle schermate.
enum Thumbnails {
    /// La miniatura del file, alla dimensione indicata (in punti, densità Retina); nil se non disponibile.
    static func load(_ url: URL, size: CGSize) async -> NSImage? {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: size,
                                                   scale: 2, representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
    }
}
