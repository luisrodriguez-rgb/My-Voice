#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "==> Building My-Voice (Swift 6, warnings as errors)"
swift build -Xswiftc -warnings-as-errors

echo "==> Running MyVoiceCoreTests"
# Las Command Line Tools no exponen Testing.framework por defecto; Xcode sí, y mezclar ambos puede fallar.
if [[ "$(xcode-select -p)" == "/Library/Developer/CommandLineTools" ]]; then
    swift test --no-parallel \
        -Xswiftc -F -Xswiftc /Library/Developer/CommandLineTools/Library/Developer/Frameworks \
        -Xlinker -F -Xlinker /Library/Developer/CommandLineTools/Library/Developer/Frameworks \
        -Xlinker -rpath -Xlinker /Library/Developer/CommandLineTools/Library/Developer/Frameworks \
        -Xlinker -rpath -Xlinker /Library/Developer/CommandLineTools/Library/Developer/usr/lib
else
    swift test --no-parallel
fi
