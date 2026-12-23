import Foundation

// Contatti doppi: confronto e anteprima dell'unione, su strutture pure (niente framework Contacts:
// l'app fa da ponte). Tutto in memoria, nessuna rete.
// Regola di fondo: nel dubbio due schede NON sono la stessa persona e due recapiti NON sono lo stesso
// recapito. Un doppione in più si toglie dopo; un numero perso non torna.

/// I dati di un contatto che servono al confronto.
public struct ContactCard: Hashable, Sendable, Identifiable {
    public let id: String
    public var givenName: String
    public var familyName: String
    public var middleName: String
    public var nickname: String
    public var organization: String
    public var jobTitle: String
    /// Valori grezzi, come in rubrica.
    public var phones: [String]
    public var emails: [String]
    /// Già formattati, per confronto e anteprima.
    public var postalAddresses: [String]
    public var urls: [String]
    public var birthday: DateComponents?
    public var hasImage: Bool

    public init(id: String, givenName: String = "", familyName: String = "", middleName: String = "",
                nickname: String = "", organization: String = "", jobTitle: String = "",
                phones: [String] = [], emails: [String] = [], postalAddresses: [String] = [],
                urls: [String] = [], birthday: DateComponents? = nil, hasImage: Bool = false) {
        self.id = id
        self.givenName = givenName
        self.familyName = familyName
        self.middleName = middleName
        self.nickname = nickname
        self.organization = organization
        self.jobTitle = jobTitle
        self.phones = phones
        self.emails = emails
        self.postalAddresses = postalAddresses
        self.urls = urls
        self.birthday = birthday
        self.hasImage = hasImage
    }

    /// Quanti campi pieni: per scegliere chi tenere.
    public var richness: Int {
        let single = [givenName, familyName, middleName, nickname, organization, jobTitle]
        let multiple = phones + emails + postalAddresses + urls
        return (single + multiple).filter { !ContactsDedup.isBlank($0) }.count
            + (birthday == nil ? 0 : 1) + (hasImage ? 1 : 0)
    }

    /// Nome (con il secondo nome) e cognome, senza ripieghi: vuoto se la scheda non ha nome.
    public var personName: String {
        [givenName, middleName, familyName].map(ContactsDedup.collapse).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// «Nome Cognome», oppure azienda, soprannome o primo recapito. Vuoto se la scheda è vuota.
    public var displayName: String {
        let name = [givenName, familyName].map(ContactsDedup.collapse).filter { !$0.isEmpty }.joined(separator: " ")
        let candidates = [name, middleName, organization, nickname] + phones + emails
        return candidates.map(ContactsDedup.collapse).first { !$0.isEmpty } ?? ""
    }
}

/// Schede che probabilmente sono la stessa persona.
public struct ContactDuplicateGroup: Identifiable, Sendable {
    public enum Kind: Sendable { case identical, sameName, sharedContactPoint }
    public let id: UUID
    public let kind: Kind
    /// La prima è quella proposta da tenere (la più ricca).
    public let cards: [ContactCard]
    /// true se ogni coppia di schede ha un telefono o un'email in comune. Quando è false in un gruppo
    /// `sameName` c'è solo il nome: possono essere persone diverse, e l'app lo deve dire.
    public let sharesContactPoint: Bool

    public init(id: UUID = UUID(), kind: Kind, cards: [ContactCard], sharesContactPoint: Bool) {
        self.id = id
        self.kind = kind
        self.cards = cards
        self.sharesContactPoint = sharesContactPoint
    }
}

/// Un dato di una scheda doppia che non trova posto nella scheda tenuta (campo singolo già occupato).
public struct ContactConflict: Hashable, Sendable {
    public enum Field: String, Sendable { case name, nickname, organization, jobTitle, birthday, image }
    public let field: Field
    /// Vuoti entrambi per `.image`.
    public let kept: String
    public let discarded: String

    public init(field: Field, kept: String, discarded: String) {
        self.field = field
        self.kept = kept
        self.discarded = discarded
    }
}

public enum ContactsDedup {

    // MARK: Forme normalizzate

    /// Solo cifre; «00» iniziale tolto (così «0039…» e «+39…» coincidono).
    public static func normalizePhone(_ raw: String) -> String {
        let digits = digitsOnly(raw)
        return digits.hasPrefix("00") ? String(digits.dropFirst(2)) : digits
    }

