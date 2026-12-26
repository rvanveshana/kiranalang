# KiranaLang (`kirana`)

**Author:** Ravikirana Byadarahalli · **Sponsored by:** [RV Anveshana](https://rvanveshana.com) · **[Documentation](https://rvanveshana.github.io/kiranalang/)** · **[Try Live Playground (WASM)](https://rvanveshana.github.io/kiranalang/playground/)**

**KiranaLang** (*ಕಿರಣ* — "Ray of Light") is a lightweight, open-source, trilingual programming language built in **Zig**. It combines **Python-like simplicity**, **colorless `async`/`await` concurrency**, **single-binary portability**, and **zero-boilerplate serverless HTTP execution** — with **zero-overhead parity** across **English (default)**, **Kannada Unicode**, and **Kanglish**.

## Performance Benchmarks (`ReleaseFast` vs Python 3.13 / Node.js v24 / Go 1.26)

Measured on Windows x86_64 via `./tools/run_benchmarks.ps1` (median of 3 runs). KiranaLang VM beats **Python 3.13 on 9/9**, **Node.js v24 V8 on 8/9**, and **Go 1.26 AOT on 5/9** end-to-end workloads:

| Workload | Result | KiranaLang VM | Python 3.13 | Node.js v24 (V8) | Go 1.26 (AOT) | Kirana vs Python |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| Cold Startup (`startup`) | `ok` | **34.95 ms** | 69.72 ms | 103.30 ms | 38.62 ms | **1.99× faster** |
| Collections (`collections_work`) | `50000` | **37.34 ms** | 54.86 ms | 119.07 ms | 53.57 ms | **1.47× faster** |
| Dictionaries (`dict_work`) | `25010000` | **35.37 ms** | 61.97 ms | 131.59 ms | 42.12 ms | **1.75× faster** |
| Strings (`strings_work`) | `85000` | **38.63 ms** | 68.90 ms | 111.88 ms | 44.99 ms | **1.78× faster** |
| JSON Encode/Decode (`json_work`) | `2083000` | **36.46 ms** | 103.97 ms | 116.70 ms | 43.34 ms | **2.85× faster** |
| Async/Await (`async_work`) | `120400` | **49.32 ms** | 258.23 ms | 119.31 ms | 45.31 ms | **5.24× faster** |
| OOP & `super` (`oop_work`, 20k) | `400000000` | **50.90 ms** | 75.40 ms | 112.16 ms | 38.61 ms | **1.48× faster** |
| Arithmetic Loop (`loop_sum`, 1M) | `2999997` | **113.70 ms** | 375.41 ms | 107.57 ms | 43.07 ms | **3.30× faster** |
| Recursion (`fib(28)`) | `317811` | **105.78 ms** | 118.95 ms | 113.22 ms | 37.35 ms | **1.12× faster** |

### Native AOT Mode (`kirana build` via Zig/LLVM — Beats Go 1.26 AOT 4/4)

| Workload | Result | **Kirana AOT (`kirana build`)** | **Go 1.26 AOT** | **Kirana AOT vs Go** |
| :--- | :---: | :---: | :---: | :---: |
| Cold Startup (`startup`) | `ok` | **26.84 ms** | 29.55 ms | **1.10× faster** |
| Arithmetic Loop (`loop_sum`, 1M) | `2999997` | **26.90 ms** | 28.79 ms | **1.07× faster** |
| Recursion (`fib(28)`) | `317811` | **28.67 ms** | 29.91 ms | **1.04× faster** |
| OOP & `super` (`oop_work`, 20k) | `400000000` | **24.74 ms** | 26.59 ms | **1.07× faster** |

## Three Profiles, One Zero-Overhead Bytecode VM

Keywords normalize at lex time via comptime O(1) `StaticStringMap` lookup. **English is the default profile** for `.krn` files; add `# kirana: language=kn` on line 1 (or pass `--lang kn`) to write in **Kannada Unicode** or **Kanglish**.

**English (Default `.krn`)**
```python
def square(x: int):
    return x * x

print(await async square(6))
```

**Kannada Unicode (`# kirana: language=kn`)**
```python
# kirana: language=kn
ಕ್ರಿಯೆ ವರ್ಗ(x: ಸಂಖ್ಯೆ):
    ಕೊಡು x * x

ಮುದ್ರಿಸು(ಕಾಯು ಅಸಮ ವರ್ಗ(6))
```

**Kanglish (`# kirana: language=kn`)**
```python
# kirana: language=kn
kriya lekka(x: sankhye):
    kodu x * x

mudrisu(kaayu asama lekka(6))
```

## Build & Run (Zig `0.17.x`)

Install [Zig `0.17.x`](https://ziglang.org/download/), then run:

```powershell
# Build CLI binary
zig build -Doptimize=ReleaseFast

# Build standalone Language Server (kirana-lsp)
zig build lsp -Doptimize=ReleaseFast

# Build WebAssembly browser playground module
zig build wasm

# Run examples
./zig-out/bin/kirana run examples/01_hello_world.krn
./zig-out/bin/kirana run examples/12_web_serverless_http.krn
./zig-out/bin/kirana run examples/14_kannada_unicode.krn
```

## Serverless & Built-In HTTP

Serve a single `.krn` file with zero frameworks — KiranaLang compiles the module once and runs each request on the bytecode VM:

```powershell
./zig-out/bin/kirana serve examples/12_web_serverless_http.krn --port 8080
# or serverless CGI mode:
./zig-out/bin/kirana cgi examples/12_web_serverless_http.krn
```

## Editor Support (VS Code & LSP)

KiranaLang ships a standalone LSP server (`kirana-lsp` via `zig build lsp`) and an official VS Code extension in [`editors/vscode/`](editors/vscode/README.md) with trilingual syntax highlighting, live diagnostics, hover docs, dot-method completions, formatting, and one-click Run/Debug.

## Verification Suite

```powershell
zig build test
./tools/test_cli.ps1
./tools/test_examples.ps1
./tools/run_benchmarks.ps1
```

## Documentation & Examples

All user documentation is maintained as a single source of truth in [`website/src/content/docs/`](website/src/content/docs/) (see [`docs/README.md`](docs/README.md) for the complete local index):

- [Full Documentation Site (Astro Starlight)](https://rvanveshana.github.io/kiranalang/)
- [Interactive Browser WASM Playground](https://rvanveshana.github.io/kiranalang/playground/)
- [24 Runnable Feature, Edge-Case & Trilingual Parity Examples](examples/)
- [Standard Library (`lib/kirana/`)](lib/README.md)
- [VS Code Extension & LSP Setup](editors/vscode/README.md)

## Author & Sponsor

- **Author & Creator**: **Ravikirana Byadarahalli**
- **Official Sponsor**: **[RV Anveshana](https://rvanveshana.com)** (`rvanveshana.com`)

## Contribute

KiranaLang is MIT-licensed open source. See [CONTRIBUTING.md](CONTRIBUTING.md), [SECURITY.md](SECURITY.md), and [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
