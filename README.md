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
- **Generated:** 2026-12-11T03:34:47Z

### Runtime & Startup Footprint

| Stack | Version | Cold Start (ms) | Post-Load RSS (MB) |
| --- | --- | ---: | ---: |
| **Crystal** | `Crystal 1.22.3 (2026-11-13)` | 27.2 ms | 18.6 MB |
| **Node.js** | `Node.js v26.8.1` | 808.8 ms | 97.6 MB |
| **Python FastAPI** | `Python 3.13.18` | 1161.5 ms | 51.9 MB |

### Throughput (Requests / Second — higher is better)

| Scenario | Crystal | Node.js | Python FastAPI | Crystal vs Node.js | Crystal vs Python FastAPI |
| --- | ---: | ---: | ---: | ---: | ---: |
| `healthz` (GET /healthz (Security + SQLite SELECT 1)) | **45,395 req/s** | **3,480 req/s** | **1,048 req/s** | 13.04x | 43.32x |
| `notes_compound` (GET /api/notes?include=author&page[size]=20) | **6,442 req/s** | **937 req/s** | **433 req/s** | 6.87x | 14.89x |
| `notes_sparse` (GET /api/notes?fields[notes]=title,status,author&page[size]=20) | **4,383 req/s** | **1,474 req/s** | **631 req/s** | 2.97x | 6.95x |
| `static_brotli` (GET /build/assets/app-bench.js (Brotli static)) | **5,527 req/s** | **1,220 req/s** | **466 req/s** | 4.53x | 11.86x |
| `notes_create` (POST /api/notes (JSON:API write + SQLite INSERT)) | **2,042 req/s** | **2,266 req/s** | **693 req/s** | 0.9x | 2.95x |

### Tail Latency p99 (Milliseconds — lower is better)

| Scenario | Crystal p50 / p99 | Node.js p50 / p99 | Python FastAPI p50 / p99 |
| --- | ---: | ---: | ---: |
| `healthz` | 0.51 ms / 5.159 ms | 2.103 ms / 144.978 ms | 27.719 ms / 79.254 ms |
| `notes_compound` | 3.896 ms / 21.801 ms | 12.881 ms / 225.876 ms | 52.144 ms / 596.413 ms |
| `notes_sparse` | 3.556 ms / 113.35 ms | 9.25 ms / 134.622 ms | 45.522 ms / 181.877 ms |
| `static_brotli` | 2.79 ms / 70.329 ms | 8.312 ms / 176.096 ms | 47.132 ms / 319.352 ms |
| `notes_create` | 3.821 ms / 184.461 ms | 5.273 ms / 153.487 ms | 41.7 ms / 128.963 ms |

**Total HTTP/verification errors across all runs:** 0

## Takeaways & Real Bottlenecks Fixed

1. **Streaming Byte-Scan JSON + Value-Type `struct` Resources (`notes_compound`):** Adding [`JSONAPI::FastWriter`](https://github.com/spcbeck/jsonapi-crystal) (byte-slice scanning with compile-time key literals), smart `IO::Memory` buffer sizing, `IncludeTree::EMPTY` / pre-sized `IncludeCollector`, and stack/inline `struct` resources in `crystal/src/server.cr` cut in-process `JSONAPI.serialize` time from `58.36 µs` to `26.38 µs` (`2.21x` faster) and `Query + Links` from `7.14 µs` to `2.24 µs` (`3.19x` faster) — pushing live `notes_compound` to **`6,442 req/s`** (**`6.87x` Node.js**, **`14.89x` Python**) at **`18.6 MB` RSS**.
2. **`static-assets` (`DiskStore`):** Caching `@real_root` once and checking `File.info?(..., follow_symlinks: false)` before resolving sidecars eliminated per-request `File::NotFoundError` exceptions and redundant `File.realpath` syscalls.
3. **`jsonapi-crystal` + `TCP_NODELAY`:** Emitting explicit `Content-Length`, skipping `Set` allocations for small allowlists/fieldsets, streamlining `HTTPSecurity::CSP#build`, and setting `tcp_nodelay = true` on `TCPServer` reduced tail latency and boosted `healthz` (`45,395 req/s`) and `static_brotli` (`5,527 req/s`).
