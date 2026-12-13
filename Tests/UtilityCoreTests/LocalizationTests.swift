import XCTest
@testable import UtilityCore

/// Controlli sulle tabelle delle traduzioni (.strings) dei quattro bundle: app, motore, widget, iOS.
/// Legge il testo grezzo con un parser suo (NSDictionary(contentsOf:) terrebbe in silenzio l'ultima
/// di due chiavi uguali) e verifica che gli argomenti (%lld, %@…) del valore corrispondano a quelli
/// della chiave: un argomento sbagliato fa chiudere l'app o mostra testo rotto, e solo a runtime.
/// Stesse regole di scripts/validate-strings.py.
final class LocalizationTests: XCTestCase {

    /// Cartelle con i .lproj, relative alla radice del repository.
    static let tableDirectories = [
        "macOS/Localization",
        "Sources/UtilityCore/Resources",
        "Sources/OmniToolsWidget",
        "iOS/OmniToolsiOS/Localization",
    ]

    struct Entry {
        let key: String
        let value: String
        let line: Int
    }

    struct Spec: Equatable {
        let position: Int?
        let type: String
    }

    // MARK: - Test

    func testTablesParseAndArgumentsMatch() throws {
        let files = Self.tableFiles()
        // Se il percorso della radice fosse sbagliato il test passerebbe senza controllare nulla.
        XCTAssertGreaterThanOrEqual(files.count, 6, "tabelle .strings non trovate: \(files.map(\.path))")
        var total = 0
        for url in files {
            let name = url.pathComponents.suffix(4).joined(separator: "/")
            let data = try Data(contentsOf: url)
            XCTAssertFalse(data.starts(with: [0xEF, 0xBB, 0xBF]), "\(name): BOM in testa al file")
            guard let text = String(data: data, encoding: .utf8) else {
                XCTFail("\(name): non è UTF-8"); continue
            }
            let (entries, errors) = Self.parse(text)
            for e in errors { XCTFail("\(name): \(e)") }
            total += entries.count

            var seen: [String: Entry] = [:]
            for entry in entries {
                if let previous = seen[entry.key], previous.value != entry.value {
                    XCTFail("\(name):\(entry.line): chiave ripetuta con valore diverso (riga \(previous.line)): \(entry.key)")
                }
                seen[entry.key] = seen[entry.key] ?? entry
                for problem in Self.argumentProblems(key: entry.key, value: entry.value) {
                    XCTFail("\(name):\(entry.line): \(problem)")
                }
            }
        }
        XCTAssertGreaterThan(total, 0)
    }

    /// Le tabelle italiane sono identità: chiave = valore, e coprono ogni chiave inglese.
    func testItalianTablesMirrorEnglish() throws {
        for dir in Self.tableDirectories {
            let base = Self.repoRoot.appendingPathComponent(dir)
            let en = base.appendingPathComponent("en.lproj/Localizable.strings")
            guard FileManager.default.fileExists(atPath: en.path) else { continue }
            let it = base.appendingPathComponent("it.lproj/Localizable.strings")
            let enText = try String(contentsOf: en, encoding: .utf8)
            let itText = try String(contentsOf: it, encoding: .utf8)
            let enKeys = Set(Self.parse(enText).entries.map(\.key))
            let itEntries = Self.parse(itText).entries
            XCTAssertEqual(Set(itEntries.map(\.key)), enKeys, "\(dir): it.lproj e en.lproj hanno chiavi diverse")
            for e in itEntries where e.key != e.value {
                XCTFail("\(dir)/it.lproj:\(e.line): valore diverso dalla chiave: \(e.key)")
            }
        }
    }

    /// Il pacchetto risorse del motore contiene davvero le traduzioni (Package.swift: resources,
    /// defaultLocalization) e la tabella inglese si legge.
    func testUtilityCoreBundleHasEnglish() throws {
        let bundle = UtilityCoreLocalization.bundle
        let path = try XCTUnwrap(bundle.path(forResource: "en", ofType: "lproj"), "en.lproj assente nel bundle")
        let en = try XCTUnwrap(Bundle(path: path))
        XCTAssertEqual(en.localizedString(forKey: "normale", value: nil, table: nil), "normal")
        XCTAssertNotNil(bundle.path(forResource: "it", ofType: "lproj"), "it.lproj assente nel bundle")
    }