    /// Uguali, oppure uno finisce con l'altro e il più corto ha almeno 8 cifre (prefisso internazionale
    /// o di zona assente). Serve a PROPORRE un gruppo, non a scartare un numero: per quello c'è `isRedundantPhone`.
    public static func samePhone(_ a: String, _ b: String) -> Bool {
        sameDigits(normalizePhone(a), normalizePhone(b))
    }

    public static func normalizeEmail(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Senza spazi superflui, maiuscole e accenti.
    public static func normalizeName(_ raw: String) -> String {
        collapse(raw).folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
    }

    /// Indirizzo per confronto: spazi, a capo e virgole non contano, il resto sì.
    public static func normalizeAddress(_ raw: String) -> String {
        normalizeName(raw.replacingOccurrences(of: ",", with: " "))
    }

    /// Sito per confronto: maiuscole ignorate solo nel dominio (nel percorso contano), barra finale ignorata.
    public static func normalizeURL(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let hostStart = text.range(of: "://")?.upperBound ?? text.startIndex
        let hostEnd = text[hostStart...].firstIndex(where: { "/?#".contains($0) }) ?? text.endIndex
        let key = text[..<hostEnd].lowercased() + String(text[hostEnd...])
        return key.hasSuffix("/") ? String(key.dropLast()) : key
    }

    /// true solo se aggiungere `other` accanto a `kept` non porterebbe nessuna informazione: stesse cifre,
    /// oppure stesso numero con e senza un vero prefisso internazionale. Più severa di `samePhone`:
    /// «12345678» e «+39 02 12345678» restano tutti e due, e così gli interni («…,,12») e i numeri con lettere.
    public static func isRedundantPhone(_ other: String, given kept: String) -> Bool {
        if hasDialingExtras(other) || hasDialingExtras(kept) { return collapse(other) == collapse(kept) }
        let a = normalizePhone(kept), b = normalizePhone(other)
        if a.isEmpty || b.isEmpty { return collapse(other) == collapse(kept) }
        let keptInternational = isInternational(kept), otherInternational = isInternational(other)
        if keptInternational == otherInternational { return a == b }
        let (full, local) = keptInternational ? (a, b) : (b, a)
        guard local.count >= 8, full.count > local.count, full.hasSuffix(local) else { return false }
        return isCountryCode(String(full.dropLast(local.count)))
    }

    // MARK: Gruppi

    /// Gruppi di probabili doppioni. Dentro un gruppo ogni coppia di schede ha un motivo proprio per
    /// stare insieme (mai solo «a catena»): due familiari con lo stesso numero di casa restano separati
    /// anche se una terza scheda senza nome ha quel numero.
    public static func groups(_ cards: [ContactCard]) -> [ContactDuplicateGroup] {
        let prepared = cards.map(Prepared.init)

        // Indici per chiave: si confrontano solo schede che hanno già qualcosa in comune.
        var bySignature: [String: [Int]] = [:]
        var byName: [String: [Int]] = [:]
        var byContactPoint: [String: [Int]] = [:]
        for (i, p) in prepared.enumerated() where p.richness > 0 {
            bySignature[p.signature, default: []].append(i)
            if let key = p.nameKey { byName[key, default: []].append(i) }
            for key in p.contactKeys { byContactPoint[key, default: []].append(i) }
        }
        // Un recapito presente in decine di schede è un centralino, non una persona.
        byContactPoint = byContactPoint.filter { $0.value.count > 1 && $0.value.count <= maxCardsPerContactPoint }

        func contactNeighbours(_ i: Int) -> Set<Int> {
            var found = Set<Int>()
            for key in prepared[i].contactKeys { found.formUnion(byContactPoint[key] ?? []) }
            found.remove(i)
            return found
        }

        // Una scheda «Rossi» o senza nome che condivide un recapito sia con Mario sia con Luca può essere
        // di uno qualunque dei due: non si propone con nessuno.
        var ambiguous = [Bool](repeating: false, count: prepared.count)
        for i in prepared.indices {
            let me = prepared[i]
            let owners = contactNeighbours(i).filter {
                me.tokens.isStrictSubset(of: prepared[$0].tokens) && sharesContactPoint(me, prepared[$0])
            }.map { prepared[$0].tokens }
            guard owners.count > 1 else { continue }
            ambiguous[i] = owners.indices.contains { a in
                owners[(a + 1)...].contains { !tokensCompatible(owners[a], $0) }
            }
        }

        /// Quanto è forte il motivo per tenere insieme due schede (0 il più forte); nil = nessun motivo.
        func evidence(_ i: Int, _ j: Int) -> Int? {
            let a = prepared[i], b = prepared[j]
            if a.signature == b.signature { return 0 }
            if let key = a.nameKey, key == b.nameKey { return 1 }
            if (ambiguous[i] || ambiguous[j]) && a.tokens != b.tokens { return nil }
            return namesCompatible(a, b) && sharesContactPoint(a, b) ? 2 : nil
        }

        let order = prepared.indices.filter { prepared[$0].richness > 0 }
            .sorted { (-prepared[$0].richness, $0) < (-prepared[$1].richness, $1) }
        var assigned = [Bool](repeating: false, count: prepared.count)
        var result: [ContactDuplicateGroup] = []
        for seed in order where !assigned[seed] {
            var candidates = contactNeighbours(seed)
            candidates.formUnion(bySignature[prepared[seed].signature] ?? [])
            if let key = prepared[seed].nameKey { candidates.formUnion(byName[key] ?? []) }
            candidates.remove(seed)
            let ranked = candidates.filter { !assigned[$0] }
                .compactMap { c -> (rank: Int, index: Int)? in
                    guard let strength = evidence(seed, c) else { return nil }
                    return (rank: strength, index: c)
                }
                .sorted {
                    ($0.rank, -prepared[$0.index].richness, $0.index) < ($1.rank, -prepared[$1.index].richness, $1.index)
                }
            var members = [seed]
            for c in ranked where members.allSatisfy({ evidence($0, c.index) != nil }) { members.append(c.index) }
            guard members.count > 1 else { continue }
            for m in members { assigned[m] = true }
            let sorted = members.sorted { (-prepared[$0].richness, $0) < (-prepared[$1].richness, $1) }
            result.append(ContactDuplicateGroup(kind: kind(of: sorted.map { prepared[$0] }),
                                                cards: sorted.map { cards[$0] },
                                                sharesContactPoint: everyPair(sorted) {
                                                    sharesContactPoint(prepared[$0], prepared[$1])
                                                }))
        }
        let keyed = result.map { (rank: rank($0), name: normalizeName($0.cards[0].displayName), group: $0) }
        return keyed.sorted { ($0.rank, $0.name) < ($1.rank, $1.name) }.map { $0.group }
    }

    // MARK: Unione

    /// Anteprima dell'unione: i dati della scheda tenuta non cambiano mai; si aggiungono i recapiti che le
    /// mancano e si riempiono i campi singoli vuoti dal primo doppione che li ha.
    /// Applicarla di nuovo sul suo risultato non aggiunge altro.
    public static func mergePreview(keep: ContactCard, absorbing: [ContactCard]) -> ContactCard {
        var merged = keep
        for card in absorbing {
            fillName(of: &merged, from: card)
            if isBlank(merged.nickname) { merged.nickname = card.nickname }
            if isBlank(merged.organization) { merged.organization = card.organization }
            if isBlank(merged.jobTitle) { merged.jobTitle = card.jobTitle }
            if merged.birthday == nil { merged.birthday = card.birthday }
            if card.hasImage { merged.hasImage = true }
            merged.phones = adding(card.phones, to: merged.phones) { isRedundantPhone($0, given: $1) }
            merged.emails = adding(card.emails, to: merged.emails) { normalizeEmail($0) == normalizeEmail($1) }
            merged.postalAddresses = adding(card.postalAddresses, to: merged.postalAddresses) {
                normalizeAddress($0) == normalizeAddress($1)
            }
            merged.urls = adding(card.urls, to: merged.urls) { normalizeURL($0) == normalizeURL($1) }
        }
        return merged
    }

    /// I dati dei doppioni che NON entrano nella scheda tenuta: campi singoli già occupati da un valore diverso.
    /// Le foto non si possono confrontare qui: ogni foto in più è segnalata, l'app toglie quelle uguali.
    public static func conflicts(keep: ContactCard, absorbing: [ContactCard]) -> [ContactConflict] {
        let merged = mergePreview(keep: keep, absorbing: absorbing)
        let mergedName = Set(nameWords(merged.personName))
        var found: [ContactConflict] = []
        func add(_ field: ContactConflict.Field, kept: String, discarded: String) {
            let conflict = ContactConflict(field: field, kept: kept, discarded: discarded)
            if !found.contains(conflict) { found.append(conflict) }
        }
        func compare(_ field: ContactConflict.Field, _ kept: String, _ other: String) {
            guard !isBlank(other), collapse(kept).lowercased() != collapse(other).lowercased() else { return }
            add(field, kept: collapse(kept), discarded: collapse(other))
        }
        var photoTaken = keep.hasImage
        for card in absorbing {
            if !Set(nameWords(card.personName)).isSubset(of: mergedName) {
                add(.name, kept: merged.personName, discarded: card.personName)
            }
            compare(.nickname, merged.nickname, card.nickname)
            compare(.organization, merged.organization, card.organization)
            compare(.jobTitle, merged.jobTitle, card.jobTitle)
            if let kept = merged.birthday, let other = card.birthday, !covers(kept, other) {
                add(.birthday, kept: birthdayText(kept), discarded: birthdayText(other))
            }
            if card.hasImage {
                if photoTaken { add(.image, kept: "", discarded: "") }
                photoTaken = true
            }
        }
        return found
    }

    /// «12 maggio 1980», o «12 maggio» se l'anno manca.
    public static func birthdayText(_ date: DateComponents) -> String {
        guard let day = date.day, let month = date.month else {
            return [date.day, date.month, date.year].compactMap { $0 }.map { "\($0)" }.joined(separator: "/")
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        // Senza anno se ne usa uno bisestile, così il 29 febbraio esiste.
        let full = DateComponents(year: date.year ?? 2000, month: month, day: day, hour: 12)
        guard let instant = calendar.date(from: full) else { return "\(day)/\(month)" }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = UtilityCoreLocalization.displayLocale
        formatter.setLocalizedDateFormatFromTemplate(date.year == nil ? "dMMMM" : "dMMMMyyyy")
        return formatter.string(from: instant)
    }

    // MARK: Interni

    /// Oltre questo numero di schede un recapito condiviso è un centralino.
    private static let maxCardsPerContactPoint = 40

    static func collapse(_ text: String) -> String {
        text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Parole del nome con gli accenti (per i conflitti: «Niccolò» e «Niccolo» si segnalano).
    private static func nameWords(_ name: String) -> [String] {
        collapse(name).lowercased().split(separator: " ").map(String.init)
    }

    private static func digitsOnly(_ raw: String) -> String {
        var digits = ""
        for scalar in raw.unicodeScalars where scalar.properties.generalCategory == .decimalNumber {
            if let value = scalar.properties.numericValue { digits += String(Int(value)) }
        }
        return digits
    }

    private static func sameDigits(_ a: String, _ b: String) -> Bool {
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        let (long, short) = a.count > b.count ? (a, b) : (b, a)
        return short.count >= 8 && long.hasSuffix(short)
    }

    private static func isInternational(_ raw: String) -> Bool {
        raw.contains("+") || digitsOnly(raw).hasPrefix("00")
    }

    /// Lettere, «*», «#», pause e interni: cifre uguali non vogliono dire numero uguale.
    private static func hasDialingExtras(_ raw: String) -> Bool {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.contains { scalar in
            switch scalar.properties.generalCategory {
            // Anche i caratteri invisibili che iOS inserisce attorno ai numeri.
            case .decimalNumber, .spaceSeparator, .dashPunctuation, .format, .control: return false
            default: return !"+()./".unicodeScalars.contains(scalar)
            }
        }
    }

    /// Prefissi internazionali: 1 e 7; quelli a due cifre elencati; tutti gli altri a tre cifre.
    private static func isCountryCode(_ code: String) -> Bool {
        let twoDigits: Set<String> = [
            "20", "27", "30", "31", "32", "33", "34", "36", "39", "40", "41", "43", "44", "45", "46", "47", "48", "49",
            "51", "52", "53", "54", "55", "56", "57", "58", "60", "61", "62", "63", "64", "65", "66",
            "81", "82", "84", "86", "90", "91", "92", "93", "94", "95", "98",
        ]
        switch code.count {
        case 1: return code == "1" || code == "7"
        case 2: return twoDigits.contains(code)
        case 3: return !["0", "1", "7"].contains(String(code.prefix(1))) && !twoDigits.contains(String(code.prefix(2)))
        default: return false
        }
    }

    private static func adding(_ extra: [String], to kept: [String],
                               isRedundant: (_ new: String, _ existing: String) -> Bool) -> [String] {
        var all = kept
        for value in extra where !isBlank(value) && !all.contains(where: { isRedundant(value, $0) }) {
            all.append(value)
        }
        return all
    }

    /// Completa il nome senza mai mescolare due persone: solo se i due nomi sono compatibili, e senza
    /// ripetere parole già presenti («Mario Rossi» scritto tutto nel campo nome).
    private static func fillName(of merged: inout ContactCard, from card: ContactCard) {
        let current = Set(nameWords(normalizeName(merged.personName)))
        guard tokensCompatible(current, Set(nameWords(normalizeName(card.personName)))) else { return }
        func fill(_ field: WritableKeyPath<ContactCard, String>) {
            guard isBlank(merged[keyPath: field]), !isBlank(card[keyPath: field]),
                  current.isDisjoint(with: nameWords(normalizeName(card[keyPath: field]))) else { return }
            merged[keyPath: field] = card[keyPath: field]
        }
        fill(\.givenName)
        fill(\.middleName)
        fill(\.familyName)
    }

    /// Il giorno tenuto contiene già l'altro (stesso giorno e mese; l'anno manca o è uguale).
    private static func covers(_ kept: DateComponents, _ other: DateComponents) -> Bool {
        kept.day == other.day && kept.month == other.month && (other.year == nil || other.year == kept.year)
    }

    /// Una scheda con le forme normalizzate già calcolate.
    private struct Prepared {
        let card: ContactCard
        let richness: Int
        let tokens: Set<String>
        /// Nome + cognome, solo se ci sono tutti e due: mai unire per il solo nome di battesimo.
        let nameKey: String?
        let nickname: String
        let organization: String
        /// Numeri confrontabili: niente interni o lettere, niente numeri brevi di servizio.
        let phones: [String]
        let emails: Set<String>
        let contactKeys: Set<String>
        let signature: String

        init(_ card: ContactCard) {
            self.card = card
            richness = card.richness
            tokens = Set(ContactsDedup.nameWords(ContactsDedup.normalizeName(card.personName)))
            let given = ContactsDedup.normalizeName(card.givenName)
            let family = ContactsDedup.normalizeName(card.familyName)
            nameKey = given.isEmpty || family.isEmpty ? nil : given + "|" + family
            nickname = ContactsDedup.normalizeName(card.nickname)
            organization = ContactsDedup.normalizeName(card.organization)
            phones = card.phones.filter { !ContactsDedup.hasDialingExtras($0) }
                .map(ContactsDedup.normalizePhone).filter { $0.count >= 6 }
            emails = Set(card.emails.map(ContactsDedup.normalizeEmail).filter { !$0.isEmpty })
            // Le ultime 8 cifre bastano a trovare i candidati; il confronto vero lo fa sameDigits.
            contactKeys = Set(phones.map { "t" + String($0.suffix(8)) }).union(emails.map { "e" + $0 })
            let singles = [given, family, ContactsDedup.normalizeName(card.middleName), nickname, organization,
                           ContactsDedup.normalizeName(card.jobTitle)]
            let lists = [
                card.phones.map { ContactsDedup.hasDialingExtras($0) ? $0 : ContactsDedup.normalizePhone($0) },
                Array(emails),
                card.postalAddresses.map(ContactsDedup.normalizeAddress),
                card.urls.map(ContactsDedup.normalizeURL),
            ].map { Set($0).sorted().joined(separator: "\u{1F}") }
            let birthday = "\(card.birthday?.day ?? 0)/\(card.birthday?.month ?? 0)/\(card.birthday?.year ?? 0)"
            signature = (singles + lists + [birthday, card.hasImage ? "1" : "0"]).joined(separator: "\u{1E}")
        }
    }

    private static func sharesContactPoint(_ a: Prepared, _ b: Prepared) -> Bool {
        if !a.emails.isDisjoint(with: b.emails) { return true }
        return a.phones.contains { phone in b.phones.contains { sameDigits(phone, $0) } }
    }

    /// Uno dei due è vuoto, o le parole di uno sono tutte nell'altro («Mario» e «Mario Rossi»).
    /// A parole intere: «Anna» non è contenuta in «Annamaria».
    private static func tokensCompatible(_ a: Set<String>, _ b: Set<String>) -> Bool {
        a.isSubset(of: b) || b.isSubset(of: a)
    }

    private static func namesCompatible(_ a: Prepared, _ b: Prepared) -> Bool {
        guard a.tokens.isEmpty && b.tokens.isEmpty else { return tokensCompatible(a.tokens, b.tokens) }
        // Nessuna delle due ha un nome: «Mamma» e «Papà», o due aziende, con lo stesso numero di casa.
        func agree(_ x: String, _ y: String) -> Bool { x.isEmpty || y.isEmpty || x == y }
        return agree(a.nickname, b.nickname) && agree(a.organization, b.organization)
    }

    private static func everyPair(_ indices: [Int], _ test: (Int, Int) -> Bool) -> Bool {
        indices.indices.allSatisfy { i in indices[(i + 1)...].allSatisfy { test(indices[i], $0) } }
    }

    private static func kind(of cards: [Prepared]) -> ContactDuplicateGroup.Kind {
        if everyPair(Array(cards.indices), { identical(cards[$0], cards[$1]) }) { return .identical }
        if let key = cards[0].nameKey, cards.allSatisfy({ $0.nameKey == key }) { return .sameName }
        return .sharedContactPoint
    }

    /// Stessi dati in tutti i campi, a parte la grafia (maiuscole, spazi, prefisso internazionale).
    private static func identical(_ a: Prepared, _ b: Prepared) -> Bool {
        if a.signature == b.signature { return true }
        guard a.nameKey == b.nameKey, a.tokens == b.tokens, a.nickname == b.nickname,
              a.organization == b.organization, a.emails == b.emails,
              a.card.hasImage == b.card.hasImage,
              normalizeName(a.card.givenName) == normalizeName(b.card.givenName),
              normalizeName(a.card.jobTitle) == normalizeName(b.card.jobTitle),
              a.card.birthday?.day == b.card.birthday?.day, a.card.birthday?.month == b.card.birthday?.month,
              a.card.birthday?.year == b.card.birthday?.year,
              Set(a.card.postalAddresses.map(normalizeAddress)) == Set(b.card.postalAddresses.map(normalizeAddress)),
              Set(a.card.urls.map(normalizeURL)) == Set(b.card.urls.map(normalizeURL)) else { return false }
        func allIn(_ x: [String], _ y: [String]) -> Bool {
            x.allSatisfy { phone in y.contains { isRedundantPhone(phone, given: $0) } }
        }
        return allIn(a.card.phones, b.card.phones) && allIn(b.card.phones, a.card.phones)
    }

    /// Ordine nell'elenco: prima i casi sicuri, per ultimi gli omonimi.
    private static func rank(_ group: ContactDuplicateGroup) -> Int {
        switch group.kind {
        case .identical: return 0
        case .sameName: return group.sharesContactPoint ? 1 : 3
        case .sharedContactPoint: return 2
        }
    }
}

/// Foto nelle copie di sicurezza: iOS non la mette da solo nel vCard che esporta.
public enum ContactVCard {
    public static func hasPhoto(_ card: String) -> Bool {
        card.range(of: "(?im)^(item[0-9]+\\.)?PHOTO[;:]", options: .regularExpression) != nil
    }

    /// Il testo di UN contatto (vCard 3.0) con la foto prima di «END:VCARD»; invariato se ne ha già una,
    /// nil se il testo non è un vCard completo.
    public static func adding(photo: Data, to card: String) -> String? {
        guard let end = card.range(of: "END:VCARD", options: [.backwards, .caseInsensitive]) else { return nil }
        if photo.isEmpty || hasPhoto(card) { return card }
        var head = String(card[..<end.lowerBound])
        // Sugli scalari: in Swift «\r\n» è un carattere solo e hasSuffix("\n") direbbe di no.
        if head.unicodeScalars.last != "\n" { head += "\r\n" }
        return head + photoProperty(photo) + String(card[end.lowerBound...])
    }

    /// Riga PHOTO ripiegata a 75 caratteri: le righe di seguito cominciano con uno spazio.
    static func photoProperty(_ photo: Data) -> String {
        let type = photo.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "PNG" : (photo.starts(with: [0x47, 0x49, 0x46]) ? "GIF" : "JPEG")
        let line = Array("PHOTO;ENCODING=b;TYPE=\(type):".utf8) + Array(photo.base64EncodedData())
        var folded: [UInt8] = []
        folded.reserveCapacity(line.count + line.count / 20)
        var start = 0
        while start < line.count {
            let room = start == 0 ? 75 : 74
            let stop = min(start + room, line.count)
            if start > 0 { folded.append(0x20) }
            folded.append(contentsOf: line[start..<stop])
            folded.append(contentsOf: [0x0D, 0x0A])
            start = stop
        }
        return String(decoding: folded, as: UTF8.self)
    }
}
