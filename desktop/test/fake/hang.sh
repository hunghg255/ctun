#!/bin/sh
# A stand-in for cloudflared that passes its prechecks, then never gets a
# quick tunnel from Cloudflare, as when its service is busy.
trap 'exit 0' INT TERM
log() { echo "$(date -u +%FT%TZ) $*" >&2; }
log "INF Requesting new quick Tunnel on trycloudflare.com..."
log "INF precheck component=\"Cloudflare API\" details=\"API is reachable\" status=pass target=api.cloudflare.com:443"
log "INF precheck complete hard_fail=false suggested_protocol=quic"
while :; do sleep 1; done
