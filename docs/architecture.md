# Spindle ECS Architecture & Design Record

Pinned toolchain: `agni 0.9.0` (`.toolchain\agni-0.9.0\dist\bin\agni.exe`). Lint profile: `first-party` (`agni-lint.toml`).
Capability evidence: [`docs/capabilities.md`](capabilities.md) (probes P1–P8). Toolchain & N0 baseline: [`docs/toolchain.md`](toolchain.md).

## 1. Module Overview

| Module | File | Responsibility |
| --- | --- | --- |
| Root re-exports | `src/lib.agni` | Public API surface re-exports |
| Errors | `src/error.agni` | `EcsError` enum, equality, descriptions |
| Identity | `src/entity.agni` | `Entity`, `Location`, `EntityDirectory` over `std::collection::Store<Location>` |
| Component registry | `src/storage/registry.agni` | `ComponentId`, `ComponentKind`, `ComponentDescriptor`, `TypeRegistry` |
| Type-erased columns | `src/storage/column.agni` | `ColumnOps` vtable, `make_column_ops<T>`, `make_tag_ops`, typed slice/push/replace helpers |
| Storage blocks | `src/storage/block.agni` | `Block`, `DEFAULT_BLOCK_TARGET_BYTES`, `compute_block_capacity` |
| Entity bundle | `src/storage/bundle.agni` | `RegisterFn`, `BundleEntry`, `EntityBundle` final-signature construction builder |
| Archetype catalog | `src/storage/archetype.agni` | `Archetype`, `ArchetypeCatalog`, `MAX_RECYCLED_BLOCKS`, transition edge caches |
| Query terms & signatures | `src/query/terms.agni` | `Signature`, `ProjectionKind`, `ProjectionTerm`, `QueryTerms` |
| Prepared queries | `src/query/plan.agni` | `ENTITY_SLOT_SENTINEL`, `LayoutBinding`, `PreparedQuery` |
| Query execution | `src/query/exec.agni` | Plan preparation, incremental layout cache refresh, typed row/batch execution (`exec_batches_*`) |
| World container | `src/world.agni` | `World` owning entity directory, registry, archetypes, resources, and `flush_commands` playback |
| Resources | `src/run/resources.agni` | `ResourceId`, `ResourceStore` |
| Deferred commands | `src/run/commands.agni` | `RegisterFn`, `CommandOp`, `CommandEntry`, `Commands` |
| Schedule graph | `src/run/graph.agni` | `PhaseId`, `SystemId`, `PhaseDecl`, `SystemDecl`, `DependencyEdge`, `ConflictDiagnostic`, `CompiledPlan`, `ScheduleGraph` |
| Diagnostics | `src/run/diagnostics.agni` | `WorldCounters`, `CommandRejectKind`, `CommandRejection`, `FlushReport`, `MAX_REJECTION_SAMPLES`, `AccessMode`, `PhaseSummary`, `SystemSummary`, `ScheduleInspection`, `TraceConfig` |

---

## 2. Supported Payloads

### Accepted
- **Owned non-linear Agni structs (`T: Owned`)**: Dense data components are registered via `TypeRegistry.register_data<T: Owned>()` and stored in per-archetype `ArrayList<T>` columns erased inside `std::any::Any`. Component identity is keyed by compiler `std::reflect::TypeId` in `TypeMap<ComponentId>` (aliases unify; distinct generic instantiations and distinct same-layout structs stay distinct; verified in P2).
- **`Copy` and non-`Copy` drop-counted types**: Both trivial `Copy` values and `impl not Copy` types with `drop fn` are supported with exact drop accounting across push, replace, cross-archetype transfer, swap-remove, block clear, and rejected `push_any`/`replace_any` paths (verified in P5, P7, and `src/storage/column.agni` tests).
- **Explicit zero-sized tags**: Registered via `TypeRegistry.register_tag<T: Owned>()` and attached via `World.add_tag`, `Commands.add_tag<T: Owned>()`, and `EntityBundle.with_tag`. Tags record `ComponentKind.tag`, `size = 0`, and `make_tag_ops()`, participate in canonical `Signature` identity, and allocate **no** dense column slots in `Block.columns` or `Archetype.data_components`.

