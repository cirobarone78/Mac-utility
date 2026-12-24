#!/bin/bash
# Prova l'app iPhone/iPad sui simulatori del Mac e salva le schermate.
# Uso (dalla cartella principale):  ./scripts/test-ios-sim.sh
# Risultato: cartella ~/Desktop/OmniTools-simulatore con le schermate di ogni sezione su iPhone e su
# iPad: pagine iniziali, poi con foto, video e contatti di prova, più alcune con il tema scuro.
# Un'altra cartella di uscita: OMNITOOLS_SIM_OUT=/percorso ./scripts/test-ios-sim.sh
# Nota: una build di TestFlight non si installa sul simulatore; qui si compila lo stesso
# codice in Debug per il simulatore.
set -euo pipefail
cd "$(dirname "$0")/.."

command -v xcodegen >/dev/null || { echo "▸ Installo XcodeGen…"; brew install xcodegen; }
(cd iOS && xcodegen generate --quiet)

OUT="${OMNITOOLS_SIM_OUT:-$HOME/Desktop/OmniTools-simulatore}"
DERIVED="$(mktemp -d)"
mkdir -p "$OUT"

echo "▸ Compilo per il simulatore…"
xcodebuild -project iOS/OmniToolsiOS.xcodeproj -scheme OmniToolsiOS -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$DERIVED" \
  CODE_SIGNING_ALLOWED=NO build -quiet

APP="$(find "$DERIVED/Build/Products" -maxdepth 2 -name 'OmniTools.app' -path '*iphonesimulator*')"
[ -n "$APP" ] || { echo "✗ App non trovata dopo la compilazione"; exit 1; }
BUNDLE="app.omnitools.ios"
ls "$APP/PlugIns/"*.appex >/dev/null 2>&1 || { echo "✗ Il widget non è dentro l'app"; exit 1; }

# Il primo iPhone e il primo iPad disponibili tra i simulatori installati.
pick() { xcrun simctl list devices available | awk -v k="$1" '!f && $1 == k { print; f = 1 }' | sed -E 's/ *\(([0-9A-F-]{36})\).*/|\1/' | sed -E 's/^ +//'; }

for kind in "iPhone" "iPad"; do
  line="$(pick "$kind")"
  [ -n "$line" ] || { echo "⚠︎ Nessun simulatore $kind installato (Xcode › Settings › Platforms)"; continue; }
  name="${line%|*}"; udid="${line#*|}"
  echo "▸ $name"
  xcrun simctl boot "$udid" 2>/dev/null || true
  xcrun simctl bootstatus "$udid" -b >/dev/null
  xcrun simctl install "$udid" "$APP"
  shoot() {  # sezione (0-4), nome del file, eventuali argomenti in più per l'app
    local tab="$1" file="$2"; shift 2
    xcrun simctl launch --terminate-running-process "$udid" "$BUNDLE" -omniTab "$tab" \
      -AppleLanguages "(it)" -AppleLocale it_IT "$@" >/dev/null
    sleep 8
    xcrun simctl io "$udid" screenshot "$OUT/$kind-$file.png" >/dev/null
    echo "  schermata: $OUT/$kind-$file.png"
  }
  xcrun simctl ui "$udid" appearance light

  # 1. Pagine iniziali, prima di qualunque permesso.
  shoot 0 01-foto-inizio; shoot 1 02-spazio-inizio; shoot 2 03-cartelle; shoot 3 04-contatti-inizio
  shoot 4 05-info

  # 2. Un breve video di prova, registrato dal simulatore.
  xcrun simctl io "$udid" recordVideo --codec=h264 --force "$DERIVED/prova.mp4" >/dev/null 2>&1 & rec=$!
  sleep 5; kill -INT "$rec" 2>/dev/null || true; wait "$rec" 2>/dev/null || true

  # 3. Permessi. Per Foto simctl da solo non basta: iOS lo considera ancora «da chiedere», quindi si
  #    completa la voce nel database dei permessi del simulatore (a simulatore spento).
  xcrun simctl privacy "$udid" grant photos "$BUNDLE" || true
  xcrun simctl privacy "$udid" grant contacts "$BUNDLE" || true
  xcrun simctl shutdown "$udid"
  tcc="$HOME/Library/Developer/CoreSimulator/Devices/$udid/data/Library/TCC/TCC.db"
  sqlite3 "$tcc" "SELECT service, auth_value, auth_version FROM access WHERE client='$BUNDLE'" || true
  sqlite3 "$tcc" "UPDATE access SET auth_value=2, auth_version=2 WHERE client='$BUNDLE' AND service='kTCCServicePhotos'" || true
  xcrun simctl boot "$udid"; xcrun simctl bootstatus "$udid" -b >/dev/null

  # Dopo il riavvio si caricano i materiali: la stessa foto due volte (un doppione), un'altra foto e il
  # video. Poi si stampa quante foto (0) e quanti video (1) ci sono davvero nella libreria.
  sips -s format jpeg "$OUT/$kind-01-foto-inizio.png" --out "$DERIVED/foto-a.jpg" >/dev/null
  cp "$DERIVED/foto-a.jpg" "$DERIVED/foto-b.jpg"
  sips -s format jpeg "$OUT/$kind-05-info.png" --out "$DERIVED/foto-c.jpg" >/dev/null
  for f in foto-a.jpg foto-b.jpg foto-c.jpg prova.mp4; do
    xcrun simctl addmedia "$udid" "$DERIVED/$f" || echo "  non caricato: $f"
  done
  sleep 15
  sqlite3 "$HOME/Library/Developer/CoreSimulator/Devices/$udid/data/Media/PhotoData/Photos.sqlite" \
    "SELECT 'libreria tipo ' || ZKIND || ': ' || COUNT(*) FROM ZASSET GROUP BY ZKIND" || true

  # 4. Le sezioni con dentro qualcosa. Le opzioni -omni… valgono solo nel simulatore.
  shoot 0 06-foto-risultati -omniAnalizza 1
  shoot 1 07-video -omniVideo 1; shoot 1 08-screenshot -omniScreenshot 1
  shoot 3 09-contatti -omniDemoContatti 1
  shoot 3 10-contatti-gruppo -omniDemoContatti 1 -omniApriGruppo 1
  xcrun simctl ui "$udid" appearance dark
  shoot 1 11-video-scuro -omniVideo 1; shoot 2 12-cartelle-scuro
  shoot 3 13-contatti-gruppo-scuro -omniDemoContatti 1 -omniApriGruppo 1
  xcrun simctl ui "$udid" appearance light
  # Unione vera di due schede inventate: alla fine deve restare un solo gruppo (Carlo Neri).
  shoot 3 14-contatti-uniti -omniDemoContatti 1 -omniUnisci 1
done

if [ -z "${CI:-}" ]; then
  open -a Simulator
  echo "✓ Fatto. Le app restano aperte nel Simulatore: puoi provarle a mano."
fi
