# crystal-vite-benchmarks

Reproducible, apples-to-apples real-world API throughput benchmarks comparing the [`crystal-vite-starter`](https://github.com/spcbeck/crystal-vite-starter) stack (`jsonapi-crystal v0.3.0` + `http-security` + `static-assets` + zero-ORM SQLite) against equivalent single-process **Node.js** (`node:http` + `node:sqlite`) and **Python** (FastAPI + Uvicorn with `uvloop` and `httptools` + `sqlite3`) servers.

## Benchmark Targets

| Target | Entrypoint | Stack Details |
| --- | --- | --- |
| **Crystal** | [`crystal/src/server.cr`](crystal/src/server.cr) | Compiled with `--release --no-debug`, `http-security ~> 0.1.1`, `static-assets ~> 0.1.2`, `jsonapi ~> 0.3.2` (`FastWriter` + single-pass `attributes_as`), value-type `struct` resources, `Mutex`-guarded startup-prepared `DB::Statement`s (`crystal-sqlite3 ~> 0.24.0`) |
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
- **Generated:** 2026-12-11T04:13:22Z

### Runtime & Startup Footprint

| Stack | Version | Cold Start (ms) | Post-Load RSS (MB) |
| --- | --- | ---: | ---: |
| **Crystal** | `Crystal 1.22.3 (2026-11-13)` | 265.2 ms | 26.3 MB |
| **Node.js** | `Node.js v26.8.1` | 221.4 ms | 130.7 MB |
| **Python FastAPI** | `Python 3.13.18` | 940.0 ms | 59.1 MB |

### Throughput (Requests / Second — higher is better)

| Scenario | Crystal | Node.js | Python FastAPI | Crystal vs Node.js | Crystal vs Python FastAPI |
| --- | ---: | ---: | ---: | ---: | ---: |
| `healthz` (GET /healthz (Security + SQLite SELECT 1)) | **57,517 req/s** | **17,476 req/s** | **1,804 req/s** | 3.29x | 31.89x |
| `notes_compound` (GET /api/notes?include=author&page[size]=20) | **6,101 req/s** | **3,753 req/s** | **977 req/s** | 1.63x | 6.25x |
| `notes_sparse` (GET /api/notes?fields[notes]=title,status,author&page[size]=20) | **9,426 req/s** | **3,773 req/s** | **657 req/s** | 2.5x | 14.35x |
| `static_brotli` (GET /build/assets/app-bench.js (Brotli static)) | **8,797 req/s** | **4,663 req/s** | **2,057 req/s** | 1.89x | 4.28x |
| `notes_create` (POST /api/notes (JSON:API write + SQLite INSERT)) | **7,811 req/s** | **5,071 req/s** | **938 req/s** | 1.54x | 8.32x |

### Tail Latency p99 (Milliseconds — lower is better)

| Scenario | Crystal p50 / p99 | Node.js p50 / p99 | Python FastAPI p50 / p99 |
| --- | ---: | ---: | ---: |
| `healthz` | 0.451 ms / 1.854 ms | 1.529 ms / 5.512 ms | 17.703 ms / 33.845 ms |
| `notes_compound` | 4.575 ms / 13.786 ms | 8.054 ms / 18.343 ms | 30.42 ms / 83.125 ms |
| `notes_sparse` | 3.034 ms / 6.746 ms | 7.351 ms / 22.517 ms | 37.731 ms / 272.716 ms |
| `static_brotli` | 3.034 ms / 8.555 ms | 6.143 ms / 15.194 ms | 11.824 ms / 45.427 ms |
| `notes_create` | 3.586 ms / 10.337 ms | 5.688 ms / 14.691 ms | 30.873 ms / 108.445 ms |

**Total HTTP/verification errors across all runs:** 0

## Takeaways & Real Bottlenecks Fixed

1. **5/5 Sweep on Both Throughput and p99 Tail Latency:** Crystal leads every scenario (`1.54x`–`3.29x` over Node.js, `4.28x`–`31.89x` over Python FastAPI) and holds the lowest `p99` across all 5 endpoints (`1.854 ms`–`13.786 ms`) at `26.3 MB` RSS (**5.0x lower than Node.js**, **2.2x lower than Python**).
2. **Symmetric Startup-Prepared SQLite Statements:** `Bench::SQLiteBenchStore` guards a dedicated checked-out `DB::Connection` and 6 startup-prepared `DB::Statement`s with a `Mutex`, matching `node:sqlite`'s `DatabaseSync#prepare(...)` pattern cleanly without fiber re-entrancy hazards — lifting `healthz` to **`57,517 req/s`** (`1.854 ms` p99) and `notes_create` to **`7,811 req/s`** (`10.337 ms` p99, `1.54x` faster than Node.js).
3. **`JSONAPI::FastWriter` + Value-Type `struct` Resources (`jsonapi-crystal v0.3.2`):** Byte-slice scanning, compile-time attribute/relationship key literals, `IncludeTree::EMPTY` / pre-sized `IncludeCollector`, smart `IO::Memory` buffer sizing, and value-type `struct` resources lift `notes_compound` to **`6,101 req/s`** (`1.63x` Node.js, `6.25x` Python).
4. **`static-assets v0.1.2` + `http-security v0.1.1` + `TCP_NODELAY`:** Caching `@real_root` and avoiding per-request `File::NotFoundError` exceptions in `DiskStore`, streaming `CSP#build` without intermediate arrays, and enabling `tcp_nodelay = true` on `TCPServer` drive **`8,797 req/s`** on `static_brotli` and **`9,426 req/s`** on `notes_sparse`.
