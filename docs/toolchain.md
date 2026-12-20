# Spindle Toolchain

## Pinned Compiler

- Compiler: `agni 0.9.0`
- Release: GitHub `willramanand/agni`, tag `v0.9.0`
- Commit: `b3b3950046210880e590a764316cff85143087c5`
- Archive SHA256: `81189ef8e2364b15f08eba804be849e7af46ffc6f69b9a37dd9d13bcce0ad275`
- Binary SHA256: `507008178C85890405792FFBBD33FBFE53887D56D6B09E9D92B02E0FC8C29E63`
- Local path: `.toolchain\agni-0.9.0\dist\bin\agni.exe`
- Target: `windows-x64` (`x86_64-pc-windows-msvc`)
- OS: Windows
- Lint policy: `profile = "first-party"` (`agni-lint.toml`)

## Verification Commands

```powershell
$AGNI = ".\.toolchain\agni-0.9.0\dist\bin\agni.exe"

# Version
& $AGNI --version

# Format check
& $AGNI fmt --check bench\baseline_arrays.agni examples\consumer_smoke\src\main.agni

# Lint & check N0 baseline
& $AGNI check bench\baseline_arrays.agni --lint --deny-warnings

# Run N0 baseline (release)
& $AGNI run bench\baseline_arrays.agni --release

# Lint & run external consumer smoke test
& $AGNI check --manifest-path examples\consumer_smoke\agni.toml --lint --deny-warnings
& $AGNI run --manifest-path examples\consumer_smoke\agni.toml
```

## N0 Baseline Timings (`bench/baseline_arrays.agni`)

Fixture: deterministic `SplitMix64` (`SEED = 0x5EED_C0DE`), `Position { x, y, z: f32 }` + `Velocity { x, y, z: f32 }` (`dt = 0.5`), `BLOCK_ROWS = 1365` (32,760 bytes payload per block, ~32 KiB). 5 warmup steps, 30 timed samples via `std::time::Instant`, `--release` build. Bit-exact FNV-1a position checksum verified equal between direct and blocked layouts.

| N | Layout | Median (ns/entity) | p95 (ns/entity) | Checksum |
|---:|---|---:|---:|---|
| 1,000 | direct SoA | 1.000 | 1.100 | `742E4C0E02C0A856` |
| 1,000 | blocked SoA (~32 KiB) | 1.200 | 1.300 | `742E4C0E02C0A856` |
| 100,000 | direct SoA | 1.058 | 1.177 | `F4E07D638B85739F` |
| 100,000 | blocked SoA (~32 KiB) | 1.299 | 1.668 | `F4E07D638B85739F` |
