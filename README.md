# aigw-file-sanitizer image

Kong AI Gateway with the `ai-file-sanitizer` custom policy from
[KongHQ-CX/kong-file-sanitizer](https://github.com/KongHQ-CX/kong-file-sanitizer) added. The
policy sanitizes the text content of `llm/v1/files` uploads before they reach the provider, using
the same AI PII Anonymizer service contract as the built-in `ai-sanitizer`.

> **Preview, not a supported Kong build.** Built by Kong CX for a specific engagement: no SLA, no
> support entitlement, no upgrade path. Pin the digest you were given. A Kong AI Gateway license
> is still required at runtime, exactly as for the stock image.

## Image

Two variants, one per AI Gateway version:

| Tag | Base (pinned by digest) |
| --- | --- |
| `ghcr.io/konghq-cx/aigw-file-sanitizer:<version>-aigw2.4.0-rc.2` | `kong/kong-ai-gateway-dev:2.4.0-rc.2-distroless` (release candidate) |
| `ghcr.io/konghq-cx/aigw-file-sanitizer:<version>-aigw2.3.3` | `kong/kong-ai-gateway:2.3.3-distroless` (GA) |

`0.1.0` and `0.1.0-aigw2.3.3` are the first release, 2.3.3 only.

- Platforms: `linux/amd64`, `linux/arm64`
- Plugin: `kong/plugins/ai-file-sanitizer` at the commit in [`PLUGIN_REF`](PLUGIN_REF)
- `KONG_PLUGINS=bundled,ai-file-sanitizer` is set in the image

## Pair it with a sanitizer service

The policy needs a service that speaks `llm.v1.sanitizePrompt`. The CX Presidio sidecar
[`ghcr.io/konghq-cx/dlp-presidio`](https://github.com/KongHQ-CX/dlp-presidio) is the one this
image was tested with. It also serves the built-in `ai-sanitizer` chat policy.

## Run it as a Konnect data plane

Use the image in place of the stock one; every other setting is the usual hybrid data-plane
configuration from Konnect:

```yaml
services:
  kong-dp:
    image: ghcr.io/konghq-cx/aigw-file-sanitizer@sha256:<digest>
    environment:
      KONG_ROLE: data_plane
      KONG_DATABASE: "off"
      KONG_KONNECT_MODE: "on"
      KONG_CLUSTER_MTLS: pki
      KONG_CLUSTER_CONTROL_PLANE: <id>.us.cp.konghq.com:443
      KONG_CLUSTER_SERVER_NAME: <id>.us.cp.konghq.com
      KONG_CLUSTER_TELEMETRY_ENDPOINT: <id>.us.tp.konghq.com:443
      KONG_CLUSTER_TELEMETRY_SERVER_NAME: <id>.us.tp.konghq.com
      KONG_CLUSTER_CERT: /etc/kong/cluster.crt
      KONG_CLUSTER_CERT_KEY: /etc/kong/cluster.key
      KONG_LUA_SSL_TRUSTED_CERTIFICATE: system
  dlp-presidio:
    image: ghcr.io/konghq-cx/dlp-presidio@sha256:<digest>
    mem_limit: 2.5g
```

## Register the policy in Konnect

Konnect has to know the policy type before a policy can use it. Register the schema shipped in
the plugin as an installed custom policy, then create the policy and attach it to a `files` AI
model. With `kongctl` (use `apply`, not `sync`):

```yaml
ai_gateway_custom_policies:
  - ref: ai-file-sanitizer-type
    ai_gateway: !ref my-gateway
    name: ai-file-sanitizer
    type: installed
    display_name: AI File Sanitizer
    schema: !file ./plugin/kong/plugins/ai-file-sanitizer/custom-policy-schema.lua

ai_gateway_policies:
  - ref: file-pii-sanitizer
    ai_gateway: !ref my-gateway
    name: file-pii-sanitizer
    type: ai-file-sanitizer
    enabled: true
    global: false
    config:
      host: dlp-presidio
      port: 8080
      scheme: http
      anonymize: [all]
      file_mime_allowlist: [text/plain, text/markdown, text/csv, application/json, application/jsonl]
      on_unsupported_file: reject
      max_file_size: 4194304
      stop_on_error: true
      block_if_detected: false
      rejection_mode: verbose
```

Attach `file-pii-sanitizer` to an AI model with the `files` capability. The full set of fields is
documented in [`plugin/Readme.md`](plugin/Readme.md).

## What was tested (2026-12-11, Konnect hybrid, dlp-presidio 0.1.0)

Both variants, same results unless noted:

- Plugin unit suite on the 2.3.3 and 2.4.0-rc.2 runtimes: 108 of 108 each.
- Konnect: `FULLY_COMPATIBLE` on 2.3.3. On 2.4.0-rc.2 Konnect reports
  `INCOMPATIBLE` with warning `AG109` (Konnect accepts `min_runtime_version` up to 2.3 only);
  config still synced and traffic flowed.
- `/files` uploads, 9 of 9:
  - `text/plain`, `text/csv`, and `.txt` sent as `application/octet-stream`: PII masked before
    the provider, the `purpose` part kept;
  - a file labelled `image/png`, two file parts, a file over `max_file_size`: refused, nothing
    sent upstream;
  - a clean file passes unchanged;
  - an unsanitized control route leaks the same PII, which shows the policy does the masking.
- Built-in `ai-sanitizer` on chat (`role=user`): PII masked.
- Sanitizer service stopped: file uploads and chat both fail closed with a 500.

## Known limits

- **Text uploads only.** PDF, Office and image uploads are refused (or bypassed, if
  `on_unsupported_file: bypass`). The plugin sends the file's text to the service in one call.
- **Chat `role=system` content is not sanitized** by the built-in `ai-sanitizer` (2.3.3 and
  2.4.0-rc.2).
- **2.4.0-rc.2 is a release candidate**, not a supported release.
- **The built-in `ai-sanitizer` breaks Claude tool requests on 2.3.3** (fixed in the
  2.4.0-rc.2 variant, where `tools` is forwarded unchanged and PII is still masked). On an Anthropic-format
  route it rebuilds the request and drops `type`, `input_schema` and the server-tool fields from
  every entry in `tools` (for example `web_search_20250305` arrives as `{"name": "web_search"}`).
  Anthropic then rejects the request with a 400. This is the upstream issue fixed by kong-ee
  [#25235](https://github.com/Kong/kong-ee/pull/25235), which is in 2.4.0-rc.2 and is not in any
  2.3.x release. Keep `ai-sanitizer` off Claude routes that use tools on this image. It does not
  affect `ai-file-sanitizer`.
- When `ai-prompt-compressor` is enabled on the same request, the plugin cannot write the final
  body, and an upload to a native-passthrough target is forwarded unsanitized (a warning is logged
  at start).

## Build and test

```bash
docker build -t aigw-file-sanitizer .                       # 2.3.3 variant (default)
ci/smoke.sh aigw-file-sanitizer
docker build -t aigw-file-sanitizer:rc2 \
  --build-arg BASE=kong/kong-ai-gateway-dev:2.4.0-rc.2-distroless@sha256:c47ec5ba33376fb329d1b23b1df790199327f7a961bd5a5693acef6229a59917 \
  --build-arg BASE_NAME=kong/kong-ai-gateway-dev:2.4.0-rc.2-distroless --build-arg AIGW=2.4.0-rc.2 .
EXPECT_VERSION=2.4.0 ci/smoke.sh aigw-file-sanitizer:rc2
cd plugin && KONG_IMAGE=kong/kong-ai-gateway:2.3.3 pongo run
```

CI runs these for both variants on every push, and on a `v*` tag publishes both variants for
both platforms and re-checks each published digest.

## Update the plugin

Replace `plugin/` with the new commit of `kong-file-sanitizer`
(`git -C <clone> archive <sha> | tar -x -C plugin`), write the sha to `PLUGIN_REF`, and set the
`PLUGIN_REF` build argument default in the `Dockerfile` to match.
