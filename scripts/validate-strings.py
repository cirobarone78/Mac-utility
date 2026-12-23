#!/usr/bin/env python3
"""Controlla i file .strings delle traduzioni (Localizable, InfoPlist, ServicesMenu, AppShortcuts, frammenti).

Uso:  python3 -I scripts/validate-strings.py <file.strings> [altri…]
      python3 -I scripts/validate-strings.py --all      (tutti i .strings dei cinque bundle)

Errori (codice d'uscita 1): sintassi, BOM, «;» mancante, a capo letterale dentro una stringa,
escape non ammessi (solo \\" \\\\ \\n \\t), stessa chiave con valori diversi, «%» orfano in una
voce con argomenti, specifier del valore diversi da quelli della chiave (tipo e ordine; con i
posizionali %1$@ ogni posizione deve avere il tipo dell'argomento corrispondente della chiave),
valore tradotto con ≥2 argomenti senza forma posizionale, segnaposto ${nome} (App Intents) diversi
tra chiave e valore.
Avvisi (non bloccano): chiave ripetuta con lo stesso valore, «%%» in una voce senza argomenti.

Solo libreria standard: gira anche con `python3 -I` (niente import dalla cartella dello script).
"""
import os
import re
import sys

# Specifier ammessi (brief §0.4/§1): %lld %llu %d %@ %lf %f, anche posizionali (%1$@). Niente flag,
# larghezza o precisione: così «50% di» non viene mai scambiato per un argomento.
SPEC_RE = re.compile(r"%(?:(\d+)\$)?(lld|llu|lf|d|f|@)")

ALLOWED_ESCAPES = {'"': '"', '\\': '\\', 'n': '\n', 't': '\t'}

# Dove stanno le tabelle dei cinque bundle (relative alla radice del repo).
BUNDLE_DIRS = {
    "app": "macOS/Localization",
    "core": "Sources/UtilityCore/Resources",
    "widget": "Sources/OmniToolsWidget",
    "ios": "iOS/OmniToolsiOS/Localization",
    "widgetios": "iOS/OmniToolsWidgetiOS/Localization",
}


class Diag:
    def __init__(self):
        self.errors = []
        self.warnings = []

    def error(self, path, line, msg):
        self.errors.append(f"{path}:{line}: errore: {msg}")

    def warn(self, path, line, msg):
        self.warnings.append(f"{path}:{line}: avviso: {msg}")


def parse_strings(path, diag):
    """Restituisce [(chiave, valore, riga)] dopo l'unescape. Gli errori finiscono in `diag`."""
    with open(path, "rb") as f:
        raw = f.read()
    if raw.startswith(b"\xef\xbb\xbf"):
        diag.error(path, 1, "BOM UTF-8 in testa al file (salvare senza BOM)")
        raw = raw[3:]
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as e:
        diag.error(path, 1, f"il file non è UTF-8 valido ({e})")
        return []

    entries = []
    i, n, line = 0, len(text), 1

    def skip_ws_and_comments():
        nonlocal i, line
        while i < n:
            c = text[i]
            if c == "\n":
                line += 1
                i += 1
            elif c in " \t\r":
                i += 1
            elif text.startswith("//", i):
                j = text.find("\n", i)
                i = n if j < 0 else j
            elif text.startswith("/*", i):
                j = text.find("*/", i + 2)
                if j < 0:
                    diag.error(path, line, "commento /* … non chiuso")
                    i = n
                    return
                line += text.count("\n", i, j)
                i = j + 2
            else:
                return

    def read_string():
        """Legge una stringa tra virgolette a partire da text[i] == '"'. None se rotta."""
        nonlocal i, line
        start_line = line
        i += 1
        out = []
        while i < n:
            c = text[i]
            if c == '"':
                i += 1
                return "".join(out)
            if c == "\n":
                diag.error(path, line, "a capo letterale dentro una stringa (usare \\n)")
                line += 1
                out.append(c)
                i += 1
                continue
            if c == "\\":
                if i + 1 >= n:
                    break
                e = text[i + 1]
                if e in ALLOWED_ESCAPES:
                    out.append(ALLOWED_ESCAPES[e])
                else:
                    diag.error(path, line, f"escape non ammesso \\{e} (ammessi: \\\" \\\\ \\n \\t)")
                    out.append(e)
                i += 2
                continue
            out.append(c)
            i += 1
        diag.error(path, start_line, "stringa non chiusa")
        return None

    def recover():
        """Dopo un errore di sintassi salta fino al prossimo «;» o a capo."""
        nonlocal i, line
        while i < n and text[i] not in ";\n":
            i += 1
        if i < n and text[i] == ";":
            i += 1

    while True:
        skip_ws_and_comments()
        if i >= n:
            break
        entry_line = line
        if text[i] != '"':
            diag.error(path, line, f"attesa una chiave tra virgolette, trovato {text[i]!r}")
            recover()
            continue
        key = read_string()
        if key is None:
            break
        skip_ws_and_comments()
        if i >= n or text[i] != "=":
            diag.error(path, entry_line, f"manca «=» dopo la chiave {key!r}")
            recover()
            continue
        i += 1
        skip_ws_and_comments()
        if i >= n or text[i] != '"':
            diag.error(path, entry_line, f"manca il valore tra virgolette per la chiave {key!r}")
            recover()
            continue
        value = read_string()
        if value is None:
            break
        # Il «;» deve stare sulla stessa riga del valore (ammessi spazi), non dopo un commento.
        j = i
        while j < n and text[j] in " \t\r":
            j += 1
        if j >= n or text[j] != ";":
            diag.error(path, line, f"manca «;» dopo la voce {key!r}")
            i = j
        else:
            i = j + 1
        entries.append((key, value, entry_line))
    return entries


