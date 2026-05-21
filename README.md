# Rust Container Optimization: Beyond Alpine

**glibc vs Alpine vs Distroless + Jemalloc**

Benchmark comparing three Rust container image strategies for an Actix-web HTTP server. Full experiment output with build metrics, benchmark artifacts, memory profiles, and visual datasets.

## Quick Results

| Metric | glibc | Alpine | Distroless+Jemalloc |
|--------|-------|--------|---------------------|
| Image Size | 107.25 MB | 12.04 MB | 36.74 MB |
| Binary Size | 2.57 MB | 2.50 MB | 2.82 MB |
| GET Throughput | 32,957 req/s | 34,261 req/s | 34,445 req/s |
| Avg Latency | 0.302 ms | 0.291 ms | 0.290 ms |
| Cold Start | 664.7 ms | 241.3 ms | 257.9 ms |
| Memory RSS | 2.52 MB | 1.09 MB | 4.33 MB |

## Structure

```
├── spec.yaml           # Experiment specification
├── fairness-policy.md  # Fairness declaration
├── benchmark-report.json  # Full canonical report
├── implementations/    # Dockerfiles + shared Rust source
│   ├── common/         # Shared Actix-web application
│   ├── glibc/Dockerfile
│   ├── alpine/Dockerfile
│   └── distroless-jemalloc/Dockerfile
├── artifacts/          # All structured outputs
│   ├── build-results.json
│   ├── test-results.json
│   ├── benchmark-results.json
│   ├── charts-data.json
│   ├── code-snippets.json
│   ├── terminal-highlights.json
│   ├── verdict.json
│   └── summary.md
└── visual-datasets/    # Chart-ready data files
    ├── ranking.json
    ├── scaling.json
    ├── distribution.json
    ├── tradeoff.json
    ├── heatmap.json
    ├── methodology.json
    ├── environment.json
    └── matrix.json
```

## Reproduce

```bash
# Requirements: podman or docker, curl, python3, oha
# Default: steady-state GET benchmark
bash artifacts/benchmark-runner.sh

# Mixed CRUD mode: 80% GET /items/{id}, 20% POST /items
WORKLOAD_MODE=mixed-crud PORT=18082 bash artifacts/benchmark-runner.sh
```
