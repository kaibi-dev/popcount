"""Budget-Conditioned PPO trainer for Popcount Least-Cash CHIMPS + Optimal Micro."""
from __future__ import annotations

import argparse
import glob
import json
import math
import time
from pathlib import Path
from typing import Any

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F

from .env import (
    ABILITY_DIM,
    GLOBAL_DIM,
    GROUP_DIM,
    MAX_ABILITIES,
    MAX_GROUPS,
    MAX_SHOP,
    MAX_TOWERS,
    NUM_OPS,
    PopcountLCCEnv,
    SHOP_DIM,
    TOWER_DIM,
)
from .model import GRID_IN_CHANNELS, PopcountAgent
from .popcount_ffi import PC_GRID_CELLS, PC_GRID_H, PC_GRID_W


def obs_to_torch(obs: dict[str, np.ndarray], device: torch.device) -> dict[str, torch.Tensor]:
    return {k: torch.from_numpy(v).to(device, non_blocking=True) for k, v in obs.items() if not k.startswith("_")}


def slice_obs(buf: dict[str, np.ndarray], idx: np.ndarray, device: torch.device) -> dict[str, torch.Tensor]:
    return {k: torch.from_numpy(v[idx]).to(device, non_blocking=True) for k, v in buf.items()}


def select_device(requested: str) -> torch.device:
    if requested != "auto":
        return torch.device(requested)
    if torch.cuda.is_available():
        return torch.device("cuda")
    if getattr(torch.backends, "mps", None) and torch.backends.mps.is_available():
        return torch.device("mps")
    return torch.device("cpu")


def expand_catalogs(patterns: list[str]) -> list[Path]:
    paths: list[Path] = []
    for pat in patterns:
        matches = sorted(glob.glob(pat))
        if matches:
            paths.extend(Path(m) for m in matches)
        else:
            p = Path(pat)
            if p.is_file():
                paths.append(p)
    unique = list(dict.fromkeys(p.resolve() for p in paths))
    if not unique:
        raise FileNotFoundError(f"No .pcat catalogs matched: {patterns}")
    return unique


def configure_openings(env: PopcountLCCEnv, maps: list[str]) -> None:
    """Keep a baseline lane in each group of four for measuring transfer."""
    unknown = set(maps) - {cat.map_name for cat in env.catalogs}
    if unknown:
        raise ValueError(f"Unknown opening maps: {sorted(unknown)}")
    if maps and env.lanes_per_catalog < 2:
        raise ValueError("Mixed openings need at least two lanes per map")
    for lane in env.lanes:
        if lane.catalog.map_name in maps:
            lane.opening_placements = (0, 2, 3, 3)[lane.local_lane % 4]


