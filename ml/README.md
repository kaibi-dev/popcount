# Popcount Least-Cash CHIMPS + Micro RL (`ml/`)

Budget-conditioned Spatial CNN + Entity Transformer PPO trained directly against Popcount's multi-threaded C ABI (`libpopcount`).

## Architecture
- **C ABI Extensions (`include/popcount.h`, `native/offline/raster.zig`, `native/actions/decisions.zig`)**:
  - `pc_batch_step_actions`: multi-threaded continuous-action batch stepping (`PC_HOLD` advances ticks without acting).
  - `pc_env_static_raster` / `pc_batch_static_raster`: `[10, 58, 75]` map terrain, LOS walls, elevation, track progress, and range-32/50 coverage heatmaps.
  - `pc_env_dynamic_raster` / `pc_batch_dynamic_raster`: `[N, 8, 58, 75]` real-time tower footprints, range/camo coverage, bloon RBE/MOAB/Camo/Lead density, and leak urgency.
  - `pc_env_site_mask` / `pc_batch_site_mask`: exact `75x58` placement legality + affordability mask computed via `Match.location` / `Match.price`.
  - `pc_batch_fork_lane`: zero-copy catalog lane fork for counterfactual `$0` micro verification and branch-and-bound search.
- **Policy (`ml/model.py`)**:
  - `SpatialUNet` over `[18, 58, 75]` (static + dynamic rasters) producing global context + `32`-channel per-cell feature map.
  - `EntityTransformer` over towers, shop, abilities, and wave preview groups.
  - **Factorized Autoregressive Heads** with exact legal action masking across `START/WAIT_IDLE`, `WAIT_MICRO_6`, `WAIT_MICRO_24`, `PLACE (shop -> 75x58 cell + continuous dx/dy)`, `UPGRADE`, `TARGET_SWAP`, `ABILITY`, `AIM/CURSOR`, `LEVEL_HERO`, and `REMOVE/SELL`.
- **Training (`ml/train.py`)**:
  - Budget-conditioned PPO + GAE with adaptive per-map cash budget tightening as win rate crosses 70%.
  - Automatically exports the lowest-cash winning traces (`runs/ml/.../best_traces/*.json`) playable directly in `popcount-tools view`.

## Quick Start

1. Build the native shared library:
```bash
zig build lib -j1   # on Linux/Windows with ample RAM, omit -j1 or use -j8
```

2. Verify FFI, rasters, exact placement masks, fork check, and rollout speed (only requires `numpy`):
```bash
python3 -m ml.bench --catalog runs/play-cubism-chimps.pcat --lanes 16 --jobs 8
```

3. Train Stage 1 (`R6 -> R40` CHIMPS micro) on GPU:
```bash
python3 -m ml.train \
  --catalogs runs/play-cubism-chimps.pcat runs/DarkCastle-CHIMPS-Sauda.pcat \
  --target-round 40 --budget 18000 --lanes-per-map 32 --jobs 32 --updates 500
```

4. Evaluate with optional `pc_env_fork` zero-spend counterfactual filtering and export a viewer trace:
```bash
python3 -m ml.eval \
  --checkpoint runs/ml/exp1/checkpoint_00500.pt \
  --catalog runs/play-cubism-chimps.pcat \
  --target-round 40 --zero-spend-check --out-trace runs/traces/lcc-r40.json
```
