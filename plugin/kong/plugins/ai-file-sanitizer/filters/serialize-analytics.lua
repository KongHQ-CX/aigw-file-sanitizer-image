-- This software is copyright Kong Inc. and its licensors.
-- Use of the software is subject to the agreement between your organization
-- and Kong Inc. If there is no such agreement, use is governed by and
-- subject to the terms of the Kong Master Software License Agreement found
-- at https://konghq.com/enterprisesoftwarelicense/.
-- [ END OF LICENSE 0867164ffc95e54f04670b5169c09574bdbd9bba ]

-- Emits what the request filter found.
--
-- The entry sits under its own `ai.file_sanitizer` key rather than the `ai.sanitizer` one
-- ai-sanitizer writes. Two plugins sharing a key would overwrite each other on a route that
-- carries both, and the plugin-agnostic half of the log redaction already treats any
-- `ai.<namespace>` container alike. `original_text` is starred out before it gets here, in
-- filters/sanitize-file-upload's `sanitize.stats`, because no shared redaction path knows
-- this key and this plugin cannot add one without patching the gateway.

local sanitize = require("kong.plugins.ai-file-sanitizer.sanitize")


local _M = {
  NAME = "ai-file-sanitizer-serialize-analytics",
  STAGE = "RES_PRE_PROCESSING",
  DESCRIPTION = "serialize what the file sanitizer found",
}


function _M:run(conf)
  if not sanitize.sanitized() then
    return true
  end

  -- Use this plugin's conf: the model conf has none of its fields, so reading
  -- `skip_logging_sanitized_items` from it would always see nil.
  kong.log.set_serialize_value("ai.file_sanitizer", sanitize.stats(conf))

  return true
end


return _M
