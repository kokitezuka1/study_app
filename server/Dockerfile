# PocketBase(公式リリースのバイナリ)をチェックサムを検証して使う。
FROM alpine:3.20

# 構築時に最新の安定版へ固定する(例: --build-arg PB_VERSION=0.xx.x)。
ARG PB_VERSION
RUN test -n "$PB_VERSION" || (echo "PB_VERSION を指定してください" && exit 1)

RUN apk add --no-cache ca-certificates unzip wget
WORKDIR /pb
RUN set -eu; \
    base="https://github.com/pocketbase/pocketbase/releases/download/v${PB_VERSION}"; \
    zip="pocketbase_${PB_VERSION}_linux_amd64.zip"; \
    wget -q "$base/$zip" -O "/tmp/$zip"; \
    wget -q "$base/pocketbase_${PB_VERSION}_checksums.txt" -O /tmp/checksums.txt; \
    cd /tmp && grep " $zip\$" checksums.txt | sha256sum -c -; \
    unzip -q "/tmp/$zip" pocketbase -d /pb; \
    rm -f /tmp/*.zip /tmp/checksums.txt

EXPOSE 8090
CMD ["/pb/pocketbase", "serve", "--http=0.0.0.0:8090", "--dir=/pb/pb_data", "--migrationsDir=/pb/pb_migrations"]
