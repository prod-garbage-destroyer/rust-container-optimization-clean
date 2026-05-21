# Rust Container Optimization: Beyond Alpine

## Overview
Compared three Rust container image strategies for an Actix-web HTTP server:
- **glibc** (rust:latest → debian:bookworm-slim)
- **Alpine** (rust:alpine → alpine:3.20)
- **Distroless + Jemalloc** (rust:latest → gcr.io/distroless/cc-debian12 + tikv-jemallocator)

## Results

### Image Size (MB)
| Target | Size |
|--------|------|
| alpine | 12.0 MB |
| distroless-jemalloc | 36.7 MB |
| glibc | 107.3 MB |

### GET Throughput (req/s)
| Target | Throughput |
|--------|-----------|
| distroless-jemalloc | 34445.4 req/s |
| alpine | 34261.1 req/s |
| glibc | 32957.1 req/s |

### Avg Latency (ms)
| Target | Latency |
|--------|---------|
| distroless-jemalloc | 0.290 ms |
| alpine | 0.291 ms |
| glibc | 0.302 ms |

### Cold Start (ms)
| Target | Cold Start |
|--------|------------|
| alpine | 241.3 ms |
| distroless-jemalloc | 257.9 ms |
| glibc | 664.7 ms |

### Memory (MB RSS)
| Target | Memory |
|--------|--------|
| alpine | 1.1 MB |
| glibc | 2.5 MB |
| distroless-jemalloc | 4.3 MB |

## Verdict
There is no single universal winner. Alpine is the strongest default tradeoff in this run: it is the smallest image by a wide margin, has the fastest cold start, the lowest RSS, and gives up only about 0.5% steady-state throughput to distroless-jemalloc. Distroless + Jemalloc posts the best steady-state GET throughput, but it is materially heavier than Alpine and uses the most memory. Standard glibc is clearly the weakest baseline here because its image is far larger while also trailing on throughput and cold start.

## Caveats
- Benchmarks were run on Apple Silicon (M-series). Results may differ on x86_64.
- The measured workload is steady-state `GET /items`, not a mixed read/write profile.
- Jemalloc benefits are workload-dependent. In this run it improved throughput slightly, but not memory usage.
- Distroless images lack a shell, making debugging harder in production.
- Only 5 measurement runs per target. More runs would improve statistical confidence.
