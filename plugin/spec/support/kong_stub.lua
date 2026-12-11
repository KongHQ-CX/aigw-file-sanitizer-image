-- This software is copyright Kong Inc. and its licensors.
-- Use of the software is subject to the agreement between your organization
-- and Kong Inc. If there is no such agreement, use is governed by and
-- subject to the terms of the Kong Master Software License Agreement found
-- at https://konghq.com/enterprisesoftwarelicense/.
-- [ END OF LICENSE 0867164ffc95e54f04670b5169c09574bdbd9bba ]

-- Test bootstrap: the `_TEST` flag and a stand-in for the `kong` global.
--
-- Both have to be in place before `kong.llm.plugin.base` is first required:
--
--   * `_TEST` is what makes base.lua expose `get_order` and `get_stage_order`, and the
--     module-level state those read is built once per process. Setting the flag later would
--     find the module already loaded without them.
--   * `spec.helpers` installs the real `kong` global, and it needs the full nginx test
--     harness, which the AI Gateway distribution image does not ship. The modules under test
--     read `kong.configuration` and log through `kong.log`, so covering those is enough.
--
-- Requiring this file is idempotent, and it leaves an existing global alone.

_G._TEST = true

if not _G.kong then
  _G.kong = {
    configuration = { loaded_plugins = {} },
    log = {
      debug = function() end,
      info = function() end,
      notice = function() end,
      warn = function() end,
      err = function() end,
      trace = function() end,
    },
  }
end

return _G.kong
