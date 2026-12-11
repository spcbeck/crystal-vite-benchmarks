# crystal-vite-starter Stack Benchmark Results

- **Machine:** Apple M5 (10 cores, 24.0 GB RAM, macOS 26.6.2)
- **Load Profile:** HTTP/1.1 keep-alive, `concurrency=32`, `warmup=2s`, `duration=5s` per scenario
- **Generated:** 2026-12-11T03:05:38Z

## Runtime & Startup Footprint

| Stack | Version | Cold Start (ms) | Post-Load RSS (MB) |
| --- | --- | ---: | ---: |
| **Crystal** | `Crystal 1.22.3 (2026-11-13)` | 294.7 ms | 26.2 MB |
| **Node.js** | `Node.js v26.8.1` | 262.7 ms | 130.5 MB |
| **Python FastAPI** | `Python 3.13.18` | 1465.3 ms | 59.0 MB |

## Throughput (Requests / Second — higher is better)

| Scenario | Crystal | Node.js | Python FastAPI | Crystal vs Node.js | Crystal vs Python FastAPI |
| --- | ---: | ---: | ---: | ---: | ---: |
| `healthz` (GET /healthz (Security + SQLite SELECT 1)) | **21,609 req/s** | **8,208 req/s** | **850 req/s** | 2.63x | 25.43x |
| `notes_compound` (GET /api/notes?include=author&page[size]=20) | **3,848 req/s** | **3,011 req/s** | **596 req/s** | 1.28x | 6.45x |
| `notes_sparse` (GET /api/notes?fields[notes]=title,status,author&page[size]=20) | **11,742 req/s** | **2,045 req/s** | **426 req/s** | 5.74x | 27.59x |
| `static_brotli` (GET /build/assets/app-bench.js (Brotli static)) | **8,311 req/s** | **1,712 req/s** | **582 req/s** | 4.86x | 14.29x |
| `notes_create` (POST /api/notes (JSON:API write + SQLite INSERT)) | **7,993 req/s** | **2,674 req/s** | **849 req/s** | 2.99x | 9.41x |

## Tail Latency p99 (Milliseconds — lower is better)

| Scenario | Crystal p50 / p99 | Node.js p50 / p99 | Python FastAPI p50 / p99 |
| --- | ---: | ---: | ---: |
| `healthz` | 0.818 ms / 8.133 ms | 1.577 ms / 58.553 ms | 22.421 ms / 198.715 ms |
| `notes_compound` | 7.007 ms / 35.59 ms | 8.071 ms / 101.757 ms | 45.916 ms / 196.344 ms |
| `notes_sparse` | 2.333 ms / 8.011 ms | 9.559 ms / 127.531 ms | 40.492 ms / 246.19 ms |
| `static_brotli` | 2.947 ms / 13.843 ms | 10.904 ms / 184.336 ms | 46.153 ms / 187.172 ms |
| `notes_create` | 3.458 ms / 9.817 ms | 4.053 ms / 142.949 ms | 24.889 ms / 156.654 ms |

**Total HTTP/verification errors across all runs:** 0
