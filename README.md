# KiranaLang (`kirana`)

[![Docs](https://img.shields.io/badge/docs-KiranaLang-14b8a6.svg)](https://rvanveshana.github.io/kiranalang/)
[![Stdlib API](https://img.shields.io/badge/api-KiranaDoc-0ea5e9.svg)](https://rvanveshana.github.io/kiranalang/api/latest/)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Sponsor: RV Anveshana](https://img.shields.io/badge/sponsor-RV%20Anveshana-8b5cf6.svg)](https://rvanveshana.com)

**Author:** Ravikirana Byadarahalli · **Sponsor:** [RV Anveshana](https://rvanveshana.com) · **[Documentation](https://rvanveshana.github.io/kiranalang/)** · **[WASM Playground](https://rvanveshana.github.io/kiranalang/playground/)**

KiranaLang (*ಕಿರಣ*) is an open-source, indentation-delimited programming language written in Zig. It compiles `.krn` modules to bytecode executed on a 64-bit NaN-boxed VM, with an optional native AOT backend (`kirana build`) for supported numeric and class workloads.

## Core Capabilities

- **Language & Types**: Gradual typing with `int` (48-bit checked signed), `float` (`f64`), `bool`, UTF-8 codepoint-indexed `str`, generics (`list[T]`, `dict[K, V]`), optional (`T?`), union (`A | B`), classes, context managers (`with`), expression decorators, and runtime reflection (`kirana.inspect`).
- **Trilingual Source Profiles**: English (`en`) is the default profile; add `# kirana: language=kn` (Kanglish) or `# kirana: language=knu` (Kannada Unicode), or pass `--lang en|kn|knu`. Keywords normalize at lex time with zero runtime overhead.
- **Dual Execution (VM + Native/WASM AOT)**: Run scripts immediately on the 64-bit NaN-boxed bytecode VM (`kirana run`), or compile ahead of time with `kirana build` (native binary or `--target wasm`) to match Go and beat Node.js V8 on sustained compute, typed buffers, and JSON workloads.
- **Small Core, Extensible Runtime**: Contiguous unboxed buffers (`kirana.buffers` for `u8`/`i32`/`i64`/`f32`/`f64`) and dynamic C-ABI FFI (`include/kirana_abi.h`, `kirana.ffi`) allow external native packages without bloating the core language.
- **Concurrency & Web**: Colorless `async`/`await` tasks with isolated per-task heaps and `kirana.tasks` channels, plus built-in HTTPS/TLS client, share-nothing concurrent `kirana serve`, and `kirana cgi` (`kirana.http`).
- **Tooling**: Standalone LSP server (`kirana-lsp`), independent [VS Code Extension](https://github.com/rvanveshana/kirana-vscode), native DAP debugger, [`kiranalint`](https://github.com/rvanveshana/kiranalint) static analyzer, [`kiranadoc`](https://github.com/rvanveshana/kiranadoc) docs generator, formatter (`kirana fmt`), and browser WASM playground (`zig build wasm`).

## Design Intent & Comparison

KiranaLang targets developers who want **Python-like readability**, **PHP-style zero-boilerplate HTTP/CGI deployment**, **isolated race-free async concurrency**, and **native AOT speed** without the runtime complexity of a JIT or the borrow-checker overhead of Rust. See the full [language comparison](https://rvanveshana.github.io/kiranalang/#comparison-with-python-nodejs-go-and-rust) and [benchmark methodology](https://rvanveshana.github.io/kiranalang/tooling/aot-and-benchmarks/) in the documentation.

### Sustained In-Process Benchmarks (`ReleaseFast`, median of 3 runs, Windows x86_64)

Measured inside each process via `./tools/run_modern_benchmarks.ps1` (excluding OS startup):

| Workload | Output | Kirana VM | **Kirana AOT** | Python 3.13 | Node V8 | Go 1.26 |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| `cpu_loop` (10M) | `29999994` | 531 ms | **17 ms** | 2368 ms | 33 ms | 15 ms |
| `cpu_fib(32)` | `2178309` | 503 ms | **29 ms** | 791 ms | 41 ms | 14 ms |
| `cpu_float` (5M) | `11` | 326 ms | **14 ms** | 1738 ms | 18 ms | 13 ms |
| `buffers_dot` (2M MACs) | `6000000` | **3 ms** | **4 ms** | 710 ms | 9 ms | 2 ms |
| `oop_dispatch` (100k) | `10000000000` | 79 ms | **25 ms** | 91 ms | 15 ms | < 1 ms |
| `dict_churn` (50k) | `3749925000` | 24 ms | **6 ms** | 47 ms | 17 ms | 5 ms |
| `json_roundtrip` (2k) | `1999000` | 12 ms | **9 ms** | 20 ms | 3 ms | 10 ms |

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
- [Data Types](https://rvanveshana.github.io/kiranalang/types/overview/)
- [Language Features](https://rvanveshana.github.io/kiranalang/language/operators/)
- [Standard Library API (All 16 Built-In Modules)](https://rvanveshana.github.io/kiranalang/stdlib/overview/)
- [Standard Library API Reference (KDoc)](https://rvanveshana.github.io/kiranalang/api/latest/)
- [Native AOT & Benchmarks](https://rvanveshana.github.io/kiranalang/tooling/aot-and-benchmarks/)
- [24 Runnable Examples](examples/)

## Official Ecosystem

| Project | Purpose | Documentation |
| :--- | :--- | :--- |
| **[KiranaUI](https://github.com/rvanveshana/kiranaui)** | Zero-WebView, reactive CSS-styled native desktop UI engine | [Docs](https://rvanveshana.github.io/kiranaui/) |
| **[KiranaDB](https://github.com/rvanveshana/kiranadb)** | Pure-async Django-style SQLite ORM & auto-migrations | [Docs](https://rvanveshana.github.io/kiranadb/) |
| **[KiranaIMG](https://github.com/rvanveshana/kiranaimg)** | Native RAW/EXIF parser, pHash & 16-bit color engine | [Docs](https://rvanveshana.github.io/kiranaimg/) |
| **[KiranaONNX](https://github.com/rvanveshana/kiranaonnx)** | Local GPU/CPU ONNX Runtime inference & ModelHub | [Docs](https://rvanveshana.github.io/kiranaonnx/) |
| **[KiranaVec](https://github.com/rvanveshana/kiranavec)** | Pure-Kirana AOT vector similarity search & clustering | [Docs](https://rvanveshana.github.io/kiranavec/) |
| **[KiranaReport](https://github.com/rvanveshana/kiranareport)** | Interactive HTML, JSON & JUnit XML test reporters | [Docs](https://rvanveshana.github.io/kiranareport/) |
| **[KiranaLint](https://github.com/rvanveshana/kiranalint)** | Configurable KEP-001/KEP-002 static analyzer | [Docs](https://rvanveshana.github.io/kiranalint/) |
| **[KiranaDoc](https://github.com/rvanveshana/kiranadoc)** | Versioned HTML/Markdown & KEP-002 docs generator | [Docs](https://rvanveshana.github.io/kiranadoc/) |
| **[Kirana VS Code](https://github.com/rvanveshana/kirana-vscode)** | Official VS Code extension with LSP, DAP & KiranaLint | [Guide](https://rvanveshana.github.io/kiranalang/tooling/vscode-extension/) |
| **[kproc](https://github.com/rvanveshana/kproc)** | Zero-dependency interactive OS process & console control for Python | [PyPI](https://pypi.org/project/kproc/) |

## Author, Sponsor & License

- **Author**: Ravikirana Byadarahalli
- **Sponsored by**: **[RV Anveshana](https://rvanveshana.com)** — [https://rvanveshana.com](https://rvanveshana.com)
- **License**: MIT-licensed open source. See [LICENSE](LICENSE), [CONTRIBUTING.md](CONTRIBUTING.md), [SECURITY.md](SECURITY.md), and [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
---

## Sponsors & Support

**KiranaLang** is free, open-source software maintained independently by **Ravikirana Byadarahalli**. Sponsors receive visible logo, name, and link credit across our documentation sites, repository READMEs, and releases.

| Tier | Sponsors | How to Sponsor |
| :--- | :--- | :--- |
| **Founding & Platinum** | **[RV Anveshana](https://rvanveshana.com)** — *Open-Source Systems & AI Research* | [Contact RV Anveshana](https://rvanveshana.com/contact/) *(corporate sponsorship, invoices & priority support)* |
| **Gold & Community Backers** | *Your name or company logo here!* | [Support via Razorpay (UPI / Card)](https://razorpay.me/@ravikiranabyadarahalli) |

## Contributing

Contributions of every kind — bug fixes, new features, tests, benchmarks, documentation improvements, and examples — are warmly welcomed! See **[CONTRIBUTING.md](CONTRIBUTING.md)** to get started, or support the project for free by starring the repository and sharing your feedback.