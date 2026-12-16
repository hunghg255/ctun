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
trap 'rm -rf "$work"' EXIT

# A cache holding the fake as cloudflared.<version>.
cache() {
  mkdir -p "$work/$1"
  cp "$here/fake/$2" "$work/$1/cloudflared.$version"
  chmod +x "$work/$1/cloudflared.$version"
  echo "$work/$1"
}

run() {
  name=$1 dir=$2
  shift 2
  echo "== $name"
  CTUN_CACHE_DIR=$dir "$app" "$@" --myzig-snapshot="$work/$name.png"
}

online=$(cache online online.sh)
fail=$(cache fail fail.sh)

run online "$online" 8080 --myzig-script="live:2;visible:Online;visible:Connected · sin01 · 198.41.200.13;visible:Forwarding to http://localhost:8080;visible:Copy"
run stop "$online" 8080 --myzig-script="live:2;click:Stop;live:1.5;visible:Idle;visible:Start"
run failed "$fail" 8080 --myzig-script="live:1.5;visible:Error;visible:The tunnel stopped"
run consent "$work/empty" --myzig-script="click:Start;visible:Accept and install"
run invalid "$work/empty" 70000 --myzig-script="visible:Error"

# No download yet, but cloudflared on the PATH (Homebrew, a package).
mkdir -p "$work/bin"
cp "$here/fake/online.sh" "$work/bin/cloudflared"
chmod +x "$work/bin/cloudflared"
PATH="$work/bin:$PATH" run path "$work/empty2" 8080 --myzig-script="live:2;visible:Online;visible:Using $work/bin/cloudflared"

# cloudflared must not outlive the app.
sleep 0.5
if pgrep -f "$work/online/cloudflared" >/dev/null || pgrep -f "$work/bin/cloudflared" >/dev/null; then
  echo "cloudflared is still running" >&2
  exit 1
fi
echo "e2e: ok"
