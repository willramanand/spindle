# Spindle Benchmarks

## Environment & Methodology (§12.2)

- **Compiler**: `agni 0.9.0` (`LLVM 23.1.6`), pinned at `.toolchain\agni-0.9.0\dist\bin\agni.exe`
  - Commit: `b3b3950046210880e590a764316cff85143087c5`
  - Binary SHA256: `507008178C85890405792FFBBD33FBFE53887D56D6B09E9D92B02E0FC8C29E63`
- **Target**: `windows-x64` (`x86_64-pc-windows-msvc`)
- **Host**: Microsoft Windows 11 Pro (`10.0.26300`), 13th Gen Intel(R) Core(TM) i9-13900K (24C/32T), 63.7 GiB RAM
- **Profile**: `--release`
- **Runtime Sampling Protocol**: Warm-up iterations followed by 30 timed samples via `std::time::Instant`. Report median and p95 latency alongside bit-exact FNV-1a checksums verified across implementations/layouts.
- **Allocation Instrumentation Note**: Agni `0.9.0` stdlib exposes `TrackingAllocator` in `std::memory::testing` for explicit `Allocator`-parameterized containers, but does **not** expose a global heap-allocation counter hook for `AllocRef.heap()`. Steady-state zero-allocation query iteration is therefore verified structurally by code audit rather than a global runtime malloc hook:
  - `query::exec::refresh_plan` ([src/query/exec.agni](../src/query/exec.agni)) returns `ok()` immediately without allocating or incrementing `WorldCounters.cache_refreshes` when `!plan.is_dirty() && plan.last_catalog_len() == catalog.len()`.
  - `query::exec::exec_write_read` ([src/query/exec.agni](../src/query/exec.agni)) iterates borrowed archetype block column slices (`column_slice_mut` / `column_slice`) in place with zero heap allocation.
  - `WorldCounters.cache_refreshes` is cumulative (1 after initial prime); warmed steady-state runs show zero delta (no increment during `warmed_run_1ent` / W5b, and W5d asserts `cache_refreshes` remains unchanged across same-layout block growth).
- **Build-Cost Protocol**: Measured via [`bench/build_cost.ps1`](../bench/build_cost.ps1) with isolated temporary `--cache-dir` and `--build-dir` directories under `.agni/bench-build-cost/` and `--no-daemon` to prevent cross-run cache or daemon contamination. Temporary directories are deleted on script exit. Consumer packages (`N = 1, 10, 100`) declare `N` distinct component structs, typed kernel functions, `register_component<Comp_i>`, `create_one`, `prepare_write<Comp_i>`, `each_write<Comp_i, u32, KernelFn_i>`, and `Schedule.add_system` registrations (exercising full per-system monomorphization cost). `agni fetch --offline` is executed outside the timed check/build window for generated consumers.

## Runtime Benchmarks

Measured with `bench/spindle_bench` under `--release` (warm-up + 30 samples via `std::time::Instant`).

### Workload 1: Dense Iteration (`seed=0x5EED_C0DE`, `dt=0.5`, warmup=5, samples=30)

| N | Variant | Median (ns/ent) | p95 (ns/ent) | Overhead vs `direct_soa` | Checksum |
|---:|---|---:|---:|---:|---|
| 1,000 | `direct_soa` | 1.200 | 1.300 | 0.0% | `742E4C0E02C0A856` |
| 1,000 | `blocked_soa_32k` | 1.400 | 1.500 | 16.7% | `742E4C0E02C0A856` |
| 1,000 | `batches_pair_32k` | 1.300 | 1.400 | 8.3% | `742E4C0E02C0A856` |
| 1,000 | `each_pair_32k` | 1.400 | 1.500 | 16.7% | `742E4C0E02C0A856` |
| 100,000 | `direct_soa` | 1.194 | 1.373 | 0.0% | `F4E07D638B85739F` |
| 100,000 | `blocked_soa_32k` | 1.276 | 1.456 | 6.9% | `F4E07D638B85739F` |
| 100,000 | `batches_pair_32k` | 1.166 | 1.227 | -2.4% | `F4E07D638B85739F` |
| 100,000 | `each_pair_32k` | 1.129 | 1.306 | -5.5% | `F4E07D638B85739F` |
| 100,000 | `target_16k` | 1.206 | 1.389 | 1.0% | `F4E07D638B85739F` |
| 100,000 | `target_32k` | 1.157 | 1.276 | -3.2% | `F4E07D638B85739F` |
| 100,000 | `target_64k` | 1.212 | 1.419 | 1.4% | `F4E07D638B85739F` |

