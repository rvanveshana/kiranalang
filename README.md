# KiranaLang (`kirana`)

[![Docs](https://img.shields.io/badge/docs-KiranaLang-14b8a6.svg)](https://rvanveshana.github.io/kiranalang/)
[![Stdlib API](https://img.shields.io/badge/api-KiranaDoc-0ea5e9.svg)](https://rvanveshana.github.io/kiranalang/api/latest/)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Sponsor: RV Anveshana](https://img.shields.io/badge/sponsor-RV%20Anveshana-8b5cf6.svg)](https://rvanveshana.com)

**Author:** Ravikirana Byadarahalli · **Sponsor:** [RV Anveshana](https://rvanveshana.com) · **[Documentation](https://rvanveshana.github.io/kiranalang/)** · **[WASM Playground](https://rvanveshana.github.io/kiranalang/playground/)**

KiranaLang (*ಕಿರಣ*) is an open-source, indentation-delimited programming language written in Zig. One `.krn` codebase runs immediately on a 64-bit NaN-boxed bytecode VM (`kirana run`), compiles to standalone Native AOT executables or C-ABI shared libraries (`kirana build`), targets WebAssembly (`--target wasm`), or compiles a strict zero-GC subset to bare-metal microcontroller firmware (`--embedded` `.bin`/`.hex`/`.elf`).

---

## Documentation Hub

| Section | What You Will Find | Links |
| :--- | :--- | :--- |
| **Getting Started** | Installation, beginner basics, 5-minute quickstart, syntax, and `en` / `kn` / `knu` profiles | [Installation](https://rvanveshana.github.io/kiranalang/getting-started/installation/) · [Quickstart](https://rvanveshana.github.io/kiranalang/getting-started/quickstart/) · [Profiles](https://rvanveshana.github.io/kiranalang/getting-started/trilingual-profiles/) |
| **Tutorials (4-Part Series)** | Step-by-step projects from a persistent CLI app to an HTTP API, Native AOT binary, and bare-metal firmware | [Part 1: CLI Task Tracker](https://rvanveshana.github.io/kiranalang/tutorials/01-cli-task-manager/) · [Part 2: HTTP JSON API](https://rvanveshana.github.io/kiranalang/tutorials/02-http-json-service/) · [Part 3: Testing, Lint & AOT](https://rvanveshana.github.io/kiranalang/tutorials/03-native-aot-and-testing/) · [Part 4: Embedded Firmware](https://rvanveshana.github.io/kiranalang/tutorials/04-embedded-firmware/) |
| **How-to Guides** | Focused recipes for everyday engineering tasks | [Error Handling](https://rvanveshana.github.io/kiranalang/how-to/error-handling-patterns/) · [C FFI & Buffers](https://rvanveshana.github.io/kiranalang/how-to/c-ffi-bindings/) · [Concurrent Pipelines](https://rvanveshana.github.io/kiranalang/how-to/concurrent-pipelines/) · [File & Binary I/O](https://rvanveshana.github.io/kiranalang/how-to/file-and-binary-io/) · [Testing & CI](https://rvanveshana.github.io/kiranalang/how-to/testing-and-ci/) · [Performance & AOT](https://rvanveshana.github.io/kiranalang/how-to/performance-and-aot/) · [Trilingual Projects](https://rvanveshana.github.io/kiranalang/how-to/trilingual-development/) |
| **Language & Data Types** | Types (`int`, `float`, `str`, `list`, `tuple`, `set`, `dict`), control flow, classes, `with`, exceptions, concurrency, and execution modes | [Data Types](https://rvanveshana.github.io/kiranalang/types/overview/) · [Language Features](https://rvanveshana.github.io/kiranalang/language/operators/) · [Memory & Performance](https://rvanveshana.github.io/kiranalang/language/memory-and-performance/) |
| **Standard Library** | Guides for all 16 built-in `kirana.*` modules (`files`, `path`, `json`, `http`, `net`, `tasks`, `testing`, `buffers`, `ffi`, `regex`, `time`, `math`, `sys`, `process`, `collections`, `inspect`) | [Stdlib Overview](https://rvanveshana.github.io/kiranalang/stdlib/overview/) · [Generated KDoc API](https://rvanveshana.github.io/kiranalang/api/latest/) |
| **Tooling & Deployment** | CLI, debugger, LSP/VS Code, KEP standards, cross-compilation, Native AOT benchmarks, and `--embedded` board maps | [CLI & Debugger](https://rvanveshana.github.io/kiranalang/tooling/cli-and-debugger/) · [KEP Standards](https://rvanveshana.github.io/kiranalang/tooling/kep-standards/) · [Native AOT & Benchmarks](https://rvanveshana.github.io/kiranalang/tooling/aot-and-benchmarks/) · [Embedded (`--embedded`)](https://rvanveshana.github.io/kiranalang/tooling/embedded-and-board-maps/) |

Local documentation sources live in [`website/src/content/docs/`](website/src/content/docs/), KEP specs in [`docs/kep/`](docs/kep/), and runnable programs in [`examples/`](examples/).

---

## Core Capabilities

- **Language & Types**: Gradual typing with `int` (48-bit checked signed), `float` (`f64`), `bool`, UTF-8 codepoint-indexed `str`, generics (`list[T]`, `dict[K, V]`), optional (`T?`), union (`A | B`), classes, deterministic `with` context managers, decorators, and runtime reflection (`kirana.inspect`).
- **Trilingual Source Profiles**: English (`en`, default), Kanglish (`# kirana: language=kn`), and Kannada Unicode (`# kirana: language=knu`), or `--lang en|kn|knu`. Keywords normalize at lex time with zero runtime overhead.
- **Four Execution Modes**: Instant bytecode VM (`kirana run`), Native AOT executables and C-ABI shared libraries (`kirana build` / `--shared`) with an adaptive mark-and-sweep GC (`KIRANA_GC_MIN_KB` tunable), WebAssembly (`--target wasm`), and zero-GC bare-metal microcontroller firmware (`--embedded --map board.map.json`).
- **Native Buffers & C-ABI FFI**: Contiguous unboxed buffers (`kirana.buffers` for `u8`/`i32`/`i64`/`f32`/`f64`) and dynamic C-ABI FFI (`include/kirana_abi.h`, `kirana.ffi`) support native extensions without bloating the core language.
- **Concurrency & HTTP**: Colorless `async`/`await` tasks with isolated per-task heaps, bounded `kirana.tasks` channels, `shared_int`/`shared_dict` atomics, built-in HTTPS/TLS client, share-nothing concurrent `kirana serve`, and `kirana cgi` (`kirana.http`).
- **Developer Toolchain**: Standalone LSP (`kirana-lsp`), [VS Code Extension](https://github.com/rvanveshana/kirana-vscode), native DAP debugger, [`kiranalint`](https://github.com/rvanveshana/kiranalint) KEP-001/KEP-002 analyzer, [`kiranadoc`](https://github.com/rvanveshana/kiranadoc) docs generator, formatter (`kirana fmt`), and WASM playground (`zig build wasm`).

---

## Quick Example

```kirana
# kirana: language=en
def square(x: int) -> int:
    return x * x

print(await async square(6))  # 36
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

## Sustained In-Process Benchmarks (`ReleaseFast`, median of 3 runs, Windows x86_64)

Measured inside each process via `./tools/run_modern_benchmarks.ps1` with Adaptive AOT GC active (excluding OS startup; see full methodology in [Native AOT & Benchmarks](https://rvanveshana.github.io/kiranalang/tooling/aot-and-benchmarks/)):

| Workload | Output | Kirana VM | **Kirana AOT** | Python 3.13 | Node V8 | Go 1.26 |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| `cpu_loop` (10M) | `29999994` | 571 ms | **16 ms** | 2333 ms | 39 ms | 28 ms |
| `cpu_fib(32)` | `2178309` | 589 ms | **11 ms** | 548 ms | 35 ms | 14 ms |
| `cpu_float` (5M) | `11` | 331 ms | **13 ms** | 917 ms | 14 ms | 13 ms |
| `buffers_dot` (2M MACs) | `6000000` | **2 ms** | **3 ms** | 469 ms | 8 ms | 2 ms |
| `oop_dispatch` (100k) | `10000000000` | 63 ms | **3 ms** | 50 ms | 7 ms | `< 1 ms` |
| `dict_churn` (50k) | `3749925000` | 11 ms | **2 ms** | 20 ms | 8 ms | 3 ms |
| `json_roundtrip` (2k) | `1999000` | 16 ms | **5 ms** | 26 ms | 3 ms | 7 ms |

## Verification Suite

```powershell
zig build test
./tools/test_cli.ps1
./tools/test_examples.ps1
./tools/test_aot_differential.ps1
node tools/test_docs_examples.mjs
./tools/run_modern_benchmarks.ps1
```

## Official Ecosystem

| Project | Purpose | Documentation |
| :--- | :--- | :--- |
| **[KiranaUI](https://github.com/rvanveshana/kiranaui)** | Zero-WebView, reactive CSS-styled native desktop UI engine | [Docs](https://rvanveshana.github.io/kiranaui/) |
| **[KiranaEmbedded](https://github.com/rvanveshana/kirana-embedded)** | Bare-metal & RTOS board maps, linker scripts, and drivers for Cortex-M & RISC-V | [Docs](https://rvanveshana.github.io/kirana-embedded/latest/) |
| **[KiranaDB](https://github.com/rvanveshana/kiranadb)** | Pure-async SQLite WAL ORM & automatic schema migrations | [Docs](https://rvanveshana.github.io/kiranadb/) |
| **[KiranaIMG](https://github.com/rvanveshana/kiranaimg)** | Native RAW/EXIF parser, pHash & 16-bit color engine | [Docs](https://rvanveshana.github.io/kiranaimg/) |
| **[KiranaONNX](https://github.com/rvanveshana/kiranaonnx)** | Local GPU/CPU ONNX Runtime inference & ModelHub | [Docs](https://rvanveshana.github.io/kiranaonnx/) |
| **[KiranaVec](https://github.com/rvanveshana/kiranavec)** | Pure-Kirana AOT vector similarity search & clustering | [Docs](https://rvanveshana.github.io/kiranavec/) |
| **[KiranaReport](https://github.com/rvanveshana/kiranareport)** | Interactive HTML, JSON & JUnit XML test reporters | [Docs](https://rvanveshana.github.io/kiranareport/) |
| **[KiranaLint](https://github.com/rvanveshana/kiranalint)** | Configurable KEP-001/KEP-002 static analyzer | [Docs](https://rvanveshana.github.io/kiranalint/) |
| **[KiranaDoc](https://github.com/rvanveshana/kiranadoc)** | Versioned HTML/Markdown & KEP-002 docs generator | [Docs](https://rvanveshana.github.io/kiranadoc/) |
| **[Kirana VS Code](https://github.com/rvanveshana/kirana-vscode)** | Official VS Code extension with LSP, DAP, Pin-Mux & KiranaLint | [Guide](https://rvanveshana.github.io/kiranalang/tooling/vscode-extension/) |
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

Contributions of every kind — bug fixes, new features, tests, benchmarks, documentation improvements, and examples — are warmly welcomed. See **[CONTRIBUTING.md](CONTRIBUTING.md)** to get started, or support the project by starring the repository and sharing your feedback.
