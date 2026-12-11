# Development

## Testing

The plugin requires `kong.llm.plugin.base`, which is AI Gateway code, so the stock Kong image
does not have it. Run the suite against an AI Gateway image:

```shell
KONG_IMAGE=kong/kong-ai-gateway:2.3.1 pongo build
KONG_IMAGE=kong/kong-ai-gateway:2.3.1 pongo run
```

`pongo run` with no argument runs every file under `spec/`. To run one:

```shell
KONG_IMAGE=kong/kong-ai-gateway:2.3.1 pongo run spec/05-filter_order_spec.lua
```

### Why the specs do not use `spec.helpers`

`spec.helpers` boots the full PDK, which needs the nginx test harness. The AI Gateway
distribution image ships neither `bin/busted`'s supporting helpers nor the shared dictionaries
that harness needs, so a spec that requires `spec.helpers` fails with
`attempt to index local 'shm' (a nil value)`.

The suites therefore load the Kong modules directly:

- `spec/support/kong_stub.lua` sets `_G._TEST` and installs a minimal `kong` global. Both must
  happen before `kong.llm.plugin.base` is first required, because `_TEST` is what makes
  `base.lua` expose `get_order` and `get_stage_order`, and the order it reads is built once per
  process.
- The RPC client is stubbed through `package.loaded`, so no PII service is needed.
- Schemas are validated with `Schema.new(...)` and `:process_auto_fields(...)`, which is the
  same pair the DAO runs on insert.

### What the suites cover

| File | Covers |
|---|---|
| `01-schema_spec.lua` | defaults, validation, the `custom`/`custom_patterns` rule, and that `custom-policy-schema.lua` matches `schema.lua` |
| `02-file_upload_spec.lua` | MIME resolution, filename parsing, allowlist, the masked body |
| `03-sanitize_spec.lua` | the RPC call, answer validation, counters, log redaction |
| `04-handler_spec.lua` | the final-body claim decision, and the priority |
| `05-filter_order_spec.lua` | the merged AI order, against a real gateway |

`05` is the one that protects the design. It asserts
`normalize-request < sanitize-file-upload < serialize-request < configure-request`, which is what
lets the filter read the resolved `route_type` and still have its rewrite reach the wire.

## Linting

```shell
luacheck kong spec
```

## Schema changes

`schema.lua` and `custom-policy-schema.lua` are separate documents. `schema.lua` is built from
`config_fields.lua`; `custom-policy-schema.lua` is literal, because Konnect evaluates it with
none of this repository's modules on the path.

When you change a field, change `config_fields.lua` and `custom-policy-schema.lua` together.
`01-schema_spec.lua` compares them field by field and fails when they drift.

Keep both free of `custom_validator` and `custom_entity_check`. Konnect refuses a custom policy
schema that carries either, and it matches the names in the document text, so a comment that
mentions one is refused too: spell them out in words in `custom-policy-schema.lua`.
`01-schema_spec.lua` checks the file text as well as the evaluated table. Two Kong typedefs
still carry one, so:

- declare `host` as a plain `string`, not `typedefs.host`;
- `custom-policy-schema.lua` omits `proxy_config`, because `kong.llm.schemas.proxy_config`
  builds two of its fields from `typedefs.host`.
