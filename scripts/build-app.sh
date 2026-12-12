#!/bin/bash
# Crea OmniTools.app (e con --install la copia in /Applications).
# Uso:  ./scripts/build-app.sh                     → build/OmniTools.app (progetto Xcode, con Comandi Rapidi e widget)
#       ./scripts/build-app.sh --install           → anche /Applications/OmniTools.app
#       ./scripts/build-app.sh --legacy [--install] → build di prima con `swift build` (senza Comandi Rapidi né widget)
#
# La build normale genera il progetto Xcode (macOS/project.yml, con XcodeGen) e lo compila con xcodebuild:
# solo così l'app contiene i metadati delle azioni per Comandi Rapidi e Siri.
# Firma: di serie lo stesso certificato «Apple Development» di prima, senza profili (OMNITOOLS_SIGN=auto
# per far gestire la firma a Xcode, con l'account Apple configurato in Xcode › Impostazioni › Account).
set -euo pipefail
cd "$(dirname "$0")/.."

LEGACY=0
INSTALL=0
for arg in "$@"; do
  case "$arg" in
    --install) INSTALL=1 ;;
    --legacy) LEGACY=1 ;;
    *) echo "Opzione sconosciuta: $arg"
       echo "Uso: ./scripts/build-app.sh [--install] [--legacy]"
       exit 2 ;;
  esac
done

APP=build/OmniTools.app
VERSION=$(git describe --tags --always 2>/dev/null || echo "0.3")
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# Le due copie dei file di configurazione, usate da entrambe le build.
PLIST_SRC=macOS/Info.plist
ENT_SRC=macOS/OmniTools.entitlements

source scripts/mac-xcode-common.sh
mkdir -p build

if [[ "$LEGACY" == 1 ]]; then
  # ---------------------------------------------------------------------------------------------
  # Build di prima: swift build + bundle fatto a mano + codesign. Niente Comandi Rapidi (i metadati
  # delle azioni li produce solo Xcode), per il resto identica. Da tenere per le emergenze.
  # ---------------------------------------------------------------------------------------------
  echo "▸ Compilo (release, swift build: senza Comandi Rapidi né widget)…"
  swift build -c release
  BIN=$(swift build -c release --show-bin-path)

  echo "▸ Preparo ${APP}…"
  rm -rf "$APP"
  mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
  cp "$BIN/OmniTools" "$APP/Contents/MacOS/OmniTools"
  cp -R "$BIN/OmniTools_OmniTools.bundle" "$APP/Contents/Resources/"
  # Traduzioni del motore (Bundle.module di UtilityCore): senza questo pacchetto l'app si chiuderebbe
  # alla prima frase tradotta del motore.
  cp -R "$BIN/OmniTools_UtilityCore.bundle" "$APP/Contents/Resources/"
  # Traduzioni dell'app (nella build Xcode le copia il progetto, qui a mano).
  cp -R macOS/Localization/*.lproj "$APP/Contents/Resources/"
  iconutil -c icns Assets/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

  # Info.plist: lo stesso file della build Xcode, con le variabili che lì sostituisce Xcode.
  MARKETING=$(sed -nE 's/^[[:space:]]*MARKETING_VERSION:[[:space:]]*"?([^"#[:space:]]+)"?.*/\1/p' macOS/project.yml | head -1)
  MARKETING=${MARKETING:-0.3}
  sed_escape() { printf '%s' "$1" | sed -e 's/[\\|&]/\\&/g'; }
  sed -e "s|\$(CURRENT_PROJECT_VERSION)|$(sed_escape "$VERSION")|g" \
      -e "s|\$(MARKETING_VERSION)|$(sed_escape "$MARKETING")|g" \
      "$PLIST_SRC" > "$APP/Contents/Info.plist"
  # Niente widget in questa build: via il gruppo di app (la variabile del Team ID la sostituisce solo
  # Xcode). L'app se ne accorge da sola e non prova a scrivere il riassunto per il widget.
  /usr/libexec/PlistBuddy -c "Delete :OmniAppGroup" "$APP/Contents/Info.plist" >/dev/null 2>&1 || true
  if grep -q '\$(' "$APP/Contents/Info.plist"; then
    echo "⚠ In Info.plist è rimasta una variabile \$(…) che --legacy non sa sostituire:"
    grep -n '\$(' "$APP/Contents/Info.plist" || true
  fi

  # "Runtime protetto" (--options runtime): impedisce ad altri programmi di iniettare codice in
  # OmniTools e usarne i permessi (Accesso completo al disco). Gli «entitlements» dicono a macOS
  # quali capacità servono comunque: comandare il Finder, Foto, Localizzazione (nome del Wi-Fi).
  ENT=build/OmniTools.entitlements
  cp "$ENT_SRC" "$ENT"
  # Il gruppo di app serve solo al widget, che qui non c'è (e la variabile $(TeamIdentifierPrefix)
  # la sostituisce solo Xcode): si toglie.
  /usr/libexec/PlistBuddy -c "Delete :com.apple.security.application-groups" "$ENT" >/dev/null 2>&1 || true
  if grep -q '\$(' "$ENT"; then
    echo "⚠ Negli entitlements è rimasta una variabile \$(…) che --legacy non sa sostituire:"
    grep -n '\$(' "$ENT" || true
  fi

  mac_detect_signing
  if [[ -n "$OMNITOOLS_IDENTITY" ]]; then
    echo "▸ Firma con: $OMNITOOLS_IDENTITY (runtime protetto)"
    codesign --force --deep --options runtime --entitlements "$ENT" --sign "$OMNITOOLS_IDENTITY" "$APP"
  else
    echo "▸ Firma locale (ad-hoc, runtime protetto): nessun certificato Apple Development trovato"
    codesign --force --deep --options runtime --entitlements "$ENT" --sign - "$APP"
  fi
