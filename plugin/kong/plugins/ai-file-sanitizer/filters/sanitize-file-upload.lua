-- This software is copyright Kong Inc. and its licensors.
-- Use of the software is subject to the agreement between your organization
-- and Kong Inc. If there is no such agreement, use is governed by and
-- subject to the terms of the Kong Master Software License Agreement found
-- at https://konghq.com/enterprisesoftwarelicense/.
-- [ END OF LICENSE 0867164ffc95e54f04670b5169c09574bdbd9bba ]

-- The request-side filter: sanitizes the text content of a `llm/v1/files` upload.
--
-- It runs behind `normalize-request`, which is what makes the target conf -- and therefore
-- `route_type` -- readable. `MODIFIES_REQUEST_BODY` seats it ahead of the body writers, so
-- the framework still owns the wire write on every path but the one below.
--
-- A masked upload is multipart, not JSON, so this filter writes the bytes itself and raises
-- `request_body_final` to keep the JSON writers off them. That holds for both write paths:
--   * driver transform (openai/azure/kimi), where the serialize-request branch would re-encode
--     the table as multipart with the client's boundary anyway, and
--   * native passthrough (bedrock mantle), where that branch would call set_json_body and ship
--     the body as JSON with the internal `__extra` part headers as a member.
-- The claim cannot be unconditional: `validate_final_body_writer` refuses to start Kong when
-- two filters claim it, and `ai-prompt-compressor` claims it in every bundled gateway.

local ai_plugin_ctx = require("kong.llm.plugin.ctx")
local file_upload   = require("kong.plugins.ai-file-sanitizer.file_upload")
local sanitize      = require("kong.plugins.ai-file-sanitizer.sanitize")
local payloads      = require("kong.llm.tools.payloads")

local _, set_global_ctx = ai_plugin_ctx.get_global_accessors("ai-file-sanitizer")


local _M = {
  NAME = "sanitize-file-upload",
  STAGE = "REQ_TRANSFORMATION",
  DESCRIPTION = "sanitize the text content of a llm/v1/files upload",
  MODIFIES_REQUEST_BODY = true,
}


local BLOCKED_BY_DETECTION = "PII data detected in the uploaded file"


local function exit(status, body)
  return kong.response.exit(status, body)
end


--- Report a block the way the guardrails do, so one client reads the same shapes everywhere.
local function reject(conf, message, detail)
  if conf.rejection_mode == "stealth" then
    return exit(403, payloads.simple_error("request forbidden"))

  elseif conf.rejection_mode == "verbose" then
    return exit(403, payloads.verbose_error("guardrail_rejected", _M.NAME, message,
                                            "GUARDRAIL_BLOCKED", detail))
  end

  -- "none": the pre-existing shape, a plain 400.
  return exit(400, payloads.simple_error(message))
end


--- An error from the service, or a shape this plugin cannot read.
-- `stop_on_error` decides whether that refuses the upload or lets it through uninspected.
-- Returns nothing: either `kong.response.exit` has taken over, or the caller carries on.
local function bail(conf, err, when_)
  kong.log.err("ai-file-sanitizer: ", when_, ": ", tostring(err))

  if conf.stop_on_error then
    return exit(500, payloads.simple_error("failed to sanitize the uploaded file: " ..
                                           tostring(err)))
  end
end


--- Write the masked upload as multipart, keeping the client's boundary and per-part headers.
-- The shallow copy is load-bearing: the encoder reads `__extra` and deletes it from the table
-- it is handed, so the in-use table has to keep its own copy of those headers.
local function ship_multipart(request_table, content_type)
  local parts = {}
  for k, v in pairs(request_table) do
    parts[k] = v
  end

  kong.service.request.set_body(parts, content_type)

  -- On the driver path `serialize-request` re-encodes the in-use body table and ignores
  -- `request_body_final`, which only the native-passthrough branch reads. Publish the masked
  -- table as the in-use body too, or the original upload is what reaches the provider.
  ai_plugin_ctx.set_request_body_table_inuse(request_table, _M.NAME)

  set_global_ctx("request_content_modified", true)
  set_global_ctx("request_body_final", true)
end


