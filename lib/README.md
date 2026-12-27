# KiranaLang Standard Library (`lib/kirana`)

The `lib/kirana/` directory contains KiranaLang's 11 built-in standard library modules:

- `kirana.math` — `abs`, `minimum`, `maximum`, `clamp`, `gcd`, `pow_int`
- `kirana.collections` — `sum`, `sum_from`, `all`, `any`
- `kirana.json` — `encode`, `decode`
- `kirana.files` — `read_text`, `write_text`, `path_join`, `basename`, `dirname`, `env_get`
- `kirana.time` — `monotonic_ms`, `wall_ms`, `sleep_ms`
- `kirana.tasks` — `cancel`, `done`, `wait_for`, `release`, `channel`, `send`, `receive`, `send_for`, `receive_for`, `close`
- `kirana.testing` — `TestSuite`, `assert_eq`, `assert_ne`, `assert_true`, `assert_false`, `assert_contains`, `assert_raises`
- `kirana.http` — `request`, `request_with_headers`, `get`, `post`, `put`, `delete`, `req_method`, `req_path`, `req_body`, `req_headers`, `req_query`, `set_header`, `respond`, `respond_json`
- `kirana.buffers` — `alloc`, `bytes_alloc`, `from_string`, `to_string`, `length`, `dtype`, `get`, `set`, `fill`, `slice`, `concat`, `sum`, `dot`, `set_i64_str`, `get_i64_str`
- `kirana.ffi` — `open`, `close`, `has_symbol`, `call_i64_1`, `call_i64_2`, `call_f64_2`, `call_cstr_i64`, `call_buf_i64`, `call_buf_f64`, `call_buf2_i64`
- `kirana.inspect` — `fn_meta`

Run repository programs from the repository root so the module loader resolves `lib/kirana/` and `.kirana/deps/` automatically (additional roots can be set via `KIRANA_PATH`).

For complete API documentation and examples, see [`website/src/content/docs/stdlib/standard-library.mdx`](../website/src/content/docs/stdlib/standard-library.mdx).
