FROM rust:1.93-alpine AS builder
RUN apk add --no-cache musl-dev
WORKDIR /app
COPY common/ .
RUN cargo build --release --jobs=8

FROM alpine:3.20
RUN apk add --no-cache ca-certificates
COPY --from=builder /app/target/release/rust-container-bench /app/rust-container-bench
EXPOSE 8080
CMD ["/app/rust-container-bench"]