### Explicitly Rejected
- **Borrowed views / `ref struct`** (e.g., `StringView`): Cannot live inside owning non-`ref` component structs or `Any` payloads (compiler `E0207`). Owning metadata stores `String` and exposes `StringView` through getters (e.g., `ComponentDescriptor.name()`).
- **Self-referential / address-sensitive payloads**: Rows relocate in memory on `swap_remove` compaction, cross-archetype transfer, and `ArrayList` buffer growth. Component values must be safely movable by value.
- **Linear obligations**: Incompatible with type-erased `Any` storage, dynamic `swap_remove`, error-path dropping of rejected payloads, and deferred command buffer clearing/dropping.
- **Non-ZST tags and kind conflicts**: `TypeRegistry.register_tag<T>()` and `Commands.add_tag<T>()` reject any type with `mem::size_of<T>() != 0` with `EcsError.unsupported_storage`. Re-registering an existing `data` type as `tag` (or vice versa) also fails with `EcsError.unsupported_storage`.

---

## 3. Safety & Ownership Invariants

1. **Zero `unsafe` in Spindle core**: Production library code under `src/` contains zero `unsafe` blocks.
   - *Audit note*: The single `unsafe` block currently present in `src/` is at `src/storage/column.agni:289` inside the unit-test-only `drop fn DropItem` fixture (incrementing a test-owned raw `usize*` drop counter).
2. **Opaque generational `Entity` handles** (`src/entity.agni`, stdlib `std::collection::store`):
   - `Entity` is an opaque `Copy`, `Plain`, `Eq`, `Hash` wrapper over `std::collection::Handle<Location>`.
   - Layout: 64-bit `raw_store_id` (`u64`), 32-bit `raw_index` slot (`u32`), 32-bit `raw_generation` (`u32`).
   - Removal increments the slot generation so stale handles return `null` / `false`. When a slot reaches `u32::MAX` (`0xFFFFFFFF`, `MAX_GENERATION`), `Store` permanently retires it (`EntityDirectory.retired_count()`) so wraparound never resurrects a stale handle.
   - Foreign handles from another world/directory are rejected by `store_id` even when slot index and generation match (verified in P1).
3. **Disjoint mutable column & archetype borrows**:
   - Multi-column mutable access goes through `ArrayList.checked_get_two_mut` (`Block.columns_two_mut`, `ArchetypeCatalog.get_two_mut`).
   - Equal or out-of-bounds indices return `null` at runtime, preventing aliasing without `unsafe` (verified in P4).
4. **Reserve-before-commit structural transitions & validated `Any` + `ColumnOps`**:
   - Capacity is reserved before mutation (`Block.try_reserve_one`, `Archetype.ensure_non_full_block`, `ArchetypeCatalog.get_or_create`, `QueryTerms.add_read`/`add_write`).
   - `swap_remove` compaction moves the last live row into the vacated slot and repairs the displaced entity's `Location` entry in `EntityDirectory`.
   - `ColumnOps.transfer_row` downcasts **both** `src` and `dst` to `ArrayList<T>`, checks `row < src_list.len()`, and checks `dst_list.len() < dst_list.capacity()` **before** mutating either column; on any failure it returns `false` leaving both columns untouched.
   - `ColumnOps.push_any` and `ColumnOps.replace_any` validate `value.is<T>()`, column downcast, and capacity/bounds before committing; rejected `Any` payloads are dropped exactly once.
   - `ColumnOps.transfer_row` moves values with `swap_remove` + `push_within_capacity`, incurring zero spurious drops.
   - Tag `ColumnOps` (`make_tag_ops()`) are safe no-ops for lifecycle ops and reject `push_any`/`replace_any` with `EcsError.unsupported_storage` (dropping the rejected payload once).
5. **No row addresses or live references in cached/deferred structures**:
   - `PreparedQuery` stores only `bound_world_id`, `bound_world_generation`, `QueryTerms`, `cached_bindings` (`archetype_id` + column slot indices), `scanned_catalog_len`, and `dirty`.
   - `Commands` stores only `owner_world_id`, monotonic `next_ordinal`, schedule context indices (`phase_index`, `barrier_index`, `system_ordinal`, `partition_id`), and `CommandEntry` values containing `Entity` handles, `TypeId`, `RegisterFn`, and owned `Any` payloads.
   - Neither holds raw pointers, slice views, or borrows into `World` storage.
