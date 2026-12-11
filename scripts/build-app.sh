#!/bin/bash
# Crea OmniTools.app (e con --install la copia in /Applications).
# Uso:  ./scripts/build-app.sh            → build/OmniTools.app
#       ./scripts/build-app.sh --install  → anche /Applications/OmniTools.app
set -euo pipefail
cd "$(dirname "$0")/.."

APP=build/OmniTools.app
VERSION=$(git describe --tags --always 2>/dev/null || echo "0.3")

echo "▸ Compilo (release)…"
swift build -c release
BIN=$(swift build -c release --show-bin-path)

echo "▸ Preparo ${APP}…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/OmniTools" "$APP/Contents/MacOS/OmniTools"
cp -R "$BIN/OmniTools_OmniTools.bundle" "$APP/Contents/Resources/"
iconutil -c icns Assets/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>OmniTools</string>
  <key>CFBundleDisplayName</key><string>OmniTools</string>
  <key>CFBundleIdentifier</key><string>app.omnitools.mac</string>
  <key>CFBundleExecutable</key><string>OmniTools</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.3</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>OmniTools</string>
  <key>NSPhotoLibraryUsageDescription</key><string>OmniTools legge le miniature della libreria di Foto per trovare doppioni e foto simili. Nessuna foto viene eliminata senza la tua conferma.</string>
  <key>NSLocationUsageDescription</key><string>macOS mostra il nome della rete Wi-Fi e delle reti vicine solo alle app con il permesso Localizzazione. OmniTools non usa né salva la tua posizione.</string>
  <key>NSLocationWhenInUseUsageDescription</key><string>macOS mostra il nome della rete Wi-Fi e delle reti vicine solo alle app con il permesso Localizzazione. OmniTools non usa né salva la tua posizione.</string>
  <key>NSLocalNetworkUsageDescription</key><string>OmniTools misura la latenza verso il router e mostra i dispositivi presenti sulla tua rete.</string>
  <key>NSAppleEventsUsageDescription</key><string>OmniTools chiede al Finder di spostare nel Cestino (e rimettere a posto) i file che macOS non gli permette di spostare da solo, come quelli di iCloud Drive, e al Terminale di eseguire i comandi di pulizia (Homebrew, Ollama) che preferisci non far eseguire a OmniTools stessa.</string>
  <key>NSServices</key>
  <array>
    <dict>
      <key>NSMenuItem</key><dict><key>default</key><string>Controlla con OmniTools</string></dict>
      <key>NSMessage</key><string>checkText</string>
      <key>NSPortName</key><string>OmniTools</string>
      <key>NSSendTypes</key>
      <array>
        <string>public.utf8-plain-text</string>
        <string>public.url</string>
      </array>
      <key>NSRequiredContext</key><dict/>
    </dict>
  </array>
</dict>
</plist>
PLIST

# Firma: con il certificato "Apple Development" (quello di Xcode) macOS riconosce sempre la
# stessa app, e i permessi (Accesso completo al disco, Automazione) restano dopo ogni aggiornamento.
# Senza certificato si usa la firma "ad-hoc": funziona, ma i permessi vanno ridati a ogni build.
#
# "Runtime protetto" (--options runtime): impedisce ad altri programmi di iniettare codice in
# OmniTools e usarne i permessi (Accesso completo al disco). Gli «entitlements» dicono a macOS
# quali capacità servono comunque: comandare il Finder, Foto, Localizzazione (nome del Wi-Fi).
ENT=build/OmniTools.entitlements
cat > "$ENT" <<ENTITLEMENTS
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.automation.apple-events</key><true/>
  <key>com.apple.security.personal-information.photos-library</key><true/>
  <key>com.apple.security.personal-information.location</key><true/>
</dict>
</plist>
ENTITLEMENTS

IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | grep -m1 "Apple Development" | sed -E 's/.*"(.*)"/\1/' || true)
if [[ -n "$IDENTITY" ]]; then
  echo "▸ Firma con: $IDENTITY (runtime protetto)"
  codesign --force --deep --options runtime --entitlements "$ENT" --sign "$IDENTITY" "$APP"
else
  echo "▸ Firma locale (ad-hoc, runtime protetto): nessun certificato Apple Development trovato"
  codesign --force --deep --options runtime --entitlements "$ENT" --sign - "$APP"
fi

if [[ "${1:-}" == "--install" ]]; then
  echo "▸ Installo in /Applications…"
  osascript -e 'quit app "OmniTools"' 2>/dev/null || true
  # Aspetta che la versione vecchia sia davvero chiusa (al massimo 10 secondi), poi la chiude a forza.
  for _ in $(seq 1 20); do pgrep -x OmniTools >/dev/null || break; sleep 0.5; done
  pkill -x OmniTools 2>/dev/null || true
  rm -rf /Applications/OmniTools.app
  cp -R "$APP" /Applications/
  # Registra la nuova copia presso macOS e aprila (con un secondo tentativo).
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/OmniTools.app 2>/dev/null || true
  sleep 1
  open /Applications/OmniTools.app 2>/dev/null || { sleep 2; open /Applications/OmniTools.app; }
  echo "✓ Installata: /Applications/OmniTools.app"
else
  echo "✓ Pronta: ${APP}  (per installarla: ./scripts/build-app.sh --install)"
fi
