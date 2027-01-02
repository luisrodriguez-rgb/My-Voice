#!/usr/bin/env bash
# Descarga el motor tinyasr en la versión exacta que usa My-Voice, sin bajar >1 GB de modelos.
#
#   fetch_tinyasr.sh [--models] [destino]
#
# --models descarga también los modelos de dictado (~38 MB) y verifica su SHA-256.
#
# Para actualizar tinyasr: cambia TINYASR_COMMIT, los hashes de tinyasr_models.sha256 y las URL de
# MyVoiceWindows/src/models.rs (una prueba del crate comprueba que coincidan).
set -euo pipefail

TINYASR_COMMIT="c2e03f26442ab2e4b9e14c3919a85eede2f86d84"
TINYASR_URL="https://github.com/dkaraush/tinyasr.git"

SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECKSUMS="$SCRIPTS_DIR/tinyasr_models.sha256"

WITH_MODELS=0
if [[ "${1:-}" == "--models" ]]; then
    WITH_MODELS=1
    shift
fi
TARGET_DIR="${1:-$SCRIPTS_DIR/../tinyasr}"

verify_models() {
    if command -v sha256sum >/dev/null; then
        (cd "$TARGET_DIR/models" && sha256sum -c "$CHECKSUMS")
    else
        (cd "$TARGET_DIR/models" && shasum -a 256 -c "$CHECKSUMS")
    fi
}

if [[ ! -e "$TARGET_DIR" ]]; then
    echo "==> Descargando tinyasr ${TINYASR_COMMIT:0:12} en $TARGET_DIR"
    git init -q "$TARGET_DIR"
    git -C "$TARGET_DIR" remote add origin "$TINYASR_URL"
    # Patrones por stdin: Git Bash en Windows convierte en rutas los argumentos que empiezan por "/".
    printf '%s\n' '/*' '!/models/*' '!/web/*' | git -C "$TARGET_DIR" sparse-checkout set --no-cone --stdin
elif [[ ! -e "$TARGET_DIR/.git" ]]; then
    echo "Error: $TARGET_DIR existe pero no es un clon de git; no se puede comprobar su versión." >&2
    exit 1
fi

if [[ "$(git -C "$TARGET_DIR" rev-parse -q --verify HEAD || true)" != "$TINYASR_COMMIT" ]]; then
    if [[ -n "$(git -C "$TARGET_DIR" status --porcelain --untracked-files=no)" ]]; then
        echo "Error: $TARGET_DIR tiene cambios locales; guárdalos antes de cambiar de versión." >&2
        exit 1
    fi
    git -C "$TARGET_DIR" fetch -q --depth 1 --filter=blob:none origin "$TINYASR_COMMIT"
    git -C "$TARGET_DIR" -c advice.detachedHead=false checkout -q --detach "$TINYASR_COMMIT"
fi

if (( WITH_MODELS )); then
    if ! verify_models >/dev/null 2>&1; then
        sed -E 's|^[0-9a-f]+ +(.+)$|/models/\1.gz|' "$CHECKSUMS" \
            | git -C "$TARGET_DIR" sparse-checkout add --stdin
        while read -r _ name; do
            gunzip -kf "$TARGET_DIR/models/$name.gz"
        done < "$CHECKSUMS"
    fi
    echo "==> Verificando modelos (SHA-256)"
    verify_models
fi

echo "==> tinyasr listo: ${TINYASR_COMMIT:0:12}"
