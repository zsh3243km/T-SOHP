#!/bin/bash
set -Eeuo pipefail

log() {
    echo "[$(date -u '+%Y-%m-%dT%H:%M:%SZ')] $*"
}

fail() {
    log "FATAL: $*"
    exit 1
}

DATA_DIR="${DATA_DIR:-/data}"
PORT="${PORT:-8080}"
ADMIN_PORT="${ADMIN_PORT:-8081}"
MT_PROXY_PORT="${MT_PROXY_PORT:-2398}"
MT_STATS_PORT="${MT_STATS_PORT:-8888}"
MT_WORKERS="${MT_WORKERS:-1}"

mkdir -p "$DATA_DIR"

# Validate hostname
PUBLIC_HOSTNAME="${PUBLIC_HOSTNAME:-}"

if [[ -z "$PUBLIC_HOSTNAME" ]]; then
    fail "PUBLIC_HOSTNAME is required"
fi

if [[ ! "$PUBLIC_HOSTNAME" =~ ^[a-zA-Z0-9.-]+$ ]]; then
    fail "Invalid PUBLIC_HOSTNAME"
fi

# Validate secret
WEB_SECRET="${WEB_SECRET:-}"

if [[ ! "$WEB_SECRET" =~ ^[0-9a-fA-F]{32}$ ]]; then
    fail "WEB_SECRET must be exactly 32 hexadecimal characters"
fi

WEB_SECRET="$(echo "$WEB_SECRET" | tr 'A-F' 'a-f')"

log "Telegram WEB Proxy starting"
log "Hostname: $PUBLIC_HOSTNAME"
log "Relay port: $PORT"
log "MTProxy backend: 127.0.0.1:$MT_PROXY_PORT"

# Persistent signing key
TOKEN_KEY="$DATA_DIR/token.key"

if [[ ! -s "$TOKEN_KEY" ]]; then
    log "Generating persistent token key"
    umask 077
    openssl rand 32 > "$TOKEN_KEY"
    chmod 600 "$TOKEN_KEY"
fi

# Download official Telegram MTProxy configuration
MT_DIR="$DATA_DIR/mtproxy"
mkdir -p "$MT_DIR"

log "Downloading Telegram MTProxy configuration"

curl -fLsS --retry 5 --retry-delay 2 \
    https://core.telegram.org/getProxySecret \
    -o "$MT_DIR/proxy-secret"

curl -fLsS --retry 5 --retry-delay 2 \
    https://core.telegram.org/getProxyConfig \
    -o "$MT_DIR/proxy-multi.conf"

[[ -s "$MT_DIR/proxy-secret" ]] || fail "Missing proxy-secret"
[[ -s "$MT_DIR/proxy-multi.conf" ]] || fail "Missing proxy-multi.conf"

# Configure relay
mkdir -p /app/runtime

sed \
    -e "s|__HOSTNAME__|$PUBLIC_HOSTNAME|g" \
    -e "s|__PORT__|$PORT|g" \
    -e "s|__ADMIN_PORT__|$ADMIN_PORT|g" \
    -e "s|__TOKEN_KEY__|$TOKEN_KEY|g" \
    /app/config.json > /app/runtime/config.json

# Configure profile
sed \
    -e "s|__SECRET__|$WEB_SECRET|g" \
    -e "s|__MT_PORT__|$MT_PROXY_PORT|g" \
    /app/profiles.json > /app/runtime/profiles.json

# Validate relay configuration before starting
/usr/local/bin/tproxy-server \
    --config /app/runtime/config.json \
    --profiles-file /app/runtime/profiles.json \
    --check

# Determine NAT information for MTProxy
PRIVATE_IP="$(hostname -i 2>/dev/null | awk '{print $1}')"
PUBLIC_IP="${OUTBOUND_PUBLIC_IP:-}"

if [[ -z "$PUBLIC_IP" ]]; then
    PUBLIC_IP="$(curl -4 -fsS --max-time 8 https://api.ipify.org || true)"
fi

NAT_ARGS=()

if [[ -n "$PRIVATE_IP" && -n "$PUBLIC_IP" ]]; then
    if [[ "$PUBLIC_IP" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        NAT_ARGS=(--nat-info "$PRIVATE_IP:$PUBLIC_IP")
        log "MTProxy NAT mapping: $PRIVATE_IP -> $PUBLIC_IP"
    fi
fi

# Start official MTProxy
log "Starting official MTProxy"

 /usr/local/bin/mtproto-proxy \
    -u nobody \
    -p "$MT_STATS_PORT" \
    -H "$MT_PROXY_PORT" \
    -S "$WEB_SECRET" \
    --aes-pwd "$MT_DIR/proxy-secret" \
    "$MT_DIR/proxy-multi.conf" \
    -M "$MT_WORKERS" \
    "${NAT_ARGS[@]}" &

MTPROXY_PID=$!

sleep 2

if ! kill -0 "$MTPROXY_PID" 2>/dev/null; then
    fail "MTProxy failed to start"
fi

# Start relay
log "Starting Telegram WEB Relay"

 /usr/local/bin/tproxy-server \
    --config /app/runtime/config.json \
    --profiles-file /app/runtime/profiles.json &

RELAY_PID=$!

shutdown() {
    log "Shutting down services"

    kill "$RELAY_PID" "$MTPROXY_PID" 2>/dev/null || true

    wait "$RELAY_PID" 2>/dev/null || true
    wait "$MTPROXY_PID" 2>/dev/null || true
}

trap shutdown SIGTERM SIGINT

# Monitor both processes
while true; do
    if ! kill -0 "$MTPROXY_PID" 2>/dev/null; then
        log "MTProxy exited unexpectedly"
        exit 1
    fi

    if ! kill -0 "$RELAY_PID" 2>/dev/null; then
        log "WEB Relay exited unexpectedly"
        exit 1
    fi

    sleep 5
done
