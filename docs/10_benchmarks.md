# 10. Performance Benchmarks

Reproducible cross-language benchmarks comparing **KiranaLang (`ReleaseFast`)** against **Python 3.13**, **Node.js (V8)**, and **Go (Native AOT)** across **9 real-world workloads** with verified identical outputs.

Run locally with:
```powershell
zig build -Doptimize=ReleaseFast
./tools/run_benchmarks.ps1
```

## Measured Results (Windows x86_64, Median of 3 Runs, End-to-End Process Time)

| Workload | Scenario | Result | **KiranaLang** | **Python 3.13** | **Node.js (V8)** | **Go (AOT)** | **Kirana vs Py** |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **`startup`** | Cold CLI + compile + print | `ok` | **30.07 ms** | 85.59 ms | 166.75 ms | 58.56 ms | **2.85× faster** |
| **`loop_sum`** | 1,000,000 arithmetic loop | `2999997` | **107.05 ms** | 280.15 ms | 99.11 ms | 44.17 ms | **2.62× faster** |
| **`fib_recursive`** | `fib(28)` (~635k calls) | `317811` | **98.62 ms** | 118.91 ms | 108.04 ms | 44.56 ms | **1.21× faster** |
| **`collections_work`** | 5k list create/sort/reverse | `50000` | **29.03 ms** | 61.46 ms | 94.52 ms | 43.00 ms | **2.12× faster** |
| **`strings_work`** | 5k strip/upper/replace/split/join | `85000` | **37.95 ms** | 62.96 ms | 107.67 ms | 41.40 ms | **1.66× faster** |
| **`dict_work`** | 5k dict create/update/get/pop | `25010000` | **34.42 ms** | 57.25 ms | 99.21 ms | 36.26 ms | **1.66× faster** |
| **`json_work`** | 2k JSON encode + decode | `2083000` | **63.09 ms** | 87.49 ms | 99.00 ms | 43.12 ms | **1.39× faster** |
| **`oop_work`** | 20k class init + `super` dispatch | `400000000` | **43.85 ms** | 63.51 ms | 90.96 ms | 35.01 ms | **1.45× faster** |
| **`async_work`** | 400 concurrent async/await tasks | `120400` | **48.43 ms** | 367.16 ms | 87.02 ms | 35.21 ms | **7.58× faster** |

## Summary

- **Beats Python 3.13 on 9/9 workloads** (1.21× to 7.58× faster).
- **Beats Node.js (V8) on 8/9 workloads** end-to-end (V8 pays ~85–165 ms cold startup; KiranaLang starts in ~30 ms).
- **Matches or beats Go AOT** on short-lived CLI/script workloads (`startup`, `collections_work`, `strings_work`, `dict_work`) while compiling to a single ~1.4 MB zero-dependency executable.

## Where KiranaLang Still Lags (and Exact Reasons Why)

1. **Tight CPU Loops (`loop_sum`, `fib_recursive`) vs. Go AOT & Warmed-Up V8 JIT**
   - **Why**: KiranaLang executes a bytecode interpreter loop (`src/vm/execution.zig`) with no native JIT or AOT machine-code backend yet. Go compiles directly to x86-64 machine instructions, and V8 JIT-compiles hot loops after warm-up.
2. **JSON (`json_work`) vs. Go AOT**
   - **Why**: Decoding JSON allocates a dynamic `ManagedDict` and calls `internString()` for every key/string (which currently scans `vm.strings` linearly rather than using a hash-based string intern table), whereas Go decodes directly into fixed struct fields.
3. **OOP Method Dispatch (`oop_work`) vs. Go AOT**
   - **Why**: Each instance stores fields in a hash dictionary (`ManagedInstance.fields`) and `callMethod`/`callSuper` scans `chunk.methods` linearly on each call (no hidden-class fixed field slots or inline method caches yet).
4. **High-Concurrency Async Scaling (`async_work` at 10k+ tasks) vs. Go Goroutines**
   - **Why**: KiranaLang's `async` tasks currently run on a bounded worker pool with per-task VM state and copied transfer packets rather than single-threaded stackless coroutines on an OS event loop (`epoll`/`kqueue`/`IOCP`). It is already **7.58× faster than Python `asyncio`** at 400 tasks, but scaling to 100k+ idle I/O tasks will require stackless event-loop coroutines.

Benchmark sources: [benchmarks/](../benchmarks/) and [tools/run_benchmarks.ps1](../tools/run_benchmarks.ps1).
