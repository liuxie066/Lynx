#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DAYU_FINS_BUILD_PYTHON="${DAYU_FINS_BUILD_PYTHON:-python3.12}"
if ! command -v "$DAYU_FINS_BUILD_PYTHON" >/dev/null 2>&1; then
  printf '%s\n' 'Python 3.12 is required. Set DAYU_FINS_BUILD_PYTHON to its executable.' >&2
  exit 2
fi
exec "$DAYU_FINS_BUILD_PYTHON" "$ROOT/dayu-fins/build.py" "$@"
