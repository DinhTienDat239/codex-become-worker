#!/usr/bin/env bash
set -euo pipefail
base=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
if [ "${1:-}" = --legacy ]; then
  shift
  exec bash "$base/install-legacy.sh" "$@"
fi
exec node "$base/src/install.mjs" "$@"
