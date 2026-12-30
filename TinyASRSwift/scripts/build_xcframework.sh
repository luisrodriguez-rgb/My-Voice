#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TINYASR_DIR="${1:-$ROOT_DIR/../tinyasr}"
XCFRAMEWORK="$ROOT_DIR/Frameworks/CTinyASR.xcframework"
SLICE="$XCFRAMEWORK/macos-arm64"

if [[ ! -f "$TINYASR_DIR/Cargo.toml" ]]; then
    echo "==> Cloning dkaraush/tinyasr (sparse checkout: code + en-es-it-pt + VAD/LID/tinypar)"
    git clone --depth 1 --filter=blob:none --no-checkout https://github.com/dkaraush/tinyasr.git "$TINYASR_DIR"
    (
        cd "$TINYASR_DIR"
        git sparse-checkout init --no-cone
        git sparse-checkout set '/*' '!/models/*' \
            '/models/en-es-it-pt.tzf.gz' \
            '/models/silero_vad.onnx.gz' \
            '/models/tinylid.bin.gz' \
            '/models/tinypar.tpar.gz'
        git checkout
        gunzip -kf models/*.gz
    )
fi

echo "==> Building libtinyasr.a (release, c-api) from $TINYASR_DIR"
(cd "$TINYASR_DIR" && cargo build --release --features c-api)

echo "==> Assembling $XCFRAMEWORK"
rm -rf "$XCFRAMEWORK"
mkdir -p "$SLICE/Headers"

cp "$TINYASR_DIR/target/release/libtinyasr.a" "$SLICE/libtinyasr.a"
cp "$TINYASR_DIR/include/tinyasr.h" "$SLICE/Headers/tinyasr.h"
cp "$TINYASR_DIR/include/tinylid.h" "$SLICE/Headers/tinylid.h"

cat > "$SLICE/Headers/module.modulemap" <<'EOF'
module CTinyASR {
    header "tinyasr.h"
    header "tinylid.h"
    export *
}
EOF

cat > "$XCFRAMEWORK/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>AvailableLibraries</key>
	<array>
		<dict>
			<key>BinaryPath</key>
			<string>libtinyasr.a</string>
			<key>HeadersPath</key>
			<string>Headers</string>
			<key>LibraryIdentifier</key>
			<string>macos-arm64</string>
			<key>LibraryPath</key>
			<string>libtinyasr.a</string>
			<key>SupportedArchitectures</key>
			<array>
				<string>arm64</string>
			</array>
			<key>SupportedPlatform</key>
			<string>macos</string>
		</dict>
	</array>
	<key>CFBundlePackageType</key>
	<string>XFWK</string>
	<key>XCFrameworkFormatVersion</key>
	<string>1.0</string>
</dict>
</plist>
EOF

ls -lh "$SLICE/libtinyasr.a"
echo "==> Done: $XCFRAMEWORK"
