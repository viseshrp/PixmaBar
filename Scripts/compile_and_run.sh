#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [[ "${1:-}" == "--test" ]]; then
    echo "==> Running unit tests..."
    make test
fi

chmod +x Scripts/package_app.sh
./Scripts/package_app.sh

echo "==> Launching dist/PixmaBar.app..."
open dist/PixmaBar.app