6. **Agni `0.9.0` compiler constraints shaping the design** (see [`docs/capabilities.md`](capabilities.md)):
   - `E0003`: Function-pointer fields cannot spell `fails E`; `ColumnOps` and `RegisterFn` return `Result<T, E>`.
   - `E0207`: `StringView` cannot be stored in non-`ref` structs; own `String` and expose `StringView` via methods.
   - `E0101`: Fields and methods cannot share a name; backing fields are private and differently named (e.g., `bound_world_id` / `world_id()`).
   - `W0934`: Generic callable bounds use `FnMut` for row and batch iteration loops and `FnOnce` for single-shot callbacks rather than over-strict `Fn`.

---

## 4. Error & Failure Contracts

### `EcsError` Categories (`src/error.agni`)

| Category | Variants | Typical Trigger |
| --- | --- | --- |
| Entity / World | `invalid_entity`, `wrong_world` | Stale/retired handle; handle or `PreparedQuery` or `Commands` target belongs to a different `world_id` |
| Component / Storage | `component_absent`, `component_duplicate`, `unsupported_storage` | Missing component in `Signature`/registry; duplicate ID; non-ZST tag, tag/data kind conflict, or `Any` type mismatch |
| Query / Plan / Access | `conflicting_access`, `invalid_plan` | Overlapping write/write or read/write in query or system; excluded+required contradiction; stale `world_generation` or mismatched `LayoutBinding` arity; duplicate system name |
| Resource | `missing_resource`, `duplicate_resource` | Absent live resource on `get`/`replace`/`remove`; inserting a resource type already present |
| Command | `stale_command` | Deferred command targets an entity invalidated before flush |
| Schedule / Barrier | `invalid_phase`, `dependency_cycle`, `unknown_system`, `missing_barrier` | Unknown or duplicate phase or backward cross-phase edge; intra-phase cycle; unregistered `before`/`after` ID; command-producing phase lacking a barrier at or after it |
| Capacity / Allocator / Invariant | `capacity_overflow`, `out_of_memory`, `internal_invariant` | `u32`/ordinal/layout overflow; `AllocError.out_of_memory` on fallible paths; mismatched `data_ops` length or erased `TypeId` mismatch |

### Recoverable Preparation Failures
Preparation and validation operations leave logical state unchanged on failure:
- `TypeRegistry.register_data`/`register_tag` validate ZST and kind conflicts and allocate name strings before pushing descriptor or inserting into `by_type`.
- `Signature` constructors reject duplicates without mutating inputs.
- `QueryTerms.add_read`/`add_write`/`add_require`/`add_exclude` validate contradictions/aliasing and reserve buffers before committing.
- `PreparedQuery.validate_world` and `PreparedQuery.add_binding` reject foreign worlds, mismatched generations, or wrong slot counts without mutating cached bindings.
- `Archetype.try_new` and `ArchetypeCatalog.get_or_create` validate all component IDs against `TypeRegistry` and reserve catalog storage before appending or bumping `rev`.
- `ScheduleGraph.add_phase`, `add_system`, and `compile` validate names, phases, internal access conflicts, edges, cycles, and barriers before returning a `CompiledPlan`.
- `Commands.destroy`/`add_tag`/`remove`/`add`/`replace` validate `entity.world_id() == owner_world_id` (and ZST size for `add_tag`) before enqueueing.

### Non-Transactional Ordered Command Playback
- Each queued command is stamped with a monotonic `ordinal: u64` and its active schedule context (`phase_index`, `barrier_index`, `system_ordinal`, `partition_id`).
- At a barrier, the queue is drained via `Commands.take_entries()` (leaving the buffer empty for reuse) and played back strictly in queue order.
- Playback is **non-transactional**: commands are validated and executed one by one in `World.flush_commands`. Recoverable rejections (`CommandRejectKind`: `stale_entity`, `wrong_world`, `component_duplicate`, `component_absent`, `unsupported_op`) skip only that command and do **not** roll back previously applied commands. `capacity_failure` (mapped from `EcsError.capacity_overflow` or `EcsError.out_of_memory` via `is_fatal_command_error`) is fatal: it records `failed_at_ordinal` and halts the flush early without rolling back earlier applied commands.
- Outcomes are recorded in `FlushReport`: `applied`, `rejected`, optional `failed_at_ordinal`, and a bounded `samples: ArrayList<CommandRejection>` capped at `MAX_REJECTION_SAMPLES = 16`.

