-- This software is copyright Kong Inc. and its licensors.
-- Use of the software is subject to the agreement between your organization
-- and Kong Inc. If there is no such agreement, use is governed by and
-- subject to the terms of the Kong Master Software License Agreement found
-- at https://konghq.com/enterprisesoftwarelicense/.
-- [ END OF LICENSE 0867164ffc95e54f04670b5169c09574bdbd9bba ]

local file_upload = require "kong.plugins.ai-file-sanitizer.file_upload"


local MULTIPART_CT = 'multipart/form-data; boundary="----KongTestBoundary"'


-- Mirror the table shape `kong.request.get_body(..., true)` builds: field values at the top
-- level, per-part headers under `__extra` with lowercase keys, as the multipart library
-- emits them.
local function multipart_body(file_content, opts)
  opts = opts or {}

  local file_headers = {
    ["content-disposition"] = 'form-data; name="file"; filename="'
      .. (opts.filename or "upload.txt") .. '"',
  }
  if opts.mime then
    file_headers["content-type"] = opts.mime
  end

  return {
    file = file_content,
    purpose = opts.purpose or "assistants",
    __extra = {
      file = { { value = file_content, headers = file_headers } },
      purpose = { { value = opts.purpose or "assistants", headers = {
        ["content-disposition"] = 'form-data; name="purpose"',
      } } },
    },
  }
end


