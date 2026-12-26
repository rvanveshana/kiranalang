# KiranaLang Standard Library (`lib/kirana`)

The `lib/kirana/` directory contains KiranaLang's 8 built-in standard library modules:

- `kirana.math` — `abs`, `minimum`, `maximum`, `clamp`, `gcd`, `pow_int`
- `kirana.collections` — `sum`, `sum_from`, `all`, `any`
- `kirana.json` — `encode`, `decode`
- `kirana.files` — `read_text`, `write_text`, `path_join`, `basename`, `dirname`, `env_get`
- `kirana.time` — `monotonic_ms`, `wall_ms`, `sleep_ms`
- `kirana.tasks` — `cancel`, `done`, `wait_for`, `release`, `channel`, `send`, `receive`, `send_for`, `receive_for`, `close`
- `kirana.testing` — `TestSuite`, `assert_eq`, `assert_ne`, `assert_true`, `assert_false`, `assert_contains`, `assert_raises`
- `kirana.http` — `request`, `get`, `post`, `put`, `delete`, `req_method`, `req_path`, `req_body`, `respond`, `respond_json`

Run repository programs from the repository root so the module loader resolves `lib/kirana/` automatically.

For complete API documentation and examples, see [`website/src/content/docs/stdlib/standard-library.mdx`](../website/src/content/docs/stdlib/standard-library.mdx).