### Fatal Allocator Aborts (Honest Boundary)
Fallible paths backed by `try_reserve`, `try_with_capacity`, `try_push`, `try_insert`, and `try_extend_from_slice` map `AllocError.out_of_memory` → `EcsError.out_of_memory` and `AllocError.invalid_layout` → `EcsError.capacity_overflow`.
However, some library paths currently use infallible stdlib allocations (e.g., `ScheduleGraph.add_phase`/`add_system`/`compile`, `ResourceStore.register_id`/`insert`/`replace`, and `FlushReport.record_rejection`). On backing allocator exhaustion, those infallible stdlib calls abort the process rather than returning `EcsError.out_of_memory`.

---

## 5. Storage & Block Sizing Tradeoffs

- **SoA by component**: Each `Block` stores one dense `entities: ArrayList<Entity>` and parallel `columns: ArrayList<Any>` where each element is an `ArrayList<T>` aligned 1:1 with `Archetype.data_components` and `Archetype.data_ops`.
- **Tags cost zero column storage**: Only `ComponentKind.data` components allocate columns or contribute to row stride; tag components affect only the archetype's canonical `Signature`.
- **Block payload target & configurability**:
  - Default: `DEFAULT_BLOCK_TARGET_BYTES = 32768` (32 KiB).
  - Capacity formula: `compute_block_capacity(entity_size, data_sizes, target_bytes)` sums `entity_size` plus all non-zero component sizes with checked arithmetic, returning `target_bytes / stride` (or `1` if stride is `0`, overflows `usize`, or exceeds `target_bytes`).
  - Configurable via `ArchetypeCatalog.with_block_target(target_bytes)` (e.g., 16 KiB / 32 KiB / 64 KiB) or `ArchetypeCatalog.with_forced_block_capacity(cap)` (clamped to `>= 1`) for deterministic boundary/recycling tests.
  - **Sizing rationale (N0 baseline, `docs/toolchain.md`)**: At 100,000 entities (`Position` + `Velocity`, 24 B payload, `BLOCK_ROWS = 1365`, ~32 KiB/block, `--release`), blocked SoA measured **1.299 ns/entity** median (**1.668** p95) vs **1.058 ns/entity** (**1.177** p95) for direct SoA with bit-exact checksum (`F4E07D638B85739F`). 32 KiB keeps working sets L1-resident while bounding per-archetype fragmentation.
- **Bounded empty block recycling (`MAX_RECYCLED_BLOCKS = 4`)**:
  - When a block becomes empty, it is cleared (retaining column capacity) and replaced in `blocks[id]` with a zero-capacity stub so live `Location.block_id` indices remain dense and stable.
  - Up to `MAX_RECYCLED_BLOCKS` (4) cleared blocks are retained in `free_blocks`. Excess empty blocks are dropped to release memory, and their IDs are pushed to `vacant_block_ids` for future reuse.
  - `Archetype.ensure_non_full_block()` selection priority: (1) `non_full_blocks`, (2) `free_blocks`, (3) `vacant_block_ids` (re-allocates a fresh block at the old slot ID), (4) append a new block ID (checked against `u32::MAX`).
  - Tradeoff: caps idle memory per archetype after burst spawns/destroys without losing O(1) direct indexing or causing churn on transient empty-block oscillations.
- **Append-only `ArchetypeCatalog`**:
  - Archetypes receive dense monotonic `u32` IDs indexed by `by_hash: Map<u64, ArrayList<u32>>` (with exact `Signature` equality check on hash collisions).
  - Archetype-to-archetype transitions are memoized in `Archetype.add_edges` and `remove_edges`.
  - A monotonic `rev: u64` tracks catalog mutations. `ArchetypeCatalog` grows append-only during normal operation so cached archetype IDs in `PreparedQuery` remain valid across incremental scans; `ArchetypeCatalog.clear()` resets the entire catalog and increments `rev`.

---

## 6. Query & Execution Model

