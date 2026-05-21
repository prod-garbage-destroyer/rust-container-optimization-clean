#!/bin/bash
set -euo pipefail

SLUG="rust-container-optimization"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE="$(cd "$SCRIPT_DIR/.." && pwd)"
IMPLS="$BASE/implementations"
ARTIFACTS="$BASE/artifacts"
TIMESTAMP="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
TARGETS=(glibc alpine distroless-jemalloc)
MEASURE_RUNS=5
WARMUP_SECONDS=5
MEASURE_SECONDS=15
CONCURRENCY=10
WORKLOAD_MODE="${WORKLOAD_MODE:-http-get}"
PORT="${PORT:-18080}"
RESULTS_URL="http://127.0.0.1:${PORT}/items"
HEALTH_URL="http://127.0.0.1:${PORT}/"

case "$WORKLOAD_MODE" in
  http-get)
    EXPERIMENT_TYPE="http-get"
    REQUEST_MIX="100% GET /items"
    ;;
  mixed-crud)
    EXPERIMENT_TYPE="mixed-crud"
    REQUEST_MIX="80% GET /items/{id}, 20% POST /items"
    ;;
  *)
    echo "Unsupported WORKLOAD_MODE: $WORKLOAD_MODE" >&2
    echo "Expected one of: http-get, mixed-crud" >&2
    exit 1
    ;;
esac

mkdir -p "$ARTIFACTS"

if [[ -n "${CONTAINER_RUNTIME:-}" ]]; then
  RUNTIME="$CONTAINER_RUNTIME"
elif command -v podman >/dev/null 2>&1; then
  RUNTIME="podman"
elif command -v docker >/dev/null 2>&1; then
  RUNTIME="docker"
else
  echo "No supported container runtime found. Set CONTAINER_RUNTIME to podman or docker." >&2
  exit 1
fi

export RUNTIME
export NO_COLOR=false

require_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "Missing required command: $1" >&2
    exit 1
  fi
}

require_cmd "$RUNTIME"
require_cmd curl
require_cmd python3
require_cmd oha

python3 - <<'PY' > "$ARTIFACTS/environment.json"
import json
import os
import platform
import subprocess
from datetime import datetime, timezone

runtime = os.environ["RUNTIME"]

def run(cmd):
    try:
        return subprocess.check_output(cmd, text=True, stderr=subprocess.DEVNULL).strip()
    except Exception:
        return "unknown"

env = {
    "os": platform.system(),
    "os_version": platform.release(),
    "cpu": run(["sysctl", "-n", "machdep.cpu.brand_string"]) or platform.machine(),
    "ram_gb": int(int(run(["sysctl", "-n", "hw.memsize"]) or "0") / 1073741824) if platform.system() == "Darwin" else None,
    "container_runtime": runtime,
    "container_runtime_version": run([runtime, "--version"]),
    "toolchains": [
        {"name": "rustc", "version": run(["rustc", "--version"])},
        {"name": "cargo", "version": run(["cargo", "--version"])},
    ],
    "benchmark_tool": "oha",
    "benchmark_tool_version": run(["oha", "--version"]),
    "timestamp": datetime.now(timezone.utc).isoformat(),
    "hostname": run(["hostname"]),
}
print(json.dumps(env, indent=2))
PY

run_container() {
  local image_tag="$1"
  local container_name="$2"
  "$RUNTIME" rm -f "$container_name" >/dev/null 2>&1 || true
  "$RUNTIME" run -d --name "$container_name" -p "${PORT}:8080" "$image_tag" >/dev/null
}

stop_container() {
  local container_name="$1"
  "$RUNTIME" stop "$container_name" >/dev/null 2>&1 || true
  "$RUNTIME" rm -f "$container_name" >/dev/null 2>&1 || true
}

wait_for_health() {
  python3 - "$HEALTH_URL" <<'PY'
import sys
import time
import urllib.request

url = sys.argv[1]
deadline = time.perf_counter() + 20.0
while time.perf_counter() < deadline:
    try:
        with urllib.request.urlopen(url, timeout=0.2) as response:
            if response.status == 200:
                raise SystemExit(0)
    except Exception:
        time.sleep(0.02)
raise SystemExit(1)
PY
}

