#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
  exec swift test --no-parallel "$@"
fi
exec swift test "$@"
