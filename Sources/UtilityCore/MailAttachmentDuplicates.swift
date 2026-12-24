import Foundation

/// Un gruppo di allegati identici byte per byte. `items[0]` è la copia proposta da tenere.
public struct MailDuplicateGroup: Identifiable, Hashable, Sendable {
    /// L'impronta SHA-256 completa: stabile tra una scansione e l'altra.
    public let id: String
    public let bytesEach: Int64
    public let items: [MailAttachment]
    public var wasted: Int64 { bytesEach * Int64(max(0, items.count - 1)) }

    public init(id: String, bytesEach: Int64, items: [MailAttachment]) {
        self.id = id
        self.bytesEach = bytesEach
        self.items = items
    }
}

/// Trova gli allegati identici tra quelli già trovati dalla scansione: prima per dimensione,
/// poi per impronta campione e impronta completa (stesso metodo del modulo Duplicati).
/// I documenti-pacchetto non si confrontano (la loro dimensione è una stima); hard link e
/// cloni APFS non contano come doppioni (cestinarli non libera spazio).
public enum MailAttachmentDuplicates {
    /// Sotto questa dimensione non si cercano doppioni (loghi e firme ripetuti in ogni mail).
    public static let minBytes: Int64 = 100_000

    /// Le copie «Aperti da Mail» sono ridondanti per definizione: vanno nel Cestino per prime.
    static func sourcePriority(_ s: MailAttachment.Source) -> Int {
        switch s {
        case .mail: 0
        case .messages: 1
        case .mailDownloads: 2
        }
    }

    /// Ordine «si tiene prima»: dentro Mail, poi Messaggi, poi «Aperti da Mail»;
    /// a parità di origine la copia più vecchia (senza data in fondo); a parità di data il percorso.
    public static func keepOrder(_ a: MailAttachment, _ b: MailAttachment) -> Bool {
        let pa = sourcePriority(a.source), pb = sourcePriority(b.source)
        if pa != pb { return pa < pb }
        let da = a.date ?? .distantFuture, db = b.date ?? .distantFuture
        if da != db { return da < db }
        return a.url.path < b.url.path
    }

    public static func find(in items: [MailAttachment], minBytes: Int64 = MailAttachmentDuplicates.minBytes,
                            progress: (String) -> Void = { _ in },
                            isCancelled: () -> Bool = { false }) -> [MailDuplicateGroup] {
        let candidates = items.filter { !$0.isPackage && $0.bytes >= minBytes }
        var compared = 0
        var groups: [MailDuplicateGroup] = []
        for (size, sameSize) in Dictionary(grouping: candidates, by: \.bytes) where sameSize.count > 1 {
            if isCancelled() { return [] }
            // Hard link: lo stesso file con due nomi conta una volta sola (si tiene il preferito).
            var seenIDs = Set<String>()
            var distinct: [MailAttachment] = []
            for m in sameSize.sorted(by: keepOrder) {
                if let rid = (try? m.url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?
                    .fileResourceIdentifier.map({ "\($0)" }) {
                    if seenIDs.contains(rid) { continue }
                    seenIDs.insert(rid)
                }
                distinct.append(m)
            }
            guard distinct.count > 1 else { continue }
            compared += distinct.count
            progress(L("\(compared) allegati confrontati…"))
            let bySample = Dictionary(grouping: distinct, by: { DuplicateFinder.sampleHash($0.url, size: size) })
            for (sample, partial) in bySample where sample != nil && partial.count > 1 {
                if isCancelled() { return [] }
                let byHash = Dictionary(grouping: partial, by: { DuplicateFinder.hash($0.url, limit: nil) })
                for (fullHash, same) in byHash where same.count > 1 {
                    guard let h = fullHash else { continue }
                    // Cloni APFS: si riusa il filtro del modulo Duplicati passando da DiskItem.
                    // L'ordine «si tiene prima» fa sì che, tra due cloni, resti quello preferito.
                    let ordered = same.sorted(by: keepOrder)
                    let kept = Set(DuplicateFinder.dropClones(ordered.map {
                        DiskItem(url: $0.url, bytes: $0.bytes, isDirectory: false, modified: $0.date)
                    }).map(\.url))
                    let group = ordered.filter { kept.contains($0.url) }
                    guard group.count > 1 else { continue }
                    groups.append(MailDuplicateGroup(id: h, bytesEach: size, items: group))
                }
            }
        }
        if isCancelled() { return [] }
        return groups.sorted { $0.wasted != $1.wasted ? $0.wasted > $1.wasted : $0.id < $1.id }
    }
}
