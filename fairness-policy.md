# Fairness Policy

## Same functionality
All three implementations use identical Rust source code — same endpoints, same Actix-web framework version, same in-memory storage, same JSON serialization (serde). The only difference is the container base image and, for the distroless-jemalloc target, the memory allocator.

## Same external dependencies
None. All implementations are self-contained with no external database or queue dependency.

## Same workload
Every implementation receives identical benchmark traffic for the selected harness mode. `http-get` measures steady-state `GET /items`. `mixed-crud` measures an 80% `GET /items/{id}` and 20% `POST /items` mix. Both modes use the same concurrency profile, duration, and warmup path across targets. Functional behavior for create/read paths is verified separately before measurement.

## Same hardware constraints
All containers run on the same Apple Silicon host via Podman. No CPU or memory limits are enforced on any container so each can use the full machine. All builds happen on the same machine with the same parallelism settings (`--jobs=8`).

## Same warmup rules
Every target receives a 5 second warmup against `GET /items` at concurrency 1 before measurement begins. Warmup data is not collected.

## Same retry policy
Retries are recorded in the report. Each target gets up to 2 retries per phase. If a phase fails after retries, it's recorded as a failure.

## Optimization policy
### Permitted (applied uniformly)
- Release builds with LTO
- Stripping symbols (`strip` or `--strip` in Dockerfile)

### Asymmetric optimizations (declared)
- **distroless-jemalloc** uses Jemalloc allocator via `#[global_allocator]` + `tikv-jemallocator` crate. This is the key experimental variable and the entire point of the comparison. The other targets use the default system allocator (glibc malloc / musl malloc). This asymmetry is intentional and documented.
- **distroless-jemalloc** uses `gcr.io/distroless/cc-debian12` as runtime base. This is a minimal image with no shell or package manager. The other targets use their respective default runtime bases (debian for glibc, alpine for alpine). This is the second experimental variable.
- **alpine** uses musl libc. glibc and distroless-jemalloc use glibc. This is inherent to the base image choice.

## Fairness verdict
The comparison is fair only if the published methodology matches the actual harness. For this project, that means reporting image size, binary size, cold start, memory RSS, and the exact benchmark mode that was run, instead of mixing conclusions from `http-get` and `mixed-crud`.