parse_mem_mb() {
  python3 - "$1" <<'PY'
import re
import sys

raw = sys.argv[1].split("/", 1)[0].strip()
match = re.match(r"([0-9.]+)\s*([A-Za-z]+)", raw)
if not match:
    print("0")
    raise SystemExit(0)
value = float(match.group(1))
unit = match.group(2)
factor = {
    "B": 1 / (1024 * 1024),
    "KB": 1 / 1024,
    "KiB": 1 / 1024,
    "MB": 1,
    "MiB": 1,
    "GB": 1024,
    "GiB": 1024,
}.get(unit, 1)
print(round(value * factor, 3))
PY
}

seed_items() {
  local count="${1:-50}"
  python3 - "$RESULTS_URL" "$count" <<'PY'
import json
import sys
import urllib.request

base_url = sys.argv[1]
count = int(sys.argv[2])
for index in range(count):
    payload = json.dumps({
        "name": f"seed-{index}",
        "price": float(index + 1),
    }).encode()
    request = urllib.request.Request(
        base_url,
        data=payload,
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(request, timeout=2) as response:
        if response.status != 201:
            raise SystemExit(f"seed failed with status {response.status}")
PY
}

run_measurement() {
  local duration_seconds="${1:-$MEASURE_SECONDS}"
  local concurrency="${2:-$CONCURRENCY}"

  if [[ "$WORKLOAD_MODE" == "http-get" ]]; then
    oha -z "${duration_seconds}s" -c "$concurrency" --output-format json "$RESULTS_URL"
    return
  fi

  python3 - "$RESULTS_URL" "$duration_seconds" "$concurrency" <<'PY'
import json
import random
import statistics
import sys
import threading
import time
import urllib.error
import urllib.request

base_url = sys.argv[1]
duration_seconds = float(sys.argv[2])
concurrency = int(sys.argv[3])
deadline = time.perf_counter() + duration_seconds
latencies_ms = []
errors = 0
completed = 0
created_ids = []
seed_ids = []
lock = threading.Lock()

def post_item(index: int):
    payload = json.dumps({
        "name": f"bench-{index}",
        "price": round((index % 100) + 0.99, 2),
    }).encode()
    request = urllib.request.Request(
        base_url,
        data=payload,
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(request, timeout=2) as response:
        data = json.loads(response.read().decode())
        if response.status != 201:
            raise urllib.error.HTTPError(base_url, response.status, "bad status", response.headers, None)
        return data["id"]

def get_item(item_id: str):
    request = urllib.request.Request(f"{base_url}/{item_id}", method="GET")
    with urllib.request.urlopen(request, timeout=2) as response:
        if response.status != 200:
            raise urllib.error.HTTPError(base_url, response.status, "bad status", response.headers, None)
        response.read()

for seed_index in range(50):
    seed_ids.append(post_item(seed_index))

def worker(worker_id: int):
    global errors, completed
    local_rng = random.Random(worker_id + 42)
    local_created = []
    local_latencies = []
    local_completed = 0
    local_errors = 0

    while time.perf_counter() < deadline:
        start = time.perf_counter()
        try:
            if local_rng.random() < 0.2:
                created_id = post_item(local_rng.randint(1000, 10_000_000))
                local_created.append(created_id)
            else:
                with lock:
                    pool = created_ids + local_created + seed_ids
                get_item(local_rng.choice(pool))
            local_completed += 1
            local_latencies.append((time.perf_counter() - start) * 1000)
        except Exception:
            local_errors += 1
            local_latencies.append((time.perf_counter() - start) * 1000)

    with lock:
        created_ids.extend(local_created)
        latencies_ms.extend(local_latencies)
        completed += local_completed
        errors += local_errors

threads = [threading.Thread(target=worker, args=(i,)) for i in range(concurrency)]
start_time = time.perf_counter()
for thread in threads:
    thread.start()
for thread in threads:
    thread.join()
elapsed = max(time.perf_counter() - start_time, 0.001)

if latencies_ms:
    ordered = sorted(latencies_ms)
    def pct(value: float) -> float:
        idx = min(int((len(ordered) - 1) * value), len(ordered) - 1)
        return ordered[idx] / 1000.0
    average_seconds = statistics.mean(ordered) / 1000.0
    p50 = pct(0.50)
    p95 = pct(0.95)
    p99 = pct(0.99)
else:
    average_seconds = p50 = p95 = p99 = 0.0

success = max(completed - errors, 0)
success_rate = (success / completed) if completed else 0.0

report = {
    "summary": {
        "successRate": success_rate,
        "total": elapsed,
        "requestsPerSec": completed / elapsed if elapsed else 0.0,
        "average": average_seconds,
    },
    "latencyPercentiles": {
        "p50": p50,
        "p95": p95,
        "p99": p99,
    },
}
print(json.dumps(report))
PY
}

build_json='{"targets":[]}'

for target in "${TARGETS[@]}"; do
  dockerfile="$IMPLS/$target/Dockerfile"
  image_tag="rust-bench-$target"

  build_start_ns="$(date +%s%N)"
  set +e
  build_output="$("$RUNTIME" build -t "$image_tag" -f "$dockerfile" "$IMPLS" 2>&1)"
  build_exit=$?
  set -e
  build_end_ns="$(date +%s%N)"
  build_duration_ms="$(( (build_end_ns - build_start_ns) / 1000000 ))"

  image_size_bytes=0
  if [[ $build_exit -eq 0 ]]; then
    image_size_bytes="$("$RUNTIME" image inspect "$image_tag" --format '{{.Size}}' 2>/dev/null || echo 0)"
  fi

  container_id=""
  binary_size_bytes=0
  if [[ $build_exit -eq 0 ]]; then
    container_id="$("$RUNTIME" create "$image_tag" 2>/dev/null || true)"
    if [[ -n "$container_id" ]]; then
      temp_bin="/private/tmp/${image_tag}.bin"
      "$RUNTIME" cp "${container_id}:/app/rust-container-bench" "$temp_bin" >/dev/null 2>&1 || true
      if [[ -f "$temp_bin" ]]; then
        binary_size_bytes="$(wc -c < "$temp_bin" | tr -d ' ')"
        rm -f "$temp_bin"
      fi
      "$RUNTIME" rm "$container_id" >/dev/null 2>&1 || true
    fi
  fi

  build_json="$(python3 - "$build_json" "$target" "$build_exit" "$build_duration_ms" "$binary_size_bytes" "$image_size_bytes" "$dockerfile" "$build_output" <<'PY'
import json
import sys

payload = json.loads(sys.argv[1])
target = sys.argv[2]
exit_code = int(sys.argv[3])
duration_ms = int(sys.argv[4])
binary_size_bytes = int(float(sys.argv[5]))
image_size_bytes = int(float(sys.argv[6]))
dockerfile = sys.argv[7]
stdout_excerpt = "\n".join(sys.argv[8].splitlines()[-20:])

payload["targets"].append({
    "name": target,
    "build_command": f"{dockerfile}",
    "exit_code": exit_code,
    "duration_ms": duration_ms,
    "binary_size_bytes": binary_size_bytes,
    "image_size_bytes": image_size_bytes,
    "stdout_excerpt": stdout_excerpt,
    "errors": [] if exit_code == 0 else ["build failed"],
})
print(json.dumps(payload))
PY
)"
done

printf '%s\n' "$build_json" | python3 -m json.tool > "$ARTIFACTS/build-results.json"

python3 - "$ARTIFACTS/build-results.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1]))
failed = [target["name"] for target in data["targets"] if target["exit_code"] != 0]
if failed:
    raise SystemExit(f"Build failed for: {', '.join(failed)}")
PY

test_json='{"targets":[]}'

for target in "${TARGETS[@]}"; do
  image_tag="rust-bench-$target"
  container_name="bench-test-$target"
  run_container "$image_tag" "$container_name"
  wait_for_health

  set +e
  health_code="$(curl -s -o /dev/null -w '%{http_code}' "$HEALTH_URL")"
  create_response="$(curl -s -w '\n%{http_code}' -X POST "${RESULTS_URL}" -H 'Content-Type: application/json' -d '{"name":"test-item","price":42.5}')"
  list_code="$(curl -s -o /dev/null -w '%{http_code}' "${RESULTS_URL}")"
  set -e

  create_code="$(printf '%s\n' "$create_response" | tail -n 1)"
  item_id=""
  if [[ "$create_code" == "201" ]]; then
    item_id="$(printf '%s\n' "$create_response" | head -n 1 | python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["id"])' 2>/dev/null || true)"
  fi

  get_code="000"
  if [[ -n "$item_id" ]]; then
    get_code="$(curl -s -o /dev/null -w '%{http_code}' "${RESULTS_URL}/${item_id}")"
  fi
  not_found_code="$(curl -s -o /dev/null -w '%{http_code}' "${RESULTS_URL}/missing")"

  stop_container "$container_name"

  test_json="$(python3 - "$test_json" "$target" "$health_code" "$create_code" "$list_code" "$get_code" "$not_found_code" <<'PY'
import json
import sys

payload = json.loads(sys.argv[1])
target = sys.argv[2]
codes = {
    "health": sys.argv[3],
    "create": sys.argv[4],
    "list": sys.argv[5],
    "get": sys.argv[6],
    "not_found": sys.argv[7],
}
expected = {
    "health": "200",
    "create": "201",
    "list": "200",
    "get": "200",
    "not_found": "404",
}
failures = [f"{name}({actual})" for name, actual in codes.items() if actual != expected[name]]
payload["targets"].append({
    "name": target,
    "exit_code": 0 if not failures else 1,
    "total": len(expected),
    "passed": len(expected) - len(failures),
    "failed": len(failures),
    "failures": failures,
})
print(json.dumps(payload))
PY
)"
done

