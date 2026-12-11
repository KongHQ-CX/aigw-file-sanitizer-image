-- This software is copyright Kong Inc. and its licensors.
-- Use of the software is subject to the agreement between your organization
-- and Kong Inc. If there is no such agreement, use is governed by and
-- subject to the terms of the Kong Master Software License Agreement found
-- at https://konghq.com/enterprisesoftwarelicense/.
-- [ END OF LICENSE 0867164ffc95e54f04670b5169c09574bdbd9bba ]

-- The schema-only document an AI Custom Policy registers, for `type: installed`.
--
-- This file is deliberately self-contained: Konnect evaluates it on its own, with none of this
-- repository's modules on the path, so it cannot `require` anything. The field definitions are
-- therefore literal, and `spec/01-schema_spec.lua` compares this document against
-- `config_fields.lua` so the two cannot drift apart unnoticed.
--
-- One thing differs from the plugin schema: there is no `proxy_config`.
-- `kong.llm.schemas.proxy_config` builds two of its fields from `typedefs.host`, which carries
-- a custom validator, and Konnect refuses a custom policy schema that carries one. An upload
-- configured through Konnect therefore cannot use a forward proxy; a plugin configured
-- directly still can.
--
-- Konnect matches those field names anywhere in this document's text, comments included, so
-- keep them spelled out in words here.

return {
  name = "ai-file-sanitizer",
  fields = {
    { protocols = {
        type = "set",
        elements = { type = "string" },
        default = { "grpc", "grpcs", "http", "https" },
    } },
    { config = {
      type = "record",
      fields = {
        { host = {
            description = "The host of the sanitizer service.",
            type = "string",
            required = true,
            default = "localhost",
        } },
        { port = {
            description = "The port of the sanitizer service.",
            type = "integer",
            between = { 0, 65535 },
            required = true,
            default = 8080,
        } },
        { scheme = {
            description = "The protocol used to reach the sanitizer service.",
            type = "string",
            required = true,
            default = "http",
            one_of = { "http", "https" },
        } },
        { timeout = {
            description = "Connection timeout with the sanitizer service, in milliseconds. It "
              .. "applies to one call, and an upload travels in a single call.",
            type = "number",
            required = true,
            default = 10000,
        } },
        { keepalive_timeout = {
            description = "The keepalive timeout for the established HTTP connection, in "
              .. "milliseconds.",
            type = "number",
            default = 60000,
        } },
        { stop_on_error = {
            description = "Whether to refuse the request when the call to the sanitizer "
              .. "service fails: the service unreachable, timing out, or answering with "
              .. "something unusable. Set it to false to let the upload continue unsanitized.",
            type = "boolean",
            required = true,
            default = true,
        } },
        { anonymize = {
            description = "The PII types to anonymize.",
            type = "array",
            elements = {
              type = "string",
              one_of = {
                "general", "phone", "email", "creditcard", "crypto", "date", "money",
                "occupation", "ssn", "ip", "nrp", "domain", "credentials", "url", "medical",
                "driverlicense", "passport", "bank", "nationalid", "custom", "all",
                "all_and_credentials",
              },
            },
            required = true,
            default = { "all_and_credentials" },
            len_min = 1,
        } },
        { custom_patterns = {
            description = "Custom regex patterns to anonymize. Required when `anonymize` "
              .. "contains `custom`.",
            type = "array",
            required = false,
            len_min = 1,
            elements = {
              type = "record",
              fields = {
                { name = { type = "string", required = true } },
                { regex = { type = "string", required = true } },
                { score = {
                    type = "number",
                    between = { 0, 1 },
                    required = true,
                    default = 0.5,
                } },
              },
            },
        } },
        { redact_type = {
            description = "The value used to redact a detected entity: a fixed placeholder or "
              .. "a synthetic value of the same type.",
            type = "string",
            default = "placeholder",
            one_of = { "placeholder", "synthetic" },
        } },
        { block_if_detected = {
            description = "Whether to block an upload that contains PII instead of forwarding "
              .. "it with the values replaced.",
            type = "boolean",
            default = false,
        } },
        { continue_on_detection = {
            description = "If true, the plugin logs what it detected but does not block the "
              .. "request.",
            type = "boolean",
            default = false,
        } },
        { rejection_mode = {
            description = "Controls the rejection. `none` returns 400 with a plain-text "
              .. "reason, `stealth` returns 403 without details, and `verbose` returns 403 with "
              .. "rich JSON details.",
            type = "string",
            required = true,
            default = "none",
            one_of = { "none", "stealth", "verbose" },
        } },
        { skip_logging_sanitized_items = {
            description = "Whether to omit the per-item findings from the Kong log plugins. "
              .. "Turn it on to keep PII out of the logs entirely.",
            type = "boolean",
            default = false,
        } },
        { file_mime_allowlist = {
            description = "MIME types of uploaded files that the plugin sanitizes. A file of "
              .. "another type follows `on_unsupported_file`.",
            type = "array",
            len_min = 1,
            elements = { type = "string" },
            default = {
              "text/plain",
              "text/markdown",
              "text/csv",
              "application/json",
              "application/jsonl",
            },
        } },
        { on_unsupported_file = {
            description = "Action for an upload outside `file_mime_allowlist`: reject the "
              .. "request, or forward the file without sanitizing it.",
            type = "string",
            one_of = { "reject", "bypass" },
            default = "reject",
        } },
        { max_file_size = {
            description = "The largest file, in bytes, that the plugin sends to the sanitizer "
              .. "service. One upload travels in one call, so a larger file is not inspected: "
              .. "it follows `on_unsupported_file`. 0 means no limit, and the upload is then "
              .. "bounded by the AI Model's `max_request_body_size` alone.",
            type = "integer",
            gt = -1,
            default = 4194304,
        } },
      },
    } },
  },
  entity_checks = {
    { conditional = {
      if_field = "config.anonymize",
      if_match = { contains = "custom" },
      then_field = "config.custom_patterns",
      then_match = { required = true },
    } },
  },
}
