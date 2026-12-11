# ai-file-sanitizer

Sanitizes the text content of `llm/v1/files` uploads before they reach the upstream provider.
It is a third-party Kong plugin: it ships as its own rock and is installed on each data plane.
It is not bundled with the gateway.

The PII detection and replacement is done by the same
[AI PII Anonymizer service](https://developer.konghq.com/ai-gateway/policies/ai-sanitizer/#ai-pii-anonymizer-service)
that the built-in `ai-sanitizer` policy uses, over the same `llm.v1.sanitizePrompt` call.

## What it does

With `llm/v1/files` enabled on an AI Model, a client uploads a file as a multipart request with
a `file` part and a `purpose` part. The plugin:

1. Reads the `file` part and resolves its MIME type, from the part's `Content-Type` and, when
   that is the generic `application/octet-stream`, from the filename extension.
2. Refuses, or forwards, an upload whose type is outside `file_mime_allowlist`.
3. Sends the file's text to the sanitizer service in one call.
4. Rebuilds the multipart body with the sanitized text, keeping the client's boundary, the
   `purpose` part, and every per-part header.

If the service finds PII, the upload reaches the provider with placeholders in place of the
values. With `block_if_detected` on, the upload is refused instead.

## What it does not do

- **No response sanitization.** A `llm/v1/files` response carries file metadata, not content.
- **No `recover_redacted`.** The placeholder mapping lives in one request's context, and a
  sanitized file is stored upstream and read back by later requests that have no mapping.
- **No chat sanitization.** For `generate` traffic use the built-in `ai-sanitizer` policy.
- **No chunking.** One upload travels in one call, and `max_file_size` bounds it. A file above
  the limit follows `on_unsupported_file`.

## Configuration

| Field | Default | Notes |
|---|---|---|
| `host`, `port`, `scheme` | `localhost`, `8080`, `http` | The sanitizer service. |
| `anonymize` | `["all_and_credentials"]` | Same default as `ai-sanitizer`. |
| `file_mime_allowlist` | `text/plain`, `text/markdown`, `text/csv`, `application/json`, `application/jsonl` | |
| `on_unsupported_file` | `reject` | `bypass` forwards the file unsanitized. |
| `max_file_size` | `4194304` (4 MB) | Bytes per file, `0` for no limit. |
| `stop_on_error` | `true` | Refuse the upload when the service call fails. |
| `block_if_detected` | `false` | Refuse instead of masking. |
| `rejection_mode` | `none` | `none` = 400, `stealth` = 403 bare, `verbose` = 403 with detail. |

`Readme.dev.md` covers the rest.

## Two things to know before you deploy

**Scope the policy to the files model, not to a model name.** A `llm/v1/files` request carries
no `model` field, so it resolves no AI Model. Attach this policy to the `api`-type AI Model that
exposes `files`.

**Do not put `ai-sanitizer` and `ai-file-sanitizer` on the same AI Model.** `ai-sanitizer`
cannot read a multipart body: it extracts no text, the request format reads as `unknown`, and
because `anonymize` defaults to `all_and_credentials` it answers with an error that
`stop_on_error` turns into a 500. Give the `generate` model the `ai-sanitizer` policy and the
`files` model this one.

## Install

Install the rock on each data plane, then add the plugin to the gateway's plugin list:

```shell
luarocks make kong-file-sanitizer-0.1.0-1.rockspec
```

```yaml
plugins: bundled,ai-file-sanitizer
```

To drive it from Konnect, register `kong/plugins/ai-file-sanitizer/custom-policy-schema.lua` as
an AI Custom Policy of `type: installed`, then attach an AI Policy whose `type` is
`ai-file-sanitizer`. See `ai-gateway.yaml`.

## One deployment constraint

This plugin writes the multipart body itself and tells the framework so, because the normal
request serializer encodes the body as JSON on a native-passthrough target, which would ship the
internal multipart part headers as a JSON member.

The framework allows one such writer per request stage, and `ai-prompt-compressor` already
claims it. When that plugin is in the gateway's plugin list, this plugin yields the claim, and
one case is lost: an upload to a **native passthrough target (Bedrock Mantle)** is then
forwarded unsanitized, with a warning in the log. Uploads to `openai`, `azure`, and `kimi`
targets are sanitized either way.

The plugin logs this at startup when it applies.

## Logging

Findings are written to the log entry under `ai.file_sanitizer`. `original_text` is starred out
before it is logged, keeping the first and last character, because no shared log redaction
knows this key. `skip_logging_sanitized_items` omits the per-item breakdown entirely.
