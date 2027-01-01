#!/usr/bin/env bash
# Clona únicamente el código fuente Rust de dkaraush/tinyasr (~1.4 MB) sin descargar los >1 GB de modelos binarios.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TARGET_DIR="${1:-$ROOT_DIR/tinyasr}"

if [[ -f "$TARGET_DIR/Cargo.toml" && -d "$TARGET_DIR/src" ]]; then
    echo "tinyasr ya existe en $TARGET_DIR"
    exit 0
fi

git clone --depth 1 --filter=blob:none --sparse https://github.com/dkaraush/tinyasr.git "$TARGET_DIR"
git -C "$TARGET_DIR" sparse-checkout set Cargo.toml Cargo.lock LICENSE include src
echo "Listo: código fuente de tinyasr descargado en $TARGET_DIR (~1.4 MB)"
