#!/usr/bin/env bash
# Start the image DB-less (no license, no Konnect) and check that Kong boots with
# ai-file-sanitizer loaded. Usage: EXPECT_VERSION=2.3.3 ci/smoke.sh <image-ref>
set -euo pipefail
ref="$1"
expect="${EXPECT_VERSION:-2.3.3}"
cfg="$(mktemp)"
printf '_format_version: "3.0"\n' > "$cfg"
chmod 644 "$cfg"
docker rm -f aigw-smoke >/dev/null 2>&1 || true
docker run -d --name aigw-smoke \
  -e KONG_DATABASE=off -e KONG_DECLARATIVE_CONFIG=/k.yaml \
  -e KONG_ADMIN_LISTEN=0.0.0.0:8001 -e KONG_NGINX_WORKER_PROCESSES=1 \
  -v "$cfg:/k.yaml:ro" -p 18001:8001 "$ref" >/dev/null
for _ in $(seq 1 30); do
  if info=$(curl -fsS localhost:18001/ 2>/dev/null); then
    version=$(jq -r .version <<< "$info")
    plugin=$(jq -c '.plugins.available_on_server["ai-file-sanitizer"]' <<< "$info")
    echo "version=$version ai-file-sanitizer=$plugin"
    docker rm -f aigw-smoke >/dev/null
    [ "$version" = "$expect" ] && [ "$plugin" != "null" ] && exit 0
    echo "unexpected version or plugin missing" >&2
    exit 1
  fi
  sleep 2
done
docker logs aigw-smoke | tail -50
docker rm -f aigw-smoke >/dev/null
exit 1
