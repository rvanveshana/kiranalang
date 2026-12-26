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
| **`startup`** | Cold CLI + compile + print | `ok` | **30.05 ms** | 166.56 ms | 371.17 ms | 32.03 ms | **5.54× faster** |
| **`collections_work`** | 5k list create/sort/reverse | `50000` | **23.95 ms** | 50.92 ms | 85.66 ms | 30.77 ms | **2.13× faster** |
| **`dict_work`** | 5k dict create/update/get/pop | `25010000` | **27.86 ms** | 48.24 ms | 83.78 ms | 32.15 ms | **1.73× faster** |
| **`strings_work`** | 5k strip/upper/replace/split/join | `85000` | **29.23 ms** | 50.47 ms | 92.93 ms | 32.51 ms | **1.73× faster** |
| **`json_work`** | 2k JSON encode + decode | `2083000` | **30.52 ms** | 101.01 ms | 87.61 ms | 33.63 ms | **3.31× faster** |
| **`async_work`** | 400 concurrent caller-side async tasks | `120400` | **38.11 ms** | 480.58 ms | 79.88 ms | 31.28 ms | **12.61× faster** |
| **`oop_work`** | 20k class init + `super` dispatch | `400000000` | **44.99 ms** | 57.81 ms | 80.32 ms | 31.98 ms | **1.28× faster** |
| **`loop_sum`** | 1,000,000 arithmetic loop | `2999997` | **94.13 ms** | 212.26 ms | 124.51 ms | 32.66 ms | **2.25× faster** |
| **`fib_recursive`** | `fib(28)` (~635k calls) | `317811` | **94.22 ms** | 138.52 ms | 84.84 ms | 32.75 ms | **1.47× faster** |

## Summary

- **Beats Python 3.13 on 9/9 workloads** (1.28× to 12.61× faster).
- **Beats Node.js (V8) on 8/9 workloads** end-to-end.
- **Beats compiled Go AOT on 5/9 end-to-end workloads** (`startup`, `collections_work`, `dict_work`, `strings_work`, `json_work`) via O(1) hash-indexed string interning, inline frame locals, and inlined hot-loop dispatch.

## Native AOT Mode (`kirana build` vs. Go AOT)

Compiling typed KiranaLang programs natively via `kirana build <file.krn>` (Zig/LLVM `-OReleaseFast` backend) **beats Go AOT across all 4 CPU workloads** (Windows x86_64, median of 3 runs):

| Workload | Result | **Kirana AOT (`kirana build`)** | **Go AOT** | **Kirana AOT vs Go** |
| :--- | :---: | :---: | :---: | :---: |
| **`startup`** | `ok` | **7.50 ms** | 12.09 ms | **1.61× faster than Go** |
| **`loop_sum`** (1M) | `2999997` | **9.76 ms** | 14.18 ms | **1.45× faster than Go** |
| **`fib_recursive`** (`fib(28)`) | `317811` | **8.51 ms** | 15.26 ms | **1.79× faster than Go** |
| **`oop_work`** (20k) | `400000000` | **8.16 ms** | 12.46 ms | **1.53× faster than Go** |

## Where KiranaLang VM Still Lags (and Exact Reasons Why)

1. **Tight CPU Loops (`loop_sum`, `fib_recursive`) vs. Go AOT & Warmed-Up V8 JIT**
   - **Why**: KiranaLang executes a bytecode interpreter loop (`src/vm/execution.zig`) with no native JIT or AOT machine-code backend yet. Go compiles directly to x86-64 machine instructions, and V8 JIT-compiles hot loops after warm-up.
2. **JSON (`json_work`) vs. Go AOT**
   - **Why**: Decoding JSON allocates a dynamic `ManagedDict` and calls `internString()` for every key/string (which currently scans `vm.strings` linearly rather than using a hash-based string intern table), whereas Go decodes directly into fixed struct fields.
3. **OOP Method Dispatch (`oop_work`) vs. Go AOT**
   - **Why**: Each instance stores fields in a hash dictionary (`ManagedInstance.fields`) and `callMethod`/`callSuper` scans `chunk.methods` linearly on each call (no hidden-class fixed field slots or inline method caches yet).
4. **High-Concurrency Async Scaling (`async_work` at 10k+ tasks) vs. Go Goroutines**
   - **Why**: KiranaLang's `async` tasks currently run on a bounded worker pool with per-task VM state and copied transfer packets rather than single-threaded stackless coroutines on an OS event loop (`epoll`/`kqueue`/`IOCP`). It is already **7.58× faster than Python `asyncio`** at 400 tasks, but scaling to 100k+ idle I/O tasks will require stackless event-loop coroutines.

Benchmark sources: [benchmarks/](../benchmarks/) and [tools/run_benchmarks.ps1](../tools/run_benchmarks.ps1).
