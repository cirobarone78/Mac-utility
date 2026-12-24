import Contacts
import ContactsUI
import SwiftUI
import UIKit
import UtilityCore

// Il tasto «Unisci» li fa uno dopo l'altro, con una sola conferma:
//  1. completa la scheda: aggiunge alla scheda tenuta ciò che le manca. Non elimina nulla.
//  2. elimina i doppioni: solo quando la rubrica, riletta, dice che la scheda tenuta ha già tutto.
// Prima di ogni modifica si salva e si controlla una copia (ContactsBackup).
// Tutto sul dispositivo: nessuna rete. Le note non sono leggibili dalle app, e lo si dice.

// MARK: - Rubrica

/// Ponte tra la rubrica e il confronto di UtilityCore. Funzioni senza stato, da usare fuori dal thread principale.
enum ContactsMerger {
    enum Failure: LocalizedError {
        case changed, linked, notAccepted, keptMissing

        var errorDescription: String? {
            switch self {
            case .changed: L("La rubrica è cambiata nel frattempo, quindi mi sono fermato. Analizza di nuovo.")
            case .linked: L("iOS tratta queste schede come una sola: eliminarne una potrebbe eliminarle tutte. Non ho eliminato nulla.")
            case .notAccepted: L("La rubrica non ha conservato tutti i dati aggiunti. Non eliminare i doppioni: contengono ancora qualcosa in più.")
            case .keptMissing: L("Non trovo più la scheda da tenere, quindi mi sono fermato. Controlla in Contatti: se manca, la ritrovi in «Copie di sicurezza».")
            }
        }
    }

    /// Una riga di una scheda, già pronta da mostrare.
    struct Row: Hashable {
        let title: String
        let value: String
    }

    /// Un dato dei doppioni che non trova posto nella scheda tenuta.
    struct Lost: Hashable {
        let title: String
        let kept: String
        let discarded: String
    }

    /// Lo stato di un gruppo appena riletto dalla rubrica, per una certa scheda da tenere.
    struct Plan {
        let keepID: String
        let otherIDs: [String]
        /// Righe di ogni scheda, per identificativo.
        let rows: [String: [Row]]
        /// La scheda tenuta come diventa (o è già).
        let merged: [Row]
        let lost: [Lost]
        /// Quanti dati mancano ancora alla scheda tenuta. 0 = completa: solo allora si può eliminare.
        let missing: Int
        /// Doppione da cui è arrivata la foto della scheda tenuta (iOS può ricomprimerla: non è una foto diversa).
        let photoSource: String?
        /// Impronta di ogni scheda: se cambia, ci si ferma.
        fileprivate let prints: [String: [String]]
    }

    struct DeleteReport {
        let deleted: Int
        let total: Int
        let failure: String?
    }

    /// Campi che bastano per il confronto (la foto no: con migliaia di contatti peserebbe troppo).
    private static var scanKeys: [CNKeyDescriptor] {
        [CNContactIdentifierKey, CNContactGivenNameKey, CNContactMiddleNameKey, CNContactFamilyNameKey, CNContactNicknameKey,
         CNContactOrganizationNameKey, CNContactJobTitleKey, CNContactPhoneNumbersKey, CNContactEmailAddressesKey,
         CNContactPostalAddressesKey, CNContactUrlAddressesKey, CNContactBirthdayKey, CNContactImageDataAvailableKey]
            .map { $0 as CNKeyDescriptor }
    }

    /// Tutti i campi che un'app può leggere, più quelli che servono al vCard. Le note NON si chiedono:
    /// senza un'autorizzazione speciale di Apple l'intera lettura fallirebbe.
    static var fullKeys: [CNKeyDescriptor] {
        let others = [CNContactTypeKey, CNContactNamePrefixKey, CNContactPreviousFamilyNameKey, CNContactNameSuffixKey,
                      CNContactPhoneticGivenNameKey, CNContactPhoneticMiddleNameKey, CNContactPhoneticFamilyNameKey,
                      CNContactDepartmentNameKey, CNContactPhoneticOrganizationNameKey, CNContactNonGregorianBirthdayKey,
                      CNContactImageDataKey, CNContactDatesKey, CNContactRelationsKey, CNContactSocialProfilesKey,
                      CNContactInstantMessageAddressesKey]
        var keys = scanKeys
        keys.append(contentsOf: others.map { $0 as CNKeyDescriptor })
        keys.append(CNContactVCardSerialization.descriptorForRequiredKeys())
        return keys
    }

    // MARK: Lettura

    /// Legge i contatti (già riuniti da iOS quando sono collegati tra account) e cerca i doppioni.
    static func scan() async throws -> (count: Int, groups: [ContactDuplicateGroup]) {
        let store = CNContactStore()
        #if DEBUG && targetEnvironment(simulator)
        if UserDefaults.standard.bool(forKey: "omniDemoContatti") { try insertDemo(store) }
        #endif
        var cards: [ContactCard] = []
        try store.enumerateContacts(with: CNContactFetchRequest(keysToFetch: scanKeys)) { contact, _ in
            cards.append(card(contact))
        }
        return (cards.count, ContactsDedup.groups(cards))
    }

    static func plan(ids: [String], keepID: String, photoSource: String?) async throws -> Plan {
        try makePlan(fetch(ids), keepID: keepID, photoSource: photoSource)
    }

    /// Per la scheda di sistema (che mostra anche la nota).
    static func contact(id: String, keys: CNKeyDescriptor) async throws -> CNContact {
        try CNContactStore().unifiedContact(withIdentifier: id, keysToFetch: [keys])
    }

    /// Rilegge le schede. Se una manca, o iOS nel frattempo l'ha collegata a un'altra, ci si ferma.
    private static func fetch(_ ids: [String]) throws -> [CNContact] {
        let store = CNContactStore()
        return try ids.map { id in
            let contact: CNContact
            do {
                contact = try store.unifiedContact(withIdentifier: id, keysToFetch: fullKeys)
            } catch let error as CNError where error.code == .recordDoesNotExist {
                throw Failure.changed
            }
            guard contact.identifier == id else { throw Failure.changed }
            return contact
        }
    }