### Four-Stage Separation
1. **Membership** (`src/query/terms.agni`):
   - `Signature` holds a sorted, deduplicated `ArrayList<u32>` and cached `SipHash13` 64-bit hash.
   - `QueryTerms` stores sorted unique `required` and `excluded` component ID lists.
   - **No 64-component limit**: `QueryTerms.matches(&Signature)` performs a linear sorted merge in `O(|required| + |excluded| + |sig|)` over arbitrary `u32` component IDs.
2. **Projection** (`src/query/terms.agni`):
   - Ordered `ArrayList<ProjectionTerm>` preserving caller declaration order across `ProjectionKind.entity`, `ProjectionKind.read`, and `ProjectionKind.write`.
   - Enforces aliasing and filter rules at build time: `write` rejects any prior `read` or `write` of the same ID (`conflicting_access`); multiple shared `read`s of the same ID are allowed; `required` and `excluded` are mutually disjoint (`invalid_plan`).
3. **Binding** (`src/query/plan.agni`):
   - `PreparedQuery` caches `LayoutBinding { archetype_id, column_slots }` mapping each projection term to its dense column slot (or `ENTITY_SLOT_SENTINEL = 0xFFFFFFFF` for `ProjectionKind.entity`).
   - Bound to `(bound_world_id, bound_world_generation)` and checked by `validate_world()`.
   - **Incremental catalog scan**: Tracks `scanned_catalog_len` and `dirty`. Because `ArchetypeCatalog` is append-only, clean queries scan only newly created archetypes `[scanned_catalog_len .. catalog.len()]` and call `mark_scanned(catalog.len())`. Mutating terms via `terms_mut()` or calling `invalidate()` clears cached bindings and resets the scan cursor.
4. **Execution**:
   - Explicit typed adapters (`src/query/exec.agni`) iterate bound archetypes and blocks using `FnMut` for both row loops and batch callbacks (`exec_batches_*`), reserving `FnOnce` for single-shot callbacks (per P6 / `W0934`).
   - Multi-column mutable borrows use `Block.columns_two_mut` (`checked_get_two_mut`) for runtime-checked non-aliasing access.

### Explicit Serial Phases, Barriers & Tie-Break Diagnostics (`src/run/graph.agni`)
- Schedules are explicitly serial and divided into ordered `PhaseDecl`s, each carrying `has_barrier_after: bool`.
- `SystemDecl` declares component reads/writes, resource reads/writes, `uses_commands`, `is_exclusive`, and explicit `before` / `after` `SystemId` edges.
- `ScheduleGraph.compile()` validates:
  - Unknown dependency targets (`unknown_system`).
  - Backward cross-phase edges (`invalid_phase`).
  - Intra-phase cycles (`dependency_cycle`; concrete cycle path extractable via `find_cycle_path()`).
  - Command-producing phases lacking a barrier at or after them (`missing_barrier`).
- Ordering uses deterministic Kahn topological sort per phase, breaking ties by lowest `SystemId.raw` (registration order).
- **Tie-break diagnostics**: For every pair of systems in the same phase where neither is transitively reachable from the other, `compile()` records a `ConflictDiagnostic` in `CompiledPlan.tie_break_diagnostics` for any overlapping component or resource write/write or read/write access. `CompiledPlan.inspect()` aggregates these into `ScheduleInspection` (`PhaseSummary.tie_break_warnings`).

---

## 7. Deferred Work & Boundaries

### C-Workstream (Compiler-Dependent)
- Automatic `world.system(integrate)` binding: Blocked on P8 — neither `std::reflect` nor `std::meta` exposes free-function parameter types or borrow modes (`&T` vs `&mut T` vs by-value), and `fn_annotation`/`annotation` accept only `fn()`.
- Contextual `::` factory syntax.
- Broader query arity beyond explicit typed adapters.

### L-Workstream (Later Library)
- P9 `jobs` parallelism (deferred from N0).
- Enableable components.
- Sparse components.
- Optional query terms.
- Typed events.
- Entity relationships.
- Prefabs.
- Per-column change filters.
- Spatial interface.

### V-Workstream (Post-Parity `vortex-crux`)
- **Hard parity boundary**: Zero `vortex-crux` access is performed or permitted under this assignment. All `vortex-crux` integration and evaluation work is strictly deferred until after Spindle reaches parity.
