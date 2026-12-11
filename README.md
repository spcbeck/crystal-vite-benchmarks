# crystal-vite-benchmarks

Reproducible, apples-to-apples real-world API throughput benchmarks comparing the [`crystal-vite-starter`](https://github.com/spcbeck/crystal-vite-starter) stack (`jsonapi-crystal v0.3.0` + `http-security` + `static-assets` + zero-ORM SQLite) against equivalent single-process **Node.js** (`node:http` + `node:sqlite`) and **Python** (FastAPI + Uvicorn with `uvloop` and `httptools` + `sqlite3`) servers.

## Benchmark Targets

| Target | Entrypoint | Stack Details |
| --- | --- | --- |
| **Crystal** | [`crystal/src/server.cr`](crystal/src/server.cr) | Compiled with `--release --no-debug`, `http-security ~> 0.1.0`, `static-assets ~> 0.1.0`, `jsonapi ~> 0.3.0` (single-pass `attributes_as` + streaming `JSON::Builder`), `crystal-sqlite3 ~> 0.24.0` |
| **Node.js** | [`node/server.mjs`](node/server.mjs) | Built-in `node:http`, `node:sqlite` (`DatabaseSync` prepared statements), `node:crypto`, `node:fs` (zero third-party dependencies) |
| **Python FastAPI** | [`python/app.py`](python/app.py) | FastAPI + Pydantic v2 validation + `uvicorn` (`--no-access-log --loop uvloop --http httptools`) + built-in `sqlite3` |

## Fairness & Parity Guarantees

Every server runs under identical production rules:

- **Single-process event loop:** One OS server process per target with access logging disabled.
- **Identical SQLite WAL setup:** Fresh copy of the deterministic 500-note / 10-author database (`fixtures/seed.db`), opened with `PRAGMA foreign_keys = ON`, `journal_mode = WAL`, `synchronous = NORMAL`, `busy_timeout = 5000`.
- **Full security headers on every response:** Generates a fresh 16-byte cryptographic CSP nonce per request (`default-src 'self'; script-src 'self' 'nonce-<base64>'...`), plus `X-Content-Type-Options: nosniff`, `Referrer-Policy`, `X-Frame-Options: DENY`, `Permissions-Policy`, `Cross-Origin-Opener-Policy`, and `Cross-Origin-Resource-Policy`.
- **Fetch Metadata CSRF + JSON:API negotiation:** Enforces `Sec-Fetch-Site` (`same-origin` / `none`) on mutations and strict `application/vnd.api+json` content negotiation on `/api/*`.
- **Disk-backed Brotli static serving:** Each server stats and reads the precompressed `app-bench.js.br` sidecar from disk per request (with weak `ETag`, `Last-Modified`, `Vary: Accept-Encoding`, and `Cache-Control: public, max-age=31536000, immutable`).
- **Preflight correctness verification:** Before timing each scenario, [`harness/run.cr`](harness/run.cr) verifies HTTP status codes, security headers (including CSP nonce), JSON:API v1.1 schema structure, sparse fieldset keys, compound `included` records, `POST` `201 Created` documents, and exact Brotli byte length.
- **Read-before-write order:** Read scenarios run before `POST /api/notes` so every server reads the exact same 500-note dataset.

## Scenarios

1. **`healthz`** — `GET /healthz`: Security middleware + `SELECT 1` SQLite check.
2. **`notes_compound`** — `GET /api/notes?include=author&page[number]=1&page[size]=20`: Paginated JSON:API collection read (`COUNT(*)` + `INNER JOIN authors` + deduplicated `included` + pagination `links` + `meta.total`).
3. **`notes_sparse`** — `GET /api/notes?fields[notes]=title,status,author&page[number]=1&page[size]=20`: Sparse fieldsets with lazy `author` relationship linkage (no `authors` join or `included` block).
4. **`static_brotli`** — `GET /build/assets/app-bench.js` (`Accept-Encoding: br`): Precompressed ~32 KB JS bundle served as 1,128-byte `.br` from disk.
5. **`notes_create`** — `POST /api/notes`: CSRF check + JSON:API `application/vnd.api+json` deserialization/validation (`title`, `body`, `status`, `author` FK lookup) + SQLite `INSERT` + `201 Created` compound response.

## Reproduce Locally

```bash
./scripts/setup.sh
./scripts/bench.sh --duration 5 --warmup 2 --concurrency 32
```

Options supported by `./scripts/bench.sh`:
- `--duration SECONDS` (default: `5`)
- `--warmup SECONDS` (default: `2`)
- `--concurrency N` (default: `32`)
- `--targets crystal,node,python` (default: `crystal,node,python`)

## Latest Results (`results/latest.md`)

- **Machine:** Apple M5 (10 cores, 24.0 GB RAM, macOS 26.6.2)
- **Load Profile:** HTTP/1.1 keep-alive, `concurrency=32`, `warmup=2s`, `duration=5s` per scenario
- **Generated:** 2026-12-11T03:05:38Z

### Runtime & Startup Footprint

| Stack | Version | Cold Start (ms) | Post-Load RSS (MB) |
| --- | --- | ---: | ---: |
| **Crystal** | `Crystal 1.22.3 (2026-11-13)` | 294.7 ms | 26.2 MB |
| **Node.js** | `Node.js v26.8.1` | 262.7 ms | 130.5 MB |
| **Python FastAPI** | `Python 3.13.18` | 1465.3 ms | 59.0 MB |

### Throughput (Requests / Second — higher is better)

| Scenario | Crystal | Node.js | Python FastAPI | Crystal vs Node.js | Crystal vs Python FastAPI |
| --- | ---: | ---: | ---: | ---: | ---: |
| `healthz` (GET /healthz (Security + SQLite SELECT 1)) | **21,609 req/s** | **8,208 req/s** | **850 req/s** | 2.63x | 25.43x |
| `notes_compound` (GET /api/notes?include=author&page[size]=20) | **3,848 req/s** | **3,011 req/s** | **596 req/s** | 1.28x | 6.45x |
| `notes_sparse` (GET /api/notes?fields[notes]=title,status,author&page[size]=20) | **11,742 req/s** | **2,045 req/s** | **426 req/s** | 5.74x | 27.59x |
| `static_brotli` (GET /build/assets/app-bench.js (Brotli static)) | **8,311 req/s** | **1,712 req/s** | **582 req/s** | 4.86x | 14.29x |
| `notes_create` (POST /api/notes (JSON:API write + SQLite INSERT)) | **7,993 req/s** | **2,674 req/s** | **849 req/s** | 2.99x | 9.41x |

### Tail Latency p99 (Milliseconds — lower is better)

| Scenario | Crystal p50 / p99 | Node.js p50 / p99 | Python FastAPI p50 / p99 |
| --- | ---: | ---: | ---: |
| `healthz` | 0.818 ms / 8.133 ms | 1.577 ms / 58.553 ms | 22.421 ms / 198.715 ms |
| `notes_compound` | 7.007 ms / 35.59 ms | 8.071 ms / 101.757 ms | 45.916 ms / 196.344 ms |
| `notes_sparse` | 2.333 ms / 8.011 ms | 9.559 ms / 127.531 ms | 40.492 ms / 246.19 ms |
| `static_brotli` | 2.947 ms / 13.843 ms | 10.904 ms / 184.336 ms | 46.153 ms / 187.172 ms |
| `notes_create` | 3.458 ms / 9.817 ms | 4.053 ms / 142.949 ms | 24.889 ms / 156.654 ms |

**Total HTTP/verification errors across all runs:** 0

## Takeaways & Real Bottlenecks Fixed

1. **5/5 Scenario Sweep & Predictable Tail Latency:** Crystal leads every scenario (`1.28x`–`5.74x` over Node.js, `6.45x`–`27.59x` over Python FastAPI) while keeping p99 latencies between `8.0 ms` and `35.6 ms` and post-load RSS at `26.2 MB` (**5.0x lower than Node.js**, **2.3x lower than Python**).
2. **`static-assets` (`DiskStore`):** Caching `@real_root` once and checking `File.info?(..., follow_symlinks: false)` before resolving sidecars eliminated per-request `File::NotFoundError` exceptions and redundant `File.realpath` syscalls — lifting `static_brotli` from `2,737 req/s` (`68.082 ms` p99) to **`8,311 req/s`** (`13.843 ms` p99).
3. **`jsonapi-crystal` + `TCP_NODELAY`:** Buffering JSON:API responses to emit explicit `Content-Length` instead of chunked encoding, skipping redundant `Set` and pagination `URI::Params` allocations, streamlining `HTTPSecurity::CSP#build`, and setting `tcp_nodelay = true` on `TCPServer` boosted `notes_sparse` from `2,012 req/s` (`283.956 ms` p99) to **`11,742 req/s`** (`8.011 ms` p99) and `notes_create` from `6,051 req/s` to **`7,993 req/s`**.
