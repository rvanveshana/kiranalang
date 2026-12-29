# KiranaLang Standard Library (`lib/kirana`)

The `lib/kirana/` directory contains KiranaLang's 13 built-in standard library modules:

- `kirana.math` — `abs`, `minimum`, `maximum`, `clamp`, `gcd`, `pow_int`
- `kirana.collections` — `sum`, `sum_from`, `all`, `any`
- `kirana.json` — `encode`, `decode`
- `kirana.files` — `open`, `File`, `read_text`, `write_text`, `append_text`, `read_lines`, `write_lines`, `copy_file`, `exists`, `is_file`, `is_dir`, `file_size`, `remove`, `rename`, `mkdir`, `list_dir`, `cwd`, `abs_path`, `path_join`, `basename`, `dirname`, `extension`, `stem`, `env_get`
- `kirana.time` — `monotonic_ms`, `monotonic_s`, `wall_ms`, `now_ms`, `sleep_ms`, `sleep_s`, deadlines, UTC calendar, ISO-8601, `format_duration`
- `kirana.tasks` — `cpu_count`, `is_cancelled`, `cancel`, `done`, `wait_for`, `release`, `channel`, `send`, `receive`, `send_for`, `receive_for`, `close`, `shared_int`, `shared_dict`
- `kirana.testing` — `TestSuite`, `assert_eq`, `assert_ne`, `assert_true`, `assert_false`, `assert_contains`, `assert_raises`
- `kirana.http` — `request`, `get`, `post`, `put`, `patch`, `delete`, `head`, `options`, `Session`, `Response`, `Request`, `current_request`, `text_response`, `json_response`
- `kirana.net` — `TcpSocket`, `TcpListener`, `UdpSocket`, `tcp_connect`, `tcp_listen`, `udp_bind`
- `kirana.process` — `run_cmd`, `exec`, `start`, `write`, `write_line`, `read_line`, `read_available`, `read_until`, `read_err_line`, `read_err_available`, `close_stdin`, `is_alive`, `kill`, `join`
- `kirana.buffers` — `alloc`, `bytes_alloc`, `from_string`, `to_string`, `length`, `dtype`, `get`, `set`, `fill`, `slice`, `concat`, `sum`, `dot`, `set_i64_str`, `get_i64_str`
- `kirana.ffi` — `open`, `close`, `has_symbol`, `call_i64_1`, `call_i64_2`, `call_f64_2`, `call_cstr_i64`, `call_buf_i64`, `call_buf_f64`, `call_buf2_i64`
- `kirana.inspect` — `fn_meta`

Run repository programs from the repository root so the module loader resolves `lib/kirana/` and `.kirana/deps/` automatically (additional roots can be set via `KIRANA_PATH`).

For complete API documentation and examples, see [`website/src/content/docs/stdlib/overview.mdx`](../website/src/content/docs/stdlib/overview.mdx).
