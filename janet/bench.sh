#!/usr/bin/env bash
# Benchmark: zig vs janet implementations.
# Usage: ./bench.sh   (run from the janet/ directory)
set -u
cd "$(dirname "$0")"
ROOT=$(cd .. && pwd)
ZIG_BIN="$ROOT/zig-out/bin"
HIST_FILE=/tmp/bench-history.txt
PYTHON=${PYTHON:-python3}

if [ ! -f "$HIST_FILE" ]; then
  echo "generating synthetic history at $HIST_FILE" >&2
  python3 - <<'PY'
import random
random.seed(42)
cmds = ["git status", "git commit -m 'update' -m 'more'", "cargo build --release",
        "ls -la /usr/local/bin", "docker compose up -d", "kubectl get pods -n default",
        "grep -rn 'pattern' src/", "python manage.py runserver", "make -j8",
        "ssh deploy@example.com", "curl -X POST https://api.example.com/v1/widgets",
        "nvim lua/plugins.lua", "nix flake update", "systemctl restart nginx"]
with open('/tmp/bench-history.txt', 'w') as f:
    for i in range(30000):
        f.write(f": {1700000000+i}:0;{random.choice(cmds)}\n")
PY
fi

have_zig=1
[ -x "$ZIG_BIN/zsh-hist" ] || { echo "zig binaries not found in $ZIG_BIN (run: zig build -Doptimize=ReleaseSafe)" >&2; have_zig=0; }

bench() { # name, iterations, cmd...
  local name=$1 iters=$2; shift 2
  local start end
  start=$(date +%s.%N)
  for ((i=0; i<iters; i++)); do "$@" >/dev/null; done
  end=$(date +%s.%N)
  awk -v n="$iters" -v s="$start" -v e="$end" -v name="$name" \
    'BEGIN { printf "%-40s %8.3f ms/run\n", name, (e-s)/n*1000 }'
}

echo "=== zsh-hist: dry-run scan of 30000-entry history ==="
[ $have_zig -eq 1 ] && bench "zig  zsh-hist (fixed string 'git')" 5 "$ZIG_BIN/zsh-hist" --file "$HIST_FILE" -F git
bench "janet zsh-hist (fixed string 'git')" 5 ./zsh-hist.janet --file "$HIST_FILE" -F git

echo
echo "=== zsh-hist: regex scan (case-insensitive 'kube.*pods') ==="
[ $have_zig -eq 1 ] && bench "zig  zsh-hist (-i 'kube.*pods')" 5 "$ZIG_BIN/zsh-hist" --file "$HIST_FILE" -i 'kube.*pods'
bench "janet zsh-hist (-i 'kube.*pods')" 5 ./zsh-hist.janet --file "$HIST_FILE" -i 'kube.*pods'

echo
echo "=== zsh-nix-env: process startup + render ==="
export IN_NIX_SHELL=impure
export NIX_GCROOT=/nix/store/91p88x63-zigutils-env
export name=zigutils-env
export buildInputs=
[ $have_zig -eq 1 ] && bench "zig  zsh-nix-env" 200 "$ZIG_BIN/zsh-nix-env"
bench "janet zsh-nix-env" 200 ./zsh-nix-env.janet
unset IN_NIX_SHELL NIX_GCROOT name buildInputs

echo
echo "=== gitclone --help-equivalent (arg parse + exit) ==="
[ $have_zig -eq 1 ] && bench "zig  gitclone (no args)" 200 "$ZIG_BIN/gitclone" || true
bench "janet gitclone (no args)" 200 ./gitclone.janet || true

echo
echo "=== tmphttp: sequential keep-alive requests (python client) ==="
bench_http() {
  local port=$1 label=$2 pid
  return 0
}
run_http_bench() {
  local label=$1; shift
  local port=$((20000 + RANDOM % 20000))
  "$@" --no-tui -p $port & local pid=$!
  # wait for the port to accept connections
  for _ in $(seq 1 50); do
    if (echo > /dev/tcp/127.0.0.1/$port) 2>/dev/null; then break; fi
    sleep 0.05
  done
  $PYTHON - "$port" <<'PY'
import http.client, sys, time
port = int(sys.argv[1])
conn = http.client.HTTPConnection('127.0.0.1', port)
N = 300
# warmup
for _ in range(10):
    conn.request('GET', '/')
    conn.getresponse().read()
start = time.time()
for _ in range(N):
    conn.request('GET', '/')
    r = conn.getresponse()
    r.read()
elapsed = time.time() - start
conn.close()
print(f"    {N} requests in {elapsed:.3f}s -> {N/elapsed:.1f} req/s")
PY
  kill -INT $pid 2>/dev/null
  wait $pid 2>/dev/null
}
[ $have_zig -eq 1 ] && echo "zig  tmphttp:" && run_http_bench zig "$ZIG_BIN/tmphttp"
echo "janet tmphttp:" && run_http_bench janet ./tmphttp.janet

echo
echo "=== lines of code (excluding blanks/comments-only lines where easy) ==="
zig_src=$(grep -cve '^\s*$' ../src/*.zig | awk -F: '{s+=$2} END {print s}')
janet_src=$(grep -cve '^\s*$' ./*.janet | awk -F: '{s+=$2} END {print s}')
echo "zig sources (incl. tests):   $zig_src"
echo "janet sources (incl. tests): $janet_src"
zig_main=$(grep -cve '^\s*$' ../src/gitclone.zig ../src/zsh-nix-env.zig ../src/zsh-hist.zig ../src/tmphttp.zig ../src/regex.zig | awk -F: '{s+=$2} END {print s}')
janet_main=$(grep -cve '^\s*$' ./gitclone.janet ./zsh-nix-env.janet ./zsh-hist.janet ./tmphttp.janet ./regex.janet | awk -F: '{s+=$2} END {print s}')
echo "zig non-test sources:        $zig_main"
echo "janet non-test sources:      $janet_main"
