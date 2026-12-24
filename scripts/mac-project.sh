#!/bin/bash
# Genera il progetto Xcode dell'app per Mac e lo apre (gemello di ios-project.sh).
# Uso: ./scripts/mac-project.sh
# Per la build di tutti i giorni non serve: basta ./scripts/build-app.sh (--install).
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/mac-xcode-common.sh

mac_detect_signing
if [[ -n "$OMNITOOLS_TEAM" ]]; then
  echo "▸ Team di sviluppo: $OMNITOOLS_TEAM"
else
  echo "▸ Team non trovato: sceglilo in Xcode (target OmniToolsMac e OmniToolsWidget › Signing & Capabilities › Team)."
fi

mac_generate_project
open macOS/OmniToolsMac.xcodeproj
echo "✓ In Xcode: schema «OmniToolsMac», destinazione «My Mac», poi ⌘R."
