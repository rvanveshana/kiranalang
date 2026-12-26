# KiranaLang (`kirana`)

**Author:** Ravikirana Byadarahalli · **Sponsored by:** [RV Anveshana](https://rvanveshana.com) · **[📚 Documentation](https://rvanveshana.github.io/kiranalang/)** · **[▶ Try Live Playground (WASM)](https://rvanveshana.github.io/kiranalang/playground/)**

**KiranaLang** (*ಕಿರಣ* — "Ray of Light") is a lightweight, open-source, bilingual programming language built in **Zig**. It combines **Python-like simplicity**, **JavaScript-like `async`/`await` concurrency**, **Go-like single-binary portability**, and **PHP-like zero-boilerplate serverless HTTP execution** — with **100% zero-overhead parity** across **Kannada Unicode**, **Kanglish**, and **English**.

## Performance Highlights (`ReleaseFast` vs Python 3.13 / Node V8 / Go)

KiranaLang beats **Python 3.13 on 9/9 workloads** (up to **12.6× faster**), **Node.js V8 on 8/9 workloads**, and **Go AOT on 5/9 end-to-end workloads** (Windows x86_64, median of 3 runs):

| Workload | KiranaLang | Python 3.13 | Node.js (V8) | Go (AOT) | Kirana vs Python |
| :--- | :---: | :---: | :---: | :---: | :---: |
| Cold Startup (`startup`) | **30.05 ms** | 166.56 ms | 371.17 ms | 32.03 ms | **5.54× faster** |
| Collections (`collections_work`) | **23.95 ms** | 50.92 ms | 85.66 ms | 30.77 ms | **2.13× faster** |
| Dictionaries (`dict_work`) | **27.86 ms** | 48.24 ms | 83.78 ms | 32.15 ms | **1.73× faster** |
| Strings (`strings_work`) | **29.23 ms** | 50.47 ms | 92.93 ms | 32.51 ms | **1.73× faster** |
| JSON Encode/Decode (`json_work`) | **30.52 ms** | 101.01 ms | 87.61 ms | 33.63 ms | **3.31× faster** |
| Async/Await (`async_work`) | **38.11 ms** | 480.58 ms | 79.88 ms | 31.28 ms | **12.61× faster** |
| OOP & `super` (`oop_work`) | **44.99 ms** | 57.81 ms | 80.32 ms | 31.98 ms | **1.28× faster** |
| Arithmetic Loop (`loop_sum`, 1M) | **94.13 ms** | 212.26 ms | 124.51 ms | 32.66 ms | **2.25× faster** |
| Recursion (`fib(28)`) | **94.22 ms** | 138.52 ms | 84.84 ms | 32.75 ms | **1.47× faster** |

### Native AOT Mode (`kirana build` via Zig/LLVM — Beats Go AOT 4/4!)

For maximum CPU performance, `kirana build <file.krn>` compiles directly to a native static binary:

| Workload | Result | **Kirana AOT (`kirana build`)** | **Go AOT** | **Kirana AOT vs Go** |
| :--- | :---: | :---: | :---: | :---: |
| Cold Startup (`startup`) | `ok` | **7.50 ms** | 12.09 ms | **1.61× faster than Go** |
| Arithmetic Loop (`loop_sum`, 1M) | `2999997` | **9.76 ms** | 14.18 ms | **1.45× faster than Go** |
| Recursion (`fib(28)`) | `317811` | **8.51 ms** | 15.26 ms | **1.79× faster than Go** |
| OOP & `super` (`oop_work`, 20k) | `400000000` | **8.16 ms** | 12.46 ms | **1.53× faster than Go** |

Reproduce locally with `./tools/run_benchmarks.ps1` — full breakdown & bottleneck analysis in [docs/10_benchmarks.md](docs/10_benchmarks.md).

## Three Profiles, One Zero-Overhead Bytecode VM

Keywords normalize at lex time via comptime O(1) `StaticStringMap` lookup. The VM has **zero language branches** on the hot path.

**Kannada Unicode (`ಕನ್ನಡ`)**
```python
ಕ್ರಿಯೆ ಲೆಕ್ಕ(x: ಸಂಖ್ಯೆ):
    ಕೊಡು x * x

ಮುದ್ರಿಸು(ಕಾಯು ಅಸಮ ಲೆಕ್ಕ(6))
```

**Kanglish (Default `.krn`)**
```python
kriya lekka(x: int):
    kodu x * x

mudrisu(kaayu asama lekka(6))
```

**English (`# kirana: language=en`)**
```python
# kirana: language=en
def square(x: int):
    return x * x

print(await async square(6))
```

## Serverless & Built-In HTTP (PHP Simplicity + Compiled Bytecode Speed)

Drop a single `.krn` file and serve it with zero frameworks or external servers — KiranaLang compiles the module **once** in memory and executes each request in microseconds:

```powershell
kirana serve examples/kirana_async_http.krn --port 8080
# or zero-server CGI / serverless mode:
kirana cgi examples/kirana_async_http.krn
```

## Build & Run (Official Zig `0.17.x`)

Install the official [Zig `0.17.x`](https://ziglang.org/download/) release, then run:

```powershell
# Build native single binary (~5s)
zig build -Doptimize=ReleaseFast

# Run a program
./zig-out/bin/kirana run examples/kirana_async_http.krn
./zig-out/bin/kirana run examples/kirana_kannada_unicode.krn

# Build WebAssembly browser playground module
zig build wasm
```

To run the full verification suite:

```powershell
zig build test --summary all -j2
./tools/test_examples.ps1
./tools/test_cli.ps1
```

## Why KiranaLang?

- **Lightweight & Fast**: 64-bit NaN-boxed `Value`, `SmpAllocator` runtime, O(1) GC root tracking, iterative root tracing, and single static binary with zero external dependencies.
- **Python-Like Syntax**: Clean indentation, multiline `()`/`[]`/`{}`, `class Child(Base):`, `from mod import x`, `with ctx as c:`, f-strings, closures, and nested `try`/`except`/`finally`.
- **Colorless Caller-Side `async`/`await`**: No function coloring! Every function is a normal `def`/`kriya`/`ಕ್ರಿಯೆ` (synchronous by default, with non-blocking timers & I/O behind the scenes); callers choose concurrency at the call site with `async fn()` / `asama fn()` / `ಅಸಮ fn()` and `await` / `kaayu` / `ಕಾಯು`.
- **Bilingual Accessibility**: Learn and build production scripts in Kannada Unicode, Kanglish, or English without sacrificing speed or switching runtimes.
- **WASM Playground Ready**: `zig build wasm` compiles the frontend & verifier to `wasm32-freestanding` for zero-install browser execution.

## User Handbook & Playground

1. [01. Quickstart & CLI](docs/01_quickstart.md)
2. [02. Variables, Types & Operators](docs/02_variables_and_types.md)
3. [03. Control Flow (Conditions & Loops)](docs/03_control_flow.md)
4. [04. Functions, Closures & Async/Await](docs/04_functions_and_async.md)
5. [05. Strings & Collections](docs/05_strings_and_collections.md)
6. [06. Classes, Visibility & Exceptions](docs/06_classes_and_exceptions.md)
7. [07. Modules & Standard Library](docs/07_modules_and_stdlib.md)
8. [08. Web, Serverless HTTP & WASM](docs/08_web_and_http.md)
9. [09. Unit Testing & Interactive Debugger](docs/09_testing_and_debugger.md)
10. [10. Performance Benchmarks](docs/10_benchmarks.md)
- [📚 Full Documentation Site (Astro Starlight)](https://rvanveshana.github.io/kiranalang/)
- [🚧 Dev Documentation (`main` branch)](https://rvanveshana.github.io/kiranalang/dev/)
- [▶ Interactive Browser WASM Playground](https://rvanveshana.github.io/kiranalang/playground/)
- [18 Runnable Feature & Trilingual Parity Examples](examples/)

## Author & Sponsor

- **Author & Creator**: **Ravikirana Byadarahalli**
- **Official Sponsor**: **[RV Anveshana](https://rvanveshana.com)** (`rvanveshana.com`)

## Contribute

KiranaLang is MIT-licensed open source. Contributions of code, tests, docs, examples, and language design feedback are welcome! See [CONTRIBUTING.md](CONTRIBUTING.md) and [Code of Conduct](CODE_OF_CONDUCT.md).
