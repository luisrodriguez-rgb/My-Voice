#!/usr/bin/env bash
# Crea build/My-Voice-<versión>-arm64.dmg con la app y los modelos verificados dentro: quien lo instala
# no necesita compilar nada ni conexión a internet.
#
# Sin un certificado "Developer ID" y la notarización de Apple, macOS bloquea la primera apertura en otros
# Mac y hay que autorizarla en Ajustes del Sistema → Privacidad y seguridad.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT_DIR/build/MyVoice.app"

BUNDLE_MODELS=1 "$ROOT_DIR/scripts/bundle_app.sh"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
DMG="$ROOT_DIR/build/My-Voice-$VERSION-arm64.dmg"
STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT

echo "==> Creating $DMG"
ditto "$APP" "$STAGING/MyVoice.app"
ln -s /Applications "$STAGING/Applications"
hdiutil create -quiet -ov -fs HFS+ -format UDZO -volname "My-Voice" -srcfolder "$STAGING" "$DMG"
hdiutil verify -quiet "$DMG"

ls -lh "$DMG"
shasum -a 256 "$DMG"
