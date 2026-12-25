# 10. Performance Benchmarks

Reproducible cross-language benchmarks comparing **KiranaLang (`ReleaseFast`)** against **Python 3.13**, **Node.js (V8)**, and **Go (Native AOT)** using identical algorithms and verified identical outputs.

Run locally with:
```powershell
zig build -Doptimize=ReleaseFast
./tools/run_benchmarks.ps1
```

## Measured Results (Windows x86_64, Median of 3 Runs)

| Workload | Result | **KiranaLang** | **Python 3.13** | **Node.js (V8)** | **Go (AOT)** | **Kirana vs Python** |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **`startup`** (cold CLI + print) | `ok` | **28.87 ms** | 53.07 ms | 96.71 ms | 33.61 ms | **1.84× faster** |
| **`loop_sum`** (1,000,000 arithmetic loop) | `2999997` | **96.92 ms** | 248.50 ms | 141.18 ms | 48.99 ms | **2.56× faster** |
| **`fib_recursive`** (`fib(28)`, ~635k calls) | `317811` | **118.90 ms** | 128.81 ms | 99.32 ms | 37.16 ms | **1.08× faster** |
| **`collections_work`** (5,000 list create/sort/reverse) | `50000` | **31.10 ms** | 56.32 ms | 99.46 ms | 33.66 ms | **1.81× faster** |

## Why KiranaLang Is Fast

- **Beats Python 3.13 on 4/4 benchmarks** and **beats Node.js V8 on 3/4 benchmarks** (`startup`, `loop_sum`, `collections_work`) while compiling to a single ~1.4 MB static binary with zero JIT warm-up cost.
- **Inline Frame Locals (SBO)**: Functions with ≤ 16 locals allocate zero heap memory per call (`src/vm/frames.zig`).
- **Inlined Fast-Path Bytecode Loop**: Hoisted debug/metrics/cooperative hooks and inlined 48-bit NaN-boxed integer arithmetic, comparisons, local access, and jumps (`src/vm/execution.zig`).
- **`SmpAllocator` + O(1) GC Roots**: Fast runtime allocation with zero O(N²) root scanning (`src/memory/gc.zig`).

Benchmark sources: [benchmarks/](../benchmarks/) and [tools/run_benchmarks.ps1](../tools/run_benchmarks.ps1).
