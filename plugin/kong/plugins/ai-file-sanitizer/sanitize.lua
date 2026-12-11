-- This software is copyright Kong Inc. and its licensors.
-- Use of the software is subject to the agreement between your organization
-- and Kong Inc. If there is no such agreement, use is governed by and
-- subject to the terms of the Kong Master Software License Agreement found
-- at https://konghq.com/enterprisesoftwarelicense/.
-- [ END OF LICENSE 0867164ffc95e54f04670b5169c09574bdbd9bba ]

-- One call to the sanitizer service for one uploaded file, plus the bookkeeping the
-- analytics filter and the log redaction read afterwards.
--
-- This module talks to `kong.llm.tools.jsonrpc_client` directly rather than reusing
-- `kong.plugins.ai-sanitizer.sanitizer`. The wire contract (`{text, msg_id}` list in, a
-- parallel list out) carries no assumption about where the text came from, and a plugin
-- must not load another plugin's private module.

local rpc_lib     = require("kong.llm.tools.jsonrpc_client")
local ai_plugin_ctx = require("kong.llm.plugin.ctx")
local EMPTY       = require("kong.tools.table").EMPTY


local _M = {}


local rpc_client = rpc_lib.new()


local SCHEMA = {
  sanitized        = "boolean",
  analyzer_results = "table",
  pii_identified   = "number",
  pii_sanitized    = "number",
  duration         = "number",
}


local get, set = ai_plugin_ctx.get_namespaced_accesors("ai-file-sanitizer", SCHEMA)


local byte = string.byte
local sub  = string.sub
local rep  = string.rep

local STAR = "*"


