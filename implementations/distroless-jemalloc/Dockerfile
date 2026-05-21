FROM rust:1.93 AS builder
WORKDIR /app
COPY common/ .
RUN cargo build --release --features jemalloc --jobs=8

FROM gcr.io/distroless/cc-debian12
COPY --from=builder /app/target/release/rust-container-bench /app/rust-container-bench
EXPOSE 8080
CMD ["/app/rust-container-bench"]
