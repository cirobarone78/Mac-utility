import Foundation

/// Nasconde i dati personali riconoscibili (nomi di persona, codici fiscali, email, telefoni, IBAN,
/// date di nascita) prima che un testo parta verso un servizio di AI, e li rimette al loro posto
/// nelle risposte, solo su questo dispositivo.
///
/// Ogni valore diventa un segnaposto numerato, per esempio `[persona 1]` o `[codice fiscale 1]`.
/// Lo stesso valore (senza distinguere maiuscole e minuscole) riceve sempre lo stesso segnaposto
/// all'interno della stessa istanza: i file di uno stesso invio restano coerenti tra loro.
///
/// È una protezione in più, non perfetta: un cognome isolato o un nome poco comune possono sfuggire.
public struct Pseudonymizer: Sendable {
    /// "tipo|valore normalizzato" → segnaposto.
    private var placeholderForValue: [String: String] = [:]
    /// Segnaposto in minuscolo → valore originale (con i separatori interni sostituiti da spazi).
    private var originalForPlaceholder: [String: String] = [:]
    private var counters: [String: Int] = [:]

    public init() {}

    /// Nessuna sostituzione fatta finora.
    public var isEmpty: Bool { originalForPlaceholder.isEmpty }

    /// Sostituisce i dati personali riconoscibili con segnaposto numerati e ricorda la corrispondenza.
    public mutating func mask(_ text: String) -> String {
        var s = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        s = substitute(s, kind: "IBAN", hits: Self.ibanHits(s))
        s = substitute(s, kind: "codice fiscale", hits: Self.fiscalCodeHits(s))
        s = substitute(s, kind: "email", hits: Self.emailHits(s))
        s = substitute(s, kind: "telefono", hits: Self.phoneHits(s))
        s = substitute(s, kind: "data di nascita", hits: Self.birthDateHits(s))
        s = substitute(s, kind: "persona", hits: Self.titledPersonHits(s))
        s = substitute(s, kind: "persona", hits: Self.namedPersonHits(s))
        return s
    }

    /// Rimette i valori originali nei segnaposto (per i testi proposti dall'AI).
    /// I segnaposto sconosciuti restano come sono.
    /// Una persona torna nella forma in cui è apparsa la prima volta, con i separatori interni
    /// sostituiti da uno spazio («Rossi_Mario» torna «Rossi Mario»).
    public func unmask(_ text: String) -> String {
        guard !originalForPlaceholder.isEmpty else { return text }
        let ns = text as NSString
        let out = NSMutableString(string: text)
        for m in Self.matches(Self.placeholderPattern, in: text).reversed() {
            if let original = originalForPlaceholder[ns.substring(with: m.range).lowercased()] {
                out.replaceCharacters(in: m.range, with: original)
            }
        }
        return out as String
    }

    // MARK: - Sostituzione

    struct Hit {
        let range: NSRange
        /// Valore normalizzato per riconoscere lo stesso dato scritto in modi diversi.
        let key: String
        /// Il valore da rimettere al posto del segnaposto.
        let original: String
    }

    /// `hits` devono essere in ordine crescente e non sovrapposti.
    private mutating func substitute(_ text: String, kind: String, hits: [Hit]) -> String {
        guard !hits.isEmpty else { return text }
        // I numeri si assegnano nell'ordine di lettura; le sostituzioni si fanno dal fondo
        // così gli intervalli ancora da sostituire restano validi.
        var labelled: [(range: NSRange, label: String)] = []
        for hit in hits {
            labelled.append((hit.range, placeholder(kind: kind, key: hit.key, original: hit.original)))
        }
        let out = NSMutableString(string: text)
        for item in labelled.reversed() {
            out.replaceCharacters(in: item.range, with: item.label)
        }
        return out as String
    }

    private mutating func placeholder(kind: String, key: String, original: String) -> String {
        let valueKey = kind + "|" + key.lowercased()
        if let existing = placeholderForValue[valueKey] { return existing }
        let n = (counters[kind] ?? 0) + 1
        counters[kind] = n
        let label = "[\(kind) \(n)]"
        placeholderForValue[valueKey] = label
        originalForPlaceholder[label.lowercased()] = original
        return label
    }