-- Where each character of `text` begins. A mask is cut on these offsets so it never splits a
-- multi-byte character and leaves half of one in a log -- a name in a script that needs them
-- costs more bytes than it does characters. Each width is read off the lead byte alone, and
-- what follows is taken on trust: a malformed sequence reads as fewer, longer characters, so
-- it masks more of the value rather than less.
local function char_starts(text)
  local starts, i, len = {}, 1, #text

  while i <= len do
    starts[#starts + 1] = i

    local b = byte(text, i)
    i = i + (b < 0xC0 and 1 or b < 0xE0 and 2 or b < 0xF0 and 3 or 4)
  end

  return starts
end


-- What a redacted value looks like in a log: its first and last character, everything between
-- them starred. Enough to tell two findings apart and to eyeball a misfiring pattern, without
-- reproducing the value. Two characters keep only the first, and one keeps none: revealing
-- both ends of a two-character value would reveal all of it.
local function redacted(text)
  local starts = char_starts(text)
  local n = #starts

  if n == 0 then
    return text
  end

  if n < 2 then
    return STAR
  end

  local first = sub(text, starts[1], starts[2] - 1)

  if n == 2 then
    return first .. STAR
  end

  return first .. rep(STAR, n - 2) .. sub(text, starts[n])
end
_M.redacted = redacted


-- Everything this module reads off the service's answer, checked before any of it is read.
-- Each field is dereferenced further down, so an answer shaped differently is a service this
-- plugin cannot account for. Whether the call goes through anyway stays `stop_on_error`'s
-- question; this only reports the shape.
local function check_answer(result)
  if type(result) ~= "table" then
    return "sanitizer service returned no result object"
  end

  local messages = result.text
  if type(messages) ~= "table" or #messages == 0 then
    return "no sanitized text returned"
  end

  for i, message in ipairs(messages) do
    if type(message) ~= "table" then
      return "sanitized entry " .. i .. " is not a table"
    end

    if type(message.sanitized_text) ~= "string" then
      return "sanitized entry " .. i .. " carries no text"
    end

    -- Kept for the log, and read back by the analytics filter, which indexes every one.
    if type(message.analyzer_results) ~= "table" then
      return "sanitized entry " .. i .. " carries no analyzer results"
    end

    for j, entry in ipairs(message.analyzer_results) do
      if type(entry) ~= "table" then
        return "sanitized entry " .. i .. " carries a malformed analyzer result " .. j
      end
    end
  end

  if type(result.identified_pii) ~= "table" then
    return "no identified PII list returned"
  end

  if type(result.anonymized_pii) ~= "table" then
    return "no anonymized PII list returned"
  end

  if type(result.duration) ~= "number" then
    return "no duration returned"
  end

  return nil
end


-- The connection settings of one call, as the shared client reads them. A fresh table each
-- time: the client writes the resolved `url` back onto the conf it is handed, and the plugin
-- conf is shared across requests.
local function call_conf(conf)
  return {
    host              = conf.host,
    port              = conf.port,
    scheme            = conf.scheme,
    timeout           = conf.timeout,
    keepalive_timeout = conf.keepalive_timeout,
    anonymize         = conf.anonymize,
    custom_patterns   = conf.custom_patterns,
    redact_type       = conf.redact_type,
    proxy_config      = conf.proxy_config,
  }
end


--- Add to a counter or append to a list, so a second call in one request accumulates.
local function add(key, value)
  local previous = get(key)

  if type(value) == "number" then
    return set(key, (previous or 0) + value)
  end

  if previous then
    for _, v in ipairs(value) do
      previous[#previous + 1] = v
    end
    return set(key, previous)
  end

  return set(key, value)
end


--- Sanitize one text and record what was found.
-- @tparam string text the uploaded file content
-- @tparam table conf the plugin configuration
-- @treturn table|nil the service result, or nil and an error
function _M.run(text, conf)
  local result, err = rpc_client:sanitize({ { text = text, msg_id = 1 } }, call_conf(conf))
  if not result then
    -- `sanitize` reports its own failures, but answers `{jsonrpc, id}` with no `result` at
    -- all without one, and a nil error would read as no reason in the caller's log.
    return nil, err or "no sanitizer result returned"
  end

  local shape_err = check_answer(result)
  if shape_err then
    return nil, shape_err
  end

  local analyzer_results = {}
  for _, message in ipairs(result.text) do
    for _, entry in ipairs(message.analyzer_results) do
      analyzer_results[#analyzer_results + 1] = entry
    end
  end

  set("sanitized", true)
  add("analyzer_results", analyzer_results)
  add("pii_identified", #result.identified_pii)
  add("duration", result.duration)
  -- A blocked upload anonymizes nothing: the file never reaches the provider in either form.
  add("pii_sanitized", conf.block_if_detected and 0 or #result.anonymized_pii)

  return result
end


--- Whether the service actually anonymized anything.
function _M.masked(result)
  return #result.anonymized_pii > 0
end


--- The text the service returned for the single entry this plugin sends.
function _M.sanitized_text(result)
  return result.text[1].sanitized_text
end


--- The analytics item the logging filter emits.
-- `original_text` is the one field that quotes what was found rather than describing it, so
-- it ships starred out. Grouping still keys off the real text, so masking never merges two
-- distinct findings.
function _M.stats(conf)
  local stats = {
    sanitized = get("pii_sanitized") or 0,
    identified = get("pii_identified") or 0,
    duration = get("duration") or 0,
  }

  if conf.skip_logging_sanitized_items then
    return stats
  end

  local position_of, items = {}, {}
  for _, result in ipairs(get("analyzer_results") or EMPTY) do
    -- An entry the service shaped differently carries nothing to report, so it is skipped
    -- rather than reported without it: a finding with no text to show is not something this
    -- log item can describe.
    local original_text = type(result) == "table" and result.original_text

    if type(original_text) == "string" then
      local position = position_of[original_text]
      if position then
        items[position].count = items[position].count + 1

      else
        items[#items + 1] = {
          original_text = redacted(original_text),
          redact_text   = result.redact_text,
          entity_type   = result.entity_type,
          count         = 1,
        }
        position_of[original_text] = #items
      end
    end
  end

  stats.sanitized_items = items

  return stats
end


--- Whether anything was sent to the service on this request.
function _M.sanitized()
  return get("sanitized") or false
end


return _M