At N=100,000, Spindle beats the ≤10% dense-iteration overhead target (`-2.4%` for `batches_pair_32k`, `-5.5%` for `each_pair_32k`) due to 32 KiB L1 block residency. At N=1,000, `each_pair_32k` (+16.7%, 1.4 vs 1.2 ns/ent) reflects Windows 100 ns timer quantization on sub-2 µs runs.

### Workload 2: Fragmentation (`N=10000`, 7 tag types)

| Archetypes | Path | Median (ns/ent) | p95 (ns/ent) |
|---:|---|---:|---:|
| 1 | `batches_pair` | 1.170 | 1.220 |
| 1 | `each_pair` | 1.230 | 1.310 |
| 16 | `batches_pair` | 1.145 | 1.200 |
| 16 | `each_pair` | 1.320 | 1.620 |
| 128 | `batches_pair` | 1.390 | 1.510 |
| 128 | `each_pair` | 1.515 | 1.760 |

### Workload 3: Structural Churn (`N=10000`, `Frozen` toggle via `Commands`)

| Churn | Commands | Queue Median (ns/ent) | Queue (ns/op) | Queue p95 (ns/ent) | Flush Median (ns/ent) | Flush (ns/op) | Flush p95 (ns/ent) |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 0% | 0 | 0.000 | 0.0 | 0.010 | 0.000 | 0.0 | 0.010 |
| 1% | 100 | 0.250 | 25.0 | 1.080 | 1.050 | 105.0 | 1.130 |
| 10% | 1,000 | 2.155 | 21.6 | 2.530 | 10.035 | 100.3 | 11.460 |
| 50% | 5,000 | 96.060 | 192.1 | 109.800 | 65.185 | 130.4 | 74.050 |

### Workload 4: Lookup (`N=10000`)

| Operation | Median (ns/lookup) | p95 (ns/lookup) |
|---|---:|---:|
| `seq_valid_read` | 12.705 | 18.580 |
| `shuf_valid_read` | 17.680 | 18.490 |
| `stale_miss_alive` | 1.630 | 2.360 |

### Workload 5: Query Lifecycle

| Operation | Median (ns) | p95 (ns) | Notes |
|---|---:|---:|---|
| `first_bind_empty` | 600.0 | 800.0 | — |
| `warmed_run_1ent` | 0.0 | 100.0 | `refreshes=1` |
| `new_matching_arch` | 100.0 | 200.0 | — |
| `same_layout_blk_grow` | 100.0 | 100.0 | — |

### Workload 6: Scheduling (3 phases, 4 systems, 1 barrier)

| Operation | Median (ns) | p95 (ns) |
|---|---:|---:|
| `schedule_compile_3p` | 1000.0 | 1300.0 |
| `schedule_run_3p_1bar` | 150.0 | 200.0 |

## Build Cost

Reproduce with:

```powershell
powershell -ExecutionPolicy Bypass -File bench/build_cost.ps1
```

### Spindle Package Build Cost

| Operation | Time (ms) |
|---|---:|
| Cold `check` | 475.6 |
| Warm no-op `check` | 472.5 |
| Cold `test --release` | 5,699.6 |

### Consumer Package Build Cost (Distinct System Registrations)

| Systems | Cold `check` (ms) | Cold `build --release` (ms) | Warm no-op `build --release` (ms) | Release Binary (bytes) |
|---:|---:|---:|---:|---:|
| 1 | 681.1 | 1,706.6 | 432.2 | 297,984 |
| 10 | 615.2 | 1,681.6 | 149.9 | 361,472 |
| 100 | 729.3 | 3,923.5 | 162.0 | 1,010,176 |

### Scaling Notes

- Cold `check` stays nearly flat from 1 to 100 distinct systems (681.1 ms → 729.3 ms).
- Cold `build --release` scales from 1,706.6 ms (1 system) to 3,923.5 ms (100 systems), ~22.4 ms per additional distinct monomorphized system.
- Warm no-op `build --release` stabilizes at ~150–162 ms for 10–100 systems (432.2 ms on the 1-system run reflects first-run `--no-daemon` warm-up; subsequent runs stay sub-200 ms).
- Release binary size grows from 297,984 bytes (1 system) to 1,010,176 bytes (100 systems), ~7,194 bytes per additional distinct monomorphized system (component descriptor + query/iteration instantiation + schedule closure).
