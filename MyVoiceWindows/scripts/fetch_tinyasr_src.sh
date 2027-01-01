#!/usr/bin/env bash
# Descarga solo el código fuente de tinyasr (~1.4 MB), en la versión que fija scripts/fetch_tinyasr.sh.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
exec "$ROOT_DIR/scripts/fetch_tinyasr.sh" "${1:-$ROOT_DIR/tinyasr}"