def train(args: argparse.Namespace) -> None:
    device = select_device(args.device)
    torch.manual_seed(args.seed)
    np.random.seed(args.seed)
    if device.type == "cuda":
        torch.backends.cuda.matmul.allow_tf32 = True
        torch.backends.cudnn.allow_tf32 = True

    catalog_paths = expand_catalogs(args.catalogs)
    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    trace_dir = out_dir / "best_traces"
    trace_dir.mkdir(parents=True, exist_ok=True)

    print(f"[popcount-ml] device={device} catalogs={len(catalog_paths)} lanes/map={args.lanes_per_map} "
          f"jobs/batch={args.jobs} target_round={args.target_round} budget={args.budget:.0f}")
    for p in catalog_paths:
        print(f"  - {p.name}")

    env = PopcountLCCEnv(
        catalog_paths=catalog_paths,
        lanes_per_catalog=args.lanes_per_map,
        jobs_per_batch=args.jobs,
        target_round=args.target_round,
        initial_budget=args.budget,
        spend_penalty=args.spend_penalty,
        max_towers=args.max_towers,
        require_opening_placement=args.require_opening_placement,
        opening_loss_penalty=args.opening_loss_penalty,
        record_traces=True,
        seed=args.seed,
    )
    configure_openings(env, args.mixed_opening_maps)
    N = env.num_envs
    T = args.rollout_steps

    agent = PopcountAgent(d_model=args.d_model, spatial_ch=args.spatial_ch, n_layers=args.n_layers).to(device)
    if args.resume:
        ckpt = torch.load(args.resume, map_location=device, weights_only=True)
        agent.load_compatible_state_dict(ckpt["model"])
        print(f"[popcount-ml] resumed from {args.resume}")

    n_params = sum(p.numel() for p in agent.parameters())
    print(f"[popcount-ml] PopcountAgent params={n_params:,} total_envs={N} batch={T * N}")

    optimizer = torch.optim.AdamW(agent.parameters(), lr=args.lr, eps=1e-5, weight_decay=1e-4)
    use_amp = (device.type == "cuda") and (not args.no_amp)
    amp_dtype = torch.bfloat16 if (use_amp and torch.cuda.is_bf16_supported()) else torch.float16
    if use_amp:
        print(f"[popcount-ml] AMP enabled ({amp_dtype})")

    # Pre-allocate rollout buffers on host RAM (pin-friendly contiguous numpy arrays)
    obs_buf = {
        "grid": np.empty((T, N, GRID_IN_CHANNELS, PC_GRID_H, PC_GRID_W), dtype=np.float32),
        "globals": np.empty((T, N, GLOBAL_DIM), dtype=np.float32),
        "towers": np.empty((T, N, MAX_TOWERS, TOWER_DIM), dtype=np.float32),
        "tower_mask": np.empty((T, N, MAX_TOWERS), dtype=bool),
        "tower_vocab_ids": np.empty((T, N, MAX_TOWERS), dtype=np.int64),
        "tower_tiers": np.empty((T, N, MAX_TOWERS, 3), dtype=np.int64),
        "shop": np.empty((T, N, MAX_SHOP, SHOP_DIM), dtype=np.float32),
        "shop_mask": np.empty((T, N, MAX_SHOP), dtype=bool),
        "shop_vocab_ids": np.empty((T, N, MAX_SHOP), dtype=np.int64),
        "abilities": np.empty((T, N, MAX_ABILITIES, ABILITY_DIM), dtype=np.float32),
        "ability_mask": np.empty((T, N, MAX_ABILITIES), dtype=bool),
        "ability_vocab_ids": np.empty((T, N, MAX_ABILITIES), dtype=np.int64),
        "groups": np.empty((T, N, MAX_GROUPS, GROUP_DIM), dtype=np.float32),
        "group_mask": np.empty((T, N, MAX_GROUPS), dtype=bool),
        "op_mask": np.empty((T, N, NUM_OPS), dtype=bool),
        "upgrade_mask": np.empty((T, N, MAX_TOWERS * 3), dtype=bool),
        "save_mask": np.empty((T, N, MAX_TOWERS * 3), dtype=bool),
        "target_mask": np.empty((T, N, MAX_TOWERS * 2), dtype=bool),
        "aim_mask": np.empty((T, N, MAX_TOWERS), dtype=bool),
        "hero_mask": np.empty((T, N, MAX_TOWERS), dtype=bool),
        "remove_mask": np.empty((T, N, MAX_TOWERS), dtype=bool),
    }
    act_op = np.empty((T, N), dtype=np.int64)
    act_arg = np.empty((T, N), dtype=np.int64)
    act_cell = np.empty((T, N), dtype=np.int64)
    act_off = np.empty((T, N, 2), dtype=np.float32)
    act_pm = np.ones((T, N, PC_GRID_CELLS), dtype=bool)
    logprobs = np.empty((T, N), dtype=np.float32)
    values = np.empty((T, N), dtype=np.float32)
    rewards = np.empty((T, N), dtype=np.float32)
    dones = np.empty((T, N), dtype=bool)
    round_deltas = np.empty((T, N), dtype=np.float32)

    obs = env.observe()
    best_lcc: dict[str, float] = {}
    best_round_seen: dict[str, int] = {}
    best_avg_round = 0.0
    best_win_rate = 0.0
    recent_episodes: list[dict[str, Any]] = []
    global_steps = 0
    t0 = time.perf_counter()
    metrics_path = out_dir / "metrics.jsonl"

    try:
        for update in range(1, args.updates + 1):
            rollout_t0 = time.perf_counter()
            # Count the whole rollout per map. Fast opening losses can
            # swamp the last 128 completions used for the dashboard.
            outcomes = {
                cat.map_name: {
                    "episodes": 0, "empty_losses": 0, "past_r6": 0, "wins": 0, "max_round": 0,
                }
                for cat in env.catalogs
            }
            opening_stats = {
                name: {
                    str(n): {"episodes": 0, "past_r6": 0, "max_round": 0,
                             "r6_loss_pops": 0, "max_r6_loss_pops": 0, "r6_loss_towers": 0}
                    for n in (0, 2, 3)
                }
                for name in args.mixed_opening_maps
            }
            agent.eval()
            for step in range(T):
                for k in obs_buf:
                    obs_buf[k][step] = obs[k]

                with torch.no_grad(), torch.amp.autocast(device_type=device.type, dtype=amp_dtype, enabled=use_amp):
                    obs_t = obs_to_torch(obs, device)
                    out, pm_t = agent.act_or_evaluate(obs_t, env=env)

                op_np = out.op.cpu().numpy()
                arg_np = out.sub_arg.cpu().numpy()
                cell_np = out.cell.cpu().numpy()
                off_np = out.offset.cpu().numpy()

                act_op[step] = op_np
                act_arg[step] = arg_np
                act_cell[step] = cell_np
                act_off[step] = off_np
                if pm_t is not None:
                    act_pm[step] = pm_t.cpu().numpy()
                else:
                    act_pm[step].fill(True)
                logprobs[step] = out.log_prob.cpu().numpy()
                values[step] = out.value.cpu().numpy()

                obs, rew, done, infos = env.step(op_np, arg_np, cell_np, off_np)
                rewards[step] = rew
                dones[step] = done
                round_deltas[step] = obs.pop("_round_deltas", np.zeros(N, dtype=np.float32))
                global_steps += N

                for lane, info in zip(env.lanes, infos):
                    if not info:
                        continue
                    recent_episodes.append(info)
                    if len(recent_episodes) > 128:
                        recent_episodes.pop(0)
                    mname = info["map"]
                    counts = outcomes[mname]
                    counts["episodes"] += 1
                    counts["empty_losses"] += int(not info["victory"] and info["tower_count"] == 0)
                    counts["past_r6"] += int(info["final_round"] > 6)
                    counts["wins"] += int(info["victory"])
                    counts["max_round"] = max(counts["max_round"], info["final_round"])
                    if mname in opening_stats:
                        group = opening_stats[mname][str(lane.opening_placements)]
                        group["episodes"] += 1
                        group["past_r6"] += int(info["final_round"] > 6)
                        group["max_round"] = max(group["max_round"], info["final_round"])
                        if info["final_round"] == 6:
                            pops = info["opening_loss_pops"]
                            group["r6_loss_pops"] += pops
                            group["max_r6_loss_pops"] = max(group["max_r6_loss_pops"], pops)
                            group["r6_loss_towers"] += info["tower_count"]
                    safe = "".join(c if c.isalnum() or c in "-_" else "_" for c in mname)
                    if info["victory"]:
                        spent = info["total_spent"]
                        best_round_seen[mname] = max(best_round_seen.get(mname, 0), args.target_round)
                        if mname not in best_lcc or spent < best_lcc[mname]:
                            best_lcc[mname] = spent
                            if info.get("trace") is not None:
                                tr_path = trace_dir / f"{safe}-WIN-R{args.target_round}-${int(spent)}.json"
                                info["trace"].save_json(tr_path)
                    elif info["final_round"] > best_round_seen.get(mname, 0) and info["final_round"] >= (
                        7 if mname in opening_stats else 15
                    ):
                        best_round_seen[mname] = info["final_round"]
                        if info.get("trace") is not None:
                            tr_path = trace_dir / f"{safe}-PROG-R{info['final_round']}-${int(info['total_spent'])}.json"
                            info["trace"].save_json(tr_path)

            with torch.no_grad(), torch.amp.autocast(device_type=device.type, dtype=amp_dtype, enabled=use_amp):
                next_val = agent.encode(obs_to_torch(obs, device))["value"].float().cpu().numpy()

            # Compute round-based GAE advantages (preserve credit across intra-round micro steps!)
            adv = np.zeros((T, N), dtype=np.float32)
            last_gae = np.zeros(N, dtype=np.float32)
            for t in reversed(range(T)):
                next_nonterm = 1.0 - dones[t].astype(np.float32)
                nv = next_val if t == T - 1 else values[t + 1]
                step_gamma = np.power(args.gamma, round_deltas[t]).astype(np.float32)
                step_lambda = np.where(round_deltas[t] > 0.0, args.gae_lambda, 0.995).astype(np.float32)
                delta = rewards[t] + step_gamma * nv * next_nonterm - values[t]
                last_gae = delta + step_gamma * step_lambda * next_nonterm * last_gae
                adv[t] = last_gae
            returns = adv + values

            rollout_dt = time.perf_counter() - rollout_t0

            # Per-map advantage normalization (GRPO-style within-map centering: eliminates cross-map difficulty bias)
            lpm = args.lanes_per_map
            for m_idx in range(len(catalog_paths)):
                s0 = m_idx * lpm
                s1 = s0 + lpm
                sub = adv[:, s0:s1]
                adv[:, s0:s1] = (sub - sub.mean()) / (sub.std() + 1e-8)

            # Flatten [T, N, ...] -> [T*N, ...]
            B = T * N
            flat_obs = {k: v.reshape(B, *v.shape[2:]) for k, v in obs_buf.items()}
            flat_op = act_op.reshape(B)
            flat_arg = act_arg.reshape(B)
            flat_cell = act_cell.reshape(B)
            flat_off = act_off.reshape(B, 2)
            flat_pm = act_pm.reshape(B, PC_GRID_CELLS)
            flat_lp = logprobs.reshape(B)
            flat_adv = np.clip(adv.reshape(B), -5.0, 5.0)
            flat_ret = returns.reshape(B)

            # Smooth cosine LR and entropy schedules to sharpen winning policies without oscillation
            frac = min(1.0, (update - 1) / max(1, args.updates - 1))
            cos_w = 0.5 * (1.0 + math.cos(math.pi * frac))
            cur_lr = args.lr_end + (args.lr - args.lr_end) * cos_w
            cur_ent_coef = args.ent_coef_end + (args.ent_coef - args.ent_coef_end) * cos_w
            for pg in optimizer.param_groups:
                pg["lr"] = cur_lr

            # PPO update epochs with target-KL early stopping to prevent post-win collapse
            opt_t0 = time.perf_counter()
            agent.train()
            pg_losses, v_losses, entropies, approx_kls = [], [], [], []
            perm = np.arange(B)
            kl_stop = False
            for _ in range(args.ppo_epochs):
                if kl_stop:
                    break
                np.random.shuffle(perm)
                for start in range(0, B, args.minibatch_size):
                    mb = perm[start : start + args.minibatch_size]
                    mb_obs = slice_obs(flat_obs, mb, device)
                    mb_op = torch.from_numpy(flat_op[mb]).to(device)
                    mb_arg = torch.from_numpy(flat_arg[mb]).to(device)
                    mb_cell = torch.from_numpy(flat_cell[mb]).to(device)
                    mb_off = torch.from_numpy(flat_off[mb]).to(device)
                    mb_pm = torch.from_numpy(flat_pm[mb]).to(device)
                    mb_old_lp = torch.from_numpy(flat_lp[mb]).to(device)
                    mb_adv = torch.from_numpy(flat_adv[mb]).to(device)
                    mb_ret = torch.from_numpy(flat_ret[mb]).to(device)

                    with torch.amp.autocast(device_type=device.type, dtype=amp_dtype, enabled=use_amp):
                        out, _ = agent.act_or_evaluate(
                            mb_obs,
                            given_op=mb_op,
                            given_sub_arg=mb_arg,
                            given_cell=mb_cell,
                            given_offset=mb_off,
                            given_place_mask=mb_pm,
                        )
                    log_ratio = (out.log_prob - mb_old_lp).clamp(-10.0, 10.0)
                    ratio = log_ratio.exp()
                    mb_kl = float(((ratio - 1.0) - log_ratio).mean().item())
                    # Guard against single outlier minibatch blowing up weights before backward()
                    if args.target_kl > 0.0 and mb_kl > max(0.08, 3.0 * args.target_kl):
                        del out, mb_obs, log_ratio, ratio
                        continue
                    pg1 = -mb_adv * ratio
                    pg2 = -mb_adv * ratio.clamp(1.0 - args.clip_coef, 1.0 + args.clip_coef)
                    pg_loss = torch.max(pg1, pg2).mean()
                    v_loss = F.smooth_l1_loss(out.value, mb_ret)
                    op_ent = out.entropy.mean()
                    # Un-diluted sub-head entropy (averaged ONLY over active PLACE/UPGRADE/ABILITY steps!)
                    sub_ent = (
                        out.sub_entropy[out.sub_active].mean()
                        if out.sub_active.any()
                        else op_ent.new_zeros(())
                    )
                    ent = op_ent + sub_ent
                    loss = pg_loss + args.vf_coef * v_loss - cur_ent_coef * op_ent - (cur_ent_coef * args.sub_ent_scale) * sub_ent

                    optimizer.zero_grad(set_to_none=True)
                    loss.backward()
                    nn.utils.clip_grad_norm_(agent.parameters(), args.max_grad_norm)
                    optimizer.step()

                    pg_losses.append(float(pg_loss.item()))
                    v_losses.append(float(v_loss.item()))
                    entropies.append(float(ent.item()))
                    approx_kls.append(mb_kl)
                    del out, mb_obs, log_ratio, ratio, loss, pg_loss, v_loss, ent, op_ent, sub_ent
                    if args.target_kl > 0.0 and len(approx_kls) >= 16 and float(np.mean(approx_kls[-16:])) > args.target_kl:
                        kl_stop = True
                        break
                if args.target_kl > 0.0 and approx_kls and float(np.mean(approx_kls)) > args.target_kl:
                    kl_stop = True

            opt_dt = time.perf_counter() - opt_t0
            if device.type == "cuda" and update % 10 == 0:
                torch.cuda.empty_cache()
            sps = B / max(1e-6, rollout_dt + opt_dt)

            if update % args.log_every == 0 or update == 1:
                wins = [e for e in recent_episodes if e["victory"]]
                win_rate = len(wins) / len(recent_episodes) if recent_episodes else 0.0
                avg_round = float(np.mean([e["final_round"] for e in recent_episodes])) if recent_episodes else 0.0
                avg_spend = float(np.mean([e["total_spent"] for e in wins])) if wins else 0.0
                avg_micro = float(np.mean([e["micro_actions"] for e in recent_episodes])) if recent_episodes else 0.0
                avg_twr = float(np.mean([e.get("tower_count", 0) for e in recent_episodes])) if recent_episodes else 0.0
                avg_max_tier = float(np.mean([e.get("max_tier", 0) for e in recent_episodes])) if recent_episodes else 0.0
                best_str = ", ".join(f"{k}:${v:.0f}" for k, v in sorted(best_lcc.items())) or "none"
                metric_row = {
                    "ts": time.time(),
                    "elapsed_s": round(time.perf_counter() - t0, 2),
                    "update": update,
                    "total_updates": args.updates,
                    "steps": global_steps,
                    "sps": round(sps, 1),
                    "rollout_by_map": outcomes,
                    "opening_by_map": opening_stats,
                    "rollout_s": round(rollout_dt, 3),
                    "opt_s": round(opt_dt, 3),
                    "win_rate": round(win_rate, 4),
                    "avg_round": round(avg_round, 2),
                    "avg_win_spend": round(avg_spend, 1),
                    "avg_micro": round(avg_micro, 2),
                    "avg_towers": round(avg_twr, 1),
                    "avg_max_tier": round(avg_max_tier, 2),
                    "pg_loss": round(float(np.mean(pg_losses)), 4),
                    "vf_loss": round(float(np.mean(v_losses)), 4),
                    "entropy": round(float(np.mean(entropies)), 3),
                    "kl": round(float(np.mean(approx_kls)), 5),
                    "best_lcc": {k: round(v, 1) for k, v in best_lcc.items()},
                    "best_round": dict(best_round_seen),
                    "budgets": {k: round(v, 1) for k, v in env.map_budgets.items()},
                    "target_round": args.target_round,
                }
                with metrics_path.open("a", encoding="utf-8") as mf:
                    mf.write(json.dumps(metric_row) + "\n")
                best_rnd_str = ", ".join(f"{k}:R{v}" for k, v in sorted(best_round_seen.items())) or "none"
                print(
                    f"upd={update:4d}/{args.updates} steps={global_steps:7d} sps={sps:6.0f} "
                    f"(roll={rollout_dt:.2f}s opt={opt_dt:.2f}s) | "
                    f"win={win_rate*100:5.1f}% rnd={avg_round:5.1f} win$={avg_spend:7.0f} "
                    f"twr={avg_twr:4.1f} T={avg_max_tier:3.1f} micro={avg_micro:5.1f} | "
                    f"pg={np.mean(pg_losses):+.3f} vf={np.mean(v_losses):.3f} "
                    f"ent={np.mean(entropies):.2f} kl={np.mean(approx_kls):.4f} lr={cur_lr:.1e} | maxR=[{best_rnd_str}] lcc=[{best_str}]",
                    flush=True,
                )

                if avg_round > best_avg_round and len(recent_episodes) >= 32:
                    best_avg_round = avg_round
                    torch.save(
                        {
                            "update": update,
                            "global_steps": global_steps,
                            "avg_round": avg_round,
                            "model": agent.state_dict(),
                            "budgets": env.map_budgets,
                            "best_lcc": best_lcc,
                            "args": vars(args),
                        },
                        out_dir / "best_avg_round.pt",
                    )

                if win_rate > best_win_rate and len(recent_episodes) >= 64:
                    best_win_rate = win_rate
                    torch.save(
                        {
                            "update": update,
                            "global_steps": global_steps,
                            "win_rate": win_rate,
                            "avg_round": avg_round,
                            "model": agent.state_dict(),
                            "budgets": env.map_budgets,
                            "best_lcc": best_lcc,
                            "args": vars(args),
                        },
                        out_dir / "best_win_rate.pt",
                    )

            if update % args.save_every == 0 or update == args.updates:
                ckpt_path = out_dir / f"checkpoint_{update:05d}.pt"
                torch.save(
                    {
                        "update": update,
                        "global_steps": global_steps,
                        "model": agent.state_dict(),
                        "optimizer": optimizer.state_dict(),
                        "budgets": env.map_budgets,
                        "best_lcc": best_lcc,
                        "args": vars(args),
                    },
                    ckpt_path,
                )
                (out_dir / "latest.json").write_text(
                    json.dumps(
                        {
                            "checkpoint": str(ckpt_path),
                            "update": update,
                            "global_steps": global_steps,
                            "elapsed_s": round(time.perf_counter() - t0, 2),
                            "budgets": env.map_budgets,
                            "best_lcc": best_lcc,
                        },
                        indent=2,
                    ),
                    encoding="utf-8",
                )
    finally:
        env.close()


def parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser(description="Train Popcount Least-Cash CHIMPS + Micro RL agent")
    p.add_argument("--catalogs", nargs="+", required=True, help="One or more .pcat file paths or globs")
    p.add_argument("--out-dir", default="runs/ml/exp1", help="Output directory for checkpoints and best traces")
    p.add_argument("--target-round", type=int, default=100, help="Target victory round (100 = full CHIMPS)")
    p.add_argument("--budget", type=float, default=178000.0, help="Initial target cash budget")
    p.add_argument("--spend-penalty", type=float, default=0.05, help="Continuous spend regularizer weight (per $100k)")
    p.add_argument("--max-towers", type=int, default=32, help="Max simultaneous placed towers (32 = full uncapped grid)")
    p.add_argument("--require-opening-placement", action="store_true",
                   help="Place a tower first when a legal, affordable opening site exists")
    p.add_argument("--mixed-opening-maps", nargs="+", default=[],
                   help="Training map names for baseline, two- and three-placement R6 openings")
    p.add_argument("--opening-loss-penalty", type=float, default=0.0,
                   help="Penalty for the fraction of R6 layers remaining on an opening loss (0 to 0.5)")
    p.add_argument("--lanes-per-map", type=int, default=20, help="Parallel simulation lanes per catalog")
    p.add_argument("--jobs", type=int, default=20, help="Worker threads per C batch")
    p.add_argument("--rollout-steps", type=int, default=256, help="Steps per env per PPO update (256 covers full R6->R100)")
    p.add_argument("--updates", type=int, default=1500, help="Total PPO updates")
    p.add_argument("--ppo-epochs", type=int, default=2)
    p.add_argument("--minibatch-size", type=int, default=256)
    p.add_argument("--lr", type=float, default=1.0e-4)
    p.add_argument("--lr-end", type=float, default=2.5e-5, help="Final cosine-annealed learning rate")
    p.add_argument("--gamma", type=float, default=0.985, help="Per-round discount factor (zero discount on mid-round micro)")
    p.add_argument("--gae-lambda", type=float, default=0.96)
    p.add_argument("--clip-coef", type=float, default=0.2)
    p.add_argument("--target-kl", type=float, default=0.02, help="Early-stop PPO update if 16-mb running KL exceeds threshold")
    p.add_argument("--vf-coef", type=float, default=0.5)
    p.add_argument("--ent-coef", type=float, default=0.005)
    p.add_argument("--ent-coef-end", type=float, default=0.0005, help="Final cosine-annealed entropy coefficient")
    p.add_argument("--sub-ent-scale", type=float, default=1.0, help="Relative weight on active sub-head entropy")
    p.add_argument("--max-grad-norm", type=float, default=0.5)
    p.add_argument("--d-model", type=int, default=128)
    p.add_argument("--spatial-ch", type=int, default=32)
    p.add_argument("--n-layers", type=int, default=2)
    p.add_argument("--device", default="auto", choices=["auto", "cpu", "cuda", "mps"])
    p.add_argument("--no-amp", action="store_true", help="Disable bfloat16/fp16 autocast on CUDA")
    p.add_argument("--seed", type=int, default=42)
    p.add_argument("--resume", default="", help="Optional checkpoint path to resume from")
    p.add_argument("--log-every", type=int, default=1)
    p.add_argument("--save-every", type=int, default=25)
    return p.parse_args()


if __name__ == "__main__":
    train(parse_args())