printf '%s\n' "$test_json" | python3 -m json.tool > "$ARTIFACTS/test-results.json"

python3 - "$ARTIFACTS/test-results.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1]))
failed = [target["name"] for target in data["targets"] if target["exit_code"] != 0]
if failed:
    raise SystemExit(f"Functional verification failed for: {', '.join(failed)}")
PY

benchmark_json="$(python3 - "$EXPERIMENT_TYPE" "$CONCURRENCY" "$MEASURE_SECONDS" "$REQUEST_MIX" "$MEASURE_RUNS" <<'PY'
import json
import sys

print(json.dumps({
    "experiment_type": sys.argv[1],
    "benchmark_tool": "oha+python" if sys.argv[1] == "mixed-crud" else "oha",
    "benchmark_tool_version": "",
    "measurement_runs": int(sys.argv[5]),
    "load_profile": {
        "concurrency": int(sys.argv[2]),
        "duration_seconds": int(sys.argv[3]),
        "request_mix": sys.argv[4],
    },
    "targets": [],
}))
PY
)"

for target in "${TARGETS[@]}"; do
  image_tag="rust-bench-$target"
  container_name="bench-measure-$target"

  start_ns="$(date +%s%N)"
  run_container "$image_tag" "$container_name"
  wait_for_health
  ready_ns="$(date +%s%N)"
  cold_start="$(python3 - "$start_ns" "$ready_ns" <<'PY'
