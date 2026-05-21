FROM rust:1.93 AS builder
WORKDIR /app
COPY common/ .
RUN cargo build --release --jobs=8

FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates && rm -rf /var/lib/apt/lists/*
COPY --from=builder /app/target/release/rust-container-bench /app/rust-container-bench
EXPOSE 8080
CMD ["/app/rust-container-bench"]
