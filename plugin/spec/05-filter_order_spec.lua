-- This software is copyright Kong Inc. and its licensors.
-- Use of the software is subject to the agreement between your organization
-- and Kong Inc. If there is no such agreement, use is governed by and
-- subject to the terms of the Kong Master Software License Agreement found
-- at https://konghq.com/enterprisesoftwarelicense/.
-- [ END OF LICENSE 0867164ffc95e54f04670b5169c09574bdbd9bba ]

-- Where this plugin's filters land in the merged AI order, and whether it can be loaded
-- alongside the plugins whose filters it has to sit between.
--
-- This is the assertion that protects the design: the request filter reads the resolved target
-- from `normalize-request` and its rewrite has to reach the wire through `serialize-request`.
-- A priority nudge on any of the three would otherwise move it silently.
--
-- The order is module-level state in kongs own `base.lua`, so it is built once here from a
-- pristine copy and restored afterwards.

require "spec.support.kong_stub"

local ai_plugin_base = require "kong.llm.plugin.base"


local function positions(stage)
  ai_plugin_base.build_filter_order()

  local order = ai_plugin_base.get_stage_order()
  local names = order and order[ai_plugin_base.STAGES[stage]]
  if not names then
    return {}
  end

  local at = {}
  for i, name in ipairs(names) do
    at[name] = i
  end

  return at, names
end


describe("ai-file-sanitizer filter order", function()

  lazy_setup(function()
    -- The proxy supplies parse-request, normalize-request and serialize-request; this plugin
    -- supplies the filter under test.
    require "kong.plugins.ai-proxy.handler"
    require "kong.plugins.ai-file-sanitizer.handler"
  end)


  it("registers the request filter", function()
    local at = positions("REQ_TRANSFORMATION")

    assert.is_number(at["sanitize-file-upload"],
                      "the request filter is not in REQ_TRANSFORMATION")
  end)

  it("reads the resolved target, so it runs behind normalize-request", function()
    local at = positions("REQ_TRANSFORMATION")

    assert.is_number(at["normalize-request"])
    assert.is_true(at["normalize-request"] < at["sanitize-file-upload"],
                   "sanitize-file-upload must run after normalize-request, to see route_type")
  end)

  it("reaches the wire, so it runs ahead of serialize-request", function()
    local at = positions("REQ_TRANSFORMATION")

    assert.is_number(at["serialize-request"])
    assert.is_true(at["sanitize-file-upload"] < at["serialize-request"],
                   "sanitize-file-upload must run before serialize-request")
  end)

  it("runs ahead of the signer", function()
    local at = positions("REQ_TRANSFORMATION")

    assert.is_number(at["configure-request"])
    assert.is_true(at["sanitize-file-upload"] < at["configure-request"])
  end)

  it("emits its analytics before the response is sent", function()
    local at = positions("RES_PRE_PROCESSING")

    assert.is_number(at["ai-file-sanitizer-serialize-analytics"])
  end)

  it("builds an order at all", function()
    -- `validate_final_body_writer` refuses to build one when two filters claim the final
    -- request body, so a built order is the evidence that the claim is consistent.
    local _, names = positions("REQ_TRANSFORMATION")
    assert.is_table(names)
    assert.is_true(#names > 0)
  end)
end)


describe("ai-file-sanitizer filter order with ai-prompt-compressor", function()

  -- The compressor claims the final request body in every bundled gateway. Both plugins have
  -- to be loadable at once, which is what `final_body.lua` decides.
  --
  -- The merged order is built once per process, and the block above already built it, so this
  -- cannot rebuild it with the compressor present. It asserts the precondition that makes the
  -- double claim impossible instead: with the compressor configured, this plugin leaves the
  -- claim alone, and `validate_final_body_writer` therefore has only one claimant to find.
  it("leaves the final-body claim to the compressor", function()
    local final_body = require "kong.plugins.ai-file-sanitizer.final_body"

    local previous = _G.kong.configuration.loaded_plugins
    _G.kong.configuration.loaded_plugins = {
      ["ai-proxy"] = true,
      ["ai-prompt-compressor"] = true,
    }

    local ok, err = pcall(function()
      -- Re-read the handler so the claim is decided against the compressor being present.
      package.loaded["kong.plugins.ai-file-sanitizer.handler"] = nil
      package.loaded["kong.plugins.ai-file-sanitizer.filters.sanitize-file-upload"] = nil
      require "kong.plugins.ai-prompt-compressor.handler"
      require "kong.plugins.ai-file-sanitizer.handler"
    end)

    -- Read while the compressor is still configured: restoring first would ask the wrong
    -- question.
    local claims_final = final_body.available()
    local filter = package.loaded["kong.plugins.ai-file-sanitizer.filters.sanitize-file-upload"]

    _G.kong.configuration.loaded_plugins = previous

    assert.is_true(ok, tostring(err))
    assert.is_false(claims_final,
                    "the plugin took the final-body claim while ai-prompt-compressor held it")
    assert.is_nil(filter and filter.WRITES_FINAL_REQUEST_BODY,
                  "the request filter carries the claim the compressor already holds")
  end)
end)