else
  # ---------------------------------------------------------------------------------------------
  # Build normale: progetto Xcode generato + xcodebuild. xcodebuild firma da solo ogni parte dell'app
  # (runtime protetto ed entitlements da macOS/project.yml): MAI ri-firmare dopo con `codesign --deep`.
  # ---------------------------------------------------------------------------------------------
  if ! xcodebuild -version >/dev/null 2>&1; then
    echo "✗ Serve Xcode completo (non bastano gli strumenti da riga di comando)."
    echo "  Installa Xcode dall'App Store, aprilo una volta, poi:"
    echo "    sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
    echo "  In alternativa, la build di prima senza Comandi Rapidi:  ./scripts/build-app.sh --legacy --install"
    exit 1
  fi

  # Firma: lo stesso certificato «Apple Development» di prima → stessa identità per macOS, i permessi
  # (Accesso completo al disco, Automazione) restano. Senza certificato: firma ad-hoc come prima.
  mac_detect_signing
  case "${OMNITOOLS_SIGN:-manual}" in
    auto)
      if [[ -z "$OMNITOOLS_TEAM" ]]; then
        echo "✗ OMNITOOLS_SIGN=auto ma il Team non è stato trovato: impostalo con OMNITOOLS_TEAM=XXXXXXXXXX"
        exit 1
      fi
      echo "▸ Firma gestita da Xcode (team $OMNITOOLS_TEAM, runtime protetto)"
      SIGN_ARGS=(-allowProvisioningUpdates -allowProvisioningDeviceRegistration
                 CODE_SIGN_STYLE=Automatic "DEVELOPMENT_TEAM=$OMNITOOLS_TEAM"
                 "TeamIdentifierPrefix=$OMNITOOLS_TEAM.")
      ;;
    *)
      if [[ -n "$OMNITOOLS_IDENTITY" ]]; then
        echo "▸ Firma con: $OMNITOOLS_IDENTITY (runtime protetto)"
        SIGN_ARGS=(CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=$OMNITOOLS_IDENTITY"
                   "DEVELOPMENT_TEAM=$OMNITOOLS_TEAM" PROVISIONING_PROFILE_SPECIFIER=)
        # Il prefisso del gruppo di app (app ↔ widget) = Team ID del certificato. Senza profilo, lo si
        # dà esplicito a Xcode: così coincide per forza con la firma e macOS non chiede permessi.
        if [[ -n "$OMNITOOLS_TEAM" ]]; then
          SIGN_ARGS+=("TeamIdentifierPrefix=$OMNITOOLS_TEAM.")
        fi
      else
        echo "▸ Firma locale (ad-hoc, runtime protetto): nessun certificato Apple Development trovato"
        SIGN_ARGS=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER=)
      fi
      ;;
  esac

  echo "▸ Genero il progetto Xcode (macOS/OmniToolsMac.xcodeproj)…"
  mac_generate_project

  LOG=build/xcodebuild.log
  DERIVED=build/DerivedData
  PRODUCT="$DERIVED/Build/Products/Release/OmniTools.app"
  echo "▸ Compilo con Xcode (release)… dettagli in $LOG"
  if ! xcodebuild -project macOS/OmniToolsMac.xcodeproj -scheme OmniToolsMac -configuration Release \
        -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$DERIVED" \
        ONLY_ACTIVE_ARCH=YES "CURRENT_PROJECT_VERSION=$VERSION" CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
        "${SIGN_ARGS[@]}" \
        build >"$LOG" 2>&1; then
    echo "✗ La compilazione con Xcode non è riuscita. Ultimi errori:"
    grep -E "error:|BUILD FAILED|requires a development team|No signing certificate|provisioning" "$LOG" | tail -25 || tail -25 "$LOG"
    echo "  Log completo: $LOG"
    echo "  Per uscire dall'impiccio subito: ./scripts/build-app.sh --legacy --install"
    exit 1
  fi
  if [[ ! -d "$PRODUCT" ]]; then
    echo "✗ Xcode ha finito ma non trovo $PRODUCT (vedi $LOG)."
    exit 1
  fi

  echo "▸ Preparo ${APP}…"
  rm -rf "$APP"
  ditto "$PRODUCT" "$APP"
  # Xcode registra presso macOS anche la copia in DerivedData: la si toglie, così in Comandi Rapidi
  # non compaiono due «OmniTools».
  "$LSREGISTER" -u "$PWD/$PRODUCT" >/dev/null 2>&1 || true

  # Controlli dopo la build: senza metadati le azioni non compaiono in Comandi Rapidi, e nessuno
  # dà errore. Meglio dirlo subito.
  if [[ -d "$APP/Contents/Resources/Metadata.appintents" ]] \
     && [[ -n "$(ls -A "$APP/Contents/Resources/Metadata.appintents" 2>/dev/null)" ]]; then
    echo "▸ Azioni per Comandi Rapidi e Siri incluse (Metadata.appintents)"
  else
    echo "⚠ Manca Contents/Resources/Metadata.appintents: l'app funziona, ma le azioni di OmniTools"
    echo "  NON compariranno in Comandi Rapidi né in Siri. Cerca «appintents» in $LOG"
    echo "  (fase «Extract App Intents Metadata») e controlla che Xcode sia aggiornato."
  fi
  if ! /usr/libexec/PlistBuddy -c "Print :NSServices:0:NSMessage" "$APP/Contents/Info.plist" >/dev/null 2>&1; then
    echo "⚠ Info.plist senza NSServices: il menu Servizi «Controlla con OmniTools» non ci sarà."
  fi
  if ! codesign --verify --strict "$APP" 2>/dev/null; then
    echo "⚠ La firma dell'app non risulta valida (codesign --verify): vedi $LOG"
  fi
  if codesign -d --entitlements - "$APP" 2>/dev/null | grep -q "get-task-allow"; then
    echo "⚠ L'app è firmata con «get-task-allow» (debug): non dovrebbe succedere nella build dello script."
  fi

  # Widget: dentro l'app, firmato, in sandbox, con lo stesso gruppo di app dell'app. Se qualcosa
  # manca l'app funziona lo stesso; è il widget che non compare o resta su «Apri OmniTools…».
  WIDGET="$APP/Contents/PlugIns/OmniToolsWidget.appex"
  if [[ ! -d "$WIDGET" ]]; then
    echo "⚠ Manca Contents/PlugIns/OmniToolsWidget.appex: l'app funziona, ma il widget «Salute del Mac»"
    echo "  NON comparirà tra i widget. Cerca «OmniToolsWidget» in $LOG."
  else
    WIDGET_OK=1
    if ! codesign --verify --strict "$WIDGET" 2>/dev/null; then
      echo "⚠ La firma del widget non risulta valida (codesign --verify): macOS non lo caricherà. Vedi $LOG"
      WIDGET_OK=0
    fi
    WIDGET_ENT=$(codesign -d --entitlements - "$WIDGET" 2>/dev/null || true)
    if ! grep -q "com.apple.security.app-sandbox" <<<"$WIDGET_ENT"; then
      echo "⚠ Il widget non è in sandbox: macOS non carica i widget fuori dalla sandbox."
      WIDGET_OK=0
    fi
    APP_GROUP=$(/usr/libexec/PlistBuddy -c "Print :OmniAppGroup" "$APP/Contents/Info.plist" 2>/dev/null || true)
    WIDGET_GROUP=$(/usr/libexec/PlistBuddy -c "Print :OmniAppGroup" "$WIDGET/Contents/Info.plist" 2>/dev/null || true)
    if [[ -z "$OMNITOOLS_TEAM" ]]; then
      echo "⚠ Firma senza Team (nessun certificato «Apple Development»): il widget c'è, ma non riceverà"
      echo "  i dati dall'app e mostrerà sempre «Apri OmniTools e fai un'analisi»."
      WIDGET_OK=0
    elif [[ "$APP_GROUP" != "$OMNITOOLS_TEAM.group.app.omnitools" || "$WIDGET_GROUP" != "$APP_GROUP" ]]; then
      echo "⚠ Gruppo di app sbagliato (app: «$APP_GROUP», widget: «$WIDGET_GROUP»,"
      echo "  atteso «$OMNITOOLS_TEAM.group.app.omnitools»): il widget non riceverà i dati."
      WIDGET_OK=0
    elif ! grep -qF "$APP_GROUP" <<<"$(codesign -d --entitlements - "$APP" 2>/dev/null || true)" \
         || ! grep -qF "$APP_GROUP" <<<"$WIDGET_ENT"; then
      echo "⚠ Il gruppo di app «$APP_GROUP» manca negli entitlements firmati dell'app o del widget:"
      echo "  il widget non riceverà i dati. Vedi $LOG"
      WIDGET_OK=0
    fi
    if [[ "$WIDGET_OK" == 1 ]]; then
      echo "▸ Widget «Salute del Mac» incluso (Contents/PlugIns/OmniToolsWidget.appex)"
    fi
  fi
