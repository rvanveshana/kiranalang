# KiranaLang (`kirana`)

**Author:** Ravikirana Byadarahalli · **Sponsored by:** [RV Anveshana](https://rvanveshana.com)

**KiranaLang** (*ಕಿರಣ* — "Ray of Light") is a lightweight, open-source, bilingual programming language built in **Zig**. It combines **Python-like simplicity**, **JavaScript-like `async`/`await` concurrency**, **Go-like single-binary portability**, and **PHP-like zero-boilerplate serverless HTTP execution** — with **100% zero-overhead parity** across **Kannada Unicode**, **Kanglish**, and **English**.

> Formerly prototyped as *Ravi Kannada*, renamed to **KiranaLang** (`kirana`, `.krn`) to avoid conflict with the Lua-derived `ravilang.org` project and establish a unique open-source identity.

## Performance Highlights (`ReleaseFast` vs Python 3.13 / Node V8 / Go)

KiranaLang beats **Python 3.13 on 9/9 workloads** (up to **7.58× faster**) and **Node.js V8 on 8/9 workloads** end-to-end (Windows x86_64, median of 3 runs):

| Workload | KiranaLang | Python 3.13 | Node.js (V8) | Go (AOT) | Kirana vs Python |
| :--- | :---: | :---: | :---: | :---: | :---: |
| Cold Startup (`startup`) | **30.07 ms** | 85.59 ms | 166.75 ms | 58.56 ms | **2.85× faster** |
| Arithmetic Loop (`loop_sum`, 1M) | **107.05 ms** | 280.15 ms | 99.11 ms | 44.17 ms | **2.62× faster** |
| Recursion (`fib(28)`) | **98.62 ms** | 118.91 ms | 108.04 ms | 44.56 ms | **1.21× faster** |
| Collections (`collections_work`) | **29.03 ms** | 61.46 ms | 94.52 ms | 43.00 ms | **2.12× faster** |
| Strings (`strings_work`) | **37.95 ms** | 62.96 ms | 107.67 ms | 41.40 ms | **1.66× faster** |
| Dictionaries (`dict_work`) | **34.42 ms** | 57.25 ms | 99.21 ms | 36.26 ms | **1.66× faster** |
| JSON Encode/Decode (`json_work`) | **63.09 ms** | 87.49 ms | 99.00 ms | 43.12 ms | **1.39× faster** |
| OOP & `super` (`oop_work`) | **43.85 ms** | 63.51 ms | 90.96 ms | 35.01 ms | **1.45× faster** |
| Async/Await (`async_work`) | **48.43 ms** | 367.16 ms | 87.02 ms | 35.21 ms | **7.58× faster** |

Reproduce locally with `./tools/run_benchmarks.ps1` — full breakdown & bottleneck analysis in [docs/10_benchmarks.md](docs/10_benchmarks.md).

## Three Profiles, One Zero-Overhead Bytecode VM

Keywords normalize at lex time via comptime O(1) `StaticStringMap` lookup. The VM has **zero language branches** on the hot path.

**Kannada Unicode (`ಕನ್ನಡ`)**
```python
ಅಸಮ ಕ್ರಿಯೆ ಲೆಕ್ಕ(x: ಸಂಖ್ಯೆ):
    ಕೊಡು x * x

ಮುದ್ರಿಸು(ಕಾಯು ಲೆಕ್ಕ(6))
```

**Kanglish (Default `.krn`)**
```python
asama kriya lekka(x: int):
    kodu x * x

mudrisu(kaayu lekka(6))
```

**English (`# kirana: language=en`)**
```python
# kirana: language=en
async def square(x: int):
    return x * x

print(await square(6))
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
- **JS-Like `async`/`await`**: `async def` / `asama kriya` / `ಅಸಮ ಕ್ರಿಯೆ` functions immediately return lightweight concurrent task handles that compose with `await` / `kaayu` / `ಕಾಯು`.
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
- [Interactive Browser WASM Playground](playground/index.html)
- [18 Runnable Feature & Trilingual Parity Examples](examples/)

## Author & Sponsor

- **Author & Creator**: **Ravikirana Byadarahalli**
- **Official Sponsor**: **[RV Anveshana](https://rvanveshana.com)** (`rvanveshana.com`)

## Contribute

KiranaLang is MIT-licensed open source. Contributions of code, tests, docs, examples, and language design feedback are welcome! See [CONTRIBUTING.md](CONTRIBUTING.md) and [Code of Conduct](CODE_OF_CONDUCT.md).
