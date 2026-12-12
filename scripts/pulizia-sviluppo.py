#!/usr/bin/env python3
"""Pulizia guidata degli strumenti di sviluppo (OmniTools).

Uso:  python3 scripts/pulizia-sviluppo.py

Non tocca mai documenti, progetti o file personali. Per ogni gruppo mostra
l'elenco preciso con lo spazio e chiede conferma: senza un «s» non cambia nulla.

- Simulatori iOS e sistemi iOS per i simulatori: si tolgono con i comandi di
  Apple (xcrun simctl). NON passano dal Cestino, ma si ricreano / riscaricano
  da Xcode quando servono.
- iOS DeviceSupport, emulatori Android e immagini di sistema Android: vanno
  nel Cestino, quindi si recuperano finché non lo svuoti.
- Modelli di Ollama: si tolgono con «ollama rm» (si riscaricano con «ollama pull»).
"""

import datetime
import json
import os
import re
import shutil
import subprocess
import sys

HOME = os.path.expanduser("~")
TRASH = os.path.join(HOME, ".Trash")
LOG = os.path.join(HOME, "Library", "Application Support", "OmniTools", "registro.log")

# ---------------------------------------------------------------- utilità


def run(args, check=False):
    """Esegue un comando (senza shell) e restituisce (codice, output)."""
    try:
        p = subprocess.run(args, capture_output=True, text=True)
    except FileNotFoundError:
        return 127, ""
    if check and p.returncode != 0:
        print("   ! " + (p.stderr or p.stdout).strip()[:300])
    return p.returncode, p.stdout


def size_of(path):
    """Spazio occupato in byte (come du)."""
    code, out = run(["du", "-sk", path])
    try:
        return int(out.split()[0]) * 1024 if code == 0 or out else 0
    except (IndexError, ValueError):
        return 0


