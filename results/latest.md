# crystal-vite-starter Stack Benchmark Results

- **Machine:** Apple M5 (10 cores, 24.0 GB RAM, macOS 26.6.2)
- **Load Profile:** HTTP/1.1 keep-alive, `concurrency=32`, `warmup=2s`, `duration=5s` per scenario
- **Generated:** 2026-12-11T04:13:22Z

## Runtime & Startup Footprint

| Stack | Version | Cold Start (ms) | Post-Load RSS (MB) |
| --- | --- | ---: | ---: |
| **Crystal** | `Crystal 1.22.3 (2026-11-13)` | 265.2 ms | 26.3 MB |
| **Node.js** | `Node.js v26.8.1` | 221.4 ms | 130.7 MB |
| **Python FastAPI** | `Python 3.13.18` | 940.0 ms | 59.1 MB |

## Throughput (Requests / Second — higher is better)

| Scenario | Crystal | Node.js | Python FastAPI | Crystal vs Node.js | Crystal vs Python FastAPI |
| --- | ---: | ---: | ---: | ---: | ---: |
| `healthz` (GET /healthz (Security + SQLite SELECT 1)) | **57,517 req/s** | **17,476 req/s** | **1,804 req/s** | 3.29x | 31.89x |
| `notes_compound` (GET /api/notes?include=author&page[size]=20) | **6,101 req/s** | **3,753 req/s** | **977 req/s** | 1.63x | 6.25x |
| `notes_sparse` (GET /api/notes?fields[notes]=title,status,author&page[size]=20) | **9,426 req/s** | **3,773 req/s** | **657 req/s** | 2.5x | 14.35x |
| `static_brotli` (GET /build/assets/app-bench.js (Brotli static)) | **8,797 req/s** | **4,663 req/s** | **2,057 req/s** | 1.89x | 4.28x |
| `notes_create` (POST /api/notes (JSON:API write + SQLite INSERT)) | **7,811 req/s** | **5,071 req/s** | **938 req/s** | 1.54x | 8.32x |

## Tail Latency p99 (Milliseconds — lower is better)

| Scenario | Crystal p50 / p99 | Node.js p50 / p99 | Python FastAPI p50 / p99 |
| --- | ---: | ---: | ---: |
| `healthz` | 0.451 ms / 1.854 ms | 1.529 ms / 5.512 ms | 17.703 ms / 33.845 ms |
| `notes_compound` | 4.575 ms / 13.786 ms | 8.054 ms / 18.343 ms | 30.42 ms / 83.125 ms |
| `notes_sparse` | 3.034 ms / 6.746 ms | 7.351 ms / 22.517 ms | 37.731 ms / 272.716 ms |
| `static_brotli` | 3.034 ms / 8.555 ms | 6.143 ms / 15.194 ms | 11.824 ms / 45.427 ms |
| `notes_create` | 3.586 ms / 10.337 ms | 5.688 ms / 14.691 ms | 30.873 ms / 108.445 ms |

**Total HTTP/verification errors across all runs:** 0
