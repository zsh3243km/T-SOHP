
FROM debian:bookworm AS mtproxy-builder

# Install trusted CA certificates before accessing GitHub
RUN apt-get update && apt-get install -y --no-install-recommends \
    git \
    ca-certificates \
    build-essential \
    libssl-dev \
    zlib1g-dev \
    && update-ca-certificates \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /build

# Clone official Telegram MTProxy repository
RUN git clone --depth 1 \
    https://github.com/TelegramMessenger/MTProxy.git .

# Compile
RUN make -j2

# Export binary
RUN mkdir -p /out && \
    cp objs/bin/mtproto-proxy /out/mtproto-proxy
