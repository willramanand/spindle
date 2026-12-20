# N0 Capability Ledger (Agni 0.9.0)

Pinned toolchain: `C:\repos\spindle\.toolchain\agni-0.9.0\dist\bin\agni.exe` (`agni 0.9.0`).

## Probe Results (P1–P8)

| Probe | Experiment | Source Path | Expected | Actual on Agni `0.9.0` | Diagnostics / Limits | Chosen Design Path |
| --- | --- | --- | --- | --- | --- | --- |
| P1 | Generational identity for `Store<Loc>` and `Handle<Loc>` (cross-store rejection, slot reuse, clear, generation retirement at `0xFFFFFFFF`) | `probes/p1_identity.agni` | Exit 0; cross-store handles rejected, stale handles invalidated, exhausted slots retired | PASS (exit 0) | None | Use `Store<Location>` / `Handle<Location>` for entity directory and generational validation |
| P2 | `std::reflect::type_id<T>()` and `TypeMap<u32>` identity rules (distinct structs, type alias, distinct generic instantiations) | `probes/p2_type_id.agni` | Exit 0; `Pos != Vel`, `Pos == PosAlias`, `Wrap<i32> != Wrap<u32>`, `TypeMap` resolves alias | PASS (exit 0) | None | Key `TypeRegistry` component lookup by compiler `TypeId` via `TypeMap<ComponentId>` |
| P3 | Type-erased `ArrayList<Item>` stored in `std::any::Any` (mismatched downcast rejected, growth beyond initial capacity, drop count) | `probes/p3_any_column.agni` | Exit 0; wrong downcasts return `null`, growth preserves values, `DROP_COUNT == 20` on scope exit | PASS (exit 0) | None | Store dense SoA component columns as `ArrayList<T>` inside `std::any::Any` |
| P4 | Disjoint mutable column borrows from `ArrayList<Any>` via `checked_get_two_mut` | `probes/p4_disjoint.agni` | Exit 0; `(0, 0)` returns `null`, `(0, 1)` and `(1, 0)` yield disjoint mutable/shared borrows, appending a 3rd column preserves data | PASS (exit 0) | None | Borrow multi-column archetypes safely via `checked_get_two_mut` (no unsafe aliasing) |
| P5 | Non-`Copy` drop-counted element lifecycle (`Tracked impl not Copy`) in `ArrayList` and `Any`-erased transfer | `probes/p5_lifecycle.agni` | Exit 0; `try_reserve`/`push_within_capacity`/`swap_remove`/replacement/transfer preserve exact drop count (`drops=7`) | PASS (exit 0, `P5_PASS: drops=7`) | None | Archetype row moves use `swap_remove` + `push_within_capacity` with zero spurious drops |
| P6 | Callables, generic `FnMut`/`FnOnce` bounds, named functions, capturing closures, row/batch iteration, `size_of`/`align_of` incl. ZST | `probes/p6_callables.agni` | Exit 0; `Position` 12/4, ZST `Frozen` 0/1, named and closure row/batch paths pass | PASS (exit 0, `P6_PASS: pos=12/4 frozen=0/1 named+closure rows+batch ok`) | `W0934` flags `Fn` as stricter than needed when `FnMut`/`FnOnce` suffice | Use `FnMut` for row loops and `FnOnce` for batch callbacks; support ZST tags without column data |
| P7 | Type-erased `ColumnOps` vtable via generic `fn make_column_ops<T: Owned>()` for `Copy` and non-`Copy` drop-counted components | `probes/p7_binding.agni` | Exit 0; mismatch transfer rejected without mutating src/dst, exact drops (`drops=3`) | PASS (exit 0, `P7_PASS: copy+tracked ops, mismatch rejected untouched, drops=3`) | `E0003` rejects `fails E` syntax inside `fn(...)` type spellings | Store `Result<T, E>` return types in `ColumnOps` fn-ptr fields; validate both `src` and `dst` types before moving |
| P8 | `std::reflect` and `std::meta` introspection (`type_id`, `type_name`, `layout_id`, `info`, `fields`, `methods`, `fn_annotation`/`annotation`) | `probes/p8_introspection.agni` | Determine whether automatic free-function parameter/borrow introspection exists | PASS (exit 0, `P8_PASS: reflect(type_id,type_name,layout_id,info,fields,fn_annotation:fn())+meta(fields,methods,annotation:fn()); NO_FN_PARAM_INTROSPECTION`) | Neither `std::reflect` nor `std::meta` exposes free-function parameter types or borrow modes (`&T` vs `&mut T` vs by-value); `fn_annotation`/`annotation` accept only `fn()` | Use explicit typed adapters (`prepare_write_read`, `each_pair`, `batches_pair`, etc.) in N1–N5; defer automatic `world.system(fn)` to C-workstream |

### Summary of P1–P7 Architecture Proof

P1–P7 all pass on Agni `0.9.0`, proving open-world type-erased SoA column storage using `Any` + `ColumnOps` + `Store<Location>` + `TypeMap` + `checked_get_two_mut` with exact drop accounting for both `Copy` and non-`Copy` types.

### Deferred Probes

- **P9 (`jobs` parallelism):** Deferred to the L-workstream per brief.

## Observed Compiler & Lint Constraints

- **`E0003` (`fails E` in function pointer types):** Function pointer field types cannot use `fails E` syntax (see `probes/p7_binding.agni`). Workaround: write the desugared `Result<T, E>` return type in `fn(...)` spellings.
- **`E0207` (`StringView` inside non-`ref` structs):** `StringView` is a `ref struct` and cannot be stored as a field of an owning non-`ref` struct. Workaround: store an owned `String` (e.g., `type_name: String` in `ComponentDescriptor` at `src/storage/registry.agni`) and expose `StringView` via a getter method.
- **`E0101` (field/method name collision):** A struct field and a method on the same struct cannot share the same identifier. Workaround: distinguish private backing field names from public getter methods (e.g., `bound_world_id` with `world_id()`, `query_terms` with `terms()`, `cached_bindings` with `bindings()`, `scanned_catalog_len` with `last_catalog_len()` in `src/query/plan.agni`).
- **`W0934` (over-strict callable bound):** Under `first-party` lint (`agni-lint.toml`), generic callable bounds using `Fn` emit `W0934` when `FnMut` or `FnOnce` suffice. Workaround: bound row callbacks with `FnMut` and single-shot batch callbacks with `FnOnce`.
