#!/bin/bash
# Crea il file di installazione di OmniTools per Mac (.dmg): si apre con doppio clic e si trascina
# l'app in Applicazioni. Vale per i Mac con chip Apple e Intel, con macOS 14 o successivo.
# Uso:  ./scripts/dmg-mac.sh                → app firmata «Developer ID» e autenticata da Apple, poi il .dmg
#       ./scripts/dmg-mac.sh --senza-apple  → solo firma, senza invio ad Apple (prova: su altri Mac verrebbe bloccata)
#
# Non tocca l'app installata e non sostituisce build-app.sh, che resta il metodo per questo Mac.
# Firma e autenticazione («notarizzazione») passano dall'account in Xcode › Impostazioni › Account:
# se serve, Xcode crea da sé il certificato «Developer ID». Qui non c'è nessuna password.
set -euo pipefail
cd "$(dirname "$0")/.."

NOTARIZE=1
case "${1:-}" in
  "")            ;;
  --senza-apple) NOTARIZE=0 ;;
  *)             echo "✗ Opzione sconosciuta: $1 (uso: $0 [--senza-apple])"; exit 2 ;;
esac

source scripts/mac-xcode-common.sh
mac_detect_signing
if [[ -z "$OMNITOOLS_IDENTITY" || -z "$OMNITOOLS_TEAM" ]]; then
  echo "✗ Certificato «Apple Development» o Team non trovato: apri Xcode › Impostazioni › Account e accedi."
  exit 1
fi

OUT=build/dmg
ARCHIVE=$OUT/OmniTools.xcarchive
APP=$OUT/app/OmniTools.app
rm -rf "$OUT" && mkdir -p "$OUT"

echo "▸ Genero il progetto Xcode…"
rm -f macOS/Generated/AppIcon.icns   # così un'icona vecchia non nasconde un errore nel crearla
mac_generate_project > "$OUT/progetto.log" 2>&1 || { tail -20 "$OUT/progetto.log"; exit 1; }

# Stessa firma di partenza di build-app.sh; quella «Developer ID» la mette l'esportazione qui sotto.
BUILD=$(date +%Y%m%d%H%M)
echo "▸ Compilo (chip Apple e Intel)… dettagli in $OUT/archivio.log"
xcodebuild -project macOS/OmniToolsMac.xcodeproj -scheme OmniToolsMac -configuration Release \
  -destination "generic/platform=macOS" -archivePath "$ARCHIVE" -derivedDataPath "$OUT/DerivedData" \
  ONLY_ACTIVE_ARCH=NO "ARCHS=arm64 x86_64" "CURRENT_PROJECT_VERSION=$BUILD" \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=$OMNITOOLS_IDENTITY" \
  "DEVELOPMENT_TEAM=$OMNITOOLS_TEAM" PROVISIONING_PROFILE_SPECIFIER= "TeamIdentifierPrefix=$OMNITOOLS_TEAM." \
  archive > "$OUT/archivio.log" 2>&1 || {
    grep -E "error:|ARCHIVE FAILED" "$OUT/archivio.log" | sort -u | head -20 || true
    echo "✗ Compilazione non riuscita. Registro completo: $OUT/archivio.log"
    exit 1
  }

DESTINATION=export
[[ "$NOTARIZE" == 1 ]] && DESTINATION=upload
cat > "$OUT/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>developer-id</string>
  <key>destination</key><string>${DESTINATION}</string>
  <key>teamID</key><string>${OMNITOOLS_TEAM}</string>
  <key>signingStyle</key><string>automatic</string>
</dict>
</plist>
PLIST

echo "▸ Firmo con «Developer ID»…"
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$OUT/ExportOptions.plist" \
  -exportPath "$OUT/app" -allowProvisioningUpdates > "$OUT/firma.log" 2>&1 || {
    grep -E "error:|Error " "$OUT/firma.log" | sort -u | head -20 || true
    echo "✗ Firma o invio non riusciti. Registro completo: $OUT/firma.log"
    exit 1
  }

if [[ "$NOTARIZE" == 1 ]]; then
  # Finché Apple non ha risposto, -exportNotarizedApp dà errore: si riprova ogni 30 secondi, per 30 minuti.
  echo "▸ App inviata ad Apple per il controllo automatico: di solito bastano pochi minuti…"
  OK=0
  for _ in $(seq 1 60); do
    rm -rf "$OUT/app"
    if xcodebuild -exportNotarizedApp -archivePath "$ARCHIVE" -exportPath "$OUT/app" \
         > "$OUT/apple.log" 2>&1 && [[ -d "$APP" ]]; then OK=1; break; fi
    if grep -qiE "rejected|invalid|failed notarization" "$OUT/apple.log"; then break; fi
    sleep 30
  done
  if [[ "$OK" != 1 ]]; then
    tail -5 "$OUT/apple.log"
    echo "✗ Apple non ha (ancora) approvato l'app. Registro completo: $OUT/apple.log"
    exit 1
  fi
fi

echo "▸ Controllo l'app…"
codesign --verify --deep --strict "$APP"
[[ -s "$APP/Contents/Resources/AppIcon.icns" ]] || { echo "✗ Manca l'icona nell'app (vedi $OUT/progetto.log)."; exit 1; }
[[ -d "$APP/Contents/PlugIns/OmniToolsWidget.appex" ]] || { echo "✗ Manca il widget nell'app."; exit 1; }
SIGNATURE=$(codesign -dvv "$APP" 2>&1)
grep -q "Authority=Developer ID Application" <<<"$SIGNATURE" || { echo "✗ L'app non è firmata «Developer ID»."; exit 1; }
if [[ "$NOTARIZE" == 1 ]]; then
  xcrun stapler validate -q "$APP" || { echo "✗ Manca l'autenticazione di Apple nell'app."; exit 1; }
  spctl --assess --type execute "$APP" || { echo "✗ macOS rifiuterebbe l'app."; exit 1; }
fi

echo "▸ Creo il file di installazione…"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
SUFFIX=""
[[ "$NOTARIZE" == 1 ]] || SUFFIX="-prova"
DMG="build/OmniTools-$VERSION$SUFFIX.dmg"
mkdir "$OUT/contenuto"
ditto "$APP" "$OUT/contenuto/OmniTools.app"
ln -s /Applications "$OUT/contenuto/Applicazioni"
hdiutil create -quiet -ov -volname "OmniTools" -srcfolder "$OUT/contenuto" -format UDZO "$DMG"
hdiutil verify -quiet "$DMG"
echo "✓ Pronto: $DMG"
