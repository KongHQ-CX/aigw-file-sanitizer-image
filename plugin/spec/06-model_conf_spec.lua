-- This software is copyright Kong Inc. and its licensors.
-- Use of the software is subject to the agreement between your organization
-- and Kong Inc. If there is no such agreement, use is governed by and
-- subject to the terms of the Kong Master Software License Agreement found
-- at https://konghq.com/enterprisesoftwarelicense/.
-- [ END OF LICENSE 0867164ffc95e54f04670b5169c09574bdbd9bba ]

-- The request filter and the analytics filter against an AI Gateway model.
--
-- On an AI Gateway model `get_current_model_conf()` returns the model's conf: it carries the
-- route type and none of this plugin's fields. Both filters must keep reading their own conf,
-- and a masked upload must reach the in-use body table, because on the driver path the
-- framework's writer re-encodes that table and ignores `request_body_final`.
--
-- Every module the filters reach is stubbed through `package.loaded`, as in the other suites.

require "spec.support.kong_stub"


local model_conf          -- what get_current_model_conf() returns
local inuse               -- what set_request_body_table_inuse() last received
local exits               -- kong.response.exit calls
local logged              -- kong.log.set_serialize_value calls
local service_body        -- kong.service.request.set_body calls
local sanitize_result     -- what the sanitize stub answers
local is_sanitized


local REQUEST = {
  file = "Email: jane.roe@example.com",
  purpose = "assistants",
  __extra = { file = { { headers = {
    ["content-disposition"] = 'form-data; name="file"; filename="pii.txt"',
    ["content-type"] = "text/plain",
  } } } },
}


package.loaded["kong.llm.plugin.ctx"] = {
  get_global_accessors = function()
    return function() end, function() end
  end,
  get_current_model_conf = function() return model_conf end,
  get_request_body_table_inuse = function() return REQUEST end,
  set_request_body_table_inuse = function(t, source) inuse = { t = t, source = source } end,
  has_namespace = function() return false end,
}

package.loaded["kong.llm.tools.payloads"] = {
  simple_error = function(m) return { error = { message = m } } end,
  verbose_error = function(_, _, m) return { error = { reason = m } } end,
}

package.loaded["kong.plugins.ai-file-sanitizer.sanitize"] = {
  run = function() return sanitize_result end,
  masked = function(r) return #r.anonymized_pii > 0 end,
  sanitized_text = function(r) return r.text[1].sanitized_text end,
  sanitized = function() return is_sanitized end,
  stats = function(conf)
    return { skip = conf.skip_logging_sanitized_items == true }
  end,
}

_G.ngx = _G.ngx or {}
ngx.get_phase = function() return "access" end

kong.request = {
  get_header = function() return "multipart/form-data; boundary=b" end,
}
kong.response = { exit = function(status, body) exits[#exits + 1] = { status, body } end }
kong.service = { request = { set_body = function(t, ct) service_body = { t = t, ct = ct } end } }
kong.log.set_serialize_value = function(k, v) logged[#logged + 1] = { k, v } end


local filter = require "kong.plugins.ai-file-sanitizer.filters.sanitize-file-upload"
local analytics = require "kong.plugins.ai-file-sanitizer.filters.serialize-analytics"


local function plugin_conf(overrides)
  local c = {
    route_type = nil,   -- the policy conf has no route_type on an AI Gateway model
    file_mime_allowlist = { "text/plain" },
    on_unsupported_file = "reject",
    max_file_size = 4194304,
    stop_on_error = true,
    block_if_detected = false,
    rejection_mode = "verbose",
  }
  for k, v in pairs(overrides or {}) do
    c[k] = v
  end
  return c
end


before_each(function()
  model_conf = { route_type = "llm/v1/files", model = { provider = "openai" } }
  inuse, service_body = nil, nil
  exits, logged = {}, {}
  is_sanitized = true
  sanitize_result = {
    text = { { sanitized_text = "Email: PLACEHOLDER1" } },
    anonymized_pii = { "email" },
    identified_pii = { "email" },
  }
end)


describe("sanitize-file-upload on an AI Gateway model", function()

  it("keeps its own conf when the model conf is present", function()
    -- The model conf has no allowlist; reading it would reject every upload.
    filter:run(plugin_conf())

    assert.same({}, exits)
    assert.is_table(service_body)
  end)

  it("takes the route type from the model conf", function()
    model_conf.route_type = "llm/v1/chat"
    filter:run(plugin_conf())

    assert.is_nil(service_body)
    assert.is_nil(inuse)
  end)

  it("uses its own rejection_mode", function()
    filter:run(plugin_conf({ file_mime_allowlist = { "text/csv" } }))

    assert.equal(1, #exits)
    assert.equal(403, exits[1][1])   -- verbose, not the plain 400 a nil rejection_mode gives
  end)

  it("publishes the masked upload as the in-use body", function()
    -- The driver-path writer re-encodes this table; leaving the original there ships the PII.
    filter:run(plugin_conf())

    assert.is_table(inuse)
    assert.equal("Email: PLACEHOLDER1", inuse.t.file)
    assert.equal("assistants", inuse.t.purpose)
    assert.is_table(inuse.t.__extra)
    assert.equal("sanitize-file-upload", inuse.source)
  end)

  it("leaves the in-use body alone when nothing was masked", function()
    sanitize_result.anonymized_pii = {}
    filter:run(plugin_conf())

    assert.is_nil(inuse)
    assert.is_nil(service_body)
  end)
end)


describe("serialize-analytics on an AI Gateway model", function()

  it("reads skip_logging_sanitized_items from its own conf", function()
    analytics:run({ skip_logging_sanitized_items = true })

    assert.equal(1, #logged)
    assert.equal("ai.file_sanitizer", logged[1][1])
    assert.is_true(logged[1][2].skip)
  end)
end)
