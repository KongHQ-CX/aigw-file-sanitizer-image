-- This software is copyright Kong Inc. and its licensors.
-- Use of the software is subject to the agreement between your organization
-- and Kong Inc. If there is no such agreement, use is governed by and
-- subject to the terms of the Kong Master Software License Agreement found
-- at https://konghq.com/enterprisesoftwarelicense/.
-- [ END OF LICENSE 0867164ffc95e54f04670b5169c09574bdbd9bba ]

-- The decision this plugin makes about the final request body, and where its filters land in
-- the merged AI order.

require "spec.support.kong_stub"

local final_body = require "kong.plugins.ai-file-sanitizer.final_body"


local function set_loaded_plugins(plugins)
  local previous = kong.configuration.loaded_plugins
  kong.configuration.loaded_plugins = plugins
  return previous
end


describe("final_body", function()

  local previous

  after_each(function()
    kong.configuration.loaded_plugins = previous
  end)


  it("claims the final body when nothing else does", function()
    previous = set_loaded_plugins({ ["ai-proxy"] = true, ["ai-sanitizer"] = true })

    assert.is_true(final_body.available())
  end)

  it("yields the claim to ai-prompt-compressor", function()
    -- Two claimants make `validate_final_body_writer` refuse to start Kong, and the
    -- compressor ships in every bundled gateway.
    previous = set_loaded_plugins({
      ["ai-proxy"] = true,
      ["ai-prompt-compressor"] = true,
    })

    assert.is_false(final_body.available())
  end)

  it("treats a plugin set it cannot read as empty", function()
    -- The plugin still works everywhere but the native-passthrough case, so an unreadable
    -- set must not take the claim away.
    previous = kong.configuration.loaded_plugins
    kong.configuration.loaded_plugins = nil

    assert.is_true(final_body.available())
  end)

  it("reads the configured set, not what happens to be loaded", function()
    -- `package.loaded` depends on the gateway build order; the configuration is the fact.
    previous = set_loaded_plugins({})

    package.loaded["kong.plugins.ai-prompt-compressor.handler"] = {}

    assert.is_true(final_body.available())

    package.loaded["kong.plugins.ai-prompt-compressor.handler"] = nil
  end)
end)


describe("handler", function()

  local plugins_before

  lazy_setup(function()
    plugins_before = kong.configuration.loaded_plugins
    kong.configuration.loaded_plugins = { ["ai-proxy"] = true }
  end)

  lazy_teardown(function()
    kong.configuration.loaded_plugins = plugins_before
  end)


  it("registers the plugin under its own name and version", function()
    local plugin = require "kong.plugins.ai-file-sanitizer.handler"

    assert.equal("ai-file-sanitizer", plugin.SUB_PLUGIN_NAME)
    assert.is_string(plugin.VERSION)
  end)

  it("declares the priority the deployment notes name", function()
    local plugin = require "kong.plugins.ai-file-sanitizer.handler"

    assert.equal(790, plugin.PRIORITY)
  end)

  it("stamps the claim on the request filter", function()
    local filter = require "kong.plugins.ai-file-sanitizer.filters.sanitize-file-upload"
    require "kong.plugins.ai-file-sanitizer.handler"

    assert.is_true(filter.WRITES_FINAL_REQUEST_BODY)
  end)

  it("declares that the request filter changes the body", function()
    local filter = require "kong.plugins.ai-file-sanitizer.filters.sanitize-file-upload"

    assert.is_true(filter.MODIFIES_REQUEST_BODY)
    assert.equal("REQ_TRANSFORMATION", filter.STAGE)
  end)
end)
