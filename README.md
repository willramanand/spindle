# Spindle

Native Entity Component System (ECS) for Agni.

## Overview

- **Archetype Structure-of-Arrays (SoA) storage**: Dense component columns packed into ~32 KiB cache-friendly `Block`s (`DEFAULT_BLOCK_TARGET_BYTES = 32768`), with zero-column presence-only ZST tags and bounded empty block recycling.
- **Generational opaque handles with world isolation**: `Entity` wraps `std::collection::Handle<Location>` backed by `Store<Location>`, rejecting stale, retired, and cross-world handles.
- **Open-world `TypeRegistry` + `ColumnOps`**: Component identity keyed by compiler `std::reflect::TypeId` in `TypeMap<ComponentId>`; type-erased `ArrayList<T>` columns inside `std::any::Any` with validated `ColumnOps` vtables supporting both `Copy` and non-`Copy` drop-counted payloads.
- **Zero `unsafe` in core**: Production library code under `src/` contains zero `unsafe` blocks; disjoint mutable column and archetype borrows use `checked_get_two_mut`.
- **Serial phase scheduler with explicit structural barriers**: `ScheduleGraph` and `Schedule` compile phase ordering, access conflict diagnostics, intra-phase cycle checks, and deferred `Commands` flush barriers.
- **Agni `first-party` lint standard**: Checked against `agni-lint.toml` with zero errors, warnings, or advisories on the pinned `agni 0.9.0` toolchain.

## Quick Start

Uses shipped `agni 0.9.0` syntax matching `src/lib.agni` and `src/world.agni`.

```agni
module app;

import spindle::{Commands, EcsError, World};

struct Position {
    x: f32;
    y: f32;
}

struct Velocity {
    x: f32;
    y: f32;
}

struct Step {
    dt: f32;
}

struct Frozen {}

type IntegrateFn = fn(&mut Position, &Velocity, &Step);
type IntegrateBatchFn = fn(SliceMut<Position>, Slice<Velocity>, &Step);

// Ordinary row-wise gameplay function.
fn integrate(p: &mut Position, v: &Velocity, step: &Step) {
    p.x += v.x * step.dt;
    p.y += v.y * step.dt;
}

// Direct contiguous block slice function.
fn integrate_batch(ps: SliceMut<Position>, vs: Slice<Velocity>, step: &Step) {
    var i: usize = 0;
    while (i < ps.len()) {
        ps[i].x += vs[i].x * step.dt;
        ps[i].y += vs[i].y * step.dt;
        i += 1;
    }
}

fn demo() fails EcsError {
    var world = World.create();

    let e1 = try world.create_pair(
        Position { x: 0.0, y: 0.0 },
        Velocity { x: 2.0, y: 1.0 },
    );
    let e2 = try world.create_pair(
        Position { x: 10.0, y: 5.0 },
        Velocity { x: 1.0, y: 0.0 },
    );
    try world.add_tag<Frozen>(e2);

    var plan = try world.prepare_write_read<Position, Velocity>();
    try world.plan_exclude_tag<Frozen>(&mut plan);

    let step = Step { dt: 0.5 };
    try world.each_pair<Position, Velocity, Step, IntegrateFn>(&mut plan, &step, integrate);
    try world.batches_pair<Position, Velocity, Step, IntegrateBatchFn>(
        &mut plan,
        &step,
        integrate_batch,
    );

    // Deferred structural mutation flushed at a barrier.
    var cmds: Commands = world.new_commands();
    try cmds.add_tag<Frozen>(e1);
    let report = try world.flush_commands(&mut cmds);
    assert(report.applied == 1 && report.rejected == 0);
    return ok();
}
```

### Target Ergonomics (Deferred to Compiler Workstream)

Automatic binding of ordinary functions without explicit query/adapter type parameters (e.g., `world.system(integrate)`) is deferred to the compiler workstream. Probe `P8` (`docs/capabilities.md`) confirmed that Agni `0.9.0`'s `std::reflect` and `std::meta` do not expose free-function parameter types or borrow modes (`&T` vs `&mut T` vs by-value).

## Verification & Reproduction

Run from the repository root with the pinned toolchain:

```powershell
$AGNI = ".\.toolchain\agni-0.9.0\dist\bin\agni.exe"

# Format, static check, doc-check, lint, and tests
& $AGNI fmt --check
& $AGNI check --doc-check --lint --deny-warnings --test
& $AGNI lint --test --deny-warnings
& $AGNI test
& $AGNI test --release

# Negative ownership/borrow compile-fail fixtures
pwsh -File fixtures/negative/run_negative.ps1

# Examples and benchmarks
& $AGNI run --manifest-path examples/getting_started/agni.toml
& $AGNI check --manifest-path examples/consumer_smoke/agni.toml --lint --deny-warnings
& $AGNI run --manifest-path examples/consumer_smoke/agni.toml
& $AGNI run --manifest-path bench/spindle_bench/agni.toml --release
```

## Documentation

- [`docs/toolchain.md`](docs/toolchain.md) — Pinned `agni 0.9.0` toolchain, hashes, verification commands, and N0 baseline timings.
- [`docs/capabilities.md`](docs/capabilities.md) — N0 capability probe ledger (`P1`–`P8`) and observed compiler/lint constraints.
- [`docs/architecture.md`](docs/architecture.md) — Module layout, supported payloads, safety invariants, error contracts, and storage tradeoffs.
- [`docs/benchmarks.md`](docs/benchmarks.md) — Spindle benchmark methodology and comparative results.

## Scope & Isolation

Spindle is a standalone library package with zero external dependencies beyond the Agni standard library and zero interaction with `vortex-crux`.
