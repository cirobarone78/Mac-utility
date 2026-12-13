#!/bin/bash
# Prepara l'app per iPhone e iPad e la carica su TestFlight.
# Prima volta: leggi docs/testflight-ios.md (app da creare su App Store Connect).
# Uso: ./scripts/ios-testflight.sh   (identico a ./scripts/archive-ios.sh, che contiene la logica)
set -euo pipefail
exec "$(dirname "$0")/archive-ios.sh" "$@"