fi

if [[ "$INSTALL" == 1 ]]; then
  echo "▸ Installo in /Applications…"
  osascript -e 'quit app "OmniTools"' 2>/dev/null || true
  # Aspetta che la versione vecchia sia davvero chiusa (al massimo 10 secondi), poi la chiude a forza.
  for _ in $(seq 1 20); do pgrep -x OmniTools >/dev/null || break; sleep 0.5; done
  pkill -x OmniTools 2>/dev/null || true
  rm -rf /Applications/OmniTools.app
  cp -R "$APP" /Applications/
  # Registra la nuova copia presso macOS e aprila (con un secondo tentativo). La copia in build/
  # si toglie dal registro: per Comandi Rapidi deve esserci una sola OmniTools, quella in Applicazioni.
  "$LSREGISTER" -u "$PWD/$APP" >/dev/null 2>&1 || true
  "$LSREGISTER" -f /Applications/OmniTools.app 2>/dev/null || true
  # Fa conoscere subito a macOS il widget della copia installata (di solito basta aprire l'app).
  if [[ -d /Applications/OmniTools.app/Contents/PlugIns/OmniToolsWidget.appex ]]; then
    pluginkit -a /Applications/OmniTools.app/Contents/PlugIns/OmniToolsWidget.appex 2>/dev/null || true
  fi
  sleep 1
  open /Applications/OmniTools.app 2>/dev/null || { sleep 2; open /Applications/OmniTools.app; }
  echo "✓ Installata: /Applications/OmniTools.app"
else
  echo "✓ Pronta: ${APP}  (per installarla: ./scripts/build-app.sh --install)"
fi
