#!/bin/sh
# A stand-in for cloudflared: logs as it does, to stderr, and waits.
[ "${1:-}" = "--version" ] && { echo "cloudflared version 2026.12.0 (fake)"; exit 0; }
trap 'echo "$(date -u +%FT%TZ) INF Initiating graceful shutdown due to signal interrupt ..." >&2; exit 0' INT TERM
log() { echo "$(date -u +%FT%TZ) $*" >&2; }
log "INF Thank you for trying Cloudflare Tunnel. args: $*"
log "INF Requesting new quick Tunnel on trycloudflare.com..."
sleep 0.3
log "INF +--------------------------------------------------------------------------------------------+"
log "INF |  Your quick Tunnel has been created! Visit it at (it may take some time to be reachable):  |"
log "INF |  https://${FAKE_TUNNEL_WORDS:-ripe-otter-$$-lamp}.trycloudflare.com                            |"
log "INF +--------------------------------------------------------------------------------------------+"
sleep 0.5
log "INF Registered tunnel connection connIndex=0 connection=8f1c2d3e-aaaa-bbbb-cccc-0123456789ab event=0 ip=198.41.200.13 location=sin01 protocol=quic"
while :; do sleep 1; done
