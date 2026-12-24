import Contacts
import Foundation
import UIKit
import UtilityCore

/// Copie di sicurezza dei contatti in formato vCard, sul dispositivo.
/// iOS non ha un cestino per i contatti: questa è l'unica rete di sicurezza, quindi ogni copia viene
/// riletta e controllata prima di toccare la rubrica. Le note non ci sono: iOS non le dà alle app.
/// Tutto sincrono: chiamare fuori dal thread principale.
enum ContactsBackup {
    enum Failure: LocalizedError {
        case unreadable, incomplete, empty

        var errorDescription: String? {
            switch self {
            case .unreadable: L("Non riesco a preparare la copia di sicurezza di uno dei contatti.")
            case .incomplete: L("La copia di sicurezza appena scritta non è completa.")
            case .empty: L("La copia non contiene contatti.")
            }
        }
    }

    /// Cartella privata dell'app (Application Support/ContattiBackup): rientra nel backup di iPhone.
    static var folder: URL {
        URL.applicationSupportDirectory.appending(path: "ContattiBackup", directoryHint: .isDirectory)
    }

    /// Scrive la copia, la rilegge e la confronta con l'originale. Se qualcosa non torna la cancella e
    /// lancia un errore: chi chiama non deve toccare la rubrica.
    /// I contatti vanno letti con `ContactsMerger.fullKeys`.
    @discardableResult
    static func save(_ contacts: [CNContact], label: String) throws -> URL {
        guard !contacts.isEmpty else { throw Failure.empty }
        // Un contatto alla volta: solo così si sa dove mettere ogni foto.
        let text = try contacts.map(vCard).joined()

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = freeURL(label: label)
        do {
            try Data(text.utf8).write(to: url, options: [.atomic, .completeFileProtection])
            try verify(url, against: contacts)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        return url
    }

    /// Le copie salvate, dalla più recente (il nome comincia con data e ora).
    static func list() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension.lowercased() == "vcf" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// Rimette nella rubrica i contatti della copia, come contatti NUOVI: non sostituisce quelli presenti.
    static func restore(_ url: URL, into store: CNContactStore) throws -> Int {
        let contacts = try read(url)
        guard !contacts.isEmpty else { throw Failure.empty }
        let request = CNSaveRequest()
        for contact in contacts {
            guard let copy = contact.mutableCopy() as? CNMutableContact else { throw Failure.unreadable }
            request.add(copy, toContainerWithIdentifier: nil)
        }
        try store.execute(request)
        return contacts.count
    }

    /// Data e ora scritte nel nome del file.
    static func date(of url: URL) -> Date? {
        stampFormatter().date(from: String(url.lastPathComponent.prefix(17)))
    }

    static func read(_ url: URL) throws -> [CNContact] {
        try CNContactVCardSerialization.contacts(with: Data(contentsOf: url))
    }

    // MARK: Interni

    private static func vCard(_ contact: CNContact) throws -> String {
        let data = try CNContactVCardSerialization.data(with: [contact])
        guard let text = String(data: data, encoding: .utf8) else { throw Failure.unreadable }
        guard let photo = photo(of: contact) else { return text }
        guard let complete = ContactVCard.adding(photo: photo, to: text) else { throw Failure.unreadable }
        return complete
    }

    private static func photo(of contact: CNContact) -> Data? {
        guard contact.isKeyAvailable(CNContactImageDataKey), let data = contact.imageData, !data.isEmpty else { return nil }
        let isJPEG = data.starts(with: [0xFF, 0xD8]), isPNG = data.starts(with: [0x89, 0x50])
        // I vCard prevedono JPEG e PNG: gli altri formati (HEIC) si convertono.
        return isJPEG || isPNG ? data : (UIImage(data: data)?.jpegData(compressionQuality: 0.95) ?? data)
    }

    private static func verify(_ url: URL, against contacts: [CNContact]) throws {
        let saved = try read(url)
        // I recapiti vuoti non contano: il vCard può tralasciarli senza perdere nulla.
        func phones(_ list: [CNContact]) -> Int { list.flatMap(\.phoneNumbers).filter { !$0.value.stringValue.isEmpty }.count }
        func emails(_ list: [CNContact]) -> Int { list.flatMap(\.emailAddresses).filter { $0.value.length > 0 }.count }
        func addresses(_ list: [CNContact]) -> Int {
            list.flatMap(\.postalAddresses).filter { !ContactsMerger.address($0.value).isEmpty }.count
        }
        func photos(_ list: [CNContact]) -> Int { list.filter { photo(of: $0) != nil }.count }
        guard saved.count == contacts.count, photos(saved) >= photos(contacts), phones(saved) >= phones(contacts),
              emails(saved) >= emails(contacts), addresses(saved) >= addresses(contacts)
        else { throw Failure.incomplete }
    }

    private static func stampFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter
    }

    private static func freeURL(label: String) -> URL {
        let allowed = label.map { $0.isLetter || $0.isNumber ? $0 : " " }
        let name = String(String(allowed).split(separator: " ").joined(separator: "-").prefix(40))
        let base = stampFormatter().string(from: Date()) + "-" + (name.isEmpty ? "contatti" : name)
        var url = folder.appending(path: base + ".vcf", directoryHint: .notDirectory)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appending(path: "\(base)-\(n).vcf", directoryHint: .notDirectory)
            n += 1
        }
        return url
    }
}
