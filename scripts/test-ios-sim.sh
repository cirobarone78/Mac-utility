#!/bin/bash
# Prova l'app iPhone/iPad sui simulatori del Mac e salva le schermate.
# Uso (dalla cartella principale):  ./scripts/test-ios-sim.sh
# Risultato: cartella ~/Desktop/OmniTools-simulatore con una schermata per sezione
# (Foto, Spazio, Cartelle, Contatti, Info) su iPhone e su iPad, più la prima sezione con il tema scuro.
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
  # Permesso Foto già dato: altrimenti la richiesta di iOS coprirebbe le schermate.
  xcrun simctl privacy "$udid" grant photos "$BUNDLE" || true
  xcrun simctl privacy "$udid" grant contacts "$BUNDLE" || true
  shoot() {  # sezione (0-4), nome del file, eventuali argomenti in più per l'app
    local tab="$1" file="$2"; shift 2
    xcrun simctl launch --terminate-running-process "$udid" "$BUNDLE" -omniTab "$tab" \
      -AppleLanguages "(it)" -AppleLocale it_IT "$@" >/dev/null
    sleep 8
    xcrun simctl io "$udid" screenshot "$OUT/$kind-$file.png" >/dev/null
    echo "  schermata: $OUT/$kind-$file.png"
  }
  xcrun simctl ui "$udid" appearance light
  shoot 0 1-foto; shoot 1 2-spazio; shoot 2 3-cartelle
  shoot 3 4-contatti -omniDemoContatti 1   # contatti inventati, solo nel simulatore
  shoot 4 5-info
  xcrun simctl ui "$udid" appearance dark
  shoot 0 6-foto-scuro
  xcrun simctl ui "$udid" appearance light
done

if [ -z "${CI:-}" ]; then
  open -a Simulator
  echo "✓ Fatto. Le app restano aperte nel Simulatore: puoi provarle a mano."
fi