    private static func exists(_ id: String) throws -> Bool {
        do {
            _ = try CNContactStore().unifiedContact(withIdentifier: id, keysToFetch: [CNContactIdentifierKey as CNKeyDescriptor])
            return true
        } catch let error as CNError where error.code == .recordDoesNotExist {
            return false
        }
    }

    // MARK: Modifiche

    /// Passo 1: copia di sicurezza, poi aggiunge alla scheda tenuta ciò che le manca. Non elimina nulla.
    static func complete(_ plan: Plan) async throws -> Plan {
        let ids = [plan.keepID] + plan.otherIDs
        let before = try unchanged(plan)
        guard let keep = before.first else { throw Failure.changed }
        let others = Array(before.dropFirst())
        let (updated, added) = merged(keep: keep, absorbing: others)
        guard added > 0 else { return try makePlan(before, keepID: plan.keepID, photoSource: plan.photoSource) }

        try ContactsBackup.save(before, label: card(keep).displayName)
        let request = CNSaveRequest()
        request.update(updated)
        try CNContactStore().execute(request)

        // Si crede solo a ciò che la rubrica restituisce: alcuni account scartano dei campi senza dirlo.
        let after = try fetch(ids)
        guard let saved = after.first else { throw Failure.changed }
        let source = photo(keep) == nil ? others.first(where: { photo($0) != nil })?.identifier : plan.photoSource
        guard merged(keep: saved, absorbing: [keep] + others).added == 0 else { throw Failure.notAccepted }
        return try makePlan(after, keepID: plan.keepID, photoSource: source)
    }

    /// Passo 2: elimina i doppioni, uno alla volta, solo se la scheda tenuta contiene già tutto.
    static func delete(_ plan: Plan) async throws -> DeleteReport {
        let contacts = try unchanged(plan)
        guard let keep = contacts.first else { throw Failure.changed }
        let others = Array(contacts.dropFirst())
        guard merged(keep: keep, absorbing: others).added == 0 else { throw Failure.notAccepted }
        guard !others.contains(where: {
            $0.isUnifiedWithContact(withIdentifier: keep.identifier) || keep.isUnifiedWithContact(withIdentifier: $0.identifier)
        }) else { throw Failure.linked }

        try ContactsBackup.save(contacts, label: card(keep).displayName)
        var deleted = 0
        var failure: String?
        for other in others {
            do {
                guard let copy = other.mutableCopy() as? CNMutableContact else { throw Failure.changed }
                let request = CNSaveRequest()
                request.delete(copy)
                try CNContactStore().execute(request)
                if try exists(other.identifier) {
                    failure = L("Una scheda è ancora in rubrica: forse è in un account che non permette modifiche.")
                } else {
                    deleted += 1
                }
            } catch {
                failure = error.localizedDescription
            }
            // Se la scheda tenuta non c'è più, non si va avanti.
            guard (try? exists(keep.identifier)) == true else { throw Failure.keptMissing }
        }
        return DeleteReport(deleted: deleted, total: others.count, failure: failure)
    }

    /// Le schede rilette adesso, la tenuta per prima; errore se una non è più quella mostrata all'utente.
    private static func unchanged(_ plan: Plan) throws -> [CNContact] {
        let contacts = try fetch([plan.keepID] + plan.otherIDs)
        guard contacts.allSatisfy({ fingerprint($0) == plan.prints[$0.identifier] }) else { throw Failure.changed }
        return contacts
    }

    // MARK: Unione

    private static func makePlan(_ contacts: [CNContact], keepID: String, photoSource: String?) throws -> Plan {
        guard let keep = contacts.first(where: { $0.identifier == keepID }) else { throw Failure.changed }
        let others = contacts.filter { $0.identifier != keepID }
        let result = merged(keep: keep, absorbing: others)
        var allRows: [String: [Row]] = [:]
        var prints: [String: [String]] = [:]
        for contact in contacts {
            allRows[contact.identifier] = rows(contact)
            prints[contact.identifier] = fingerprint(contact)
        }
        return Plan(keepID: keepID, otherIDs: others.map(\.identifier), rows: allRows, merged: rows(result.contact),
                    lost: lost(in: result.contact, from: keep, absorbing: others, photoSource: photoSource),
                    missing: result.added, photoSource: photoSource, prints: prints)
    }

    /// La scheda tenuta con ciò che le manca. Non cambia e non toglie mai un dato che c'è già.
    /// `added` = quanti dati sono stati aggiunti: 0 vuol dire che la scheda li conteneva già tutti.
    private static func merged(keep: CNContact, absorbing others: [CNContact]) -> (contact: CNMutableContact, added: Int) {
        // mutableCopy di un CNContact è sempre un CNMutableContact (contratto di NSMutableCopying).
        let result = keep.mutableCopy() as! CNMutableContact
        var added = 0

        // Nome, soprannome, azienda, ruolo: le regole (e i test) stanno in UtilityCore.
        let preview = ContactsDedup.mergePreview(keep: card(keep), absorbing: others.map(card))
        func fill(_ current: String, _ value: String, _ set: (String) -> Void) {
            guard isBlank(current), !isBlank(value) else { return }
            set(value)
            added += 1
        }
        fill(result.givenName, preview.givenName) { result.givenName = $0 }
        fill(result.middleName, preview.middleName) { result.middleName = $0 }
        fill(result.familyName, preview.familyName) { result.familyName = $0 }
        fill(result.nickname, preview.nickname) { result.nickname = $0 }
        fill(result.organizationName, preview.organization) { result.organizationName = $0 }
        fill(result.jobTitle, preview.jobTitle) { result.jobTitle = $0 }
        for field in extraTexts {
            fill(field.get(result), others.map(field.get).first { !isBlank($0) } ?? "") { field.set(result, $0) }
        }

        if result.birthday == nil, let value = others.compactMap(\.birthday).first {
            result.birthday = value
            added += 1
        }
        if result.nonGregorianBirthday == nil, let value = others.compactMap(\.nonGregorianBirthday).first {
            result.nonGregorianBirthday = value
            added += 1
        }
        if photo(result) == nil, let value = others.compactMap(photo).first {
            result.imageData = value
            added += 1
        }

        for other in others {
            result.phoneNumbers = joining(other.phoneNumbers, to: result.phoneNumbers, count: &added, samePhone)
            result.emailAddresses = joining(other.emailAddresses, to: result.emailAddresses, count: &added, sameEmail)
            result.postalAddresses = joining(other.postalAddresses, to: result.postalAddresses, count: &added, sameAddress)
            result.urlAddresses = joining(other.urlAddresses, to: result.urlAddresses, count: &added, sameURL)
            result.dates = joining(other.dates, to: result.dates, count: &added) {
                labelKey($0.label) == labelKey($1.label) && dateKey($0.value as DateComponents) == dateKey($1.value as DateComponents)
            }
            result.contactRelations = joining(other.contactRelations, to: result.contactRelations, count: &added) {
                labelKey($0.label) == labelKey($1.label) && ContactsDedup.normalizeName($0.value.name) == ContactsDedup.normalizeName($1.value.name)
            }
            result.socialProfiles = joining(other.socialProfiles, to: result.socialProfiles, count: &added) {
                socialKey($0.value) == socialKey($1.value)
            }
            result.instantMessageAddresses = joining(other.instantMessageAddresses, to: result.instantMessageAddresses,
                                                     count: &added) {
                messageKey($0.value) == messageKey($1.value)
            }
        }
        return (result, added)
    }

