# Kong AI Gateway + the ai-file-sanitizer plugin (KongHQ-CX/kong-file-sanitizer).
# BASE is pinned by digest (multi-arch index: amd64 + arm64); CI builds one variant per AI
# Gateway version (see .github/workflows/build.yml). The plugin is vendored in plugin/ at the
# commit named in PLUGIN_REF; bump both together.
ARG BASE=kong/kong-ai-gateway:2.3.3-distroless@sha256:0dfe00701224f93db879fe3d4b1d85e1a7c39955b6ff14b01a06318c15306629
FROM ${BASE}

ARG AIGW=2.3.3
ARG BASE_NAME=kong/kong-ai-gateway:2.3.3-distroless

ARG VERSION=dev
ARG REVISION=unknown
ARG PLUGIN_REF=b6d7a3d

COPY --chown=kong:kong plugin/kong/plugins/ai-file-sanitizer /usr/local/share/lua/5.1/kong/plugins/ai-file-sanitizer

# Load the plugin alongside the bundled ones. Override KONG_PLUGINS at runtime only to add more.
ENV KONG_PLUGINS=bundled,ai-file-sanitizer

LABEL org.opencontainers.image.title="aigw-file-sanitizer" \
      org.opencontainers.image.description="Kong AI Gateway ${AIGW} with the ai-file-sanitizer custom policy (CX preview, not a supported Kong build)" \
      org.opencontainers.image.source="https://github.com/KongHQ-CX/aigw-file-sanitizer-image" \
      org.opencontainers.image.vendor="Kong CX (preview)" \
      org.opencontainers.image.version="${VERSION}" \
      org.opencontainers.image.revision="${REVISION}" \
      org.opencontainers.image.base.name="${BASE_NAME}" \
      com.konghq.cx.plugin.source="https://github.com/KongHQ-CX/kong-file-sanitizer" \
      com.konghq.cx.plugin.revision="${PLUGIN_REF}"