describe("file_upload", function()

  describe("is_file_upload", function()
    it("accepts a file part and a purpose part", function()
      assert.is_true(file_upload.is_file_upload(multipart_body("hello"), MULTIPART_CT))
    end)

    it("rejects a JSON body", function()
      assert.is_false(file_upload.is_file_upload({ file = "x", purpose = "f" },
                                                 "application/json"))
    end)

    it("rejects an audio transcription, which carries file but no purpose", function()
      -- The two routes are both multipart with a `file` part, so the pair is what tells
      -- them apart.
      local body = multipart_body("audio", { purpose = nil })
      body.purpose = nil

      assert.is_false(file_upload.is_file_upload(body, MULTIPART_CT))
    end)

    it("rejects a body with a non-string purpose", function()
      local body = multipart_body("hello")
      body.purpose = { "assistants" }

      assert.is_false(file_upload.is_file_upload(body, MULTIPART_CT))
    end)

    it("rejects a nil body and a nil content type", function()
      assert.is_false(file_upload.is_file_upload(nil, MULTIPART_CT))
      assert.is_false(file_upload.is_file_upload(multipart_body("x"), nil))
    end)

    it("tolerates a quoted boundary", function()
      assert.is_true(file_upload.is_file_upload(multipart_body("x"), MULTIPART_CT))
    end)
  end)


  describe("resolve_mime", function()
    it("prefers a specific part content type", function()
      local mime = file_upload.resolve_mime(multipart_body("x", {
        mime = "text/csv", filename = "data.txt",
      }))

      assert.equal("text/csv", mime)
    end)

    it("strips the parameters of a part content type", function()
      local mime = file_upload.resolve_mime(multipart_body("x", {
        mime = "text/plain; charset=utf-8",
      }))

      assert.equal("text/plain", mime)
    end)

    it("falls back to the extension when curl sends application/octet-stream", function()
      -- curl cannot know .jsonl or .md, so the filename is the only reliable signal.
      for _, case in ipairs({
        { "notes.jsonl", "application/jsonl" },
        { "readme.md", "text/markdown" },
        { "data.ndjson", "application/x-ndjson" },
        { "rows.csv", "text/csv" },
        { "plain.txt", "text/plain" },
      }) do
        local mime = file_upload.resolve_mime(multipart_body("x", {
          mime = "application/octet-stream", filename = case[1],
        }))

        assert.equal(case[2], mime, "wrong type for " .. case[1])
      end
    end)

    it("is case-insensitive on the extension", function()
      local mime = file_upload.resolve_mime(multipart_body("x", {
        mime = "application/octet-stream", filename = "NOTES.JSONL",
      }))

      assert.equal("application/jsonl", mime)
    end)

    it("falls back to the extension when the part carries no content type", function()
      local mime = file_upload.resolve_mime(multipart_body("x", { filename = "readme.md" }))

      assert.equal("text/markdown", mime)
    end)

    it("keeps octet-stream when the extension is unknown", function()
      local mime = file_upload.resolve_mime(multipart_body("x", {
        mime = "application/octet-stream", filename = "archive.xyz",
      }))

      assert.equal("application/octet-stream", mime)
    end)

    it("returns nil when the body carries no part headers", function()
      local body = multipart_body("x")
      body.__extra = nil

      assert.is_nil(file_upload.resolve_mime(body))
    end)
  end)


  describe("filename", function()
    local function filename_of(disposition)
      local body = multipart_body("x")
      body.__extra.file[1].headers["content-disposition"] = disposition

      local _, filename = file_upload.resolve_mime(body)
      return filename
    end

    it("reads a quoted filename", function()
      assert.equal("upload.txt", filename_of('form-data; name="file"; filename="upload.txt"'))
    end)

    it("reads an unquoted filename", function()
      assert.equal("upload.txt", filename_of('form-data; name="file"; filename=upload.txt'))
    end)

    it("keeps only the basename of a full path", function()
      -- The specification asks for a basename but a client may send a path.
      assert.equal("upload.txt",
                   filename_of('form-data; name="file"; filename="../../etc/upload.txt"'))
      assert.equal("upload.txt",
                   filename_of('form-data; name="file"; filename="C:\\tmp\\upload.txt"'))
    end)

    it("is nil when there is no filename", function()
      assert.is_nil(filename_of('form-data; name="file"'))
    end)

    it("is nil for an empty filename", function()
      assert.is_nil(filename_of('form-data; name="file"; filename=""'))
    end)
  end)


  describe("mime_allowed", function()
    local conf = { file_mime_allowlist = { "text/plain", "application/jsonl" } }

    it("matches a listed type", function()
      assert.is_true(file_upload.mime_allowed(conf, "text/plain"))
    end)

    it("rejects an unlisted type", function()
      assert.is_false(file_upload.mime_allowed(conf, "image/png"))
    end)

    it("rejects a nil type", function()
      assert.is_false(file_upload.mime_allowed(conf, nil))
    end)

    it("rejects when the allowlist is absent", function()
      assert.is_false(file_upload.mime_allowed({}, "text/plain"))
    end)
  end)


  describe("has_multiple_files", function()
    it("is false for a single file part", function()
      assert.is_false(file_upload.has_multiple_files(multipart_body("x")))
    end)

    it("is true when the part repeats", function()
      local body = multipart_body("x")
      body.file = { "first", "second" }

      assert.is_true(file_upload.has_multiple_files(body))
    end)
  end)


  describe("masked_body", function()
    local body = multipart_body("my email is a@b.co")

    it("replaces the file and keeps the other fields", function()
      local masked = file_upload.masked_body(body, "my email is EMAIL_1")

      assert.equal("my email is EMAIL_1", masked.file)
      assert.equal("assistants", masked.purpose)
    end)

    it("shares the part headers rather than copying them", function()
      local masked = file_upload.masked_body(body, "x")

      assert.equal(body.__extra, masked.__extra)
    end)

    it("does not modify the body it was handed", function()
      file_upload.masked_body(body, "x")

      assert.equal("my email is a@b.co", body.file)
    end)

    it("survives the encoder deleting __extra from its argument", function()
      -- kong.service.request.set_body removes `__extra` from the table it is handed, so the
      -- mask must not be written onto the in-use table: the headers would be gone before the
      -- driver re-encodes the request.
      local masked = file_upload.masked_body(body, "x")
      masked.__extra = nil

      assert.is_table(body.__extra)
      assert.is_table(body.__extra.file)
    end)
  end)
end)
