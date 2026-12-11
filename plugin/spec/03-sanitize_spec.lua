-- This software is copyright Kong Inc. and its licensors.
-- Use of the software is subject to the agreement between your organization
-- and Kong Inc. If there is no such agreement, use is governed by and
-- subject to the terms of the Kong Master Software License Agreement found
-- at https://konghq.com/enterprisesoftwarelicense/.
-- [ END OF LICENSE 0867164ffc95e54f04670b5169c09574bdbd9bba ]

-- The sanitizer call, the bookkeeping it feeds, and the log redaction.
--
-- The RPC client is stubbed through `package.loaded` so the suite runs without a PII service.

local calls
local answer


local client_stub = {
  new = function()
    return {
      sanitize = function(_, input, conf)
        calls[#calls + 1] = { input = input, conf = conf }
        return answer
      end,
    }
  end,
}


package.loaded["kong.llm.tools.jsonrpc_client"] = client_stub


local sanitize


local function result(fields)
  return {
    text = { {
      sanitized_text = fields.text or "sanitized",
      analyzer_results = fields.analyzer_results or {},
      msg_id = 1,
    } },
    identified_pii = fields.identified or {},
    anonymized_pii = fields.anonymized or {},
    duration = fields.duration or 7,
  }
end


local function conf(overrides)
  local base = {
    host = "pii.internal",
    port = 8080,
    scheme = "http",
    timeout = 10000,
    keepalive_timeout = 60000,
    anonymize = { "all_and_credentials" },
    redact_type = "placeholder",
    block_if_detected = false,
  }

  for k, v in pairs(overrides or {}) do
    base[k] = v
  end

  return base
end


describe("sanitize", function()

  lazy_setup(function()
    sanitize = require "kong.plugins.ai-file-sanitizer.sanitize"
  end)


  before_each(function()
    -- Each test reads the accumulated context, so it starts empty.
    ngx.ctx.ai_namespaced_ctx = nil
    calls = {}
    answer = result({})
  end)


  describe("run", function()
    it("sends the text in one call", function()
      assert.is_table(sanitize.run("my email is a@b.co", conf()))

      assert.equal(1, #calls)
      assert.same({ { text = "my email is a@b.co", msg_id = 1 } }, calls[1].input)
    end)

    it("passes a copy of the connection settings, not the plugin conf", function()
      -- The shared client writes the resolved url back onto the table it is handed, and the
      -- plugin conf is shared across requests.
      local original = conf()
      sanitize.run("x", original)

      assert.is_table(calls[1].conf)
      assert.not_equal(original, calls[1].conf)
      assert.equal("pii.internal", calls[1].conf.host)
      assert.equal(8080, calls[1].conf.port)
      assert.is_nil(original.url)
    end)

    it("returns the service result", function()
      local out = sanitize.run("x", conf())

      assert.equal("sanitized", out.text[1].sanitized_text)
    end)

    it("reports a transport failure", function()
      answer = nil
      local out, err = sanitize.run("x", conf())

      assert.is_nil(out)
      assert.equal("no sanitizer result returned", err)
    end)
  end)


  describe("answer shape", function()
    local function rejects(mutate, expected)
      local bad = result({})
      mutate(bad)

      answer = bad
      local out, err = sanitize.run("x", conf())

      assert.is_nil(out)
      assert.matches(expected, err, 1, true)
    end

    it("rejects an answer with no text list", function()
      rejects(function(r) r.text = nil end, "no sanitized text returned")
    end)

    it("rejects an empty text list", function()
      rejects(function(r) r.text = {} end, "no sanitized text returned")
    end)

    it("rejects an entry with no sanitized text", function()
      rejects(function(r) r.text[1].sanitized_text = nil end, "carries no text")
    end)

    it("rejects an entry with no analyzer results", function()
      rejects(function(r) r.text[1].analyzer_results = nil end, "no analyzer results")
    end)

    it("rejects a malformed analyzer result", function()
      rejects(function(r) r.text[1].analyzer_results = { "not a table" } end,
              "malformed analyzer result")
    end)

    it("rejects a missing identified list", function()
      rejects(function(r) r.identified_pii = nil end, "no identified PII list")
    end)

    it("rejects a missing anonymized list", function()
      rejects(function(r) r.anonymized_pii = nil end, "no anonymized PII list")
    end)

    it("rejects a missing duration", function()
      rejects(function(r) r.duration = nil end, "no duration")
    end)
  end)


  describe("bookkeeping", function()
    it("records that something was sanitized", function()
      sanitize.run("x", conf())

      assert.is_true(sanitize.sanitized())
    end)

    it("is not marked sanitized before a call", function()
      assert.is_false(sanitize.sanitized())
    end)

    it("counts the identified entities", function()
      answer = result({ identified = { "email", "phone" }, anonymized = { "email" } })
      sanitize.run("x", conf())

      local stats = sanitize.stats(conf())
      assert.equal(2, stats.identified)
      assert.equal(1, stats.sanitized)
      assert.equal(7, stats.duration)
    end)

    it("adds up across two calls in one request", function()
      answer = result({
        identified = { "email" },
        anonymized = { "email" },
        analyzer_results = { { original_text = "a@b.co", redact_text = "EMAIL_1",
                               entity_type = "email" } },
      })
      sanitize.run("first", conf())
      sanitize.run("second", conf())

      local stats = sanitize.stats(conf())
      assert.equal(2, stats.identified)
      assert.equal(2, stats.sanitized)
      assert.equal(14, stats.duration)
      -- The same value found twice in one request is one item with a count of two.
      assert.equal(1, #stats.sanitized_items)
      assert.equal(2, stats.sanitized_items[1].count)
    end)
  end)


  describe("block_if_detected", function()
    it("counts nothing as sanitized when a detection blocks", function()
      -- The file never reaches the provider in either form, so nothing was replaced in a
      -- request that shipped.
      answer = result({ identified = { "email" }, anonymized = { "email" } })
      sanitize.run("x", conf({ block_if_detected = true }))

      local stats = sanitize.stats(conf())
      assert.equal(1, stats.identified)
      assert.equal(0, stats.sanitized)
    end)
  end)


  describe("masked", function()
    it("is true when the service anonymized something", function()
      assert.is_true(sanitize.masked(result({ anonymized = { "email" } })))
    end)

    it("is false when the service found nothing", function()
      assert.is_false(sanitize.masked(result({})))
    end)
  end)


  describe("stats", function()
    local analyzer_results = {
      { original_text = "a@b.co", redact_text = "EMAIL_1", entity_type = "email" },
      { original_text = "a@b.co", redact_text = "EMAIL_1", entity_type = "email" },
      { original_text = "+15550100", redact_text = "PHONE_1", entity_type = "phone" },
    }

    it("groups repeated findings and counts them", function()
      answer = result({ identified = { "email" }, anonymized = { "email" },
                        analyzer_results = analyzer_results })
      sanitize.run("x", conf())

      local items = sanitize.stats(conf()).sanitized_items

      assert.equal(2, #items)
      assert.equal(2, items[1].count)
      assert.equal(1, items[2].count)
    end)

    it("stars out the original text, keeping its ends", function()
      -- `original_text` is the one field that quotes the value, and no shared log redaction
      -- knows this plugin's key, so it is masked here.
      answer = result({ identified = { "email" }, anonymized = { "email" },
                        analyzer_results = analyzer_results })
      sanitize.run("x", conf())

      local items = sanitize.stats(conf()).sanitized_items

      assert.equal("a****o", items[1].original_text)
      assert.equal("EMAIL_1", items[1].redact_text)
      assert.equal("email", items[1].entity_type)
    end)

    it("omits the items when skip_logging_sanitized_items is set", function()
      answer = result({ identified = { "email" }, anonymized = { "email" },
                        analyzer_results = analyzer_results })
      sanitize.run("x", conf())

      local stats = sanitize.stats(conf({ skip_logging_sanitized_items = true }))

      assert.is_nil(stats.sanitized_items)
      assert.equal(1, stats.sanitized)
    end)

    it("skips an entry the service shaped without text", function()
      answer = result({ identified = {}, anonymized = {},
                        analyzer_results = { { entity_type = "email" } } })
      sanitize.run("x", conf())

      assert.same({}, sanitize.stats(conf()).sanitized_items)
    end)

    it("reports no items when nothing was sanitized", function()
      local stats = sanitize.stats(conf())

      assert.equal(0, stats.sanitized)
      assert.equal(0, stats.identified)
      assert.equal(0, stats.duration)
    end)
  end)


  describe("redacted", function()
    it("keeps the ends of a long value", function()
      assert.equal("a****o", sanitize.redacted("a@b.co"))
    end)

    it("keeps only the first character of a two-character value", function()
      -- Keeping both ends of a two-character value would reveal all of it.
      assert.equal("a*", sanitize.redacted("ab"))
    end)

    it("reveals nothing of a single character", function()
      assert.equal("*", sanitize.redacted("a"))
    end)

    it("returns an empty value unchanged", function()
      assert.equal("", sanitize.redacted(""))
    end)

    it("does not split a multi-byte character", function()
      -- A four-byte emoji is one character, so the mask keeps a whole one at each end.
      local value = "\240\159\152\128abc\240\159\152\128"
      local masked = sanitize.redacted(value)

      assert.equal("\240\159\152\128***\240\159\152\128", masked)

      -- The middle is three stars, so neither end left a partial one behind.
      local middle = masked:sub(5, -5)
      assert.equal("***", middle)
    end)
  end)
end)
