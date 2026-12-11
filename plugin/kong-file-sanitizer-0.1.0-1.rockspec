local plugin_name = "ai-file-sanitizer"
local package_name = "kong-file-sanitizer"
local package_version = "0.1.0"
local rockspec_revision = "1"

local github_account_name = "Kong"
local github_repo_name = "kong-file-sanitizer"

package = package_name
version = package_version .. "-" .. rockspec_revision
supported_platforms = { "linux", "macosx" }

source = {
  url = "git+https://github.com/"..github_account_name.."/"..github_repo_name..".git",
  branch = "main",
}

description = {
  summary = "Sanitize PII in AI Gateway file uploads (llm/v1/files) before they "..
            "reach the upstream provider.",
  homepage = "https://"..github_account_name..".github.io/"..github_repo_name,
  license = "Proprietary",
}

dependencies = {
}

build = {
  type = "builtin",
  modules = {
    ["kong.plugins."..plugin_name..".handler"] = "kong/plugins/"..plugin_name.."/handler.lua",
    ["kong.plugins."..plugin_name..".schema"] = "kong/plugins/"..plugin_name.."/schema.lua",
    ["kong.plugins."..plugin_name..".config_fields"] = "kong/plugins/"..plugin_name.."/config_fields.lua",
    ["kong.plugins."..plugin_name..".custom-policy-schema"] = "kong/plugins/"..plugin_name.."/custom-policy-schema.lua",
    ["kong.plugins."..plugin_name..".final_body"] = "kong/plugins/"..plugin_name.."/final_body.lua",
    ["kong.plugins."..plugin_name..".file_upload"] = "kong/plugins/"..plugin_name.."/file_upload.lua",
    ["kong.plugins."..plugin_name..".sanitize"] = "kong/plugins/"..plugin_name.."/sanitize.lua",
    ["kong.plugins."..plugin_name..".filters.sanitize-file-upload"] = "kong/plugins/"..plugin_name.."/filters/sanitize-file-upload.lua",
    ["kong.plugins."..plugin_name..".filters.serialize-analytics"] = "kong/plugins/"..plugin_name.."/filters/serialize-analytics.lua",
  }
}