    /// Il parser e il controllo degli argomenti riconoscono gli errori tipici.
    func testCheckerCatchesMistakes() {
        XCTAssertTrue(Self.argumentProblems(key: "Caldo da %lld minuti.", value: "Hot for %lld minutes.").isEmpty)
        XCTAssertFalse(Self.argumentProblems(key: "Caldo da %lld minuti.", value: "Hot for %@ minutes.").isEmpty)
        XCTAssertTrue(Self.argumentProblems(key: "%@ ha %lld file", value: "%2$lld files in %1$@").isEmpty)
        XCTAssertFalse(Self.argumentProblems(key: "%@ ha %lld file", value: "%lld files in %@").isEmpty)
        XCTAssertFalse(Self.argumentProblems(key: "%@ ha %lld file", value: "%1$lld files in %2$@").isEmpty)
        XCTAssertFalse(Self.argumentProblems(key: "%lld su %lld", value: "%1$lld of").isEmpty)
        XCTAssertTrue(Self.argumentProblems(key: "CPU 50%", value: "CPU 50%").isEmpty)
        XCTAssertFalse(Self.argumentProblems(key: "Uso %lld% di CPU", value: "Use %lld% CPU").isEmpty)
        XCTAssertTrue(Self.argumentProblems(key: "%lld%% usato", value: "%lld%% used").isEmpty)

        XCTAssertFalse(Self.parse("\"a\" = \"b\"\n").errors.isEmpty, "; mancante")
        XCTAssertFalse(Self.parse("\"a\" = \"b\nc\";").errors.isEmpty, "a capo letterale")
        XCTAssertFalse(Self.parse("\"a\" = \"b\\qc\";").errors.isEmpty, "escape non ammesso")
        let ok = Self.parse("/* c */\n// c\n\"a \\\"x\\\"\" = \"b\\n\";\n")
        XCTAssertTrue(ok.errors.isEmpty)
        XCTAssertEqual(ok.entries.first?.key, "a \"x\"")
        XCTAssertEqual(ok.entries.first?.value, "b\n")
    }

    // MARK: - File

