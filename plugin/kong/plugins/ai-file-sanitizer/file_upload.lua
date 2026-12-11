-- This software is copyright Kong Inc. and its licensors.
-- Use of the software is subject to the agreement between your organization
-- and Kong Inc. If there is no such agreement, use is governed by and
-- subject to the terms of the Kong Master Software License Agreement found
-- at https://konghq.com/enterprisesoftwarelicense/.
-- [ END OF LICENSE 0867164ffc95e54f04670b5169c09574bdbd9bba ]

-- The shape of a `llm/v1/files` upload, read off the multipart body that
-- `kong.request.get_body(..., true)` produces: field values at the top level, per-part
-- headers under `__extra`.

local mime_type_is = require("kong.tools.mime_type").is_type


local _M = {}


-- curl sends application/octet-stream for every extension unknown to the system MIME
-- database, which includes .jsonl and .md. The filename is the only reliable type signal
-- for those formats.
_M.MIME_BY_EXTENSION = {
  ["txt"]      = "text/plain",
  ["text"]     = "text/plain",
  ["md"]       = "text/markdown",
  ["markdown"] = "text/markdown",
  ["csv"]      = "text/csv",
  ["json"]     = "application/json",
  ["jsonl"]    = "application/jsonl",
  ["ndjson"]   = "application/x-ndjson",
}


-- The headers of the first `file` part, or nil when the body carries none. A repeated part
-- arrives as an array, so the caller checks the type before indexing.
local function file_part_headers(request_table)
  local extra = request_table.__extra
  if type(extra) ~= "table"
     or type(extra.file) ~= "table"
     or type(extra.file[1]) ~= "table" then
    return nil
  end

  return extra.file[1].headers
end


-- The basename of the uploaded file. A client can send a full path although the
-- specification asks for a basename, so only the last segment is kept.
local function filename_from_headers(headers)
  local cd = headers and headers["content-disposition"]
  if type(cd) ~= "string" then
    return nil
  end

  local filename = cd:match('filename="([^"]+)"')
  if not filename then
    -- The unquoted form must not match the opening quote of an empty quoted value, or
    -- `filename=""` would parse as the two-character name `""`.
    filename = cd:match('filename=([^;%s"]+)')
  end

  if filename then
    filename = filename:match("([^/\\]+)$")
  end

  if not filename or filename == "" then
    return nil
  end

  return filename
end


local function mime_from_headers(headers)
  local ct = headers and headers["content-type"]
  if type(ct) ~= "string" or ct == "" then
    return nil
  end

  -- Strip parameters: "text/plain; charset=utf-8" -> "text/plain".
  local mime = ct:match("^%s*([^;%s]+)")
  return mime and mime:lower() or nil
end


--- The MIME type of the uploaded file, with the filename it was read from.
-- A specific part Content-Type wins. The generic application/octet-stream, and a missing
-- header, fall back to the filename extension, because that is where curl hides the real
-- type of a .jsonl or .md file.
-- @tparam table request_table the parsed multipart body
-- @treturn string|nil the MIME type
-- @treturn string|nil the basename of the uploaded file
function _M.resolve_mime(request_table)
  local headers = file_part_headers(request_table)
  local mime = mime_from_headers(headers)
  local filename = filename_from_headers(headers)

  if mime and mime ~= "application/octet-stream" then
    return mime, filename
  end

  if not filename then
    return mime, filename
  end

  local extension = filename:match("%.([%w%-]+)$")
  if extension then
    local by_extension = _M.MIME_BY_EXTENSION[extension:lower()]
    if by_extension then
      return by_extension, filename
    end
  end

  return mime, filename
end


--- Whether the configured allowlist carries this MIME type.
function _M.mime_allowed(conf, mime)
  local allowlist = conf.file_mime_allowlist
  if type(allowlist) ~= "table" or type(mime) ~= "string" then
    return false
  end

  for i = 1, #allowlist do
    if allowlist[i]:lower() == mime then
      return true
    end
  end

  return false
end


--- Whether this body is a `llm/v1/files` upload.
--
-- The route shape carries a `file` part and a `purpose` part. Audio transcription also
-- carries a `file` part but no `purpose`, so the pair is what identifies this route, and
-- `purpose` alone is not enough: it is any string at this point, and the value is the
-- upstream's to validate.
--
-- The content type is a parameter so a caller reads it once from the request, and so unit
-- tests can pass one directly.
-- @tparam table request_table the parsed body
-- @tparam string content_type the client's Content-Type header
-- @treturn boolean
function _M.is_file_upload(request_table, content_type)
  if type(request_table) ~= "table" then
    return false
  end

  if not mime_type_is(content_type, "multipart", "form-data") then
    return false
  end

  return request_table.file ~= nil
     and type(request_table.purpose) == "string"
end


--- Whether the body carries more than one `file` part.
-- A repeated part arrives as an array, and only the first one can be sent to the service,
-- so the caller refuses the request instead of sanitizing half of it.
function _M.has_multiple_files(request_table)
  return type(request_table.file) ~= "string"
end


--- The body with the uploaded file replaced by its sanitized text.
--
-- The copy is shallow on purpose. `__extra` holds the per-part headers, and the multipart
-- encoder reads it and then deletes it from the table it is handed, so the caller must keep
-- the original in-use table intact: a deep copy would drop the headers the encoder needs,
-- and passing the original would strip them before the driver turns the table into bytes.
-- @tparam table request_table the parsed body
-- @tparam string sanitized_text the text the service returned
-- @treturn table a new table, safe to hand to the encoder
function _M.masked_body(request_table, sanitized_text)
  local masked = {}
  for k, v in pairs(request_table) do
    masked[k] = v
  end

  masked.file = sanitized_text

  return masked
end


return _M
