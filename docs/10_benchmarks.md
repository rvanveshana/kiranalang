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
| **`startup`** (cold CLI + print) | `ok` | **52.78 ms** | 106.73 ms | 144.33 ms | 53.40 ms | **2.02× faster** |
| **`collections_work`** (5,000 list create/sort/reverse) | `50000` | **38.87 ms** | 116.59 ms | 143.13 ms | 38.17 ms | **3.00× faster** |
| **`loop_sum`** (1,000,000 arithmetic loop) | `2999997` | 365.82 ms | 309.32 ms | 144.32 ms | 55.31 ms | **0.85×** |
| **`fib_recursive`** (`fib(28)`, ~635k calls) | `317811` | 240.93 ms | 121.41 ms | 98.84 ms | 43.59 ms | **0.50×** |

## Analysis

- **Strengths**:
  - **Cold Startup (`52.78 ms`)**: **2× faster than Python 3.13**, **2.7× faster than Node.js**, and on par with **Go (`53.40 ms`)** — ideal for serverless CGI and CLI workflows.
  - **Collections & Allocation (`38.87 ms`)**: **3× faster than Python 3.13**, **3.7× faster than Node.js**, and virtually tied with **Go (`38.17 ms`)** via `SmpAllocator` and O(1) GC root tracking.
- **Optimization Roadmap**:
  - **Tight Numeric Loops (`loop_sum`)**: Eliminate per-instruction debug/metrics/cooperative checks on the fast interpreter path and add specialized integer opcodes.
  - **Deep Recursion (`fib_recursive`)**: Store frame locals directly in the contiguous VM operand stack instead of per-frame heap slices (`ensureLocals`).

Benchmark sources: [benchmarks/](../benchmarks/) and [tools/run_benchmarks.ps1](../tools/run_benchmarks.ps1).