    /// Aggiunge i valori che mancano, con la loro etichetta. `same(nuovo, presente)` decide se c'è già.
    private static func joining<V: NSObject & NSCopying & NSSecureCoding>(
        _ extra: [CNLabeledValue<V>], to kept: [CNLabeledValue<V>], count: inout Int,
        _ same: (CNLabeledValue<V>, CNLabeledValue<V>) -> Bool
    ) -> [CNLabeledValue<V>] {
        var all = kept
        for item in extra where !isEmpty(item.value) && !all.contains(where: { same(item, $0) }) {
            all.append(CNLabeledValue(label: item.label, value: item.value))
            count += 1
        }
        return all
    }

    /// Un recapito senza contenuto: non si copia (la rubrica potrebbe scartarlo).
    private static func isEmpty(_ value: NSObject) -> Bool {
        switch value {
        case let text as NSString: return isBlank(text as String)
        case let phone as CNPhoneNumber: return isBlank(phone.stringValue)
        case let place as CNPostalAddress: return address(place).isEmpty
        case let person as CNContactRelation: return isBlank(person.name)
        case let profile as CNSocialProfile: return isBlank(profile.username + profile.urlString)
        case let message as CNInstantMessageAddress: return isBlank(message.username)
        default: return false
        }
    }

    private static func samePhone(_ a: CNLabeledValue<CNPhoneNumber>, _ b: CNLabeledValue<CNPhoneNumber>) -> Bool {
        ContactsDedup.isRedundantPhone(a.value.stringValue, given: b.value.stringValue)
    }

    private static func sameEmail(_ a: CNLabeledValue<NSString>, _ b: CNLabeledValue<NSString>) -> Bool {
        ContactsDedup.normalizeEmail(a.value as String) == ContactsDedup.normalizeEmail(b.value as String)
    }

    private static func sameURL(_ a: CNLabeledValue<NSString>, _ b: CNLabeledValue<NSString>) -> Bool {
        ContactsDedup.normalizeURL(a.value as String) == ContactsDedup.normalizeURL(b.value as String)
    }

    private static func sameAddress(_ a: CNLabeledValue<CNPostalAddress>, _ b: CNLabeledValue<CNPostalAddress>) -> Bool {
        ContactsDedup.normalizeAddress(address(a.value)) == ContactsDedup.normalizeAddress(address(b.value))
    }

    /// Nelle date e nelle relazioni l'etichetta fa parte del dato («madre», «anniversario»). Nessuna e «altro» si
    /// equivalgono: salvando, la rubrica può scambiarle.
    private static func labelKey(_ label: String?) -> String {
        guard let label, !isBlank(label), label != CNLabelOther else { return "" }
        return label.lowercased()
    }

    private static func dateKey(_ date: DateComponents) -> String {
        let calendar = date.calendar.map { "\($0.identifier)" } ?? "gregorian"
        let leap = date.isLeapMonth == true ? "l" : ""
        return "\(calendar)|\(date.year ?? 0)|\(date.month ?? 0)\(leap)|\(date.day ?? 0)"
    }

    private static func socialKey(_ profile: CNSocialProfile) -> String {
        let user = isBlank(profile.username) ? ContactsDedup.normalizeURL(profile.urlString) : profile.username.lowercased()
        return profile.service.lowercased() + "|" + user
    }

    private static func messageKey(_ message: CNInstantMessageAddress) -> String {
        message.service.lowercased() + "|" + message.username.lowercased()
    }

    /// Campi di testo singoli che il confronto di UtilityCore non conosce.
    private struct ExtraText {
        let title: String
        let get: (CNContact) -> String
        let set: (CNMutableContact, String) -> Void
    }

    private static var extraTexts: [ExtraText] {
        [
            ExtraText(title: L("Titolo"), get: { $0.namePrefix }, set: { $0.namePrefix = $1 }),
            ExtraText(title: L("Suffisso"), get: { $0.nameSuffix }, set: { $0.nameSuffix = $1 }),
            ExtraText(title: L("Cognome precedente"), get: { $0.previousFamilyName }, set: { $0.previousFamilyName = $1 }),
            ExtraText(title: L("Pronuncia del nome"), get: { $0.phoneticGivenName }, set: { $0.phoneticGivenName = $1 }),
            ExtraText(title: L("Pronuncia del secondo nome"), get: { $0.phoneticMiddleName }, set: { $0.phoneticMiddleName = $1 }),
            ExtraText(title: L("Pronuncia del cognome"), get: { $0.phoneticFamilyName }, set: { $0.phoneticFamilyName = $1 }),
            ExtraText(title: L("Reparto"), get: { $0.departmentName }, set: { $0.departmentName = $1 }),
            ExtraText(title: L("Pronuncia dell'azienda"), get: { $0.phoneticOrganizationName }, set: { $0.phoneticOrganizationName = $1 }),
        ]
    }

