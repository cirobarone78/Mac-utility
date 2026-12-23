#!/usr/bin/env python3
"""Unisce i frammenti di traduzione nelle tabelle definitive dei cinque bundle.

Uso:  python3 -I scripts/merge-strings.py [--check] <cartella-frammenti> [altre cartelle o file…]

Frammenti: file `en-batch-<N>-<bundle>.strings` con <bundle> = app | core | widget | ios.
Per ogni bundle si parte dalla tabella inglese già nel repo (le voci della Fase 0 e dei merge
precedenti), si aggiungono i frammenti, si tolgono i doppioni identici e si scrivono:
  <cartella del bundle>/en.lproj/Localizable.strings   (ordinato per chiave)
  <cartella del bundle>/it.lproj/Localizable.strings   (identità: valore = chiave)
Cartelle: app = macOS/Localization, core = Sources/UtilityCore/Resources,
          widget = Sources/OmniToolsWidget, ios = iOS/OmniToolsiOS/Localization.
Un bundle senza voci non viene creato.

Stessa chiave con traduzioni diverse = conflitto: elencato, nessun file scritto, uscita 1
(risolvere a mano nei frammenti, con il glossario del brief §0.7).
Prima di scrivere fa girare il validatore su tutto; con --check controlla e basta.
InfoPlist.strings e ServicesMenu.strings non sono toccati (si scrivono a mano).
"""
import glob
import importlib.util
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def load_validator():
    # Import per percorso: con `python3 -I` la cartella dello script non è in sys.path.
    spec = importlib.util.spec_from_file_location(
        "validate_strings", os.path.join(ROOT, "scripts", "validate-strings.py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


V = load_validator()
FRAGMENT_RE = re.compile(r"^en-batch-[0-9A-Za-z]+-(app|core|widgetios|widget|ios)\.strings$")


def escape(s):
    return (s.replace("\\", "\\\\").replace('"', '\\"')
             .replace("\n", "\\n").replace("\t", "\\t"))


def render(entries, note):
    lines = [
        "/* Generato da scripts/merge-strings.py: " + note + " */",
        "/* Non modificare a mano le voci: si correggono nei frammenti e si rifà il merge. */",
        "",
    ]
    for key in sorted(entries):
        lines.append(f'"{escape(key)}" = "{escape(entries[key])}";')
    return "\n".join(lines) + "\n"


def collect_fragments(args):
    found = []
    for a in args:
        if os.path.isdir(a):
            for p in sorted(glob.glob(os.path.join(a, "en-batch-*.strings"))):
                found.append(p)
        elif os.path.isfile(a):
            found.append(a)
        else:
            print(f"percorso inesistente: {a}")
            sys.exit(2)
    out = []
    for p in found:
        m = FRAGMENT_RE.match(os.path.basename(p))
        if not m:
            print(f"nome di frammento non riconosciuto (atteso en-batch-N-app|core|widget|widgetios|ios.strings): {p}")
            sys.exit(2)
        out.append((m.group(1), p))
    return out


def main(argv):
    check_only = False
    if argv and argv[0] == "--check":
        check_only, argv = True, argv[1:]
    fragments = collect_fragments(argv)

    diag = V.Diag()
    # bundle -> chiave -> (valore, origine)
    merged = {b: {} for b in V.BUNDLE_DIRS}
    conflicts = []

    def add(bundle, path):
        for key, value, line in V.validate_file(path, diag):
            origin = f"{os.path.relpath(path, ROOT) if path.startswith(ROOT) else path}:{line}"
            prev = merged[bundle].get(key)
            if prev is None:
                merged[bundle][key] = (value, origin)
            elif prev[0] != value:
                conflicts.append(f"[{bundle}] {key!r}\n    {prev[1]}: {prev[0]!r}\n    {origin}: {value!r}")

    for bundle, rel in V.BUNDLE_DIRS.items():
        base = os.path.join(ROOT, rel, "en.lproj", "Localizable.strings")
        if os.path.isfile(base):
            add(bundle, base)
    for bundle, path in fragments:
        add(bundle, path)

    # Le tabelle italiane identità esistenti si validano soltanto (vengono riscritte).
    for bundle, rel in V.BUNDLE_DIRS.items():
        it = os.path.join(ROOT, rel, "it.lproj", "Localizable.strings")
        if os.path.isfile(it):
            V.validate_file(it, diag)

    for w in diag.warnings:
        print(w)
    for e in diag.errors:
        print(e)
    if conflicts:
        print(f"{len(conflicts)} conflitti di traduzione (stessa chiave, valori diversi):")
        for c in conflicts:
            print("  " + c)
    if diag.errors or conflicts:
        print("merge interrotto: nessun file scritto")
        return 1

    for bundle, entries in merged.items():
        print(f"{bundle}: {len(entries)} voci")
    if check_only:
        print("--check: nessun file scritto")
        return 0

    written = []
    for bundle, entries in merged.items():
        if not entries:
            continue
        base = os.path.join(ROOT, V.BUNDLE_DIRS[bundle])
        en = {k: v for k, (v, _) in entries.items()}
        it = {k: k for k in en}
        for lang, table, note in (("en", en, "inglese"),
                                  ("it", it, "italiano identità (chiave = valore)")):
            d = os.path.join(base, f"{lang}.lproj")
            os.makedirs(d, exist_ok=True)
            p = os.path.join(d, "Localizable.strings")
            with open(p, "w", encoding="utf-8", newline="\n") as f:
                f.write(render(table, note))
            written.append(p)

    # Controllo finale sui file appena scritti.
    diag2 = V.Diag()
    for p in written:
        V.validate_file(p, diag2)
    for e in diag2.errors:
        print(e)
    for p in written:
        print("scritto " + os.path.relpath(p, ROOT))
    return 1 if diag2.errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