def specifiers(s):
    """[(posizione o None, tipo)] e numero di «%» orfani. «%%» è un percento letterale."""
    specs, orphans, has_double = [], 0, False
    i = 0
    while True:
        j = s.find("%", i)
        if j < 0:
            break
        if s.startswith("%%", j):
            has_double = True
            i = j + 2
            continue
        m = SPEC_RE.match(s, j)
        if m:
            specs.append((int(m.group(1)) if m.group(1) else None, m.group(2)))
            i = m.end()
        else:
            orphans += 1
            i = j + 1
    return specs, orphans, has_double


# Segnaposto di App Intents (frasi di Siri in AppShortcuts.strings, ParameterSummary): ${nome}.
# L'ordine può cambiare nella traduzione, l'insieme (con le ripetizioni) no.
PLACEHOLDER_RE = re.compile(r"\$\{([A-Za-z_][A-Za-z0-9_]*)\}")


def check_placeholders(path, key, value, line, diag):
    kp = sorted(PLACEHOLDER_RE.findall(key))
    vp = sorted(PLACEHOLDER_RE.findall(value))
    if kp != vp:
        diag.error(path, line, f"segnaposto ${{…}} diversi: chiave {kp} valore {vp} ({key!r})")


def check_entry(path, key, value, line, diag):
    check_placeholders(path, key, value, line, diag)
    kspecs, korph, kdouble = specifiers(key)
    vspecs, vorph, vdouble = specifiers(value)
    formatted = bool(kspecs)
    if formatted:
        # Voce con argomenti: la stringa passa da String(format:), un «%» nudo è un bug.
        if korph:
            diag.error(path, line, f"«%» orfano nella chiave {key!r} (usare %% o riscrivere senza %)")
        if vorph:
            diag.error(path, line, f"«%» orfano nel valore di {key!r} (usare %% o riscrivere senza %)")
    else:
        # Solo ricerca, nessun formato: il «%» letterale è ammesso; «%%» invece resterebbe doppio.
        if kdouble or vdouble:
            diag.warn(path, line, f"«%%» in una voce senza argomenti ({key!r}): potrebbe vedersi «%%»")
        if vorph and not korph:
            diag.warn(path, line, f"«%» letterale nel valore ma non nella chiave ({key!r})")

    if any(p is not None for p, _ in kspecs):
        diag.error(path, line, f"chiave con specifier posizionali ({key!r}): le chiavi vengono da Swift, mai posizionali")
        return
    ktypes = [t for _, t in kspecs]
    vpos = [p for p, _ in vspecs]
    if any(p is not None for p in vpos) and any(p is None for p in vpos):
        diag.error(path, line, f"valore che mescola specifier posizionali e non ({key!r})")
        return
    if vspecs and vpos[0] is not None:
        for p, t in vspecs:
            if p < 1 or p > len(ktypes):
                diag.error(path, line, f"%{p}$ fuori intervallo: la chiave ha {len(ktypes)} argomenti ({key!r})")
            elif ktypes[p - 1] != t:
                diag.error(path, line, f"%{p}${t} ma l'argomento {p} della chiave è %{ktypes[p-1]} ({key!r})")
        used = {p for p, _ in vspecs}
        missing = [p for p in range(1, len(ktypes) + 1) if p not in used]
        if missing:
            diag.error(path, line, f"argomenti della chiave non usati nel valore: {missing} ({key!r})")
    else:
        vtypes = [t for _, t in vspecs]
        if vtypes != ktypes:
            diag.error(path, line,
                       f"specifier diversi: chiave {['%' + t for t in ktypes]} valore {['%' + t for t in vtypes]} ({key!r})")
        elif len(vtypes) >= 2 and value != key:
            diag.error(path, line, f"traduzione con {len(vtypes)} argomenti: usare la forma posizionale %1$… %2$… ({key!r})")


def validate_file(path, diag):
    entries = parse_strings(path, diag)
    seen = {}
    for key, value, line in entries:
        if key in seen:
            prev_value, prev_line = seen[key]
            if prev_value == value:
                diag.warn(path, line, f"chiave ripetuta (stesso valore, riga {prev_line}): {key!r}")
            else:
                diag.error(path, line, f"chiave ripetuta con valore diverso (riga {prev_line}): {key!r}")
        else:
            seen[key] = (value, line)
        check_entry(path, key, value, line, diag)
    return entries


def repo_root():
    return os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def all_table_files(root):
    files = []
    for rel in BUNDLE_DIRS.values():
        base = os.path.join(root, rel)
        if not os.path.isdir(base):
            continue
        for d in sorted(os.listdir(base)):
            if d.endswith(".lproj"):
                ld = os.path.join(base, d)
                for f in sorted(os.listdir(ld)):
                    if f.endswith(".strings"):
                        files.append(os.path.join(ld, f))
    return files


def main(argv):
    if not argv:
        print(__doc__.strip())
        return 2
    paths = all_table_files(repo_root()) if argv == ["--all"] else argv
    if not paths:
        print("nessun file .strings trovato")
        return 1
    diag = Diag()
    total = 0
    for p in paths:
        if not os.path.isfile(p):
            diag.error(p, 0, "file inesistente")
            continue
        total += len(validate_file(p, diag))
    for w in diag.warnings:
        print(w)
    for e in diag.errors:
        print(e)
    print(f"{len(paths)} file, {total} voci, {len(diag.errors)} errori, {len(diag.warnings)} avvisi")
    return 1 if diag.errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
