-- This software is copyright Kong Inc. and its licensors.
-- Use of the software is subject to the agreement between your organization
-- and Kong Inc. If there is no such agreement, use is governed by and
-- subject to the terms of the Kong Master Software License Agreement found
-- at https://konghq.com/enterprisesoftwarelicense/.
-- [ END OF LICENSE 0867164ffc95e54f04670b5169c09574bdbd9bba ]

-- Sanitizes the text content of `llm/v1/files` uploads.
--
-- Deliberately not a guardrail-builder plugin. The guardrail path hands a masked body to
-- `guard-request`, which re-encodes it, and a multipart body cannot survive that: it needs
-- its boundary and its per-part headers. This plugin writes the multipart bytes itself
-- instead, which is also why it patches nothing in `kong/llm/`.

local ai_plugin_base = require("kong.llm.plugin.base")
local final_body = require("kong.plugins.ai-file-sanitizer.final_body")


local NAME = "ai-file-sanitizer"

-- Between ai-custom-guardrail (785) and ai-prompt-compressor (769), and clear of every
-- built-in AI policy priority. The filter's position is set by its `run_after` edge, not by
-- this number; the priority only decides where it starts.
local PRIORITY = 790

local SHARED_FILTERS = {
  "license-counter",
  "license-ee",
}


local AIPlugin = ai_plugin_base.define(NAME, PRIORITY)


for _, filter in ipairs(SHARED_FILTERS) do
  AIPlugin:enable(AIPlugin.register_filter(require("kong.llm.plugin.shared-filters." .. filter)))
end


local request_filter = require("kong.plugins.ai-file-sanitizer.filters.sanitize-file-upload")


-- Set before registration: `register_filter` records the ordering fact, and
-- `validate_final_body_writer` reads it while the order is built. See final_body.lua for why
-- the claim is conditional.
local can_write_final_body = final_body.available()
request_filter.WRITES_FINAL_REQUEST_BODY = can_write_final_body or nil

if not can_write_final_body then
  kong.log.warn(NAME .. ": ai-prompt-compressor is enabled, so this plugin cannot write the " ..
                "final request body; an upload to a native passthrough target is forwarded " ..
                "unsanitized")
end


AIPlugin:enable(AIPlugin.register_filter(request_filter), { "normalize-request" })

AIPlugin:enable(AIPlugin.register_filter(
  require("kong.plugins.ai-file-sanitizer.filters.serialize-analytics")))


return AIPlugin:as_kong_plugin()