import sys
start_ns = int(sys.argv[1])
ready_ns = int(sys.argv[2])
print(round((ready_ns - start_ns) / 1_000_000, 1))
PY
)"

  if [[ "$WORKLOAD_MODE" == "http-get" ]]; then
    oha -z "${WARMUP_SECONDS}s" -c 1 --output-format json "$RESULTS_URL" >/dev/null
  else
    seed_items 50
    run_measurement "$WARMUP_SECONDS" 1 >/dev/null
  fi

  mem_raw="$("$RUNTIME" stats --no-stream --format '{{.MemUsage}}' "$container_name" 2>/dev/null || echo '0MiB / 0MiB')"
  mem_rss_mb="$(parse_mem_mb "$mem_raw")"

  runs_json='[]'
  for run in $(seq 1 "$MEASURE_RUNS"); do
    run_output="$(run_measurement "$MEASURE_SECONDS" "$CONCURRENCY")"
    runs_json="$(python3 - "$runs_json" "$run" "$run_output" <<'PY'
import json
import sys

runs = json.loads(sys.argv[1])
run_number = int(sys.argv[2])
report = json.loads(sys.argv[3])
success = report.get("summary", {}).get("successRate", 1.0)
duration_seconds = report.get("summary", {}).get("total", 0)
rps = report["summary"]["requestsPerSec"]
requests = round(rps * duration_seconds)
errors = round(requests * (1 - success))
runs.append({
    "run": run_number,
    "duration_seconds": duration_seconds,
    "requests": requests,
    "rps": rps,
    "latency_avg_ms": report["summary"]["average"] * 1000,
    "latency_p50_ms": report["latencyPercentiles"]["p50"] * 1000,
    "latency_p95_ms": report["latencyPercentiles"]["p95"] * 1000,
    "latency_p99_ms": report["latencyPercentiles"]["p99"] * 1000,
    "errors": errors,
    "error_rate_pct": round((1 - success) * 100, 4),
})
print(json.dumps(runs))
PY
)"
  done

  stop_container "$container_name"

  benchmark_json="$(python3 - "$benchmark_json" "$target" "$cold_start" "$mem_rss_mb" "$runs_json" "$ARTIFACTS/build-results.json" <<'PY'
