# Build Telegram WEB Relay
FROM golang:1.25-bookworm AS relay-builder

RUN apt-get update && apt-get install -y --no-install-recommends \
    git ca-certificates \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /build

RUN git clone --depth 1 \
    https://github.com/telegramdesktop/tproxy-server.git .

RUN go test ./...

RUN CGO_ENABLED=0 go build \
    -trimpath \
    -ldflags="-s -w" \
    -o /out/tproxy-server \
    ./cmd/tproxy-server


# Build official Telegram MTProxy
FROM debian:bookworm AS mtproxy-builder

RUN apt-get update && apt-get install -y --no-install-recommends \
    git build-essential libssl-dev zlib1g-dev \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /build

RUN git clone --depth 1 \
    https://github.com/TelegramMessenger/MTProxy.git .

RUN make -j2

RUN mkdir -p /out && \
    cp objs/bin/mtproto-proxy /out/mtproto-proxy


# Runtime
FROM debian:bookworm-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    openssl \
    libssl3 \
    zlib1g \
    iproute2 \
    procps \
    && rm -rf /var/lib/apt/lists/*

RUN useradd -r -s /usr/sbin/nologin mtproxy || true

COPY --from=relay-builder /out/tproxy-server /usr/local/bin/tproxy-server
COPY --from=mtproxy-builder /out/mtproto-proxy /usr/local/bin/mtproto-proxy

WORKDIR /app

COPY entrypoint.sh /app/entrypoint.sh
COPY config.json /app/config.json
COPY profiles.json /app/profiles.json
COPY public/ /app/public/

RUN chmod +x /app/entrypoint.sh && \
    mkdir -p /data

ENV DATA_DIR=/data
ENV ADMIN_PORT=8081
ENV MT_PROXY_PORT=2398
ENV MT_STATS_PORT=8888
ENV MT_WORKERS=1

EXPOSE 8080

ENTRYPOINT ["/app/entrypoint.sh"]
