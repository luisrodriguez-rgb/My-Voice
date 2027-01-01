#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC_DIR="${1:-$ROOT_DIR/../tinyasr/models}"
DST_DIR="$HOME/Library/Application Support/TinyASR/models"

# Nunca instala modelos sin verificar, salvo que indiques tu propia carpeta.
if [[ $# -eq 0 ]]; then
    "$ROOT_DIR/../scripts/fetch_tinyasr.sh" --models "$ROOT_DIR/../tinyasr"
fi

mkdir -p "$DST_DIR"

copied=0
for ext in tzf onnx tpar bin; do
    for f in "$SRC_DIR"/*."$ext"; do
        [[ -e "$f" ]] || continue
        cp -f "$f" "$DST_DIR/"
        copied=$((copied + 1))
    done
done

echo "Installed $copied model files into: $DST_DIR"
ls -lh "$DST_DIR"
