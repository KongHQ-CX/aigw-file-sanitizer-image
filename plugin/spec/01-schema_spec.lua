-- This software is copyright Kong Inc. and its licensors.
-- Use of the software is subject to the agreement between your organization
-- and Kong Inc. If there is no such agreement, use is governed by and
-- subject to the terms of the Kong Master Software License Agreement found
-- at https://konghq.com/enterprisesoftwarelicense/.
-- [ END OF LICENSE 0867164ffc95e54f04670b5169c09574bdbd9bba ]

-- Validates the plugin config against the real Kong metaschema, and holds the two schema
-- documents together.
--
-- `spec.helpers` is not used on purpose: it boots the PDK, which needs the full nginx test
-- harness, and the AI Gateway distribution image ships no test infrastructure. Building the
-- schema directly is both available here and closer to what Konnect checks when it registers
-- `custom-policy-schema.lua` as an AI Custom Policy schema.

local Schema = require "kong.db.schema"
local schema_def = require "kong.plugins.ai-file-sanitizer.schema"
local custom_policy_schema = require "kong.plugins.ai-file-sanitizer.custom-policy-schema"
local config_fields = require "kong.plugins.ai-file-sanitizer.config_fields"


local schema


local function fields_of(document)
  for _, entry in ipairs(document.fields) do
    if entry.config then
      local fields = {}
      for _, field in ipairs(entry.config.fields) do
        local name, definition = next(field)
        fields[name] = definition
      end
      return fields
    end
  end
end


