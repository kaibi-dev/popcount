"""Deterministic evaluation + pc_env_fork zero-spend counterfactual micro verification & trace export."""
from __future__ import annotations

import argparse
from pathlib import Path

import numpy as np
import torch

from .env import AgentOp, PopcountLCCEnv
from .model import PopcountAgent
from .train import obs_to_torch, select_device


def evaluate(args: argparse.Namespace) -> None:
    device = select_device(args.device)
    ckpt = torch.load(args.checkpoint, map_location=device, weights_only=True)
    saved_args = ckpt.get("args", {})
    agent = PopcountAgent(
        d_model=int(saved_args.get("d_model", 128)),
        spatial_ch=int(saved_args.get("spatial_ch", 32)),
        n_layers=int(saved_args.get("n_layers", 2)),
    ).to(device)
    agent.load_compatible_state_dict(ckpt["model"])
    agent.eval()

    env = PopcountLCCEnv(
        catalog_paths=[args.catalog],
        lanes_per_catalog=args.episodes,
        jobs_per_batch=min(args.episodes, args.jobs),
        target_round=args.target_round,
        initial_budget=args.budget,
        require_opening_placement=bool(saved_args.get("require_opening_placement", False)),
        record_traces=True,
        seed=args.seed,
    )

    finished: list[dict] = []
    done_mask = np.zeros(env.num_envs, dtype=bool)
    obs = env.observe()
    try:
        while not done_mask.all():
            with torch.no_grad():
                out, _ = agent.act_or_evaluate(obs_to_torch(obs, device), env=env, deterministic=args.deterministic)
            ops = out.op.cpu().numpy()
            args_np = out.sub_arg.cpu().numpy()
            cells = out.cell.cpu().numpy()
            offs = out.offset.cpu().numpy()

            # Optional counterfactual zero-spend micro filter via pc_env_fork:
            # If the policy proposes spending between rounds, check if $0 already beats the round!
            if args.zero_spend_check:
                for i in range(env.num_envs):
                    if done_mask[i]:
                        continue
                    if ops[i] in (AgentOp.PLACE, AgentOp.UPGRADE, AgentOp.LEVEL_HERO):
                        if env.lanes[i].last_round >= 6 and env.verify_zero_spend_round(i):
                            ops[i] = AgentOp.START_OR_WAIT_IDLE

            obs, _, dones, infos = env.step(ops, args_np, cells, offs)
            for i, (d, info) in enumerate(zip(dones, infos)):
                if d and not done_mask[i]:
                    done_mask[i] = True
                    finished.append(info)
    finally:
        env.close()

    wins = [e for e in finished if e["victory"]]
    print(f"[eval] catalog={Path(args.catalog).name} episodes={len(finished)} wins={len(wins)}/{len(finished)}")
    for idx, e in enumerate(finished):
        status = "WIN" if e["victory"] else f"LOSS(R{e['final_round']})"
        print(f"  ep {idx:2d}: {status:10s} spent=${e['total_spent']:8.0f} micro={e['micro_actions']:4d} steps={e['steps']}")

    if wins and args.out_trace:
        best = min(wins, key=lambda e: e["total_spent"])
        best["trace"].save_json(args.out_trace)
        print(f"[eval] saved lowest-cash winning trace (${best['total_spent']:.0f}) to {args.out_trace}")


def main() -> None:
    p = argparse.ArgumentParser(description="Evaluate a Popcount LCC checkpoint and export viewer trace")
    p.add_argument("--checkpoint", required=True)
    p.add_argument("--catalog", required=True)
    p.add_argument("--target-round", type=int, default=40)
    p.add_argument("--budget", type=float, default=15000.0)
    p.add_argument("--episodes", type=int, default=4)
    p.add_argument("--jobs", type=int, default=4)
    p.add_argument("--deterministic", action="store_true")
    p.add_argument("--zero-spend-check", action="store_true", help="Fork-verify whether $0 survives before spending")
    p.add_argument("--out-trace", default="")
    p.add_argument("--device", default="auto", choices=["auto", "cpu", "cuda", "mps"])
    p.add_argument("--seed", type=int, default=100)
    evaluate(p.parse_args())


if __name__ == "__main__":
    main()
