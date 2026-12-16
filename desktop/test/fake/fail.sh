#!/bin/sh
# A stand-in for cloudflared that fails as a rate-limited quick tunnel does.
echo "2026-12-16T04:00:00Z INF Requesting new quick Tunnel on trycloudflare.com..." >&2
sleep 0.2
echo '2026-12-16T04:00:01Z ERR Failed to create new quick Tunnel error="429 Too Many Requests"' >&2
exit 1
