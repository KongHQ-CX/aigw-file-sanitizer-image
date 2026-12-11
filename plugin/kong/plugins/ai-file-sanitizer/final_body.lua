-- This software is copyright Kong Inc. and its licensors.
-- Use of the software is subject to the agreement between your organization
-- and Kong Inc. If there is no such agreement, use is governed by and
-- subject to the terms of the Kong Master Software License Agreement found
-- at https://konghq.com/enterprisesoftwarelicense/.
-- [ END OF LICENSE 0867164ffc95e54f04670b5169c09574bdbd9bba ]

-- Whether this plugin may claim the final request body.
--
-- `validate_final_body_writer` in kong/llm/plugin/base.lua refuses to start Kong when two
-- filters of REQ_TRANSFORMATION both set `writes_final_body`, and `ai-prompt-compressor` sets
-- it in every bundled gateway. The claim is therefore taken only when nothing else holds it.
--
-- What it is for: a masked upload is multipart, and the only writer that would otherwise ship
-- it is `serialize-request`'s native-passthrough branch, which encodes the in-use table as
-- JSON. That would put the internal `__extra` part headers in the body and drop the boundary.
-- On the driver path (openai/azure/kimi) the serializer already re-encodes multipart with the
-- client's own boundary, so the claim changes nothing there.
--
-- Withholding it costs one case: an upload to a native-passthrough target is forwarded
-- unsanitized, and the request filter says so in a warning.

local _M = {}


local COMPRESSOR = "ai-prompt-compressor"


--- The plugin names the gateway loaded, or nil.
-- Read from the configuration rather than `package.loaded`: handler load order depends on the
-- gateway build, and it must not decide what this plugin is able to do.
local function loaded_plugins()
  if not kong or not kong.configuration then
    return nil
  end

  local plugins = kong.configuration.loaded_plugins
  if type(plugins) ~= "table" then
    return nil
  end

  return plugins
end
_M.loaded_plugins = loaded_plugins


--- Whether this plugin may set `WRITES_FINAL_REQUEST_BODY`.
-- @treturn boolean
function _M.available()
  local plugins = loaded_plugins()

  -- An unknown plugin set is treated as empty: the plugin still works everywhere but the
  -- native-passthrough case, so failing open here keeps it usable.
  if not plugins then
    return true
  end

  return plugins[COMPRESSOR] == nil
end


return _M
