# KiranaLang (`kirana`)

**Author:** Ravikirana Byadarahalli · **Sponsor:** [RV Anveshana](https://rvanveshana.com) · **[Documentation](https://rvanveshana.github.io/kiranalang/)** · **[WASM Playground](https://rvanveshana.github.io/kiranalang/playground/)**

KiranaLang (*ಕಿರಣ*) is an open-source, indentation-delimited programming language written in Zig. It compiles `.krn` modules to bytecode executed on a 64-bit NaN-boxed VM, with an optional native AOT backend (`kirana build`) for supported numeric and class workloads.

## Core Capabilities

- **Language & Types**: Gradual typing with `int` (48-bit checked signed), `float` (`f64`), `bool`, UTF-8 codepoint-indexed `str`, generics (`list[T]`, `dict[K, V]`), optional (`T?`), union (`A | B`), classes, context managers (`with`), expression decorators, and runtime reflection (`kirana.inspect`).
- **Trilingual Source Profiles**: English (`en`) is the default profile; add `# kirana: language=kn` (Kanglish) or `# kirana: language=knu` (Kannada Unicode), or pass `--lang en|kn|knu`. Keywords normalize at lex time with zero runtime overhead.
- **Dual Execution (VM + Native/WASM AOT)**: Run scripts immediately on the 64-bit NaN-boxed bytecode VM (`kirana run`), or compile ahead of time with `kirana build` (native binary or `--target wasm`) to match Go and beat Node.js V8 on sustained compute, typed buffers, and JSON workloads.
- **Small Core, Extensible Runtime**: Contiguous unboxed buffers (`kirana.buffers` for `u8`/`i32`/`i64`/`f32`/`f64`) and dynamic C-ABI FFI (`include/kirana_abi.h`, `kirana.ffi`) allow external native packages without bloating the core language.
- **Concurrency & Web**: Colorless `async`/`await` tasks with isolated per-task heaps and `kirana.tasks` channels, plus built-in HTTPS/TLS client, share-nothing concurrent `kirana serve`, and `kirana cgi` (`kirana.http`).
- **Tooling**: Standalone LSP server (`kirana-lsp`), VS Code extension (`editors/vscode/`), source-level CLI debugger, formatter (`kirana fmt`), and browser WASM playground (`zig build wasm`).

## Design Intent & Comparison

KiranaLang targets developers who want **Python-like readability**, **PHP-style zero-boilerplate HTTP/CGI deployment**, **isolated race-free async concurrency**, and **native AOT speed** without the runtime complexity of a JIT or the borrow-checker overhead of Rust. See the full [language comparison](https://rvanveshana.github.io/kiranalang/#comparison-with-python-nodejs-go-and-rust) and [benchmark methodology](https://rvanveshana.github.io/kiranalang/tooling/aot-and-benchmarks/) in the documentation.

### Sustained In-Process Benchmarks (`ReleaseFast`, median of 3 runs, Windows x86_64)

Measured inside each process via `./tools/run_modern_benchmarks.ps1` (excluding OS startup):

| Workload | Output | Kirana VM | **Kirana AOT** | Python 3.13 | Node V8 | Go 1.26 |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| `cpu_loop` (10M) | `29999994` | 1116 ms | **18 ms** | 1600 ms | 40 ms | 18 ms |
| `cpu_fib(32)` | `2178309` | 609 ms | **8 ms** | 589 ms | 41 ms | 14 ms |
| `cpu_float` (5M) | `11` | 490 ms | **13 ms** | 896 ms | 18 ms | 12 ms |
| `buffers_dot` (2M MACs) | `6000000` | **3 ms** | **3 ms** | 389 ms | 11 ms | 2 ms |
| `oop_dispatch` (100k) | `10000000000` | 112 ms | **< 1 ms** | 50 ms | 12 ms | < 1 ms |
| `dict_churn` (50k) | `3749925000` | 24 ms | **6 ms** | 23 ms | 14 ms | 4 ms |
| `json_roundtrip` (2k) | `1999000` | 16 ms | **2 ms** | 12 ms | 2 ms | 4 ms |

## Quick Example

```python
def square(x: int) -> int:
    return x * x

print(await async square(6))
```

## Build & Run

Requires [Zig `0.17.x`](https://ziglang.org/download/) (or download prebuilt archives from [GitHub Releases](https://github.com/rvanveshana/kiranalang/releases)):

```bash
zig build -Doptimize=ReleaseFast
zig build lsp -Doptimize=ReleaseFast
zig build wasm

./zig-out/bin/kirana run examples/01_hello_world.krn
./zig-out/bin/kirana test tests/language/test_foundations.krn
./zig-out/bin/kirana serve examples/12_web_serverless_http.krn --host 127.0.0.1 --port 8080
```

## Verification Suite

```powershell
zig build test
./tools/test_cli.ps1
./tools/test_examples.ps1
./tools/test_aot_differential.ps1
./tools/run_modern_benchmarks.ps1
```

## Documentation

Full documentation lives in [`website/src/content/docs/`](website/src/content/docs/) (see [`docs/README.md`](docs/README.md) for the local index):

- [Installation & Quickstart](https://rvanveshana.github.io/kiranalang/getting-started/installation/)
- [Language Guide](https://rvanveshana.github.io/kiranalang/guide/variables-and-types/)
- [Language Reference (Memory Model, C-ABI, Precedence)](https://rvanveshana.github.io/kiranalang/reference/memory-model/)
- [Standard Library API (`http`, `buffers`, `ffi`, `inspect`, core modules)](https://rvanveshana.github.io/kiranalang/stdlib/standard-library/)
- [Native AOT & Benchmarks](https://rvanveshana.github.io/kiranalang/tooling/aot-and-benchmarks/)
- [24 Runnable Examples](examples/)

## License & Governance

MIT-licensed open source. See [LICENSE](LICENSE), [CONTRIBUTING.md](CONTRIBUTING.md), [SECURITY.md](SECURITY.md), and [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
