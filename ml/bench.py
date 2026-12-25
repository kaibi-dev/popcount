"""Zero-PyTorch FFI verification & throughput benchmark for Popcount ABI 4 + raster extensions."""
from __future__ import annotations

import argparse
import time
from pathlib import Path

import numpy as np

from .env import AgentOp, PopcountLCCEnv
from .popcount_ffi import PC_GRID_CELLS, Op, cell_to_world, world_to_cell


def main() -> None:
    p = argparse.ArgumentParser(description="Verify FFI, spatial rasters, site masks, fork, and measure rollout throughput")
    p.add_argument("--catalog", required=True, help="Path to a .pcat catalog")
    p.add_argument("--lanes", type=int, default=16)
    p.add_argument("--jobs", type=int, default=8)
    p.add_argument("--steps", type=int, default=200)
    p.add_argument("--target-round", type=int, default=40)
    args = p.parse_args()

    t_init = time.perf_counter()
    env = PopcountLCCEnv(
        catalog_paths=[Path(args.catalog)],
        lanes_per_catalog=args.lanes,
        jobs_per_batch=args.jobs,
        target_round=args.target_round,
        seed=7,
    )
    init_ms = (time.perf_counter() - t_init) * 1000.0
    obs = env.observe()
    static = env.catalogs[0].static_raster
    print(f"[bench] loaded {env.catalogs[0].map_name} ({args.lanes} lanes, {args.jobs} jobs) in {init_ms:.1f} ms")
    print(f"[bench] static raster shape={static.shape} land={int((static[0] > 0.5).sum())} "
          f"water={int((static[1] > 0.5).sum())} track={int((static[3] > 0.5).sum())} "
          f"los={int((static[5] > 0.5).sum())}")

    # Verify site mask for shop 0 (Dart Monkey)
    t_mask = time.perf_counter()
    pm = env.query_place_masks([0], [0])
    mask_ms = (time.perf_counter() - t_mask) * 1000.0
    legal_cells = int(pm[0].sum())
    print(f"[bench] shop 0 exact 75x58 site_mask: {legal_cells}/{PC_GRID_CELLS} legal+affordable cells ({mask_ms:.3f} ms)")
    sites = []
    if not legal_cells:
        batch = env.batches[0]
        core = batch.view(0).core
        for j in range(core.build_count):
            act = core.actions[j]
            if act.op != Op.PLACE or act.shop != 0:
                continue
            cell = world_to_cell(act.x, act.y)
            if cell is None:
                continue
            ok, price = batch.site(0, 0, act.x, act.y)
            if ok and price <= core.global_.cash:
                x, y = cell_to_world(cell)
                sites.append((cell, (act.x - x, act.y - y)))
        assert sites, "Expected at least one legal placement for shop 0"
        print(f"[bench] using {len(sites)} verified off-center placements for shop 0")

    # Verify fork counterfactual check
    t_fork = time.perf_counter()
    zero_ok = env.verify_zero_spend_round(0)
    fork_ms = (time.perf_counter() - t_fork) * 1000.0
    print(f"[bench] pc_batch_fork_lane zero-spend R6 check: survived={zero_ok} ({fork_ms:.2f} ms)")

    rng = np.random.default_rng(123)
    t0 = time.perf_counter()
    placed = 0
    micro = 0
    for step in range(args.steps):
        ops = np.zeros(env.num_envs, dtype=np.int64)
        sub = np.zeros(env.num_envs, dtype=np.int64)
        cells = np.zeros(env.num_envs, dtype=np.int64)
        offs = np.zeros((env.num_envs, 2), dtype=np.float32)

        for i in range(env.num_envs):
            if step == 0 and obs["op_mask"][i, AgentOp.PLACE]:
                ops[i] = AgentOp.PLACE
                sub[i] = 0
                valid_idx = np.flatnonzero(env.query_place_masks([i], [0])[0])
                if valid_idx.size:
                    cells[i] = int(rng.choice(valid_idx))
                    offs[i] = rng.uniform(-1.5, 1.5, size=2)
                else:
                    cells[i], offs[i] = sites[rng.integers(len(sites))]
                placed += 1
            elif obs["op_mask"][i, AgentOp.TARGET_SWAP] and step % 5 == 1:
                ops[i] = AgentOp.TARGET_SWAP
                valid_t = np.flatnonzero(obs["target_mask"][i])
                sub[i] = int(rng.choice(valid_t))
                micro += 1
            elif obs["op_mask"][i, AgentOp.WAIT_MICRO_24]:
                ops[i] = AgentOp.WAIT_MICRO_24
            else:
                ops[i] = AgentOp.START_OR_WAIT_IDLE

        obs, rew, dones, infos = env.step(ops, sub, cells, offs)

    dt = time.perf_counter() - t0
    total_env_steps = args.steps * args.lanes
    print(f"[bench] {total_env_steps} env steps across {args.lanes} lanes in {dt:.2f}s "
          f"({total_env_steps / dt:,.0f} env-steps/s) | placed={placed} micro={micro}")
    env.close()


if __name__ == "__main__":
    main()
