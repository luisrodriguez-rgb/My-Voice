#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="MyVoice"
BUNDLE_DIR="$ROOT_DIR/build/${APP_NAME}.app"
INSTALL_MODE="${1:-}"

if [[ -z "${SIGN_IDENTITY:-}" ]]; then
    if security find-identity -v -p codesigning 2>/dev/null | grep -q '"My-Voice Local Dev"'; then
        SIGN_IDENTITY="My-Voice Local Dev"
    elif security find-identity -v -p codesigning 2>/dev/null | grep -q '"TinyDictate Local Dev"'; then
        SIGN_IDENTITY="TinyDictate Local Dev"
    else
        SIGN_IDENTITY="-"
    fi
fi

cd "$ROOT_DIR"

echo "==> Building ${APP_NAME} (Release, Swift 6, warnings as errors)"
swift build -c release -Xswiftc -warnings-as-errors

BIN_PATH="$(swift build -c release --show-bin-path)/${APP_NAME}"
if [[ ! -f "$BIN_PATH" ]]; then
    echo "Error: compiled binary not found at $BIN_PATH" >&2
    exit 1
fi

echo "==> Assembling ${BUNDLE_DIR}"
rm -rf "$BUNDLE_DIR"
mkdir -p "$BUNDLE_DIR/Contents/MacOS" "$BUNDLE_DIR/Contents/Resources"

cp "$BIN_PATH" "$BUNDLE_DIR/Contents/MacOS/${APP_NAME}"
strip -S "$BUNDLE_DIR/Contents/MacOS/${APP_NAME}" || true

if [[ -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
    cp "$ROOT_DIR/Resources/AppIcon.icns" "$BUNDLE_DIR/Contents/Resources/AppIcon.icns"
fi

cp "$ROOT_DIR/../LICENSE" "$ROOT_DIR/../THIRD_PARTY_NOTICES.md" "$BUNDLE_DIR/Contents/Resources/"

# package_dmg.sh pide los modelos dentro de la app; en una compilación local se usan los compartidos.
if [[ "${BUNDLE_MODELS:-0}" == "1" ]]; then
    "$ROOT_DIR/../scripts/fetch_tinyasr.sh" --models
    mkdir -p "$BUNDLE_DIR/Contents/Resources/Models"
    while read -r _ name; do
        cp "$ROOT_DIR/../tinyasr/models/$name" "$BUNDLE_DIR/Contents/Resources/Models/"
    done < "$ROOT_DIR/../scripts/tinyasr_models.sha256"
fi

cat > "$BUNDLE_DIR/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>es</string>
	<key>CFBundleExecutable</key>
	<string>MyVoice</string>
	<key>CFBundleIconFile</key>
	<string>AppIcon</string>
	<key>CFBundleIdentifier</key>
	<string>com.myvoice.app</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>My-Voice</string>
	<key>CFBundleDisplayName</key>
	<string>My-Voice</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>0.1.0</string>
	<key>CFBundleVersion</key>
	<string>1</string>
	<key>LSMinimumSystemVersion</key>
	<string>13.0</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSMicrophoneUsageDescription</key>
	<string>My-Voice usa el micrófono para transcribir tu voz 100% en este Mac sin enviar audio a internet.</string>
	<key>NSHighResolutionCapable</key>
	<true/>
</dict>
</plist>
EOF

echo "==> Signing bundle (${SIGN_IDENTITY})"
# Hardened runtime: blocks DYLD_INSERT_LIBRARIES / foreign dylibs, so other local processes cannot
# borrow the Microphone and Accessibility permissions granted to My-Voice.
codesign --force --options runtime \
    --entitlements "$ROOT_DIR/Resources/MyVoice.entitlements" \
    --sign "$SIGN_IDENTITY" "$BUNDLE_DIR"
codesign --verify --strict "$BUNDLE_DIR"

du -sh "$BUNDLE_DIR"
ls -lh "$BUNDLE_DIR/Contents/MacOS/${APP_NAME}"

if [[ "$INSTALL_MODE" == "--install" ]]; then
    echo "==> Installing to /Applications/${APP_NAME}.app"
    pkill -x "$APP_NAME" 2>/dev/null || true
    # Espera a que se cierre: abrir la app mientras la anterior termina falla con el error -600.
    for _ in {1..50}; do
        pgrep -x "$APP_NAME" >/dev/null || break
        sleep 0.1
    done
    rm -rf "/Applications/${APP_NAME}.app"
    cp -R "$BUNDLE_DIR" "/Applications/${APP_NAME}.app"
    echo "Installed: /Applications/${APP_NAME}.app"
fi