--- Whether the target takes the native passthrough path, which is the only case that needs
-- the final-writer claim. Read off the plan `normalize-request` left behind.
local function native_passthrough()
  if not ai_plugin_ctx.has_namespace("normalize-request") then
    return false
  end

  local plan = ai_plugin_ctx.get_namespaced_ctx("normalize-request", "body_plan")
  return plan ~= nil and plan.driver_transform == false
end


function _M:run(conf)
  -- A balancer retry re-enters this filter. The upload was sanitized on the first pass and
  -- the service must not be called again: a retry changes the target, not the file.
  if ngx.get_phase() == "balancer" then
    return true
  end

  -- The model conf carries the route shape and nothing of this plugin's own config: on an AI
  -- Gateway model it is the model's conf, built by `merge-models-conf`, and replacing `conf`
  -- with it would leave every field below (the allowlist, the service, rejection_mode) nil.
  -- Read the route type from it and keep the plugin conf for everything else.
  local model_conf = ai_plugin_ctx.get_current_model_conf()
  local route_type = (model_conf and model_conf.route_type) or conf.route_type

  -- The route shape is the cheap gate, and it is also the one that holds when no proxy is on
  -- the route and there is no plan to read.
  if route_type ~= "llm/v1/files" then
    return true
  end

  local content_type = kong.request.get_header("Content-Type")
  local request_table = ai_plugin_ctx.get_request_body_table_inuse()

  if not file_upload.is_file_upload(request_table, content_type) then
    return true
  end

  -- Without the claim, a native passthrough target would have its upload re-encoded as JSON
  -- by the body writer, with the internal part headers as a member of the JSON body. Skip
  -- instead: an unsanitized upload is a known gap, a corrupt one is a broken request.
  if native_passthrough() and not _M.WRITES_FINAL_REQUEST_BODY then
    kong.log.warn("ai-file-sanitizer: skipping this upload because the target takes the native " ..
                  "passthrough path and this gateway cannot claim the final request body " ..
                  "(ai-prompt-compressor is enabled); the file is forwarded unsanitized")
    return true
  end

  if file_upload.has_multiple_files(request_table) then
    -- Only the first part can reach the service, so half an upload must not be forwarded.
    bail(conf, "file upload sanitization supports a single file part only",
         "unsupported upload shape")
    return true
  end

  local mime, filename = file_upload.resolve_mime(request_table)
  if not file_upload.mime_allowed(conf, mime) then
    if conf.on_unsupported_file == "bypass" then
      kong.log.warn("ai-file-sanitizer: forwarding ", tostring(filename), " unsanitized, its ",
                    "type ", tostring(mime), " is not in file_mime_allowlist")
      return true
    end

    local reason = "the type of the uploaded file is not allowed for sanitization"
    return reject(conf, reason, { file_mime = mime, filename = filename })
  end

  local max_size = conf.max_file_size
  if type(max_size) == "number" and max_size > 0 and #request_table.file > max_size then
    if conf.on_unsupported_file == "bypass" then
      kong.log.warn("ai-file-sanitizer: forwarding ", tostring(filename), " unsanitized, it is ",
                    #request_table.file, " bytes and max_file_size is ", max_size)
      return true
    end

    -- One upload travels in one call, so a file past the limit would only time out.
    return reject(conf, "the uploaded file is larger than max_file_size",
                  { file_size = #request_table.file, max_file_size = max_size })
  end

  local result, err = sanitize.run(request_table.file, conf)
  if not result then
    if bail(conf, err, "the sanitizer call failed") then
      return true
    end

    -- stop_on_error is false: forward the file as it arrived.
    return true
  end

  local masked = sanitize.masked(result)
  if conf.block_if_detected and masked then
    local detail = {
      pii_count = #result.identified_pii,
      identified_pii_types = result.identified_pii,
      filename = filename,
    }

    if conf.continue_on_detection then
      kong.log.warn("ai-file-sanitizer: ", BLOCKED_BY_DETECTION, " and continue_on_detection is on")
      -- Fall through without masking: the caller asked for detection only.
      return true
    end

    return reject(conf, BLOCKED_BY_DETECTION, detail)
  end

  if not masked then
    kong.log.debug("ai-file-sanitizer: no PII found in ", tostring(filename))
    return true
  end

  ship_multipart(file_upload.masked_body(request_table, sanitize.sanitized_text(result)),
                 content_type)

  return true
end


return _M