    /// Che cosa dei doppioni resta fuori dalla scheda tenuta. Da mostrare sempre, mai in silenzio.
    private static func lost(in result: CNContact, from keep: CNContact, absorbing others: [CNContact],
                             photoSource: String?) -> [Lost] {
        var found: [Lost] = []
        func add(_ title: String, _ kept: String, _ discarded: String) {
            let item = Lost(title: title, kept: kept, discarded: discarded)
            if !found.contains(item) { found.append(item) }
        }
        for conflict in ContactsDedup.conflicts(keep: card(keep), absorbing: others.map(card)) {
            switch conflict.field {
            case .name: add(L("Nome"), conflict.kept, conflict.discarded)
            case .nickname: add(L("Soprannome"), conflict.kept, conflict.discarded)
            case .organization: add(L("Azienda"), conflict.kept, conflict.discarded)
            case .jobTitle: add(L("Ruolo"), conflict.kept, conflict.discarded)
            case .birthday: add(L("Compleanno"), conflict.kept, conflict.discarded)
            case .image: break  // si confrontano le foto vere, qui sotto
            }
        }
        let texts = extraTexts
        for other in others {
            for field in texts {
                let kept = field.get(result), value = field.get(other)
                if !isBlank(value), kept.trimmingCharacters(in: .whitespaces).lowercased() != value.trimmingCharacters(in: .whitespaces).lowercased() {
                    add(field.title, kept, value)
                }
            }
            if let kept = result.nonGregorianBirthday, let value = other.nonGregorianBirthday, dateKey(kept) != dateKey(value) {
                add(L("Compleanno (altro calendario)"), plainDate(kept), plainDate(value))
            }
            if let value = photo(other), value != photo(result), other.identifier != photoSource {
                add(L("Foto del contatto"), "", L("un'altra foto"))
            }
            for lost in lostLabels(other.phoneNumbers, result.phoneNumbers, text: { $0.stringValue }, samePhone) { add(L("Etichetta"), "", lost) }
            for lost in lostLabels(other.emailAddresses, result.emailAddresses, text: { $0 as String }, sameEmail) { add(L("Etichetta"), "", lost) }
            for lost in lostLabels(other.postalAddresses, result.postalAddresses, text: address, sameAddress) { add(L("Etichetta"), "", lost) }
            for lost in lostLabels(other.urlAddresses, result.urlAddresses, text: { $0 as String }, sameURL) { add(L("Etichetta"), "", lost) }
        }
        return found
    }

    /// Etichette scritte a mano («Casa al mare») di un recapito che c'è già con un'altra etichetta.
    private static func lostLabels<V: NSObject & NSCopying & NSSecureCoding>(
        _ extra: [CNLabeledValue<V>], _ kept: [CNLabeledValue<V>], text: (V) -> String,
        _ same: (CNLabeledValue<V>, CNLabeledValue<V>) -> Bool
    ) -> [String] {
        extra.compactMap { item in
            // Le etichette di iOS sono scritte «_$!<Home>!$_»; «iPhone» e «Apple Watch» sono di iOS anche loro.
            guard let label = item.label, !isBlank(label), !label.hasPrefix("_$!<"),
                  !["iPhone", "Apple Watch"].contains(label) else { return nil }
            let matches = kept.filter { same(item, $0) }
            guard !matches.isEmpty, !matches.contains(where: { $0.label?.lowercased() == label.lowercased() }) else { return nil }
            return label + " · " + text(item.value)
        }
    }

    // MARK: Conversioni

    private static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func photo(_ contact: CNContact) -> Data? {
        guard let data = contact.imageData, !data.isEmpty else { return nil }
        return data
    }

    private static func card(_ contact: CNContact) -> ContactCard {
        ContactCard(id: contact.identifier, givenName: contact.givenName, familyName: contact.familyName,
                    middleName: contact.middleName, nickname: contact.nickname, organization: contact.organizationName,
                    jobTitle: contact.jobTitle, phones: contact.phoneNumbers.map { $0.value.stringValue },
                    emails: contact.emailAddresses.map { $0.value as String },
                    postalAddresses: contact.postalAddresses.map { address($0.value) },
                    urls: contact.urlAddresses.map { $0.value as String },
                    birthday: contact.birthday.map { DateComponents(year: $0.year, month: $0.month, day: $0.day) },
                    hasImage: contact.imageDataAvailable)
    }

    /// Indirizzo su una riga con TUTTI i campi: il formato di sistema può ometterne qualcuno.
    static func address(_ value: CNPostalAddress) -> String {
        let town = [value.postalCode, value.city].filter { !isBlank($0) }.joined(separator: " ")
        return [value.street.replacingOccurrences(of: "\n", with: ", "), value.subLocality, town,
                value.subAdministrativeArea, value.state, value.country]
            .filter { !isBlank($0) }.joined(separator: ", ")
    }

    private static func plainDate(_ date: DateComponents) -> String {
        [date.day, date.month, date.year].compactMap { $0 }.map { "\($0)" }.joined(separator: "/")
    }