def fmt(n):
    gb = n / 1_000_000_000
    if gb >= 1:
        return ("%.1f GB" % gb).replace(".", ",")
    return "%d MB" % (n // 1_000_000)


def free_space():
    return shutil.disk_usage(HOME).free


def ask(question, default=False):
    hint = "[S/n]" if default else "[s/N]"
    try:
        answer = input("%s %s " % (question, hint)).strip().lower()
    except EOFError:
        return False
    if not answer:
        return default
    return answer in ("s", "si", "sì", "y", "yes")


def ask_mode(question):
    """s = sì a tutti, n = no, u = uno per uno."""
    try:
        answer = input("%s [s = sì a tutti / u = scelgo uno per uno / N = no] " % question).strip().lower()
    except EOFError:
        return "n"
    return answer[:1] if answer[:1] in ("s", "u") else "n"


def log(kind, text):
    try:
        os.makedirs(os.path.dirname(LOG), exist_ok=True)
        stamp = datetime.datetime.now().astimezone().isoformat(timespec="seconds")
        with open(LOG, "a", encoding="utf-8") as f:
            f.write("%s\t%s\t%s\n" % (stamp, kind, text))
    except OSError:
        pass


def to_trash(path):
    """Sposta nel Cestino dell'utente (recuperabile dal Finder)."""
    name = os.path.basename(path.rstrip("/"))
    dest = os.path.join(TRASH, name)
    if os.path.exists(dest):
        dest = os.path.join(TRASH, "%s %s" % (name, datetime.datetime.now().strftime("%H.%M.%S")))
    shutil.move(path, dest)
    log("CESTINO", path)
    return dest


def parse_date(s):
    if not s:
        return None
    try:
        d = datetime.datetime.fromisoformat(s.replace("Z", "+00:00"))
    except ValueError:
        return None
    # Sempre con fuso orario, così le date si confrontano tra loro.
    return d if d.tzinfo else d.replace(tzinfo=datetime.timezone.utc)


def ago(d):
    if d is None:
        return "mai usato / sconosciuto"
    now = datetime.datetime.now(d.tzinfo) if d.tzinfo else datetime.datetime.now()
    days = (now - d).days
    if days <= 0:
        return "usato oggi"
    if days == 1:
        return "usato ieri"
    if days < 60:
        return "usato %d giorni fa" % days
    return "non usato da %d mesi" % (days // 30)


def version_tuple(v):
    return tuple(int(x) for x in re.findall(r"\d+", v or ""))


def title(text):
    print("\n" + "=" * 64 + "\n" + text + "\n" + "=" * 64)


# ---------------------------------------------------------------- 1. simulatori


def simulators():
    title("1. Simulatori di iPhone e iPad")
    code, out = run(["xcrun", "simctl", "list", "devices", "--json"])
    if code != 0:
        print("Xcode non risponde: salto i simulatori.")
        return set()
    data = json.loads(out).get("devices", {})
    devices = []
    for runtime, items in data.items():
        for d in items:
            path = d.get("dataPath") or os.path.join(
                HOME, "Library/Developer/CoreSimulator/Devices", d["udid"], "data")
            folder = os.path.dirname(path)
            size = d.get("dataPathSize") or size_of(folder)
            devices.append({
                "udid": d["udid"], "name": d.get("name", "?"), "runtime": runtime,
                "state": d.get("state", ""), "last": parse_date(d.get("lastBootedAt")),
                "size": size,
            })
    if not devices:
        print("Nessun simulatore.")
        return set()

    def runtime_label(r):
        m = re.search(r"SimRuntime\.([A-Za-z]+)-([\d-]+)", r)
        return "%s %s" % (m.group(1), m.group(2).replace("-", ".")) if m else r

    ios = [d for d in devices if ".iOS-" in d["runtime"]]
    newest = max((version_tuple(d["runtime"].split("iOS-")[-1]) for d in ios), default=())
    on_newest = [d for d in ios if version_tuple(d["runtime"].split("iOS-")[-1]) == newest] or ios

    def most_recent(kind):
        pool = [d for d in on_newest if kind in d["name"]] or [d for d in ios if kind in d["name"]]
        epoch = datetime.datetime(1970, 1, 1, tzinfo=datetime.timezone.utc)
        return max(pool, key=lambda d: (d["last"] or epoch, d["size"]), default=None)

    keep = {d["udid"] for d in (most_recent("iPhone"), most_recent("iPad")) if d}
    keep |= {d["udid"] for d in devices if d["state"] == "Booted"}

    total = sum(d["size"] for d in devices)
    print("Hai %d simulatori, %s in tutto.\n" % (len(devices), fmt(total)))
    print("TENGO:")
    for d in devices:
        if d["udid"] in keep:
            print("   %-34s %-12s %9s  %s" % (d["name"][:34], runtime_label(d["runtime"]), fmt(d["size"]), ago(d["last"])))
    remove = sorted([d for d in devices if d["udid"] not in keep], key=lambda d: -d["size"])
    print("\nPROPONGO DI TOGLIERE (%d, %s):" % (len(remove), fmt(sum(d["size"] for d in remove))))
    for d in remove:
        print("   %-34s %-12s %9s  %s" % (d["name"][:34], runtime_label(d["runtime"]), fmt(d["size"]), ago(d["last"])))
    print("\nSi perdono solo le app di prova installate dentro quei simulatori.")
    print("Si ricreano da Xcode › Window › Devices and Simulators. NON vanno nel Cestino.")

    mode = ask_mode("\nTolgo i simulatori proposti?")
    if mode == "n":
        return {d["runtime"] for d in devices}
    chosen = remove if mode == "s" else [d for d in remove if ask("   Tolgo %s (%s, %s)?" % (d["name"], runtime_label(d["runtime"]), fmt(d["size"])))]
    if not chosen:
        return {d["runtime"] for d in devices}
    run(["xcrun", "simctl", "shutdown", "all"])
    freed = 0
    for d in chosen:
        code, _ = run(["xcrun", "simctl", "delete", d["udid"]], check=True)
        if code == 0:
            freed += d["size"]
            log("SIMULATORE", "%s %s %s" % (d["name"], d["runtime"], d["udid"]))
    print("Fatto: circa %s liberati." % fmt(freed))
    gone = {d["udid"] for d in chosen}
    return {d["runtime"] for d in devices if d["udid"] not in gone}


# ---------------------------------------------------------------- 2. sistemi iOS


def runtimes(used_runtimes):
    title("2. Sistemi iOS e watchOS per i simulatori")
    code, out = run(["xcrun", "simctl", "runtime", "list", "-j"])
    if code != 0 or not out.strip():
        print("Elenco non disponibile: si gestiscono da Xcode › Settings › Components.")
        return
    items = list(json.loads(out).values())
    if not items:
        print("Nessun sistema scaricato.")
        return
    for r in items:
        plat = r.get("platformIdentifier", "") + r.get("runtimeIdentifier", "")
        r["_platform"] = "watchOS" if "watch" in plat.lower() else "tvOS" if "tv" in plat.lower() else \
            "visionOS" if ("xr" in plat.lower() or "vision" in plat.lower()) else "iOS"
        r["_last"] = parse_date(r.get("lastUsedAt"))
        r["_size"] = int(r.get("sizeBytes") or 0)

    watch = any(r["_platform"] == "watchOS" for r in items)
    keep_watch = watch and ask("Sviluppi app per Apple Watch (tengo watchOS)?")

    keep = set()
    epoch = datetime.datetime(1970, 1, 1, tzinfo=datetime.timezone.utc)
    for plat in ("iOS", "watchOS", "tvOS", "visionOS"):
        group = [r for r in items if r["_platform"] == plat]
        if not group or (plat == "watchOS" and not keep_watch) or plat in ("tvOS", "visionOS"):
            continue
        best = max(group, key=lambda r: (version_tuple(r.get("version")), r["_last"] or epoch))
        keep.add(best.get("identifier"))
    # Si tiene anche il sistema usato dai simulatori rimasti (uno per tipo).
    for rid in used_runtimes:
        same = [r for r in items if r.get("runtimeIdentifier") == rid]
        if same and not any(r.get("identifier") in keep for r in same):
            keep.add(max(same, key=lambda r: r["_last"] or epoch).get("identifier"))

    print("TENGO:")
    for r in items:
        if r.get("identifier") in keep:
            print("   %-9s %-7s (%s) %9s  %s" % (r["_platform"], r.get("version"), r.get("build"), fmt(r["_size"]), ago(r["_last"])))
    remove = [r for r in items if r.get("identifier") not in keep]
    if not remove:
        print("\nNiente da togliere.")
        return
    print("\nPROPONGO DI TOGLIERE (%s):" % fmt(sum(r["_size"] for r in remove)))
    for r in remove:
        print("   %-9s %-7s (%s) %9s  %s" % (r["_platform"], r.get("version"), r.get("build"), fmt(r["_size"]), ago(r["_last"])))
    print("\nSi riscaricano da Xcode › Settings › Components. NON vanno nel Cestino.")
    mode = ask_mode("\nTolgo i sistemi proposti?")
    if mode == "n":
        return
    chosen = remove if mode == "s" else [r for r in remove if ask("   Tolgo %s %s (%s)?" % (r["_platform"], r.get("version"), fmt(r["_size"])))]
    for r in chosen:
        code, _ = run(["xcrun", "simctl", "runtime", "delete", r.get("identifier")], check=True)
        if code == 0:
            log("SISTEMA SIMULATORE", "%s %s %s" % (r["_platform"], r.get("version"), r.get("build")))
            print("   tolto %s %s" % (r["_platform"], r.get("version")))
        else:
            print("   non riuscito: puoi toglierlo da Xcode › Settings › Components.")


# ---------------------------------------------------------------- 3. DeviceSupport


def device_support():
    title("3. iOS DeviceSupport (file copiati da Xcode dal tuo iPhone)")
    base = os.path.join(HOME, "Library/Developer/Xcode/iOS DeviceSupport")
    if not os.path.isdir(base):
        print("Cartella assente.")
        return
    entries = [os.path.join(base, n) for n in os.listdir(base) if not n.startswith(".")]
    entries = [e for e in entries if os.path.isdir(e)]
    if len(entries) <= 1:
        print("C'è al massimo una versione: niente da togliere.")
        return
    def ios_version(e):
        # I nomi sono tipo «iPhone16,2 27.2 (24B8117)»: conta la versione di iOS, non il modello.
        m = re.search(r"(\d+(?:\.\d+)+)\s*\(", os.path.basename(e))
        return (version_tuple(m.group(1)) if m else (), os.path.getmtime(e))

    entries.sort(key=ios_version, reverse=True)
    newest = entries[0]
    print("TENGO la più recente: %s" % os.path.basename(newest))
    remove = entries[1:]
    sizes = {e: size_of(e) for e in remove}
    print("\nPROPONGO DI SPOSTARE NEL CESTINO (%s):" % fmt(sum(sizes.values())))
    for e in remove:
        print("   %-50s %9s" % (os.path.basename(e)[:50], fmt(sizes[e])))
    print("\nXcode li ricrea da solo se colleghi un iPhone con quella versione di iOS.")
    mode = ask_mode("\nLi sposto nel Cestino?")
    if mode == "n":
        return
    for e in remove:
        if mode == "u" and not ask("   Sposto %s (%s)?" % (os.path.basename(e), fmt(sizes[e]))):
            continue
        to_trash(e)
    print("Fatto (sono nel Cestino).")


# ---------------------------------------------------------------- 4. Android


def android():
    title("4. Emulatori Android")
    avd_dir = os.path.join(HOME, ".android/avd")
    if not os.path.isdir(avd_dir):
        print("Nessun emulatore.")
        return
    code, out = run(["pgrep", "-f", "qemu-system"])
    if code == 0 and out.strip():
        print("Un emulatore Android è acceso: chiudilo (e chiudi Android Studio), poi rilancia lo script.")
        return
    avds = []
    for n in sorted(os.listdir(avd_dir)):
        if not n.endswith(".avd"):
            continue
        path = os.path.join(avd_dir, n)
        name = n[:-4]
        cfg = {}
        try:
            with open(os.path.join(path, "config.ini"), encoding="utf-8", errors="ignore") as f:
                for line in f:
                    if "=" in line:
                        k, v = line.split("=", 1)
                        cfg[k.strip()] = v.strip()
        except OSError:
            pass
        used = max((os.path.getmtime(os.path.join(path, f)) for f in os.listdir(path)), default=os.path.getmtime(path))
        avds.append({"name": name, "path": path, "ini": os.path.join(avd_dir, name + ".ini"),
                     "size": size_of(path), "used": datetime.datetime.fromtimestamp(used),
                     "image": cfg.get("image.sysdir.1", "").rstrip("/"),
                     "device": cfg.get("hw.device.name", "")})
    if not avds:
        print("Nessun emulatore.")
        return
    phones = [a for a in avds if not re.search(r"tablet|wear|tv|fold|auto", a["name"] + a["device"], re.I)] or avds
    keep = max(phones, key=lambda a: a["used"])
    print("TENGO: %s (%s, %s)" % (keep["name"], fmt(keep["size"]), ago(keep["used"])))
    remove = [a for a in avds if a is not keep]
    print("\nPROPONGO DI SPOSTARE NEL CESTINO (%s):" % fmt(sum(a["size"] for a in remove)))
    for a in remove:
        print("   %-28s %9s  %s" % (a["name"][:28], fmt(a["size"]), ago(a["used"])))
    print("\nSi ricreano da Android Studio › Device Manager.")
    mode = ask_mode("\nLi sposto nel Cestino?")
    kept = [keep]
    if mode != "n":
        for a in remove:
            if mode == "u" and not ask("   Sposto %s (%s)?" % (a["name"], fmt(a["size"]))):
                kept.append(a)
                continue
            to_trash(a["path"])
            if os.path.exists(a["ini"]):
                to_trash(a["ini"])
        print("Fatto (sono nel Cestino).")
    else:
        kept = avds

    # Immagini di sistema non più usate da nessun emulatore rimasto.
    sdk = os.path.join(HOME, "Library/Android/sdk")
    images_root = os.path.join(sdk, "system-images")
    if not os.path.isdir(images_root):
        return
    used = {os.path.normpath(os.path.join(sdk, a["image"])) for a in kept if a["image"]}
    images = []
    for api in sorted(os.listdir(images_root)):
        p1 = os.path.join(images_root, api)
        if not os.path.isdir(p1):
            continue
        for tag in os.listdir(p1):
            p2 = os.path.join(p1, tag)
            if not os.path.isdir(p2):
                continue
            for abi in os.listdir(p2):
                p3 = os.path.normpath(os.path.join(p2, abi))
                if os.path.isdir(p3):
                    images.append(p3)
    unused = [p for p in images if p not in used]
    if not unused:
        return
    sizes = {p: size_of(p) for p in unused}
    print("\nImmagini di sistema Android non usate dagli emulatori rimasti (%s):" % fmt(sum(sizes.values())))
    for p in unused:
        print("   %-55s %9s" % (os.path.relpath(p, images_root)[:55], fmt(sizes[p])))
    print("Si riscaricano da Android Studio › SDK Manager.")
    mode = ask_mode("Le sposto nel Cestino?")
    if mode == "n":
        return
    for p in unused:
        if mode == "u" and not ask("   Sposto %s (%s)?" % (os.path.relpath(p, images_root), fmt(sizes[p]))):
            continue
        to_trash(p)
    print("Fatto (sono nel Cestino).")


# ---------------------------------------------------------------- 5. Ollama


def ollama():
    title("5. Modelli di intelligenza artificiale (Ollama)")
    code, out = run(["ollama", "list"])
    if code != 0:
        print("Ollama non è installato o non è acceso: salto.")
        return
    lines = [l for l in out.splitlines()[1:] if l.strip()]
    if not lines:
        print("Nessun modello.")
        return
    print(out.rstrip())
    print("\nNomi e date sono quelli di Ollama. Si riscaricano con «ollama pull <nome>».")
    print("Ti chiedo uno per uno: se non sai, rispondi no.")
    for l in lines:
        name = l.split()[0]
        if ask("   Tolgo %s?" % name):
            code, _ = run(["ollama", "rm", name], check=True)
            if code == 0:
                log("MODELLO OLLAMA", name)
                print("   tolto %s" % name)


# ---------------------------------------------------------------- main


def main():
    if sys.platform != "darwin":
        print("Questo script è per macOS.")
        return
    print("OmniTools – pulizia guidata degli strumenti di sviluppo")
    print("Non tocca documenti né progetti. Senza un «s» non cambia nulla.")
    print("Puoi interrompere in qualsiasi momento con Ctrl+C.")
    before = free_space()
    print("Spazio libero ora: %s" % fmt(before))

    used = simulators()
    runtimes(used)
    device_support()
    android()
    ollama()

    after = free_space()
    title("Riepilogo")
    print("Spazio libero prima: %s – adesso: %s" % (fmt(before), fmt(after)))
    trash = size_of(TRASH) if os.path.isdir(TRASH) else 0
    if trash:
        print("Nel Cestino ci sono %s: si liberano quando lo svuoti." % fmt(trash))
        print("Prima controlla che Xcode e Android Studio funzionino come prima.")
    print("Le operazioni sono scritte in: %s" % LOG)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print("\nInterrotto. Quanto già fatto resta; il resto è invariato.")
