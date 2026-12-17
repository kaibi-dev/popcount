# Popcount Standalone Engine Architecture

Popcount is a standalone, cross-platform Zig reimplementation of BTD6 solo simulation (Steam build `27219645`, game `58.2`) with bit-exact 1:1 parity goals.

## Why We Are Refactoring

The pre-refactor engine (`093f29b`) flattened BTD6's Entity/Behavior architecture into monolithic structs and manual queue-merge hacks:
- `native/catalog/model.zig` (`Attack`: 191 fields, `Weapon`: 59 fields) imported `World` and runtime modules.
- `native/sim/world.zig` (`World`: 96 fields) lived inside a **116-file strongly connected dependency cycle**.
- `World.move()` manually merge-sorted 5 queues (`bloons`, `shots`, `sentries`, `child_turns`, `due_effects`) using synthetic watermarks to approximate BTD6's single creation-ordered `Simulation.Simulate` process list.
- `native/core/track.zig` called Windows `ucrtbase` `sinf`/`cosf`/`atan2f` on Windows and fell back to `f64` math on Linux/macOS, breaking cross-platform bit-exactness.
- Every new BTD6 behavior required adding flat struct fields and bumping `PCAT` (20 bumps in 4 days: PCAT 96 → 116).

## Target Architecture & Non-Negotiable Invariants

1. **Cross-Platform Bit-Exact Core (`native/core/`)**
   - Zero OS-specific math or platform divergence in simulation ticks.
   - Pure Zig deterministic binary32 `sinf`/`cosf`/`atan2f` matching Windows UCRT bit-for-bit across `x86_64-windows`, `x86_64-linux-gnu`, and `aarch64-macos`.
   - Windows-only observer/pipe bridge code strictly isolated inside `native/bridge/`.

2. **Strict Layered DAG (Breaking the 116-File `World` Cycle)**
   - `native/core/` → zero imports from other engine layers.
   - `native/catalog/` → immutable data definitions & archive serialization ONLY; **zero imports** from `sim/`, `combat/`, `bloons/`, or `towers/` runtime logic.
   - `native/sim/` → match/world state, unified `ProcessList`, factory pool lifecycle, and typed phase contexts.
   - `native/combat/`, `native/bloons/`, `native/towers/`, `native/economy/`, `native/maps/`, `native/boss/` → depend downward on `core/`, `catalog/`, and explicit `sim/` interfaces, never back into `replay/`, `bridge/`, or `assets/`.
   - Enforced automatically by `python tools/gate.py` (dependency-cycle & struct-field budgets can only shrink, never grow).

3. **Unified Creation-Ordered `ProcessList`**
   - Mirrors `Simulation.Simulate (bf99d0)` and `FlushProcessList (bf18c0)` directly.
   - Bloons, Projectiles, Weapons/Attacks, Sub-towers (Sentries/AirUnits/Pets), and timed Mutators register into one creation-ordered process list with explicit lifetime/tombstone removal and `UpdatedModel` preservation.
   - Eliminates `moveBefore`, `childrenBefore`, `sentriesBefore`, `next_bloon_at_emit`, and manual multi-stream interleaving.

4. **Composable Behavior Pipelines (Replacing 191-Field `Attack`)**
   - Immutable tagged behavior slices (`EmissionBehavior`, `TravelBehavior`, `CollisionBehavior`, `TriggerBehavior`, `StatusBehavior`, `WeaponBehavior`) stored contiguously in the catalog arena.
   - Adding a newly reverse-engineered BTD6 `*BehaviorModel` becomes adding a self-contained tagged union variant rather than expanding flat structs and churning archive versions.

5. **Discipline Rules**
   - One authoritative verification command: `python tools/gate.py`.
   - Never create `group*` artifact directories or duplicate `.pcat` copies in `runs/`.
   - Every architectural milestone lands as a clean, reviewed git commit passing `gate.py` with zero regressions.
