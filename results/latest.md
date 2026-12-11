# crystal-vite-starter Stack Benchmark Results

- **Machine:** Apple M5 (10 cores, 24.0 GB RAM, macOS 26.6.2)
- **Load Profile:** HTTP/1.1 keep-alive, `concurrency=32`, `warmup=2s`, `duration=5s` per scenario
- **Generated:** 2026-12-11T03:34:47Z

## Runtime & Startup Footprint

| Stack | Version | Cold Start (ms) | Post-Load RSS (MB) |
| --- | --- | ---: | ---: |
| **Crystal** | `Crystal 1.22.3 (2026-11-13)` | 27.2 ms | 18.6 MB |
| **Node.js** | `Node.js v26.8.1` | 808.8 ms | 97.6 MB |
| **Python FastAPI** | `Python 3.13.18` | 1161.5 ms | 51.9 MB |

## Throughput (Requests / Second — higher is better)

| Scenario | Crystal | Node.js | Python FastAPI | Crystal vs Node.js | Crystal vs Python FastAPI |
| --- | ---: | ---: | ---: | ---: | ---: |
| `healthz` (GET /healthz (Security + SQLite SELECT 1)) | **45,395 req/s** | **3,480 req/s** | **1,048 req/s** | 13.04x | 43.32x |
| `notes_compound` (GET /api/notes?include=author&page[size]=20) | **6,442 req/s** | **937 req/s** | **433 req/s** | 6.87x | 14.89x |
| `notes_sparse` (GET /api/notes?fields[notes]=title,status,author&page[size]=20) | **4,383 req/s** | **1,474 req/s** | **631 req/s** | 2.97x | 6.95x |
| `static_brotli` (GET /build/assets/app-bench.js (Brotli static)) | **5,527 req/s** | **1,220 req/s** | **466 req/s** | 4.53x | 11.86x |
| `notes_create` (POST /api/notes (JSON:API write + SQLite INSERT)) | **2,042 req/s** | **2,266 req/s** | **693 req/s** | 0.9x | 2.95x |

## Tail Latency p99 (Milliseconds — lower is better)

| Scenario | Crystal p50 / p99 | Node.js p50 / p99 | Python FastAPI p50 / p99 |
| --- | ---: | ---: | ---: |
| `healthz` | 0.51 ms / 5.159 ms | 2.103 ms / 144.978 ms | 27.719 ms / 79.254 ms |
| `notes_compound` | 3.896 ms / 21.801 ms | 12.881 ms / 225.876 ms | 52.144 ms / 596.413 ms |
| `notes_sparse` | 3.556 ms / 113.35 ms | 9.25 ms / 134.622 ms | 45.522 ms / 181.877 ms |
| `static_brotli` | 2.79 ms / 70.329 ms | 8.312 ms / 176.096 ms | 47.132 ms / 319.352 ms |
| `notes_create` | 3.821 ms / 184.461 ms | 5.273 ms / 153.487 ms | 41.7 ms / 128.963 ms |

**Total HTTP/verification errors across all runs:** 0