    private static func rows(_ contact: CNContact) -> [Row] {
        var all: [Row] = []
        func add(_ title: String, _ value: String, label: String? = nil) {
            guard !isBlank(value) else { return }
            var full = title
            if let label, !label.isEmpty {
                full += " · " + CNLabeledValue<NSString>.localizedString(forLabel: label)
            }
            all.append(Row(title: full, value: value))
        }
        add(L("Nome"), card(contact).personName)
        for field in extraTexts { add(field.title, field.get(contact)) }
        add(L("Soprannome"), contact.nickname)
        add(L("Azienda"), contact.organizationName)
        add(L("Ruolo"), contact.jobTitle)
        for item in contact.phoneNumbers { add(L("Telefono"), item.value.stringValue, label: item.label) }
        for item in contact.emailAddresses { add(L("Email"), item.value as String, label: item.label) }
        for item in contact.postalAddresses { add(L("Indirizzo"), address(item.value), label: item.label) }
        for item in contact.urlAddresses { add(L("Sito"), item.value as String, label: item.label) }
        if let date = contact.birthday { add(L("Compleanno"), ContactsDedup.birthdayText(date)) }
        if let date = contact.nonGregorianBirthday { add(L("Compleanno (altro calendario)"), plainDate(date)) }
        for item in contact.dates { add(L("Data"), ContactsDedup.birthdayText(item.value as DateComponents), label: item.label) }
        for item in contact.contactRelations { add(L("Relazione"), item.value.name, label: item.label) }
        for item in contact.socialProfiles {
            add(L("Profilo social"), isBlank(item.value.username) ? item.value.urlString : item.value.username, label: item.value.service)
        }
        for item in contact.instantMessageAddresses { add(L("Messaggi"), item.value.username, label: item.value.service) }
        if photo(contact) != nil { add(L("Foto del contatto"), L("presente")) }
        return all
    }

    private static func fingerprint(_ contact: CNContact) -> [String] {
        // L'ordine dei recapiti può cambiare da una lettura all'altra: non è una modifica.
        rows(contact).map { $0.title + "|" + $0.value }.sorted() + ["\(photo(contact)?.count ?? 0)|\(photo(contact)?.hashValue ?? 0)"]
    }

    // MARK: Prove sul simulatore

    #if DEBUG && targetEnvironment(simulator)
    /// Contatti finti per le schermate (scripts/test-ios-sim.sh). Una volta sola: se ci sono già, non fa nulla.
    private static func insertDemo(_ store: CNContactStore) throws {
        let marker = CNContact.predicateForContacts(matchingEmailAddress: "maria.verdi@example.com")
        guard try store.unifiedContacts(matching: marker, keysToFetch: [CNContactIdentifierKey as CNKeyDescriptor]).isEmpty else { return }
        let request = CNSaveRequest()
        func add(_ given: String, _ family: String, phone: String, email: String? = nil, company: String = "") {
            let contact = CNMutableContact()
            contact.givenName = given
            contact.familyName = family
            contact.organizationName = company
            contact.phoneNumbers = [CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: phone))]
            if let email { contact.emailAddresses = [CNLabeledValue(label: CNLabelHome, value: email as NSString)] }
            request.add(contact, toContainerWithIdentifier: nil)
        }
        add("Maria", "Verdi", phone: "+39 333 0000001", email: "maria.verdi@example.com")
        add("Maria", "Verdi", phone: "333 0000001", email: "m.verdi@example.org", company: "Studio Verdi")
        add("Carlo", "Neri", phone: "333 0000002")
        add("Carlo", "Neri", phone: "333 0000003", company: "Officina Neri")
        add("Elena", "Gialli", phone: "333 0000004")
        add("Paolo", "Grigi", phone: "333 0000005")
        try store.execute(request)
    }
    #endif
}

// MARK: - Elenco

@MainActor
final class ContactsModel: ObservableObject {
    @Published private(set) var status = CNContactStore.authorizationStatus(for: .contacts)
    @Published private(set) var scanning = false
    @Published private(set) var scanned: Int?
    @Published private(set) var groups: [ContactDuplicateGroup] = []
    @Published private(set) var message: String?
    /// L'ultima lettura non è riuscita: «nessun doppione» sarebbe falso.
    @Published private(set) var failed = false

    /// Accesso pieno, oppure ai soli contatti scelti (iOS 18): in entrambi i casi si legge e si modifica.
    var canUse: Bool { status == .authorized || isLimited }

    var isLimited: Bool {
        // .limited esiste solo dall'SDK di Xcode 16: doppia guardia.
        #if compiler(>=6.0)
        if #available(iOS 18.0, *) { return status == .limited }
        #endif
        return false
    }

    /// All'apertura: nessuna richiesta di permesso, si analizza solo se è già stato dato.
    func start() {
        status = CNContactStore.authorizationStatus(for: .contacts)
        if canUse, scanned == nil { scan() }
    }

    func requestAccess() {
        Task {
            // Un rifiuto arriva come errore: lo stato riletto basta a dire com'è andata.
            let store = CNContactStore()
            _ = try? await store.requestAccess(for: .contacts)
            start()
        }
    }

    func scan(message text: String? = nil) {
        guard !scanning, canUse else { return }
        scanning = true
        message = text
        Task {
            do {
                let result = try await ContactsMerger.scan()
                scanned = result.count
                groups = result.groups
                failed = false
            } catch {
                scanned = 0
                groups = []
                failed = true
                message = L("Non riesco a leggere i contatti: \(error.localizedDescription)")
            }
            scanning = false
        }
    }
}

/// Pagine raggiungibili dall'elenco.
private enum ContactsRoute: Hashable {
    case group(ContactDuplicateGroup)
    case backups

    static func == (a: ContactsRoute, b: ContactsRoute) -> Bool { a.key == b.key }
    func hash(into hasher: inout Hasher) { hasher.combine(key) }

    private var key: UUID? {
        if case .group(let group) = self { return group.id }
        return nil
    }
}