import json
import statistics
import sys

payload = json.loads(sys.argv[1])
target = sys.argv[2]
cold_start = float(sys.argv[3])
mem_rss_mb = float(sys.argv[4])
runs = json.loads(sys.argv[5])
build_results = json.load(open(sys.argv[6]))
build_target = next(item for item in build_results["targets"] if item["name"] == target)

def summarize(values):
    ordered = sorted(values)
    n = len(ordered)
    return {
        "mean": round(statistics.mean(ordered), 3),
        "median": round(statistics.median(ordered), 3),
        "p50": round(ordered[int((n - 1) * 0.50)], 3),
        "p95": round(ordered[int((n - 1) * 0.95)], 3),
        "p99": round(ordered[int((n - 1) * 0.99)], 3),
        "min": round(min(ordered), 3),
        "max": round(max(ordered), 3),
        "stddev": round(statistics.pstdev(ordered), 3),
    }

throughput = [run["rps"] for run in runs]
latency = [run["latency_avg_ms"] for run in runs]
error_rate = round(sum(run["error_rate_pct"] for run in runs) / len(runs), 4) if runs else 0.0

payload["targets"].append({
    "name": target,
    "cold_start_ms": cold_start,
    "memory_rss_mb": mem_rss_mb,
    "binary_size_bytes": build_target["binary_size_bytes"],
    "image_size_bytes": build_target["image_size_bytes"],
    "throughput": {**summarize(throughput), "run_values": throughput, "error_rate_pct": error_rate},
    "latency_avg_ms": {**summarize(latency), "run_values": latency, "error_rate_pct": error_rate},
    "raw_runs": runs,
})
print(json.dumps(payload))
PY
)"
done

benchmark_json="$(python3 - "$benchmark_json" "$(oha --version)" "$WORKLOAD_MODE" <<'PY'
import json
import sys

payload = json.loads(sys.argv[1])
payload["benchmark_tool_version"] = sys.argv[2] if sys.argv[3] == "http-get" else f"{sys.argv[2]} + embedded-python-mixed-runner"
print(json.dumps(payload))
PY
)"

printf '%s\n' "$benchmark_json" | python3 -m json.tool > "$ARTIFACTS/benchmark-results.json"

python3 - "$ARTIFACTS/build-results.json" "$ARTIFACTS/test-results.json" "$ARTIFACTS/benchmark-results.json" > "$BASE/benchmark-report.json" <<'PY'
import json
import sys

build_results = json.load(open(sys.argv[1]))
test_results = json.load(open(sys.argv[2]))
bench_results = json.load(open(sys.argv[3]))

summary = {
    "timestamp": __import__("datetime").datetime.utcnow().isoformat() + "Z",
    "runtime": json.load(open("{}".format(sys.argv[1].replace("build-results.json", "environment.json"))))["container_runtime"],
    "targets": {},
}

for target in bench_results["targets"]:
    summary["targets"][target["name"]] = {
        "image_size_mb": round(target["image_size_bytes"] / (1024 * 1024), 2),
        "binary_size_mb": round(target["binary_size_bytes"] / (1024 * 1024), 2),
        "throughput_req_s_mean": target["throughput"]["mean"],
        "latency_avg_ms_mean": target["latency_avg_ms"]["mean"],
        "cold_start_ms": target["cold_start_ms"],
        "memory_rss_mb": target["memory_rss_mb"],
    }

report = {
    "schema_version": "2.0.0",
    "meta": {
        "benchmark_id": "rust-container-optimization",
        "generated_timestamp": summary["timestamp"],
    },
    "environment": json.load(open(sys.argv[1].replace("build-results.json", "environment.json"))),
    "build_results": build_results,
    "test_results": test_results,
    "benchmarks": bench_results,
    "summary": summary,
}
print(json.dumps(report, indent=2))
PY

echo "Benchmark complete:"
python3 - "$ARTIFACTS/benchmark-results.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1]))
for target in data["targets"]:
    print(
        f"{target['name']}: "
        f"image={target['image_size_bytes'] / (1024 * 1024):.2f}MB "
        f"binary={target['binary_size_bytes'] / (1024 * 1024):.2f}MB "
        f"throughput={target['throughput']['mean']:.1f} req/s "
        f"latency={target['latency_avg_ms']['mean']:.3f} ms "
        f"cold_start={target['cold_start_ms']:.1f} ms "
        f"rss={target['memory_rss_mb']:.3f} MB"
    )
PY
