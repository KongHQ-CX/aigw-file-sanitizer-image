-- This software is copyright Kong Inc. and its licensors.
-- Use of the software is subject to the agreement between your organization
-- and Kong Inc. If there is no such agreement, use is governed by and
-- subject to the terms of the Kong Master Software License Agreement found
-- at https://konghq.com/enterprisesoftwarelicense/.
-- [ END OF LICENSE 0867164ffc95e54f04670b5169c09574bdbd9bba ]

-- The config fields, in one place, because two schemas are built from them:
--
--   * `schema.lua`, the plugin schema Kong loads, and
--   * `custom-policy-schema.lua`, the schema-only document an AI Custom Policy registers.
--
-- The shared PII fields mirror `ai-sanitizer` on purpose: operators expect the two to behave
-- the same wherever they overlap. That definition lives in `kong/llm/schemas/sanitizer.lua`,
-- which ships only in the AI Gateway supplemental rock, so a third-party plugin cannot
-- require it. The fields are restated here, and `spec/01-schema_spec.lua` pins the ones that
-- decide behavior.
--
-- Konnect refuses a custom policy schema that carries a custom validator function or a custom
-- entity check, in both the streaming and the installed mode. It matches those field names
-- anywhere in the document text, comments included, so this file and custom-policy-schema.lua
-- spell them out in words. Two Kong typedefs carry a custom validator and can still be
-- reached from here:
--
--   * `kong.db.schema.typedefs.host`, which is why `host` is a plain string below, and
--   * `kong.llm.schemas.proxy_config`, which builds two of its fields from that typedef.
--
-- `protocols_http` and `typedefs.port` are clean, and so are the declarative checks used below.

local typedefs = require("kong.db.schema.typedefs")
local proxy_config_schema = require("kong.llm.schemas.proxy_config")


local ANONYMIZE_TYPES = {
  "general", "phone", "email", "creditcard", "crypto", "date", "money", "occupation",
  "ssn", "ip", "nrp", "domain", "credentials", "url", "medical", "driverlicense",
  "passport", "bank", "nationalid", "custom", "all", "all_and_credentials",
}


-- `ai-sanitizer` defaults this list, so a config copied from there keeps its behavior. The
-- generic application/octet-stream curl sends for an unknown extension is resolved against
-- the filename first, see `file_upload.resolve_mime`.
local DEFAULT_FILE_MIME_ALLOWLIST = {
  "text/plain",
  "text/markdown",
  "text/csv",
  "application/json",
  "application/jsonl",
}


local _M = {
  ANONYMIZE_TYPES = ANONYMIZE_TYPES,
  DEFAULT_FILE_MIME_ALLOWLIST = DEFAULT_FILE_MIME_ALLOWLIST,
}


--- The `config` record's fields.
-- @tparam[opt] table opts `proxy_config = false` omits the forward-proxy record, for the
-- document an AI Custom Policy registers.
-- @treturn table the field list
function _M.build(opts)
  local with_proxy = not (opts and opts.proxy_config == false)

  local fields = {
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
        description = "Whether to refuse the request when the call to the sanitizer service "
          .. "fails: the service unreachable, timing out, or answering with something "
          .. "unusable. Set it to false to let the upload continue unsanitized.",
        type = "boolean",
        required = true,
        default = true,
    } },
    { anonymize = {
        description = "The PII types to anonymize.",
        type = "array",
        elements = { type = "string", one_of = ANONYMIZE_TYPES },
        required = true,
        default = { "all_and_credentials" },
        len_min = 1,
    } },
    { custom_patterns = {
        description = "Custom regex patterns to anonymize. Required when `anonymize` contains "
          .. "`custom`.",
        type = "array",
        required = false,
        len_min = 1,
        elements = {
          type = "record",
          fields = {
            { name = { type = "string", required = true } },
            { regex = { type = "string", required = true } },
            { score = { type = "number", between = { 0, 1 }, required = true, default = 0.5 } },
          },
        },
    } },
    { redact_type = {
        description = "The value used to redact a detected entity: a fixed placeholder or a "
          .. "synthetic value of the same type.",
        type = "string",
        default = "placeholder",
        one_of = { "placeholder", "synthetic" },
    } },
    { block_if_detected = {
        description = "Whether to block an upload that contains PII instead of forwarding it "
          .. "with the values replaced.",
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
        description = "Controls the rejection. `none` returns 400 with a plain-text reason, "
          .. "`stealth` returns 403 without details, and `verbose` returns 403 with rich JSON "
          .. "details.",
        type = "string",
        required = true,
        default = "none",
        one_of = { "none", "stealth", "verbose" },
    } },
    { skip_logging_sanitized_items = {
        description = "Whether to omit the per-item findings from the Kong log plugins. Turn "
          .. "it on to keep PII out of the logs entirely.",
        type = "boolean",
        default = false,
    } },
    { file_mime_allowlist = {
        description = "MIME types of uploaded files that the plugin sanitizes. A file of "
          .. "another type follows `on_unsupported_file`.",
        type = "array",
        len_min = 1,
        elements = { type = "string" },
        default = DEFAULT_FILE_MIME_ALLOWLIST,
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
          .. "service. One upload travels in one call, so a larger file is not inspected: it "
          .. "follows `on_unsupported_file`. 0 means no limit, and the upload is then bounded "
          .. "by the AI Model's `max_request_body_size` alone.",
        type = "integer",
        gt = -1,
        default = 4194304,
    } },
  }

  if with_proxy then
    fields[#fields + 1] = { proxy_config = proxy_config_schema }
  end

  return fields
end


--- The cross-field checks. Declarative only, for the reason in the file header.
function _M.entity_checks()
  return {
    -- `custom` selects the operator's own patterns, so there must be at least one.
    { conditional = {
      if_field = "config.anonymize",
      if_match = { contains = "custom" },
      then_field = "config.custom_patterns",
      then_match = { required = true },
    } },
  }
end


--- The full schema, minus the forward-proxy record, as an AI Custom Policy registers it.
function _M.as_custom_policy_schema()
  return {
    name = "ai-file-sanitizer",
    fields = {
      { protocols = typedefs.protocols_http },
      { config = {
        type = "record",
        fields = _M.build({ proxy_config = false }),
      } },
    },
    entity_checks = _M.entity_checks(),
  }
end


return _M
