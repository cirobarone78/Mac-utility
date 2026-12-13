#!/bin/bash
# Prova l'app iPhone/iPad sui simulatori del Mac e salva le schermate.
# Uso (dalla cartella principale):  ./scripts/test-ios-sim.sh
# Risultato: cartella ~/Desktop/OmniTools-simulatore con una schermata per dispositivo.
# Nota: una build di TestFlight non si installa sul simulatore; qui si compila lo stesso
# codice in Debug per il simulatore.
set -euo pipefail
cd "$(dirname "$0")/.."

command -v xcodegen >/dev/null || { echo "▸ Installo XcodeGen…"; brew install xcodegen; }
(cd iOS && xcodegen generate --quiet)

OUT="$HOME/Desktop/OmniTools-simulatore"
DERIVED="$(mktemp -d)"
mkdir -p "$OUT"

echo "▸ Compilo per il simulatore…"
xcodebuild -project iOS/OmniToolsiOS.xcodeproj -scheme OmniToolsiOS -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$DERIVED" \
  CODE_SIGNING_ALLOWED=NO build -quiet

APP="$(find "$DERIVED/Build/Products" -name 'OmniToolsiOS.app' -path '*iphonesimulator*' | head -1)"
[ -n "$APP" ] || { echo "✗ App non trovata dopo la compilazione"; exit 1; }
BUNDLE="app.omnitools.ios"

# Il primo iPhone e il primo iPad disponibili tra i simulatori installati.
pick() { xcrun simctl list devices available | grep -E "^ +$1" | head -1 | sed -E 's/ *\(([0-9A-F-]{36})\).*/|\1/' | sed -E 's/^ +//'; }

for kind in "iPhone" "iPad"; do
  line="$(pick "$kind")"
  [ -n "$line" ] || { echo "⚠︎ Nessun simulatore $kind installato (Xcode › Settings › Platforms)"; continue; }
  name="${line%|*}"; udid="${line#*|}"
  echo "▸ $name"
  xcrun simctl boot "$udid" 2>/dev/null || true
  xcrun simctl bootstatus "$udid" -b >/dev/null
  xcrun simctl install "$udid" "$APP"
  xcrun simctl launch "$udid" "$BUNDLE" >/dev/null
  sleep 4
  xcrun simctl io "$udid" screenshot "$OUT/${kind}.png" >/dev/null
  echo "  schermata: $OUT/${kind}.png"
done

open -a Simulator
echo "✓ Fatto. Le app restano aperte nel Simulatore: puoi provarle a mano."
