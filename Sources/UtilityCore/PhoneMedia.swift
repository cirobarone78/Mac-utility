import Foundation

/// Un file (foto o video) sul rullino di un iPhone o iPad collegato al Mac.
public struct PhoneItem: Identifiable, Hashable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case photo = "Foto", video = "Video", screenshot = "Screenshot", other = "Altro"
    }
    /// Cartella + nome sul dispositivo (es. «102APPLE/IMG_2041.HEIC»): unico.
    public let id: String
    public let name: String
    public let bytes: Int64
    public let date: Date?
    public let kind: Kind

    public init(id: String, name: String, bytes: Int64, date: Date?) {
        self.id = id
        self.name = name
        self.bytes = bytes
        self.date = date
        self.kind = PhoneMedia.kind(of: name)
    }

    /// Nome senza estensione: unisce la foto e il video di una Live Photo (IMG_1.HEIC + IMG_1.MOV).
    public var stem: String { (id as NSString).deletingPathExtension.uppercased() }
}

public enum PhoneMedia {
    static let videoTypes: Set<String> = ["mov", "mp4", "m4v", "3gp", "avi"]
    static let photoTypes: Set<String> = ["heic", "heif", "jpg", "jpeg", "dng", "tif", "tiff", "gif", "webp", "raw"]

    public static func kind(of name: String) -> PhoneItem.Kind {
        let ext = (name as NSString).pathExtension.lowercased()
        if videoTypes.contains(ext) { return .video }
        // Gli screenshot di iPhone sono PNG; le foto della fotocamera mai.
        if ext == "png" { return .screenshot }
        if photoTypes.contains(ext) { return .photo }
        return .other
    }

    /// Aggiunge alla selezione l'altra metà delle Live Photo (foto + breve video con lo stesso nome),
    /// così non resta sul telefono mezza Live Photo.
    public static func withLivePhotoPartners(_ selected: Set<String>, in items: [PhoneItem]) -> Set<String> {
        let stems = Set(items.filter { selected.contains($0.id) }.map(\.stem))
        return selected.union(items.filter { stems.contains($0.stem) }.map(\.id))
    }

    /// Sottocartella «anno-mese» dove copiare il file (es. «2024-07»), o «Senza data».
    public static func folderName(for date: Date?, calendar: Calendar = .current) -> String {
        guard let date else { return "Senza data" }
        let c = calendar.dateComponents([.year, .month], from: date)
        guard let y = c.year, let m = c.month else { return "Senza data" }
        return String(format: "%04d-%02d", y, m)
    }

    /// true se la copia sul Mac è completa: esiste e ha esattamente la dimensione del file sul telefono.
    public static func isCompleteCopy(at url: URL, expectedBytes: Int64) -> Bool {
        guard expectedBytes > 0,
              let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber else { return false }
        return size.int64Value == expectedBytes
    }

    public struct Summary: Identifiable, Hashable, Sendable {
        public let kind: PhoneItem.Kind
        public let count: Int
        public let bytes: Int64
        public var id: String { kind.rawValue }
    }

    /// Riepilogo per tipo: numero di file e spazio occupato.
    public static func summary(_ items: [PhoneItem]) -> [Summary] {
        PhoneItem.Kind.allCases.compactMap { kind in
            let list = items.filter { $0.kind == kind }
            return list.isEmpty ? nil : Summary(kind: kind, count: list.count, bytes: list.reduce(0) { $0 + $1.bytes })
        }
    }
}