struct ContactsScreen: View {
    @StateObject private var model = ContactsModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var path: [ContactsRoute] = []

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if model.canUse {
                    if model.scanning || model.scanned == nil {
                        ProgressView("Confronto i contatti…")
                    } else {
                        list
                    }
                } else {
                    permission
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Contatti")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    NavigationLink(value: ContactsRoute.backups) {
                        Label("Copie di sicurezza", systemImage: "archivebox")
                    }
                    if model.canUse {
                        Button("Analizza di nuovo", systemImage: "arrow.clockwise") { model.scan() }
                            .disabled(model.scanning)
                    }
                }
            }
            .navigationDestination(for: ContactsRoute.self) { route in
                switch route {
                case .group(let group):
                    ContactGroupScreen(group: group) { text in model.scan(message: text) }
                case .backups:
                    ContactBackupsScreen(canRestore: model.canUse, onRestored: { model.scan() })
                }
            }
        }
        .onAppear { model.start() }
        .onChange(of: model.groups.count) { _, _ in
            // Prove sul simulatore: apre da solo il primo gruppo (e, con omniUnisci, lo unisce).
            guard path.isEmpty, let first = model.groups.first else { return }
            if TestOption.isOn("omniApriGruppo") || (TestOption.isOn("omniUnisci") && !first.mayBeDifferentPeople) {
                path = [.group(first)]
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // Di ritorno da Impostazioni il permesso può essere cambiato.
            if phase == .active { model.start() }
        }
    }

    private var permission: some View {
        let canAsk = model.status == .notDetermined
        return WelcomePage(icon: "person.2", title: L("Contatti doppi"),
                           text: L("OmniTools confronta i contatti solo sul telefono. Niente viene inviato a nessuno e nessun contatto viene modificato o eliminato senza la tua conferma."),
                           note: canAsk ? nil : L("Per cercare i doppioni consenti l'accesso: Impostazioni › OmniTools › Contatti."),
                           actionTitle: canAsk ? L("Cerca i doppioni") : L("Apri Impostazioni"),
                           actionIcon: canAsk ? "magnifyingglass" : "gear",
                           points: [
                               .init(icon: "person.crop.circle.badge.plus", title: L("Una scheda completa"),
                                     text: L("Riunisce telefoni, email e indirizzi nella scheda che scegli di tenere."), color: Theme.accent),
                               .init(icon: "archivebox", title: L("Prima una copia"),
                                     text: L("Ogni modifica parte solo dopo aver salvato una copia di sicurezza."), color: WelcomePage.blue),
                               .init(icon: "note.text", title: L("Attenzione alle note"),
                                     text: L("Le app non possono leggerle: controllale prima di eliminare una scheda."), color: WelcomePage.orange)
                           ]) {
            if canAsk { model.requestAccess() } else { WelcomePage.openSettings() }
        }
    }

    private var list: some View {
        List {
            Section {
                if !model.failed {
                    Text("Contatti letti: \(model.scanned ?? 0) · Gruppi da controllare: \(model.groups.count)")
                        .foregroundStyle(.secondary)
                }
                if let text = model.message { Text(text) }
                if model.isLimited {
                    Text("Stai mostrando all'app solo alcuni contatti: i doppioni si cercano solo tra quelli.")
                        .foregroundStyle(.orange)
                }
            } footer: {
                Text("Apri un gruppo, controlla le schede e tocca «Unisci». Nulla cambia finché non lo confermi, un gruppo alla volta.")
            }
            if model.groups.isEmpty, !model.failed {
                ContentUnavailableView("Nessun contatto doppio", systemImage: "checkmark.circle")
            } else if !model.groups.isEmpty {
                Section {
                    ForEach(model.groups) { group in
                        NavigationLink(value: ContactsRoute.group(group)) { ContactGroupRow(group: group) }
                    }
                }
            }
            Section {
                Text("Anche l'app Contatti di iPhone può segnalare i doppioni: se ne trova, in cima all'elenco compare «Duplicati trovati».")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .brandBackground()
        .readableWidth()
    }
}

private struct ContactGroupRow: View {
    let group: ContactDuplicateGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(group.title).font(.headline)
            HStack(spacing: 6) {
                switch group.kind {
                case .identical: Badge(text: L("identici"), color: Theme.accent)
                case .sameName: Badge(text: L("stesso nome"), color: .orange)
                case .sharedContactPoint: Badge(text: L("recapito in comune"), color: .orange)
                }
                Text("\(group.cards.count) schede").font(.caption).foregroundStyle(.secondary)
            }
            if group.mayBeDifferentPeople {
                Text("Stesso nome, forse persone diverse").font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

private extension ContactDuplicateGroup {
    var title: String { cards.map(\.displayName).first { !$0.isEmpty } ?? L("Senza nome") }
    var mayBeDifferentPeople: Bool { kind == .sameName && !sharesContactPoint }
}

private extension View {
    /// Su iPad l'elenco resta al centro, a una larghezza comoda da leggere.
    func readableWidth() -> some View {
        frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
            .background(Theme.background)
    }
}

// MARK: - Un gruppo

@MainActor
final class ContactGroupModel: ObservableObject {
    /// Scheda di sistema aperta sopra la pagina.
    struct OpenedCard: Identifiable {
        let id: String
        let contact: CNContact
    }

    let group: ContactDuplicateGroup
    @Published private(set) var keepID: String
    @Published private(set) var plan: ContactsMerger.Plan?
    @Published private(set) var working = false
    /// Rilettura in corso: «Unisci» aspetta, così la conferma parla sempre delle schede di adesso.
    @Published private(set) var loading = false
    @Published private(set) var message: String?
    @Published private(set) var problem: String?
    @Published var opened: OpenedCard?
    /// Conta le letture: vale solo l'ultima (si può cambiare scheda da tenere mentre si legge).
    private var generation = 0
    /// Per ogni scheda tenuta, il doppione che le ha dato la foto.
    private var photoSources: [String: String] = [:]

    init(group: ContactDuplicateGroup) {
        self.group = group
        keepID = group.cards[0].id
    }

    func choose(_ id: String) {
        guard !working, id != keepID else { return }
        keepID = id
        plan = nil
        message = nil
        load()
    }

    func load() {
        guard !working else { return }
        generation += 1
        loading = true
        let current = generation, ids = group.cards.map(\.id), keep = keepID, source = photoSources[keepID]
        Task {
            do {
                let fresh = try await ContactsMerger.plan(ids: ids, keepID: keep, photoSource: source)
                guard current == generation else { return }
                loading = false
                plan = fresh
                problem = nil
            } catch {
                guard current == generation else { return }
                loading = false
                fail(error)
            }
        }
    }

    /// «Unisci»: completa la scheda tenuta, la rilegge dalla rubrica e solo allora elimina i doppioni.
    func merge(onFinished: @escaping @MainActor (String) -> Void) {
        guard let shown = plan, !working, !loading else { return }
        begin()
        Task {
            var completed = false
            do {
                var current = shown
                if shown.missing > 0 {
                    current = try await ContactsMerger.complete(shown)
                    completed = true
                    plan = current
                    photoSources[current.keepID] = current.photoSource
                    // Se resta fuori qualcosa che la conferma non diceva, non si elimina nulla.
                    guard current.missing == 0, Set(current.lost).isSubset(of: Set(shown.lost)) else {
                        message = L("La scheda che tieni è completa, ma qualcosa resta fuori: guarda in questa pagina, poi tocca di nuovo «Unisci».")
                        working = false
                        return
                    }
                }
                let report = try await ContactsMerger.delete(current)
                var text = L("Schede unite in una sola. La copia di com'erano prima è in «Copie di sicurezza».")
                if let failure = report.failure {
                    text = L("Schede eliminate: \(report.deleted) su \(report.total). \(failure)")
                }
                plan = nil
                working = false
                onFinished(text)
            } catch {
                fail(error)
                if completed {
                    problem = L("La scheda che tieni è stata completata, ma l'unione si è fermata prima della fine: \(error.localizedDescription)")
                }
                working = false
            }
        }
    }

    func open(_ id: String) {
        let keys = CNContactViewController.descriptorForRequiredKeys()
        Task {
            do {
                opened = OpenedCard(id: id, contact: try await ContactsMerger.contact(id: id, keys: keys))
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func begin() {
        // Una lettura ancora in corso non deve sostituire il risultato della modifica.
        generation += 1
        working = true
        message = nil
        problem = nil
    }

    /// Dopo un errore non si sa più com'è la rubrica: niente azioni finché non si rilegge.
    private func fail(_ error: Error) {
        plan = nil
        problem = error.localizedDescription
    }
}

private struct ContactGroupScreen: View {
    @StateObject private var model: ContactGroupModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirmMerge = false
    /// Torna all'elenco, che si rilegge da capo e mostra il messaggio (se c'è).
    private let onChanged: (String?) -> Void

    init(group: ContactDuplicateGroup, onChanged: @escaping (String?) -> Void) {
        _model = StateObject(wrappedValue: ContactGroupModel(group: group))
        self.onChanged = onChanged
    }

    var body: some View {
        List {
            if model.group.mayBeDifferentPeople {
                Section {
                    Label("Stesso nome, forse persone diverse: non tutte le schede hanno un telefono o un'email in comune. Controlla bene prima di procedere.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }
            if let problem = model.problem {
                Section {
                    Text(problem).foregroundStyle(.orange)
                    Button("Analizza di nuovo") { leave(nil) }
                }
            }
            ForEach(model.group.cards) { card in cardSection(card) }
            if let plan = model.plan {
                if let text = model.message { Section { Text(text).foregroundStyle(.orange) } }
                result(plan)
            } else if model.problem == nil {
                Section { ProgressView("Leggo le schede…") }
            }
            notes
        }
        .brandBackground()
        .readableWidth()
        .navigationTitle(model.group.title)
        .navigationBarTitleDisplayMode(.inline)
        // Durante una modifica non si esce: il risultato va visto.
        .navigationBarBackButtonHidden(model.working)
        .disabled(model.working)
        .onAppear { if model.plan == nil { model.load() } }
        .sheet(item: $model.opened, onDismiss: { model.load() }) { card in
            SystemContactCard(contact: card.contact) { model.opened = nil }
                .ignoresSafeArea()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if model.plan != nil || model.working { mergeBar }
        }
        .alert("Unire le schede in una sola?", isPresented: $confirmMerge) {
            Button("Unisci", role: .destructive) { merge() }
            Button("Annulla", role: .cancel) {}
        } message: {
            Text(mergeWarning)
        }
        .onChange(of: model.plan != nil) { _, ready in
            if ready, TestOption.isOn("omniUnisci"), !model.group.mayBeDifferentPeople { merge() }
        }
    }

    private func merge() {
        model.merge { text in leave(text) }
    }

    /// Sempre in vista, anche mentre si scorrono le schede.
    private var mergeBar: some View {
        Button { confirmMerge = true } label: {
            HStack(spacing: 8) {
                if model.working {
                    ProgressView()
                    Text("Unisco le schede…")
                } else {
                    Label("Unisci in una scheda sola", systemImage: "arrow.triangle.merge")
                }
            }
            .font(.headline)
            .foregroundStyle(Color(light: 0xFFFFFF, dark: 0x04201D))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(model.working || model.loading)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .padding(.horizontal).padding(.vertical, 10)
        .background(.bar)
    }

    private func leave(_ text: String?) {
        dismiss()
        onChanged(text)
    }

    private func cardSection(_ card: ContactCard) -> some View {
        let isKept = card.id == model.keepID
        return Section {
            Button { model.choose(card.id) } label: {
                HStack {
                    Image(systemName: isKept ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isKept ? Theme.accent : .secondary)
                    Text(card.displayName.isEmpty ? L("Senza nome") : card.displayName).font(.headline)
                    Spacer()
                    Text(isKept ? L("da tenere") : L("doppione")).font(.caption).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isKept ? .isSelected : [])
            .accessibilityHint("Tocca per tenere questa scheda")
            ForEach(Array((model.plan?.rows[card.id] ?? []).enumerated()), id: \.offset) { _, row in
                ContactRowView(row: row, isNew: false)
            }
            Button("Apri la scheda") { model.open(card.id) }
        }
    }

    @ViewBuilder private func result(_ plan: ContactsMerger.Plan) -> some View {
        let before = plan.rows[plan.keepID] ?? []
        Section {
            ForEach(Array(plan.merged.enumerated()), id: \.offset) { _, row in
                ContactRowView(row: row, isNew: !before.contains(row))
            }
        } header: {
            Text(plan.missing == 0 ? L("La scheda che tieni") : L("Come diventa la scheda che tieni"))
        } footer: {
            if plan.missing > 0 { Text("Con il segno + ciò che arriva dalle altre schede.") }
        }
        if !plan.lost.isEmpty {
            Section {
                ForEach(plan.lost, id: \.self) { item in
                    Text(lostText(item)).foregroundStyle(.orange)
                }
            } header: {
                Text("Resta fuori")
            } footer: {
                Text("Qui c'è posto per un solo valore, già occupato. Se ti serve, copialo a mano prima di unire le schede.")
            }
        }
    }

    private var notes: some View {
        Section("Prima di unire") {
            Text("Le note dei contatti non sono leggibili dalle app: OmniTools non può dirti se ci sono, né copiarle. Se ne usi, tocca «Apri la scheda» e controlla.")
            Text("iOS non ha un cestino per i contatti. OmniTools salva una copia prima di ogni modifica, ma senza note, suonerie, preferiti e liste.")
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }

    private func lostText(_ item: ContactsMerger.Lost) -> String {
        item.kept.isEmpty
            ? L("Non entra nella scheda tenuta: \(item.title), \(item.discarded).")
            : L("Non entra nella scheda tenuta: \(item.title), \(item.discarded). Resta \(item.kept).")
    }

    private var mergeWarning: String {
        var parts = [L("I dati di tutte le schede vanno in quella «da tenere», poi le altre vengono eliminate. Prima si salva una copia.")]
        if model.group.mayBeDifferentPeople {
            parts.append(L("Attenzione: hanno lo stesso nome, ma potrebbero essere persone diverse."))
        }
        parts += (model.plan?.lost ?? []).map(lostText)
        parts.append(L("iOS non ha un cestino per i contatti e le note non sono nella copia: se ne usi, annulla e apri le schede per controllare."))
        return parts.joined(separator: "\n\n")
    }
}

private struct ContactRowView: View {
    let row: ContactsMerger.Row
    let isNew: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title).font(.caption).foregroundStyle(.secondary)
                Text(row.value).font(.subheadline).textSelection(.enabled)
            }
            Spacer(minLength: 8)
            if isNew {
                Image(systemName: "plus.circle.fill").foregroundStyle(Theme.accent)
                    .accessibilityLabel("Dato aggiunto")
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// La scheda di Contatti, quella di sistema: mostra anche ciò che le app non possono leggere.
private struct SystemContactCard: UIViewControllerRepresentable {
    let contact: CNContact
    let onClose: () -> Void

    func makeUIViewController(context: Context) -> UINavigationController {
        let card = CNContactViewController(for: contact)
        card.contactStore = CNContactStore()
        card.allowsEditing = false
        card.navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { _ in onClose() })
        return UINavigationController(rootViewController: card)
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {}
}

// MARK: - Copie di sicurezza

private struct ContactBackupsScreen: View {
    struct Item: Identifiable, Sendable {
        var id: URL { url }
        let url: URL
        let date: Date?
        /// nil = file non leggibile.
        let count: Int?
    }

    /// Per ripristinare serve l'accesso ai contatti; per esportare no.
    let canRestore: Bool
    let onRestored: () -> Void

    @State private var items: [Item]?
    @State private var message: String?
    @State private var working = false
    @State private var restoring: Item?
    @State private var deleting: Item?

    var body: some View {
        List {
            Section {
                if let message { Text(message) }
                if let items {
                    if items.isEmpty {
                        Text("Nessuna copia. OmniTools ne salva una prima di ogni modifica ai contatti.").foregroundStyle(.secondary)
                    }
                    ForEach(items) { item in row(item) }
                } else {
                    ProgressView()
                }
            } footer: {
                Text("Le copie restano sul dispositivo e non contengono le note. Se elimini l'app spariscono: esporta quelle che vuoi conservare.")
            }
        }
        .brandBackground()
        .readableWidth()
        .navigationTitle("Copie di sicurezza")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(working)
        .task { items = await Self.load() }
        .alert("Ripristinare questa copia?", isPresented: isShown($restoring), presenting: restoring) { item in
            Button("Ripristina") { restore(item) }
            Button("Annulla", role: .cancel) {}
        } message: { _ in
            Text("I contatti della copia vengono aggiunti alla rubrica come contatti nuovi: quelli che hai già non cambiano. Eventuali doppioni li ritrovi in Contatti.")
        }
        .alert("Eliminare questa copia?", isPresented: isShown($deleting), presenting: deleting) { item in
            Button("Elimina", role: .destructive) { remove(item) }
            Button("Annulla", role: .cancel) {}
        } message: { _ in
            Text("I contatti eliminati che sono solo qui non si potranno più recuperare.")
        }
    }

    private func isShown(_ item: Binding<Item?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }

    private func row(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                if let date = item.date {
                    Text(date, format: .dateTime.day().month().year().hour().minute()).font(.headline)
                } else {
                    Text(item.url.lastPathComponent).font(.headline)
                }
                Text(item.count.map { L("Contatti nella copia: \($0)") } ?? L("Copia non leggibile"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 20) {
                ShareLink(item: item.url) { Label("Esporta", systemImage: "square.and.arrow.up") }
                if canRestore, item.count != nil {
                    Button("Ripristina") { restoring = item }
                }
                Spacer()
                Button("Elimina copia", systemImage: "trash", role: .destructive) { deleting = item }
                    .labelStyle(.iconOnly)
            }
            // In una riga di List ogni pulsante deve rispondere solo al proprio tocco.
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
    }

    private func restore(_ item: Item) {
        guard !working else { return }
        working = true
        Task {
            do {
                let count = try await Self.restore(item.url)
                message = count == 1 ? L("Aggiunto 1 contatto alla rubrica.") : L("Aggiunti \(count) contatti alla rubrica.")
                onRestored()
            } catch {
                message = L("Copia non ripristinata: \(error.localizedDescription)")
            }
            working = false
        }
    }

    private func remove(_ item: Item) {
        do {
            try FileManager.default.removeItem(at: item.url)
            items?.removeAll { $0.id == item.id }
        } catch {
            message = error.localizedDescription
        }
    }

    nonisolated private static func load() async -> [Item] {
        ContactsBackup.list().map { url in
            Item(url: url, date: ContactsBackup.date(of: url), count: try? ContactsBackup.read(url).count)
        }
    }

    nonisolated private static func restore(_ url: URL) async throws -> Int {
        try ContactsBackup.restore(url, into: CNContactStore())
    }
}