    // MARK: - Riconoscimento

    static func regex(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: options)
    }

    static func matches(_ regex: NSRegularExpression?, in text: String) -> [NSTextCheckingResult] {
        guard let regex else { return [] }
        return regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }

    static let placeholderPattern = regex(
        #"\[(?:persona|codice fiscale|email|telefono|IBAN|data di nascita) \d+\]"#, .caseInsensitive)

    /// IBAN italiano, compatto o con gli spazi ogni 4 caratteri (27 caratteri in tutto).
    static let iban = regex(
        #"(?<![A-Za-z0-9])IT\d{2} ?[A-Z]\d{3} ?\d{4} ?\d{3}[0-9A-Z] ?[0-9A-Z]{4} ?[0-9A-Z]{4} ?[0-9A-Z]{3}(?![A-Za-z0-9])"#,
        .caseInsensitive)

    static let fiscalCode = regex(
        #"(?<![A-Za-z0-9])[A-Z]{6}\d{2}[A-EHLMPRST]\d{2}[A-Z]\d{3}[A-Z](?![A-Za-z0-9])"#, .caseInsensitive)

    static let email = regex(
        #"[A-Z0-9._%+\-]+@[A-Z0-9\-]+(?:\.[A-Z0-9\-]+)*\.[A-Z]{2,}"#, .caseInsensitive)

    /// Una sequenza massimale di cifre con eventuale «+» iniziale e separatori spazio, punto o trattino.
    static let digitRun = regex(#"(?<![\d+])\+?\d(?:[ .\-]?\d)*"#)

    /// Forme di data che non devono mai diventare un telefono.
    static let dateShape = regex(
        #"(?<!\d)(?:\d{4}-\d{2}-\d{2}|\d{2}[.\-]\d{2}[.\-]\d{4}|(?:19|20)\d{6})(?!\d)"#)

    /// Una data preceduta entro 20 caratteri da «nato/nata», «nascita», «DN», «d.n.».
    static let birthDate = regex(
        #"(?<!\p{L})(?:nat[oa]|nascita|dn|d\.n\.)(?!\p{L}).{0,20}?(?<!\d)(\d{1,2}[/.\-]\d{1,2}[/.\-]\d{4}|\d{4}-\d{2}-\d{2})(?!\d)"#,
        .caseInsensitive)

    /// Un titolo (dott., prof., sig.ra, paziente…) seguito da una o due parole con l'iniziale maiuscola.
    static let titled = regex(
        #"(?<!\p{L})(?i:dottoressa|dottore|dottor|dott\.?ssa|dott|dr|professoressa|professore|prof\.?ssa|prof|signora|signore|signor|sig\.?ra|sig|paziente|pz)(?:[.:][ _\-]*|[ _\-]+)(\p{Lu}[\p{L}'’]*)(?:[ _\-]+(\p{Lu}[\p{L}'’]*))?"#)

    /// Un segnaposto già inserito (resta un blocco unico) oppure una parola tra i separatori.
    static let token = regex(#"\[[^\[\]]*\]|[^\s_\-.,;:()\[\]/"«»!?]+"#)

    static func ibanHits(_ s: String) -> [Hit] {
        let ns = s as NSString
        return matches(iban, in: s).map { m in
            let value = ns.substring(with: m.range)
            return Hit(range: m.range, key: value.replacingOccurrences(of: " ", with: ""), original: value)
        }
    }

    static func fiscalCodeHits(_ s: String) -> [Hit] {
        let ns = s as NSString
        return matches(fiscalCode, in: s).map { m in
            let value = ns.substring(with: m.range)
            return Hit(range: m.range, key: value, original: value)
        }
    }

    static func emailHits(_ s: String) -> [Hit] {
        let ns = s as NSString
        return matches(email, in: s).map { m in
            let value = ns.substring(with: m.range)
            return Hit(range: m.range, key: value, original: value)
        }
    }

    /// Da 9 a 13 cifre in tutto; mai date (aaaa-mm-gg, gg.mm.aaaa, aaaammgg) né numeri più corti.
    static func phoneHits(_ s: String) -> [Hit] {
        let ns = s as NSString
        var hits: [Hit] = []
        for m in matches(digitRun, in: s) {
            let value = ns.substring(with: m.range)
            let digits = value.filter(\.isNumber)
            guard (9...13).contains(digits.count), matches(dateShape, in: value).isEmpty else { continue }
            hits.append(Hit(range: m.range, key: digits, original: value))
        }
        return hits
    }

    static func birthDateHits(_ s: String) -> [Hit] {
        let ns = s as NSString
        var hits: [Hit] = []
        for m in matches(birthDate, in: s) {
            let range = m.range(at: 1)
            guard range.location != NSNotFound else { continue }
            let value = ns.substring(with: range)
            hits.append(Hit(range: range, key: value, original: value))
        }
        return hits
    }

    static func titledPersonHits(_ s: String) -> [Hit] {
        let ns = s as NSString
        var hits: [Hit] = []
        for m in matches(titled, in: s) {
            let first = m.range(at: 1)
            guard first.location != NSNotFound else { continue }
            let firstWord = ns.substring(with: first)
            guard firstWord.count >= 2, !stopwords.contains(firstWord.lowercased()) else { continue }
            var range = first
            var words = [firstWord]
            let second = m.range(at: 2)
            if second.location != NSNotFound {
                let secondWord = ns.substring(with: second)
                if secondWord.count >= 2, !stopwords.contains(secondWord.lowercased()) {
                    range = NSRange(location: first.location, length: NSMaxRange(second) - first.location)
                    words.append(secondWord)
                }
            }
            let original = words.joined(separator: " ")
            hits.append(Hit(range: range, key: original, original: original))
        }
        return hits
    }

    /// Un nome proprio dell'elenco, unito alla parola accanto (prima e/o dopo) se ha l'aspetto
    /// di un cognome: «Rossi Mario», «Mario_Rossi», «ROSSI MARIO» diventano una sola persona.
    static func namedPersonHits(_ s: String) -> [Hit] {
        let ns = s as NSString
        let tokens = matches(token, in: s).map { (range: $0.range, text: ns.substring(with: $0.range)) }
        var spans: [(lo: Int, hi: Int)] = []
        for (i, t) in tokens.enumerated() where isGivenName(t.text) {
            var lo = i, hi = i
            if i > 0, looksLikeSurname(tokens[i - 1].text) { lo = i - 1 }
            if i + 1 < tokens.count, looksLikeSurname(tokens[i + 1].text) { hi = i + 1 }
            if let last = spans.last, lo <= last.hi {
                spans[spans.count - 1].hi = max(last.hi, hi)
            } else {
                spans.append((lo, hi))
            }
        }
        return spans.map { span in
            let start = tokens[span.lo].range.location
            let range = NSRange(location: start, length: NSMaxRange(tokens[span.hi].range) - start)
            let original = tokens[span.lo...span.hi].map { $0.text }.joined(separator: " ")
            return Hit(range: range, key: original, original: original)
        }
    }

    static func isGivenName(_ word: String) -> Bool {
        guard word.count >= 3, word.allSatisfy(\.isLetter) else { return false }
        let lower = word.lowercased()
        guard givenNames.contains(lower) else { return false }
        // Nomi che sono anche parole comuni («bruno», «franco», «ali»): solo con l'iniziale maiuscola.
        return !capitalizedOnly.contains(lower) || word.first?.isUppercase == true
    }

    static func looksLikeSurname(_ word: String) -> Bool {
        guard word.count >= 2, word.first?.isUppercase == true,
              word.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "’" }) else { return false }
        return !stopwords.contains(word.lowercased())
    }

    private static func words(_ list: String) -> Set<String> {
        Set(list.split(whereSeparator: { $0 == " " || $0 == "\n" }).map { String($0) })
    }

    /// Nomi propri comuni in Italia (italiani e stranieri), in minuscolo.
    static let givenNames: Set<String> = words("""
    mario giuseppe giovanni antonio francesco luca marco andrea paolo alessandro lorenzo matteo leonardo \
    riccardo gabriele tommaso edoardo federico davide simone stefano roberto massimo fabio claudio daniele \
    enrico alberto angelo carlo domenico emanuele filippo franco gianluca giorgio luigi maurizio michele \
    nicola pietro raffaele salvatore sergio vincenzo gennaro pasquale ciro carmine rocco saverio gaetano \
    alfonso aniello biagio bruno cesare corrado dario diego emilio ernesto fabrizio fausto ferdinando flavio \
    gianni giacomo gianfranco gino giulio guido ignazio ivan jacopo lucio luciano manuel marcello mattia \
    mauro nicolò niccolò nino orazio ottavio piero pierluigi renato renzo rino rosario samuele sebastiano \
    silvio tiziano umberto valerio vittorio walter alessio christian cristian elia enzo ettore gabriel \
    giancarlo gioele ugo achille adriano agostino alfredo arturo attilio beniamino calogero ciriaco cosimo \
    damiano elio eugenio ezio gerardo giampaolo gianmarco graziano italo loris martino nunzio oreste \
    osvaldo raimondo rodolfo settimio tullio valentino virgilio vito \
    maria anna giulia francesca sara laura chiara valentina alessandra elena rosa lucia carmela concetta \
    immacolata assunta teresa sofia martina giorgia alice emma ginevra beatrice ludovica matilde camilla \
    elisa federica silvia paola roberta simona monica barbara cristina daniela patrizia antonella angela \
    rita giovanna giuseppina raffaella michela manuela marta nadia ilaria irene veronica vanessa debora \
    deborah erika erica eleonora elisabetta emanuela fabiana filomena gabriella gaia graziella ida ines \
    isabella lorenza loredana luisa margherita mariangela marisa melissa miriam nicoletta noemi rebecca \
    rossella sabrina stefania tiziana viviana annalisa annamaria antonietta carla caterina cinzia claudia \
    donatella enza franca gina iolanda lidia lina livia lucrezia nunzia ornella pina rachele rosaria \
    rosanna rosalba sonia susanna tina adele agnese agata angelica arianna carolina diana elvira eva \
    flavia giada jessica letizia lisa mirella rosetta sabina sandra virginia benedetta ilenia jennifer \
    katia maddalena mara mariella pamela tamara valeria clara enrica giuliana luciana maura mariagrazia \
    marilena \
    john james michael david robert william peter thomas paul mark daniel joseph charles christopher \
    matthew anthony steven andrew kevin brian george edward richard mary elizabeth patricia sarah emily \
    linda susan karen sophie marie jean pierre hans mohamed mohammed muhammad ahmed ali hassan omar \
    youssef fatima aisha ana olga irina natalia svetlana sergei dmitri andrei ion mihai ioana jose josé \
    juan carlos luis pedro jorge miguel carmen
    """)

    /// Nomi che sono anche parole comuni: contano solo con l'iniziale maiuscola.
    static let capitalizedOnly: Set<String> = words(
        "rosa bruno franco franca angelo angela lisa ali mark ion carmen tina gina lina eva ida"
    )

    /// Parole che non fanno mai parte di un nome di persona, in minuscolo.
    static let stopwords: Set<String> = words("""
    referto referti fattura fatture ecografia esame esami visita lettera certificato analisi copia \
    scansione documento documenti foto pagina ricevuta contratto preventivo modulo allegato nota appunti \
    verbale relazione prescrizione ricetta esito risultati consenso dimissione cartella clinica ospedale \
    asl del della dello dei degli delle di da dal dalla per con il la lo gli le un una uno ed al alla \
    in nel nella su dott dottor dottore dottssa dottoressa dr prof professore professoressa sig sigra \
    signor signora signore gennaio febbraio marzo aprile maggio giugno luglio agosto settembre ottobre \
    novembre dicembre lunedì lunedi martedì martedi mercoledì mercoledi giovedì giovedi venerdì venerdi \
    sabato domenica report scan img screenshot schermata whatsapp final finale bozza gentile caro cara \
    egregio spett ciao buongiorno salve copy new nuovo nuova image photo video audio senza titolo untitled \
    document invoice receipt pdf jpg jpeg png heic gif tif tiff doc docx xls xlsx ppt pptx txt rtf csv \
    zip mov mp4 mp3 m4a wav tac rmn rm rx ecg eeg emg pet eco ct mri cv id ok
    """)
}
