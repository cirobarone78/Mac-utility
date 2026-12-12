#!/bin/bash
# Funzioni comuni a build-app.sh e mac-project.sh (progetto Xcode dell'app per Mac).
# Si include con `source`, dalla cartella principale del repository.

# Il certificato con cui firmare: lo stesso «Apple Development» usato dalle build di prima, così macOS
# riconosce sempre la stessa app e i permessi (Accesso completo al disco, Automazione) restano.
# Imposta OMNITOOLS_IDENTITY (nome del certificato, vuoto = nessuno) e OMNITOOLS_TEAM (Team ID, campo OU
# del certificato, come in ios-project.sh). Un OMNITOOLS_TEAM già impostato a mano vince.
mac_detect_signing() {
  OMNITOOLS_IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null \
    | grep -m1 "Apple Development" | sed -E 's/.*"(.*)"/\1/' || true)
  if [[ -z "${OMNITOOLS_TEAM:-}" && -n "$OMNITOOLS_IDENTITY" ]]; then
    OMNITOOLS_TEAM=$(security find-certificate -c "$OMNITOOLS_IDENTITY" -p 2>/dev/null \
      | openssl x509 -noout -subject 2>/dev/null | sed -nE 's/.*OU ?= ?([A-Z0-9]{10}).*/\1/p' | head -1 || true)
  fi
  OMNITOOLS_TEAM=${OMNITOOLS_TEAM:-}
  export OMNITOOLS_IDENTITY OMNITOOLS_TEAM
}

# XcodeGen: se manca lo installa con Homebrew (come ios-project.sh); senza Homebrew spiega cosa fare.
mac_require_xcodegen() {
  command -v xcodegen >/dev/null && return 0
  if command -v brew >/dev/null; then
    echo "▸ XcodeGen non c'è: lo installo con Homebrew (una volta sola)…"
    brew install xcodegen
  else
    echo "✗ Manca XcodeGen, che serve a creare il progetto Xcode dell'app."
    echo "  Installalo con:  brew install xcodegen"
    echo "  (Homebrew si installa da https://brew.sh)"
    echo "  In alternativa, la build di prima senza Comandi Rapidi:  ./scripts/build-app.sh --legacy --install"
    return 1
  fi
}

# Icona .icns (file generato, non in git) + progetto macOS/OmniToolsMac.xcodeproj.
mac_generate_project() {
  mac_require_xcodegen || return 1
  mkdir -p macOS/Generated
  iconutil -c icns Assets/AppIcon.iconset -o macOS/Generated/AppIcon.icns
  (cd macOS && xcodegen generate)
}
