#!/bin/bash
# Archivia l'app per iPhone/iPad e la carica su App Store Connect (o esporta la .ipa).
# Prima volta: leggi docs/testflight-ios.md (app da creare su App Store Connect).
# Uso:  ./scripts/archive-ios.sh            → archivio + upload su TestFlight
#       ./scripts/archive-ios.sh --export   → archivio + .ipa in build/ios/export (nessun upload)
# Il Team viene da OMNITOOLS_TEAM o dal certificato «Apple Development» (campo OU).
set -euo pipefail
cd "$(dirname "$0")/.."

DESTINATION=upload
case "${1:-}" in
  "")       ;;
  --export) DESTINATION=export ;;
  *)        echo "✗ Opzione sconosciuta: $1 (uso: $0 [--export])"; exit 2 ;;
esac

command -v xcodegen >/dev/null || { echo "▸ Installo XcodeGen…"; brew install xcodegen; }

# Team di sviluppo (dal certificato Apple Development, campo OU), salvo indicazione diversa.
if [[ -z "${OMNITOOLS_TEAM:-}" ]]; then
  OMNITOOLS_TEAM=$(security find-certificate -c "Apple Development" -p 2>/dev/null \
    | openssl x509 -noout -subject 2>/dev/null | sed -nE 's/.*OU ?= ?([A-Z0-9]{10}).*/\1/p' | head -1 || true)
fi
if [[ -z "$OMNITOOLS_TEAM" ]]; then
  echo "✗ Team non trovato. Avvia così: OMNITOOLS_TEAM=XXXXXXXXXX $0"
  echo "  (il Team ID è in developer.apple.com › Account › Membership)"
  exit 1
fi
export OMNITOOLS_TEAM
echo "▸ Team: $OMNITOOLS_TEAM"

# Numero di build sempre crescente (TestFlight rifiuta un numero già usato).
BUILD=$(date +%Y%m%d%H%M)
echo "▸ Build numero $BUILD"

(cd iOS && xcodegen generate --quiet)

ARCHIVE=build/ios/OmniTools.xcarchive
rm -rf build/ios && mkdir -p build/ios

echo "▸ Archivio (Release)…"
xcodebuild -project iOS/OmniToolsiOS.xcodeproj -scheme OmniToolsiOS -configuration Release \
  -destination "generic/platform=iOS" -archivePath "$ARCHIVE" \
  -allowProvisioningUpdates DEVELOPMENT_TEAM="$OMNITOOLS_TEAM" CURRENT_PROJECT_VERSION="$BUILD" \
  archive > build/ios/archivio.log 2>&1 || true
if [[ ! -d "$ARCHIVE" ]]; then
  grep -E "error:|ARCHIVE FAILED" build/ios/archivio.log | sort -u | head -20 || true
  echo "✗ Archivio non riuscito. Il registro completo è in build/ios/archivio.log"
  exit 1
fi

cat > build/ios/ExportOptions.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>${DESTINATION}</string>
  <key>teamID</key><string>${OMNITOOLS_TEAM}</string>
  <key>signingStyle</key><string>automatic</string>
  <key>uploadSymbols</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict>
</plist>
PLIST

if [[ "$DESTINATION" == "upload" ]]; then echo "▸ Caricamento su App Store Connect…"; else echo "▸ Esporto la .ipa…"; fi
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist build/ios/ExportOptions.plist \
  -exportPath build/ios/export -allowProvisioningUpdates > build/ios/caricamento.log 2>&1 || {
  grep -E "error:|Error |ITMS-" build/ios/caricamento.log | sort -u | head -20 || true
  echo "✗ Caricamento non riuscito. Il registro completo è in build/ios/caricamento.log"
  echo "  Se dice che l'app non esiste: va creata prima su App Store Connect (docs/testflight-ios.md, punto 1.3)."
  exit 1
}

if [[ "$DESTINATION" == "upload" ]]; then
  echo "✓ Caricata la build $BUILD."
  echo "  Tra 5-15 minuti compare in App Store Connect › OmniTools › TestFlight;"
  echo "  poi arriva su iPhone e iPad dall'app TestFlight (aggiornamento automatico se attivo)."
else
  echo "✓ Build $BUILD esportata: pacchetto .ipa in build/ios/export/."
fi