local function names_of(fields)
  local names = {}
  for name in pairs(fields) do
    names[#names + 1] = name
  end
  table.sort(names)
  return names
end


local function default_config()
  return {
    protocols = { "http" },
    config = {
      host = "localhost",
      port = 8080,
      scheme = "http",
      anonymize = { "all_and_credentials" },
    },
  }
end


local function with_config(overrides)
  local entity = default_config()
  for k, v in pairs(overrides) do
    entity.config[k] = v
  end
  return entity
end


--- Run the metaschema, defaults included, the way the DAO does on insert.
local function validate(entity)
  local filled, fill_err = schema:process_auto_fields(entity, "insert", true)
  if not filled then
    return nil, fill_err
  end

  local ok, err = schema:validate(filled)
  if not ok then
    return nil, err
  end

  return filled
end


--- The message the metaschema produced for a named config field, or nil.
local function field_error(err, field)
  if type(err) ~= "table" then
    return nil
  end

  local config = err.config
  return type(config) == "table" and config[field] or nil
end


-- Everything Konnect refuses to find anywhere in a custom policy schema.
local BANNED = {
  custom_validator = true,
  custom_entity_check = true,
}


local function find_banned(value, path, found)
  if type(value) ~= "table" then
    return found
  end

  for k, v in pairs(value) do
    if BANNED[k] then
      found[#found + 1] = path .. "." .. tostring(k)
    end

    if type(v) == "table" then
      find_banned(v, path .. "." .. tostring(k), found)
    end
  end

  return found
end


describe("ai-file-sanitizer schema", function()

  lazy_setup(function()
    schema = assert(Schema.new(schema_def))
  end)


  describe("defaults", function()
    it("accepts a minimal config", function()
      assert.is_table(validate(default_config()))
    end)

    it("defaults the sanitizer endpoint to a local service", function()
      local fields = fields_of(schema_def)
      assert.equal("localhost", fields.host.default)
      assert.equal(8080, fields.port.default)
      assert.equal("http", fields.scheme.default)
    end)

    it("defaults anonymize to all_and_credentials, as ai-sanitizer does", function()
      -- Same default on purpose: a config copied from ai-sanitizer must not silently start
      -- masking less.
      assert.same({ "all_and_credentials" }, fields_of(schema_def).anonymize.default)
    end)

    it("defaults to rejecting an upload it cannot inspect", function()
      local fields = fields_of(schema_def)
      assert.is_true(fields.stop_on_error.default)
      assert.equal("reject", fields.on_unsupported_file.default)
      assert.is_false(fields.block_if_detected.default)
      assert.equal("none", fields.rejection_mode.default)
    end)

    it("defaults the allowlist to text-like formats only", function()
      assert.same({
        "text/plain", "text/markdown", "text/csv", "application/json", "application/jsonl",
      }, fields_of(schema_def).file_mime_allowlist.default)
    end)

    it("caps one sanitizer call at a size a single RPC can finish", function()
      -- One upload travels in one call, so the cap is what stops a multi-megabyte upload from
      -- timing out.
      assert.equal(4194304, fields_of(schema_def).max_file_size.default)
    end)

    it("applies its defaults on insert", function()
      local entity = assert(validate(default_config()))

      assert.equal(4194304, entity.config.max_file_size)
      assert.equal("reject", entity.config.on_unsupported_file)
      assert.is_true(entity.config.stop_on_error)
      assert.equal(5, #entity.config.file_mime_allowlist)
    end)
  end)


  describe("validation", function()
    it("rejects an unknown rejection_mode", function()
      assert.is_nil(validate(with_config({ rejection_mode = "loud" })))
    end)

    it("rejects an unknown on_unsupported_file", function()
      assert.is_nil(validate(with_config({ on_unsupported_file = "ignore" })))
    end)

    it("rejects an unknown anonymize type", function()
      assert.is_nil(validate(with_config({ anonymize = { "not_a_type" } })))
    end)

    it("rejects an empty anonymize list", function()
      assert.is_nil(validate(with_config({ anonymize = {} })))
    end)

    it("rejects an empty allowlist", function()
      assert.is_nil(validate(with_config({ file_mime_allowlist = {} })))
    end)

    it("rejects a negative max_file_size", function()
      assert.is_nil(validate(with_config({ max_file_size = -1 })))
    end)

    it("accepts 0 as no size limit", function()
      assert.is_table(validate(with_config({ max_file_size = 0 })))
    end)

    it("rejects a port outside the valid range", function()
      assert.is_nil(validate(with_config({ port = 70000 })))
      assert.is_nil(validate(with_config({ port = -1 })))
    end)
  end)


  describe("custom patterns", function()
    it("requires custom_patterns when custom is selected", function()
      local entity, err = validate(with_config({ anonymize = { "custom" } }))

      assert.is_nil(entity)
      -- The metaschema reports the missing field by name, so an operator can act on it.
      assert.is_truthy(field_error(err, "custom_patterns"),
                       "expected a custom_patterns error")
    end)

    it("accepts custom_patterns alongside custom", function()
      local entity = validate(with_config({
        anonymize = { "custom" },
        custom_patterns = { { name = "ticket", regex = "TCK-%d{5}", score = 1 } },
      }))

      assert.is_table(entity)
      assert.equal(1, #entity.config.custom_patterns)
    end)

    it("accepts custom_patterns without custom", function()
      -- A config may carry patterns it does not currently select; the check is one way.
      assert.is_table(validate(with_config({
        anonymize = { "email" },
        custom_patterns = { { name = "ticket", regex = "TCK-%d{5}", score = 1 } },
      })))
    end)

    it("resolves the score default", function()
      local entity = validate(with_config({
        anonymize = { "custom" },
        custom_patterns = { { name = "ticket", regex = "TCK-%d{5}" } },
      }))

      assert.is_table(entity)
      assert.equal(0.5, entity.config.custom_patterns[1].score)
    end)
  end)


  describe("AI Custom Policy schema", function()
    it("names the plugin the policy registers under", function()
      assert.equal("ai-file-sanitizer", custom_policy_schema.name)
      assert.equal(schema_def.name, custom_policy_schema.name)
    end)

    it("carries no construct Konnect refuses", function()
      local found = find_banned(custom_policy_schema, "schema", {})
      assert.same({}, found)
    end)

    it("does not name a refused construct anywhere in its text, comments included", function()
      -- Konnect matches the names in the uploaded document text, not in the evaluated
      -- table: a comment that mentions one is refused with a 400 just like the field.
      local path = assert(package.searchpath("kong.plugins.ai-file-sanitizer.custom-policy-schema",
                                             package.path))
      local f = assert(io.open(path, "r"))
      local text = f:read("*a")
      f:close()

      for name in pairs(BANNED) do
        assert.is_nil(text:find(name, 1, true), path .. " mentions " .. name)
      end
    end)

    it("builds as a Kong schema", function()
      assert.is_table(assert(Schema.new(custom_policy_schema)))
    end)

    it("declares the same fields as the plugin, minus the forward proxy", function()
      -- The custom policy document is literal because Konnect evaluates it without this
      -- repository's modules, so this comparison is what keeps the two in step.
      local plugin = names_of(fields_of(schema_def))
      local policy = names_of(fields_of(custom_policy_schema))

      local expected = {}
      for _, name in ipairs(plugin) do
        if name ~= "proxy_config" then
          expected[#expected + 1] = name
        end
      end

      assert.same(expected, policy)
    end)

    it("declares each shared field identically", function()
      local plugin = fields_of(schema_def)
      local policy = fields_of(custom_policy_schema)

      -- The attributes that change behavior for an operator.
      local compared = { "type", "required", "default", "one_of", "between", "gt", "len_min",
                        "elements" }

      for name, definition in pairs(policy) do
        for _, attribute in ipairs(compared) do
          assert.same(plugin[name][attribute], definition[attribute],
                      "field '" .. name .. "' differs on " .. attribute)
        end
      end
    end)

    it("declares the same entity checks", function()
      assert.same(schema_def.entity_checks, custom_policy_schema.entity_checks)
    end)

    it("uses only declarative entity checks that name declared fields", function()
      local fields = fields_of(custom_policy_schema)

      for _, check in ipairs(custom_policy_schema.entity_checks or {}) do
        local cond = assert(check.conditional, "only declarative checks are allowed")

        for _, key in ipairs({ "if_field", "then_field" }) do
          local field = assert(cond[key]:match("^config%.(.+)$"),
                               "entity check path is not under config: " .. cond[key])
          assert.is_truthy(fields[field], "entity check names an undeclared field: " .. field)
        end
      end
    end)

    it("declares every field with a description an operator can read", function()
      for name, definition in pairs(fields_of(custom_policy_schema)) do
        assert.is_string(definition.description, "field " .. name .. " has no description")
      end
    end)
  end)


  describe("config_fields", function()
    it("omits the forward proxy only when asked", function()
      local function has(fields, wanted)
        for _, field in ipairs(fields) do
          if next(field) == wanted then
            return true
          end
        end
        return false
      end

      assert.is_true(has(config_fields.build(), "proxy_config"))
      assert.is_false(has(config_fields.build({ proxy_config = false }), "proxy_config"))
    end)

    it("declares no recover_redacted", function()
      -- The placeholder mapping is request-scoped, and the file is stored upstream while a
      -- files response carries no content. There is nothing to recover from.
      assert.is_nil(fields_of(schema_def).recover_redacted)
    end)
  end)
end)
