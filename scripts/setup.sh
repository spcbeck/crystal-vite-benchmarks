#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "==> Generating shared SQLite + Brotli static asset fixtures..."
node fixtures/generate.mjs

echo "==> Building release Crystal server..."
mkdir -p bin
(cd crystal && shards install && crystal build --release --no-debug src/server.cr -o ../bin/server-crystal)

echo "==> Syncing Python FastAPI + Uvicorn environment..."
(cd python && uv sync --python 3.13)

echo "==> Building multi-threaded Crystal benchmark harness..."
crystal build --release --no-debug -Dpreview_mt harness/run.cr -o bin/run-benchmarks

echo "Setup complete."
