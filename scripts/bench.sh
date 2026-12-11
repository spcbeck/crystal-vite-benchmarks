#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

export CRYSTAL_WORKERS="${CRYSTAL_WORKERS:-4}"
exec ./bin/run-benchmarks "$@"