    static var repoRoot: URL {
        // …/Tests/UtilityCoreTests/LocalizationTests.swift → radice del repository.
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static func tableFiles() -> [URL] {
        let fm = FileManager.default
        var out: [URL] = []
        for dir in tableDirectories {
            let base = repoRoot.appendingPathComponent(dir)
            guard let lprojs = try? fm.contentsOfDirectory(atPath: base.path) else { continue }
            for lproj in lprojs.sorted() where lproj.hasSuffix(".lproj") {
                let folder = base.appendingPathComponent(lproj)
                let files = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
                for f in files.sorted() where f.hasSuffix(".strings") {
                    out.append(folder.appendingPathComponent(f))
                }
            }
        }
        return out
    }

    // MARK: - Parser (sottoinsieme del formato OpenStep usato da noi)

    static func parse(_ text: String) -> (entries: [Entry], errors: [String]) {
        let c = Array(text.unicodeScalars)
        var i = 0
        var line = 1
        var entries: [Entry] = []
        var errors: [String] = []

        func skipSpaceAndComments() {
            while i < c.count {
                let ch = c[i]
                if ch == "\n" { line += 1; i += 1 }
                else if ch == " " || ch == "\t" || ch == "\r" { i += 1 }
                else if ch == "/", i + 1 < c.count, c[i + 1] == "/" {
                    while i < c.count, c[i] != "\n" { i += 1 }
                } else if ch == "/", i + 1 < c.count, c[i + 1] == "*" {
                    i += 2
                    while i < c.count, !(c[i] == "*" && i + 1 < c.count && c[i + 1] == "/") {
                        if c[i] == "\n" { line += 1 }
                        i += 1
                    }
                    if i >= c.count { errors.append("riga \(line): commento /* non chiuso"); return }
                    i += 2
                } else { return }
            }
        }

        func readString() -> String? {
            let start = line
            i += 1   // virgolette di apertura
            var out = String.UnicodeScalarView()
            while i < c.count {
                let ch = c[i]
                if ch == "\"" { i += 1; return String(out) }
                if ch == "\n" {
                    errors.append("riga \(line): a capo letterale dentro una stringa (usare \\n)")
                    line += 1
                }
                if ch == "\\", i + 1 < c.count {
                    switch c[i + 1] {
                    case "\"": out.append("\"")
                    case "\\": out.append("\\")
                    case "n": out.append("\n")
                    case "t": out.append("\t")
                    default:
                        errors.append("riga \(line): escape non ammesso \\\(c[i + 1])")
                        out.append(c[i + 1])
                    }
                    i += 2
                    continue
                }
                out.append(ch)
                i += 1
            }
            errors.append("riga \(start): stringa non chiusa")
            return nil
        }

        func recover() {
            while i < c.count, c[i] != ";", c[i] != "\n" { i += 1 }
            if i < c.count, c[i] == ";" { i += 1 }
        }

        while true {
            skipSpaceAndComments()
            if i >= c.count { break }
            let entryLine = line
            guard c[i] == "\"" else {
                errors.append("riga \(line): attesa una chiave tra virgolette")
                recover(); continue
            }
            guard let key = readString() else { break }
            skipSpaceAndComments()
            guard i < c.count, c[i] == "=" else {
                errors.append("riga \(entryLine): manca «=» dopo \(key)")
                recover(); continue
            }
            i += 1
            skipSpaceAndComments()
            guard i < c.count, c[i] == "\"" else {
                errors.append("riga \(entryLine): manca il valore per \(key)")
                recover(); continue
            }
            guard let value = readString() else { break }
            var j = i
            while j < c.count, c[j] == " " || c[j] == "\t" || c[j] == "\r" { j += 1 }
            if j < c.count, c[j] == ";" {
                i = j + 1
            } else {
                errors.append("riga \(line): manca «;» dopo \(key)")
                i = j
            }
            entries.append(Entry(key: key, value: value, line: entryLine))
        }
        return (entries, errors)
    }

    // MARK: - Argomenti

    /// Argomenti ammessi: %lld %llu %lf %d %f %@, anche posizionali (%1$@). «%%» è un percento.
    static func specifiers(_ s: String) -> (specs: [Spec], orphans: Int) {
        let c = Array(s.unicodeScalars)
        var specs: [Spec] = []
        var orphans = 0
        var i = 0
        let types = ["lld", "llu", "lf", "d", "f", "@"]   // i più lunghi prima
        func matches(_ t: String, at j: Int) -> Bool {
            let u = Array(t.unicodeScalars)
            return j + u.count <= c.count && Array(c[j..<(j + u.count)]) == u
        }
        while i < c.count {
            guard c[i] == "%" else { i += 1; continue }
            if i + 1 < c.count, c[i + 1] == "%" { i += 2; continue }
            var j = i + 1
            var number = 0
            var hasDigits = false
            while j < c.count, c[j].value >= 48, c[j].value <= 57 {
                if number < 100_000 { number = number * 10 + Int(c[j].value - 48) }   // niente overflow
                hasDigits = true
                j += 1
            }
            var position: Int?
            if hasDigits, j < c.count, c[j] == "$" {
                position = number
                j += 1
            } else {
                j = i + 1
            }
            if let t = types.first(where: { matches($0, at: j) }) {
                specs.append(Spec(position: position, type: t))
                i = j + t.unicodeScalars.count
            } else {
                orphans += 1
                i += 1
            }
        }
        return (specs, orphans)
    }

    static func argumentProblems(key: String, value: String) -> [String] {
        let k = specifiers(key)
        let v = specifiers(value)
        var problems: [String] = []
        if !k.specs.isEmpty {
            if k.orphans > 0 { problems.append("«%» orfano nella chiave: \(key)") }
            if v.orphans > 0 { problems.append("«%» orfano nel valore di: \(key)") }
        }
        if k.specs.contains(where: { $0.position != nil }) {
            return problems + ["chiave con argomenti posizionali: \(key)"]
        }
        let keyTypes = k.specs.map(\.type)
        let positional = v.specs.filter { $0.position != nil }
        if !positional.isEmpty {
            if positional.count != v.specs.count {
                return problems + ["valore che mescola argomenti posizionali e non: \(key)"]
            }
            for s in v.specs {
                let p = s.position!
                if p < 1 || p > keyTypes.count {
                    problems.append("%\(p)$ fuori intervallo (\(keyTypes.count) argomenti): \(key)")
                } else if keyTypes[p - 1] != s.type {
                    problems.append("%\(p)$\(s.type) ma l'argomento \(p) della chiave è %\(keyTypes[p - 1]): \(key)")
                }
            }
            let used = Set(v.specs.compactMap(\.position))
            if keyTypes.indices.contains(where: { !used.contains($0 + 1) }) {
                problems.append("argomenti della chiave non usati nel valore: \(key)")
            }
        } else {
            let valueTypes = v.specs.map(\.type)
            if valueTypes != keyTypes {
                problems.append("argomenti diversi: chiave \(keyTypes) valore \(valueTypes): \(key)")
            } else if valueTypes.count >= 2, value != key {
                problems.append("traduzione con più argomenti senza forma posizionale (%1$…): \(key)")
            }
        }
        return problems
    }
}
