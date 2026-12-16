#!/bin/sh
# Runs the app headless against a fake cloudflared, through myzig's
# snapshot flags, and checks what the window shows. Linux and macOS.
#
#   zig build && test/e2e.sh [path/to/ctun]
set -eu

here=$(cd "$(dirname "$0")" && pwd)
app=${1:-"$here/../zig-out/bin/ctun"}
version=$(sed -n 's/^pub const version = "\(.*\)";/\1/p' "$here/../src/cloudflared.zig")
work=$(mktemp -d)
# Snapshots go to E2E_OUT when set (CI uploads them), else are thrown away.
out=${E2E_OUT:-"$work/out"}
mkdir -p "$out"
trap 'rm -rf "$work"' EXIT

# A cache holding the fake as cloudflared.<version>.
cache() {
  mkdir -p "$work/$1"
  cp "$here/fake/$2" "$work/$1/cloudflared.$version"
  chmod +x "$work/$1/cloudflared.$version"
  echo "$work/$1"
}

# run NAME CACHE_DIR SCRIPT [ARGS...]: the app's script, then a snapshot.
# When a step of the script fails, the app runs again with the script's
# waits and clicks alone, for a snapshot of what it showed instead.
run() {
  name=$1 dir=$2 script=$3
  shift 3
  echo "== $name"
  if ! CTUN_CACHE_DIR=$dir "$app" "$@" --myzig-snapshot="$out/$name.png" --myzig-script="$script"; then
    steps=$(printf '%s' "$script" | tr ';' '\n' | grep -v '^visible:' | paste -sd ';' -)
    CTUN_CACHE_DIR=$dir "$app" "$@" --myzig-snapshot="$out/$name-failed.png" --myzig-script="$steps" || true
    echo "e2e: $name failed; what the window showed: $out/$name-failed.png" >&2
    # Which of the texts were there, for logs without the snapshot.
    printf '%s' "$script" | tr ';' '\n' | grep '^visible:' | while IFS= read -r v; do
      if CTUN_CACHE_DIR=$dir "$app" "$@" --myzig-snapshot="$work/probe.png" --myzig-script="$steps;$v" >/dev/null 2>&1; then
        echo "  shown:   ${v#visible:}" >&2
      else
        echo "  missing: ${v#visible:}" >&2
      fi
    done
    exit 1
  fi
}

online=$(cache online online.sh)
fail=$(cache fail fail.sh)
hang=$(cache hang hang.sh)

# Every name resolves but "notyet-…", over a local DNS-over-HTTPS stand-in.
port=$((20000 + $$ % 20000))
python3 "$here/doh.py" "$port" &
doh=$!
trap 'kill $doh 2>/dev/null; rm -rf "$work"' EXIT
export CTUN_DOH_URL="http://127.0.0.1:$port/dns-query"
sleep 1

# A new executable can take macOS a few seconds to vet before it first runs.
run online "$online" "live:6;visible:Online;visible:1 online;visible:Connected · sin01 · 198.41.200.13;visible:http://localhost:8080;visible:Open in browser" 8080
run several "$online" "live:6;visible:3 online;visible:http://localhost:5173;visible:http://localhost:3000" 8080 5173 3000
(export FAKE_TUNNEL_WORDS=notyet-otter-lamp; run dns "$online" "live:6;visible:Connecting;visible:Waiting for the URL's DNS…" 8080)
run stop "$online" "live:6;click:Stop;live:1.5;visible:Stopped;visible:Restart;visible:Idle" 8080
(export CTUN_START_TIMEOUT_MS=2000; run timeout "$hang" "live:4;visible:Error;visible:Restart" 8080)
run failed "$fail" "live:3;visible:Error;visible:The tunnel stopped" 8080
run consent "$work/empty" "click:Start;visible:Accept and install"
run invalid "$work/empty" "click:3000, localhost:5173 or http://…;type:70000;click:Start;visible:Enter a port between 1 and 65535."

# No download yet, but cloudflared on the PATH (Homebrew, a package).
mkdir -p "$work/bin"
cp "$here/fake/online.sh" "$work/bin/cloudflared"
chmod +x "$work/bin/cloudflared"
# Exported in a subshell: macOS's sh does not pass `VAR=x function` on to
# the commands the function runs.
(
  export PATH="$work/bin:$PATH"
  run path "$work/empty2" "live:8;visible:Online;visible:Using $work/bin/cloudflared" 8080
)

# cloudflared must not outlive the app.
sleep 0.5
if pgrep -f "$work/online/cloudflared" >/dev/null || pgrep -f "$work/bin/cloudflared" >/dev/null || pgrep -f "$work/hang/cloudflared" >/dev/null; then
  echo "cloudflared is still running" >&2
  exit 1
fi
echo "e2e: ok"
