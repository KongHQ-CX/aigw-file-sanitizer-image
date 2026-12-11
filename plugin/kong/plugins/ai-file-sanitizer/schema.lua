-- This software is copyright Kong Inc. and its licensors.
-- Use of the software is subject to the agreement between your organization
-- and Kong Inc. If there is no such agreement, use is governed by and
-- subject to the terms of the Kong Master Software License Agreement found
-- at https://konghq.com/enterprisesoftwarelicense/.
-- [ END OF LICENSE 0867164ffc95e54f04670b5169c09574bdbd9bba ]

-- The plugin schema Kong loads. The fields live in `config_fields.lua`, which
-- `custom-policy-schema.lua` also builds from, so the two cannot drift.

local typedefs = require("kong.db.schema.typedefs")
local config_fields = require("kong.plugins.ai-file-sanitizer.config_fields")


return {
  name = "ai-file-sanitizer",
  fields = {
    { protocols = typedefs.protocols_http },
    { config = {
      type = "record",
      fields = config_fields.build(),
    } },
  },
  entity_checks = config_fields.entity_checks(),
}
