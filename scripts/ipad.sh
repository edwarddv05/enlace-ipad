#!/bin/bash
# Compila e instala la app de desarrollo en el iPad simulado (x86sim, Linux)
# y arranca Metro. x86sim solo hace expo prebuild si falta ios/Podfile, así
# que aquí se rehace ios/ cuando cambia algo de lo que sale el código nativo
# (app.json, plugins, dependencias, el módulo nativo).
#   npm run ipad            [-- --phone OTRO]
set -euo pipefail
cd "$(dirname "$0")/.."
X86="${X86SIM:-$HOME/x86sim/app/AppRun}"
PHONE=ipada16
[ "${1:-}" = "--phone" ] && PHONE="$2"

bash scripts/webrtc.sh >/dev/null

HASH_FILE=ios/.enlace-native-hash
hash=$(cat app.json package.json package-lock.json plugins/* \
  $(find modules -name '*.podspec' -o -name 'expo-module.config.json' | sort) | sha256sum | cut -d' ' -f1)

if [ ! -f ios/Podfile ] || [ "$(cat "$HASH_FILE" 2>/dev/null)" != "$hash" ]; then
  echo "== Cambió la configuración nativa: expo prebuild + pod install"
  CI=1 EXPO_NO_TELEMETRY=1 npx expo prebuild -p ios --no-install
  "$X86" x86sim dev pod ios install
  echo "$hash" > "$HASH_FILE"
fi

exec "$X86" x86sim dev run . --phone "$PHONE"
