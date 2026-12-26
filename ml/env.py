"""Multi-map vectorized Least-Cash CHIMPS + frame-level micro RL environment."""
from __future__ import annotations

import json
import math
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Optional

import numpy as np

from .popcount_ffi import (
    Batch,
    Catalog,
    Env,
    Op,
    PC_DYNAMIC_CHANNELS,
    PC_GRID_CELLS,
    PC_GRID_H,
    PC_GRID_W,
    PC_HOLD,
    PC_STATIC_CHANNELS,
    PcAction,
    PcTacticalView,
    cell_to_world,
)

# Fixed tensor dimensions across all maps (stock + Maplist)
MAX_TOWERS = 32
MAX_SHOP = 32
MAX_ABILITIES = 16
MAX_GROUPS = 16
GLOBAL_DIM = 16
TOWER_DIM = 28
SHOP_DIM = 12
ABILITY_DIM = 10
GROUP_DIM = 11
NUM_OPS = 11


class AgentOp:
    START_OR_WAIT_IDLE = 0
    WAIT_MICRO_6 = 1
    WAIT_MICRO_24 = 2
    PLACE = 3
    UPGRADE = 4
    TARGET_SWAP = 5
    ABILITY = 6
    AIM_OR_CURSOR = 7
    LEVEL_HERO = 8
    REMOVE_OR_SELL = 9
    SAVE_FOR_UPGRADE = 10


@dataclass
class EpisodeTrace:
    map_name: str
    catalog_path: str
    seed: int
    decisions: list[dict[str, Any]] = field(default_factory=list)
    total_spent: float = 0.0
    final_round: int = 0
    victory: bool = False

    def save_json(self, path: str | Path) -> None:
        out = Path(path)
        out.parent.mkdir(parents=True, exist_ok=True)
        payload = {
            "map": self.map_name,
            "catalog": Path(self.catalog_path).name,
            "seed": int(self.seed),
            "total_spent": round(float(self.total_spent), 2),
            "final_round": int(self.final_round),
            "victory": bool(self.victory),
            "decisions": self.decisions,
        }
        out.write_text(json.dumps(payload, indent=2), encoding="utf-8")


@dataclass
class LaneMeta:
    batch_idx: int
    local_lane: int
    catalog: Catalog
    seed: int
    budget: float
    total_spent: float = 0.0
    last_round: int = 6
    last_lives: float = 1.0
    last_cash: float = 650.0
    zero_tick_streak: int = 0
    micro_actions: int = 0
    steps: int = 0
    opening_rbe: float = 0.0
    opening_placements: int = 0  # Optional training curriculum, fixed per lane
    trace: Optional[EpisodeTrace] = None
    # Cached legal per-step lookups from the latest tactical view
    legal_target_actions: dict[tuple[int, int], PcAction] = field(default_factory=dict)
    legal_ability_actions: dict[int, tuple[PcAction, int]] = field(default_factory=dict)
    legal_aim_actions: dict[int, PcAction] = field(default_factory=dict)
    legal_remove_actions: list[PcAction] = field(default_factory=list)
    legal_upgrade_actions: dict[tuple[int, int], tuple[PcAction, float]] = field(default_factory=dict)
    legal_save_targets: dict[tuple[int, int], tuple[int, int, float]] = field(default_factory=dict)
    legal_level_actions: dict[int, tuple[PcAction, float]] = field(default_factory=dict)
    legal_shop_mask: np.ndarray = field(default_factory=lambda: np.zeros(MAX_SHOP, dtype=bool))


def _action_to_trace_dict(catalog: Catalog, act: PcAction, round_num: int, tick: int) -> Optional[dict[str, Any]]:
    if act.op == PC_HOLD:
        return None
    op = Op(act.op)
    d: dict[str, Any] = {
        "op": op.name.lower(),
        "op_id": int(act.op),
        "round": int(round_num),
        "tick": int(tick),
    }
    if op == Op.PLACE:
        name = catalog.shop_names[act.shop] if act.shop < len(catalog.shop_names) else str(act.shop)
        d.update({"shop": int(act.shop), "tower": name, "x": float(act.x), "y": float(act.y), "points": 1})
    elif op == Op.UPGRADE:
        d.update({"id": int(act.id), "path": int(act.path)})
    elif op == Op.TARGET:
        d.update({"id": int(act.id), "previous": int(act.previous)})
    elif op == Op.ABILITY:
        d.update({"id": int(act.id), "path": int(act.path), "target": int(act.target), "points": int(act.points)})
        if act.points > 0:
            d.update({"x": float(act.x), "y": float(act.y)})
    elif op in (Op.AIM, Op.CURSOR):
        d.update({"id": int(act.id), "x": float(act.x), "y": float(act.y), "points": 1})
    elif op == Op.LEVEL:
        d.update({"id": int(act.id)})
    elif op == Op.SELL:
        d.update({"id": int(act.id)})
    elif op == Op.REMOVE:
        d.update({"id": int(act.id)})
    return d


class PopcountLCCEnv:
    """Vectorized multi-map Popcount environment for Least-Cash CHIMPS & micro RL."""

    def __init__(
        self,
        catalog_paths: list[str | Path],
        lanes_per_catalog: int = 8,
        jobs_per_batch: int = 8,
        target_round: int = 40,
        initial_budget: float = 20000.0,
        spend_penalty: float = 0.04,
        max_towers: int = 10,
        max_zero_tick_streak: int = 10,
        record_traces: bool = False,
        seed: int = 1,
        require_opening_placement: bool = False,
        opening_loss_penalty: float = 0.0,
    ):
        self.catalogs: list[Catalog] = [Catalog(p) for p in catalog_paths]
        self.lanes_per_catalog = lanes_per_catalog
        self.target_round = int(target_round)
        self.spend_penalty = float(spend_penalty)
        self.max_towers = max(1, min(MAX_TOWERS, int(max_towers)))
        self.max_zero_tick_streak = int(max_zero_tick_streak)
        self.record_traces = bool(record_traces)
        self.require_opening_placement = require_opening_placement
        if not 0 <= opening_loss_penalty <= 0.5:
            raise ValueError("opening_loss_penalty must be between 0 and 0.5")
        self.opening_loss_penalty = opening_loss_penalty
        self._rng = np.random.default_rng(seed)

        self.batches: list[Batch] = []
        self.lanes: list[LaneMeta] = []
        self.map_budgets: dict[str, float] = {c.map_name: float(initial_budget) for c in self.catalogs}
        self.map_win_history: dict[str, list[tuple[bool, float]]] = {c.map_name: [] for c in self.catalogs}
        self._map_ep_since_adjust: dict[str, int] = {c.map_name: 0 for c in self.catalogs}

        for b_idx, cat in enumerate(self.catalogs):
            seeds = [int(self._rng.integers(1, 2**30)) for _ in range(lanes_per_catalog)]
            batch = Batch(cat, seeds, jobs=min(jobs_per_batch, lanes_per_catalog))
            self.batches.append(batch)
            for l_idx, s in enumerate(seeds):
                meta = LaneMeta(
                    batch_idx=b_idx,
                    local_lane=l_idx,
                    catalog=cat,
                    seed=s,
                    budget=self.map_budgets[cat.map_name],
                )
                if record_traces:
                    meta.trace = EpisodeTrace(cat.map_name, str(cat.path), s)
                self.lanes.append(meta)

        self.num_envs = len(self.lanes)
        self._site_mask_scratch = np.empty((PC_GRID_H, PC_GRID_W), dtype=np.uint8)
        self._static_stack = np.stack([lane.catalog.static_raster for lane in self.lanes], axis=0)
        self._init_lane_baselines()

    def _init_lane_baselines(self) -> None:
        for meta in self.lanes:
            v = self.batches[meta.batch_idx].view(meta.local_lane)
            g = v.core.global_
            meta.last_round = int(g.round)
            meta.last_lives = float(g.lives)
            meta.last_cash = float(g.cash)
            meta.total_spent = 0.0
            meta.zero_tick_streak = 0
            meta.micro_actions = 0
            meta.steps = 0

    def update_budget_curriculum(self, map_name: str, won: bool, spent: float) -> None:
        hist = self.map_win_history[map_name]
        hist.append((won, spent))
        if len(hist) > 64:
            hist.pop(0)
        self._map_ep_since_adjust[map_name] += 1
        if len(hist) >= 16 and self._map_ep_since_adjust[map_name] >= 16:
            self._map_ep_since_adjust[map_name] = 0
            wins = [s for w, s in hist if w]
            win_rate = len(wins) / len(hist)
            cur = self.map_budgets[map_name]
            if win_rate >= 0.45 and wins:
                p50 = float(np.median(wins))
                p25 = float(np.percentile(wins, 25))
                # Always keep the under-budget target reachable just below current winning spend
                # so the +2.0 budget bonus continuously pulls LCC downward without collapsing to $17k.
                target = max(5000.0, min(p50 * 0.96, p25 * 0.99))
                self.map_budgets[map_name] = (0.5 * cur + 0.5 * target) if cur < p50 else target
            elif win_rate < 0.15 and cur < 178909.0:
                self.map_budgets[map_name] = min(178909.0, cur * 1.05)

    def _populate_lane_obs(
        self,
        env_i: int,
        meta: LaneMeta,
        v: PcTacticalView,
        globals_out: np.ndarray,
        towers_out: np.ndarray,
        tower_mask: np.ndarray,
        tower_vocab_ids: np.ndarray,
        tower_tiers: np.ndarray,
        shop_out: np.ndarray,
        shop_mask: np.ndarray,
        shop_vocab_ids: np.ndarray,
        abilities_out: np.ndarray,
        ability_mask: np.ndarray,
        ability_vocab_ids: np.ndarray,
        groups_out: np.ndarray,
        group_mask: np.ndarray,
        op_mask: np.ndarray,
        upgrade_mask: np.ndarray,
        save_mask: np.ndarray,
        target_mask: np.ndarray,
        aim_mask: np.ndarray,
        hero_mask: np.ndarray,
        remove_mask: np.ndarray,
    ) -> None:
        core = v.core
        g = core.global_
        cash = float(g.cash)
        active = g.active > 0.5

        meta.legal_target_actions.clear()
        meta.legal_ability_actions.clear()
        meta.legal_aim_actions.clear()
        meta.legal_remove_actions.clear()
        meta.legal_upgrade_actions.clear()
        meta.legal_save_targets.clear()
        meta.legal_level_actions.clear()
        meta.legal_shop_mask.fill(False)

        # Parse core choices/actions for non-placement legal commands.
        # Layout in decisions.View: [level/upgrade prefix] [place...] [start] | build_count | [target, sell, tactical extras...]
        # Skipping the coarse placement grid avoids thousands of ctypes struct reads per lane.
        n_choices = int(core.count)
        build_count = int(core.build_count)
        arg_start = n_choices - int(v.argument_count)

        for ci in range(build_count):
            act = core.actions[ci]
            op_id = int(act.op)
            if op_id == Op.PLACE or op_id == Op.START:
                break
            ch = core.choices[ci]
            slot = int(round(ch.slot))
            if op_id == Op.UPGRADE and 0 <= slot < MAX_TOWERS:
                path = int(act.path)
                if 0 <= path < 3:
                    meta.legal_upgrade_actions[(slot, path)] = (act, float(ch.cost))
                    upgrade_mask[env_i, slot * 3 + path] = True
            elif op_id == Op.LEVEL and 0 <= slot < MAX_TOWERS:
                meta.legal_level_actions[slot] = (act, float(ch.cost))
                hero_mask[env_i, slot] = True

        for ci in range(build_count, n_choices):
            ch = core.choices[ci]
            act = core.actions[ci]
            op_id = int(act.op)
            slot = int(round(ch.slot))
            if op_id == Op.TARGET and 0 <= slot < MAX_TOWERS:
                prev = 1 if act.previous else 0
                meta.legal_target_actions[(slot, prev)] = act
                target_mask[env_i, slot * 2 + prev] = True
            elif op_id == Op.ABILITY and ci >= arg_start:
                arg = v.arguments[ci - arg_start]
                ab_idx = int(round(arg.ability))
                if 0 <= ab_idx < MAX_ABILITIES and ab_idx not in meta.legal_ability_actions:
                    meta.legal_ability_actions[ab_idx] = (act, int(round(arg.points)))
            elif op_id in (Op.AIM, Op.CURSOR) and 0 <= slot < MAX_TOWERS:
                if slot not in meta.legal_aim_actions:
                    meta.legal_aim_actions[slot] = act
                    aim_mask[env_i, slot] = True
            elif op_id in (Op.REMOVE, Op.SELL):
                if len(meta.legal_remove_actions) < MAX_TOWERS:
                    idx = len(meta.legal_remove_actions)
                    meta.legal_remove_actions.append(act)
                    remove_mask[env_i, idx] = True

        # Shop table
        n_shop = min(int(core.shop_count), MAX_SHOP)
        vocab = meta.catalog.shop_vocab_ids
        # On maps where every attempted defense leaks, the placement cost
        # makes starting empty the cheapest loss. Constrain only the opener,
        # before sampling, so PPO uses the same masks during optimization.
        opening = (
            self.require_opening_placement and meta.steps == 0
            and not active and core.tower_count == 0
        )
        # Keep the budget for the remaining placements on exploration lanes.
        # Only constrain the initial sequence, never a later round or a wait.
        remaining = min(meta.opening_placements, self.max_towers) - meta.steps
        explore = (
            remaining > 0 and meta.steps == core.tower_count
            and not active and g.round == 6 and g.tick == 0
        )
        for si in range(n_shop):
            s = core.shop[si]
            avail = s.available > 0.5
            price = float(s.price)
            can_buy = avail and (price <= cash) and (int(core.tower_count) < self.max_towers)
            if (opening or explore) and can_buy:
                # An affordable tower may have no sites (e.g. water towers).
                can_buy = bool(self.query_place_masks([env_i], [si]).any())
            if can_buy:
                meta.legal_shop_mask[si] = True
            shop_mask[env_i, si] = meta.legal_shop_mask[si]
            shop_vocab_ids[env_i, si] = vocab[si] if si < len(vocab) else 0
            shop_out[env_i, si] = [
                si / float(MAX_SHOP),
                price / 10000.0,
                1.0 if can_buy else 0.0,
                1.0 if avail else 0.0,
                min(float(s.free), 5.0) / 5.0,
                1.0 if s.remaining < 0 else min(float(s.remaining), 10.0) / 10.0,
                float(s.range) / 100.0,
                float(s.camo),
                float(s.radius) / 20.0,
                1.0 if (s.remaining == 1.0 and price >= 300.0) else 0.0,
                1.0 if meta.legal_shop_mask[si] else 0.0,
                math.log1p(max(0.0, price)) / 10.0,
            ]

        if explore and meta.legal_shop_mask.any():
            legal = np.flatnonzero(meta.legal_shop_mask)
            cheapest = min(core.shop[i].price for i in legal)
            reserve = cheapest * (remaining - 1)
            # If the desired count is infeasible, leave normal play available.
            if cheapest + reserve <= cash:
                for i in legal:
                    if core.shop[i].price + reserve > cash:
                        meta.legal_shop_mask[i] = shop_mask[env_i, i] = False
                        shop_out[env_i, i, 2] = shop_out[env_i, i, 10] = 0.0
                opening = True

        # Towers table
        n_towers = min(int(core.tower_count), MAX_TOWERS)
        for ti in range(n_towers):
            t = core.towers[ti]
            c = v.controls[ti]
            tower_mask[env_i, ti] = True
            s_idx = int(round(t.shop))
            tower_vocab_ids[env_i, ti] = vocab[s_idx] if 0 <= s_idx < len(vocab) else 0
            tower_tiers[env_i, ti, 0] = max(0, min(5, int(round(t.top))))
            tower_tiers[env_i, ti, 1] = max(0, min(5, int(round(t.middle))))
            tower_tiers[env_i, ti, 2] = max(0, min(5, int(round(t.bottom))))
            towers_out[env_i, ti] = [
                float(t.shop) / float(MAX_SHOP),
                float(t.top) / 5.0,
                float(t.middle) / 5.0,
                float(t.bottom) / 5.0,
                float(t.x) / 150.0,
                float(t.y) / 116.0,
                float(t.target) / 25.0,
                float(t.range) / 100.0,
                float(t.camo),
                float(t.worth) / 10000.0,
                math.log1p(max(0.0, float(t.pops))) / 12.0,
                math.log1p(max(0.0, float(t.damage))) / 12.0,
                max(0.0, float(t.upgrade_top)) / 10000.0,
                max(0.0, float(t.upgrade_middle)) / 10000.0,
                max(0.0, float(t.upgrade_bottom)) / 10000.0,
                max(0.0, float(t.hero_level)) / 20.0,
                max(0.0, float(t.hero_price)) / 10000.0,
                min(float(c.ready_in), 120.0) / 120.0,
                float(c.x) / 150.0,
                float(c.y) / 116.0,
                float(c.focus),
                float(c.marked),
                float(c.pursuit),
                1.0 if ti in meta.legal_aim_actions else 0.0,
                1.0 if ((ti, 0) in meta.legal_target_actions) else 0.0,
                1.0 if ((ti, 0) in meta.legal_upgrade_actions) else 0.0,
                1.0 if ((ti, 1) in meta.legal_upgrade_actions) else 0.0,
                1.0 if ((ti, 2) in meta.legal_upgrade_actions) else 0.0,
            ]
            # Unaffordable future upgrades (up to $85k) are eligible SAVE_FOR_UPGRADE macro targets
            if t.hero_level < 0:
                for path_i, upg_price in enumerate((float(t.upgrade_top), float(t.upgrade_middle), float(t.upgrade_bottom))):
                    if upg_price > cash and 0.0 < upg_price <= 85000.0 and (ti, path_i) not in meta.legal_upgrade_actions:
                        meta.legal_save_targets[(ti, path_i)] = (ti, path_i, upg_price)
                        save_mask[env_i, ti * 3 + path_i] = True

        # Abilities table
        n_ab = min(int(v.ability_count), MAX_ABILITIES)
        for ai in range(n_ab):
            ab = v.abilities[ai]
            usable = ai in meta.legal_ability_actions
            ability_mask[env_i, ai] = usable
            slot = int(round(ab.slot))
            sx = float(core.towers[slot].x) / 150.0 if 0 <= slot < n_towers else 0.0
            ability_vocab_ids[env_i, ai] = tower_vocab_ids[env_i, slot] if 0 <= slot < n_towers else 0
            abilities_out[env_i, ai] = [
                slot / float(MAX_TOWERS),
                float(ab.index) / 4.0,
                float(ab.ready),
                1.0 if usable else 0.0,
                float(ab.active),
                min(float(ab.cooldown), 3600.0) / 3600.0,
                min(float(ab.remaining), 3600.0) / 3600.0,
                float(ab.points),
                min(float(ab.charges), 5.0) / 5.0,
                sx,
            ]

        # Capture the initial R6 wave before the preview changes during play.
        if self.opening_loss_penalty and meta.steps == 0 and g.round == 6:
            meta.opening_rbe = sum(
                group.count * group.leak for group in core.groups[:core.group_count]
            )

        # Round bloon groups preview
        n_grp = min(int(core.group_count), MAX_GROUPS)
        any_camo = 0.0
        any_lead = 0.0
        any_moab = 0.0
        for gi in range(n_grp):
            gr = core.groups[gi]
            group_mask[env_i, gi] = True
            if gr.camo > 0.5:
                any_camo = 1.0
            if gr.lead > 0.5:
                any_lead = 1.0
            if gr.moab > 0.5:
                any_moab = 1.0
            groups_out[env_i, gi] = [
                float(gr.layer) / 60.0,
                math.log1p(max(0.0, float(gr.count))) / 6.0,
                min(float(gr.start), 3000.0) / 3000.0,
                min(float(gr.end), 3000.0) / 3000.0,
                math.log1p(max(0.0, float(gr.hp))) / 10.0,
                float(gr.speed) / 10.0,
                math.log1p(max(0.0, float(gr.leak))) / 10.0,
                float(gr.camo),
                float(gr.moab),
                float(gr.lead),
                float(gr.regrow),
            ]

        # Globals
        globals_out[env_i] = [
            float(g.round) / 100.0,
            float(self.target_round) / 100.0,
            cash / 10000.0,
            meta.total_spent / 50000.0,
            meta.budget / 50000.0,
            (meta.budget - meta.total_spent) / 50000.0,
            min(float(g.lives), 200.0) / 200.0,
            1.0 if active else 0.0,
            min(float(v.live.frame), 6000.0) / 6000.0,
            min(float(v.bloon_count), 300.0) / 300.0,
            n_towers / float(MAX_TOWERS),
            meta.zero_tick_streak / float(self.max_zero_tick_streak),
            1.0 if meta.legal_remove_actions else 0.0,
            any_camo,
            any_lead,
            any_moab,
        ]

        # High-level op legality mask
        force_advance = meta.zero_tick_streak >= self.max_zero_tick_streak
        if opening and not force_advance and meta.legal_shop_mask.any():
            op_mask[env_i, AgentOp.PLACE] = True
            return
        op_mask[env_i, AgentOp.START_OR_WAIT_IDLE] = True
        op_mask[env_i, AgentOp.WAIT_MICRO_6] = active
        op_mask[env_i, AgentOp.WAIT_MICRO_24] = active
        if not force_advance:
            op_mask[env_i, AgentOp.PLACE] = bool(meta.legal_shop_mask.any())
            op_mask[env_i, AgentOp.UPGRADE] = bool(meta.legal_upgrade_actions)
            op_mask[env_i, AgentOp.TARGET_SWAP] = bool(meta.legal_target_actions)
            op_mask[env_i, AgentOp.ABILITY] = bool(meta.legal_ability_actions)
            op_mask[env_i, AgentOp.AIM_OR_CURSOR] = bool(meta.legal_aim_actions)
            op_mask[env_i, AgentOp.LEVEL_HERO] = bool(meta.legal_level_actions)
            op_mask[env_i, AgentOp.REMOVE_OR_SELL] = bool(meta.legal_remove_actions)
            op_mask[env_i, AgentOp.SAVE_FOR_UPGRADE] = (not active) and bool(meta.legal_save_targets)

    def observe(self) -> dict[str, np.ndarray]:
        N = self.num_envs
        dyn_parts = [b.dynamic_rasters() for b in self.batches]
        dyn_all = np.concatenate(dyn_parts, axis=0)
        grid = np.concatenate([self._static_stack, dyn_all], axis=1)

        globals_out = np.zeros((N, GLOBAL_DIM), dtype=np.float32)
        towers_out = np.zeros((N, MAX_TOWERS, TOWER_DIM), dtype=np.float32)
        tower_mask = np.zeros((N, MAX_TOWERS), dtype=bool)
        tower_vocab_ids = np.zeros((N, MAX_TOWERS), dtype=np.int64)
        tower_tiers = np.zeros((N, MAX_TOWERS, 3), dtype=np.int64)
        shop_out = np.zeros((N, MAX_SHOP, SHOP_DIM), dtype=np.float32)
        shop_mask = np.zeros((N, MAX_SHOP), dtype=bool)
        shop_vocab_ids = np.zeros((N, MAX_SHOP), dtype=np.int64)
        abilities_out = np.zeros((N, MAX_ABILITIES, ABILITY_DIM), dtype=np.float32)
        ability_mask = np.zeros((N, MAX_ABILITIES), dtype=bool)
        ability_vocab_ids = np.zeros((N, MAX_ABILITIES), dtype=np.int64)
        groups_out = np.zeros((N, MAX_GROUPS, GROUP_DIM), dtype=np.float32)
        group_mask = np.zeros((N, MAX_GROUPS), dtype=bool)
        op_mask = np.zeros((N, NUM_OPS), dtype=bool)
        upgrade_mask = np.zeros((N, MAX_TOWERS * 3), dtype=bool)
        save_mask = np.zeros((N, MAX_TOWERS * 3), dtype=bool)
        target_mask = np.zeros((N, MAX_TOWERS * 2), dtype=bool)
        aim_mask = np.zeros((N, MAX_TOWERS), dtype=bool)
        hero_mask = np.zeros((N, MAX_TOWERS), dtype=bool)
        remove_mask = np.zeros((N, MAX_TOWERS), dtype=bool)

        for env_i, meta in enumerate(self.lanes):
            v = self.batches[meta.batch_idx].view(meta.local_lane)
            self._populate_lane_obs(
                env_i, meta, v,
                globals_out, towers_out, tower_mask, tower_vocab_ids, tower_tiers,
                shop_out, shop_mask, shop_vocab_ids,
                abilities_out, ability_mask, ability_vocab_ids,
                groups_out, group_mask,
                op_mask, upgrade_mask, save_mask, target_mask, aim_mask, hero_mask, remove_mask,
            )

        return {
            "grid": grid,
            "globals": globals_out,
            "towers": towers_out,
            "tower_mask": tower_mask,
            "tower_vocab_ids": tower_vocab_ids,
            "tower_tiers": tower_tiers,
            "shop": shop_out,
            "shop_mask": shop_mask,
            "shop_vocab_ids": shop_vocab_ids,
            "abilities": abilities_out,
            "ability_mask": ability_mask,
            "ability_vocab_ids": ability_vocab_ids,
            "groups": groups_out,
            "group_mask": group_mask,
            "op_mask": op_mask,
            "upgrade_mask": upgrade_mask,
            "save_mask": save_mask,
            "target_mask": target_mask,
            "aim_mask": aim_mask,
            "hero_mask": hero_mask,
            "remove_mask": remove_mask,
        }

    def query_place_masks(self, env_indices: list[int], shop_ids: list[int]) -> np.ndarray:
        """Query exact 75x58 legal+affordable placement masks for a subset of envs."""
        out = np.zeros((len(env_indices), PC_GRID_CELLS), dtype=bool)
        for row_i, (env_i, shop_id) in enumerate(zip(env_indices, shop_ids)):
            meta = self.lanes[env_i]
            batch = self.batches[meta.batch_idx]
            raw = batch.site_mask(meta.local_lane, int(shop_id), out_mask=self._site_mask_scratch)
            # bit 1 (0x02) => geometrically placeable AND affordable & in stock
            out[row_i] = (raw.reshape(-1) & 0x02) != 0
        return out

    def step(
        self,
        ops: np.ndarray,
        sub_args: np.ndarray,
        cells: np.ndarray,
        offsets: np.ndarray,
    ) -> tuple[dict[str, np.ndarray], np.ndarray, np.ndarray, list[dict[str, Any]]]:
        """Execute factorized actions across all parallel lanes."""
        per_batch_actions: list[list[PcAction]] = [[] for _ in self.batches]
        per_batch_ticks: list[list[int]] = [[] for _ in self.batches]
        spend_deltas = np.zeros(self.num_envs, dtype=np.float32)
        action_costs = np.zeros(self.num_envs, dtype=np.float32)
        save_goals: dict[int, tuple[int, int]] = {}
        removal_cash: dict[int, float] = {}

        for env_i, meta in enumerate(self.lanes):
            batch = self.batches[meta.batch_idx]
            v = batch.view(meta.local_lane)
            g = v.core.global_
            active = g.active > 0.5
            op = int(ops[env_i])
            arg = int(sub_args[env_i])
            cell = int(cells[env_i])
            dx = float(offsets[env_i, 0])
            dy = float(offsets[env_i, 1])

            act = PcAction.hold()
            ticks = 0

            if op == AgentOp.START_OR_WAIT_IDLE:
                if not active:
                    act = PcAction(op=int(Op.START), shop=PC_HOLD, id=-1, path=PC_HOLD)
                    ticks = 18
                else:
                    # Finish current round cleanly so multi-round Tier-5 saveups take 1 decision per round
                    ticks = 60000
                meta.zero_tick_streak = 0
            elif op == AgentOp.WAIT_MICRO_6:
                ticks = 6
                action_costs[env_i] = 0.0005
                meta.zero_tick_streak = 0
            elif op == AgentOp.WAIT_MICRO_24:
                ticks = 24
                action_costs[env_i] = 0.0005
                meta.zero_tick_streak = 0
            elif op == AgentOp.PLACE:
                x, y = cell_to_world(cell, dx, dy)
                ok, price = batch.site(meta.local_lane, arg, x, y)
                if not ok or price > float(g.cash):
                    # Snap offset back to cell center if sub-cell shift clipped boundary
                    x, y = cell_to_world(cell, 0.0, 0.0)
                    ok, price = batch.site(meta.local_lane, arg, x, y)
                if ok and price <= float(g.cash):
                    act = PcAction(op=int(Op.PLACE), shop=arg, id=-1, path=PC_HOLD, x=x, y=y, points=1)
                    spend_deltas[env_i] = price
                    # Tiny per-placement tie-breaker nudges compact Tier-4/5 carries over 32-tower spam
                    action_costs[env_i] = 0.004
                    meta.zero_tick_streak += 1
                else:
                    # Fallback safe advance if no valid cell existed for that shop
                    ticks = 6 if active else 0
                    if not active:
                        act = PcAction(op=int(Op.START), shop=PC_HOLD, id=-1, path=PC_HOLD)
                        ticks = 10
                    meta.zero_tick_streak = 0
            elif op == AgentOp.UPGRADE:
                slot, path = divmod(arg, 3)
                entry = meta.legal_upgrade_actions.get((slot, path))
                if entry is not None:
                    act, cost = entry
                    spend_deltas[env_i] = cost
                    meta.zero_tick_streak += 1
                else:
                    ticks = 6 if active else 0
                    meta.zero_tick_streak = 0
            elif op == AgentOp.TARGET_SWAP:
                slot, prev = divmod(arg, 2)
                entry = meta.legal_target_actions.get((slot, prev))
                if entry is not None:
                    act = entry
                    meta.micro_actions += 1
                    action_costs[env_i] = 0.002
                    meta.zero_tick_streak += 1
                else:
                    ticks = 6 if active else 0
                    meta.zero_tick_streak = 0
            elif op == AgentOp.ABILITY:
                entry = meta.legal_ability_actions.get(arg)
                if entry is not None:
                    base_act, pts = entry
                    act = PcAction(
                        op=base_act.op, shop=base_act.shop, id=base_act.id, path=base_act.path,
                        previous=base_act.previous, x=base_act.x, y=base_act.y,
                        target=base_act.target, x2=base_act.x2, y2=base_act.y2, points=base_act.points,
                    )
                    if pts > 0:
                        x, y = cell_to_world(cell, dx, dy)
                        act.x, act.y, act.points = x, y, 1
                    meta.micro_actions += 1
                    meta.zero_tick_streak += 1
                else:
                    ticks = 6 if active else 0
                    meta.zero_tick_streak = 0
            elif op == AgentOp.AIM_OR_CURSOR:
                base_act = meta.legal_aim_actions.get(arg)
                if base_act is not None:
                    x, y = cell_to_world(cell, dx, dy)
                    act = PcAction(op=base_act.op, shop=PC_HOLD, id=base_act.id, path=PC_HOLD, x=x, y=y, points=1)
                    meta.micro_actions += 1
                    action_costs[env_i] = 0.002
                    meta.zero_tick_streak += 1
                else:
                    ticks = 6 if active else 0
                    meta.zero_tick_streak = 0
            elif op == AgentOp.LEVEL_HERO:
                entry = meta.legal_level_actions.get(arg)
                if entry is not None:
                    act, cost = entry
                    spend_deltas[env_i] = cost
                    meta.zero_tick_streak += 1
                else:
                    ticks = 6 if active else 0
                    meta.zero_tick_streak = 0
            elif op == AgentOp.REMOVE_OR_SELL:
                if 0 <= arg < len(meta.legal_remove_actions):
                    act = meta.legal_remove_actions[arg]
                    if act.op == Op.REMOVE:
                        removal_cash[env_i] = float(g.cash)
                    meta.zero_tick_streak += 1
                else:
                    ticks = 6 if active else 0
                    meta.zero_tick_streak = 0
            elif op == AgentOp.SAVE_FOR_UPGRADE:
                # Commit 1 clean full round to saving for (slot, path), then auto-buy if affordable!
                slot, path = divmod(arg, 3)
                entry = meta.legal_save_targets.get((slot, path))
                if not active:
                    act = PcAction(op=int(Op.START), shop=PC_HOLD, id=-1, path=PC_HOLD)
                    ticks = 60000
                else:
                    ticks = 60000
                meta.zero_tick_streak = 0
                if entry is not None:
                    save_goals[env_i] = (entry[0], entry[1])

            if meta.trace is not None and act.op != PC_HOLD:
                rec = _action_to_trace_dict(meta.catalog, act, int(g.round), int(g.tick))
                if rec is not None:
                    meta.trace.decisions.append(rec)

            per_batch_actions[meta.batch_idx].append(act)
            per_batch_ticks[meta.batch_idx].append(ticks)

        # Step all C batches in parallel across each batch's worker pool
        errored_envs: set[int] = set()
        for b_idx, batch in enumerate(self.batches):
            try:
                batch.step_actions(per_batch_actions[b_idx], per_batch_ticks[b_idx], until_idle=True)
            except RuntimeError:
                # Recover any individual errored lane cleanly and force episode termination + meta reset
                for l_idx in range(batch.count):
                    if batch.lane_error(l_idx) is not None:
                        errored_envs.add(b_idx * self.lanes_per_catalog + l_idx)
                        new_seed = int(self._rng.integers(1, 2**30))
                        batch.reset(l_idx, new_seed)

        # Fulfill any SAVE_FOR_UPGRADE macro-option whose target upgrade became affordable after the round
        if save_goals:
            for b_idx, batch in enumerate(self.batches):
                auto_acts: list[PcAction] = []
                auto_ticks: list[int] = []
                any_auto = False
                pending_records: list[tuple[int, PcAction, float, int, int]] = []
                for l_idx in range(batch.count):
                    env_i = b_idx * self.lanes_per_catalog + l_idx
                    goal = save_goals.get(env_i)
                    chosen_act = PcAction.hold()
                    if goal is not None and env_i not in errored_envs:
                        v = batch.view(l_idx)
                        g = v.core.global_
                        if int(g.phase) == 0:
                            want_slot, want_path = goal
                            n_build = int(v.core.build_count)
                            for ci in range(n_build):
                                cand = v.core.actions[ci]
                                op_id = int(cand.op)
                                if op_id == Op.PLACE or op_id == Op.START:
                                    break
                                if (
                                    op_id == Op.UPGRADE
                                    and int(round(v.core.choices[ci].slot)) == want_slot
                                    and int(cand.path) == want_path
                                ):
                                    chosen_act = PcAction(
                                        op=int(cand.op),
                                        shop=int(cand.shop),
                                        id=int(cand.id),
                                        path=int(cand.path),
                                        previous=int(cand.previous),
                                        target=int(cand.target),
                                        x=float(cand.x),
                                        y=float(cand.y),
                                        x2=float(cand.x2),
                                        y2=float(cand.y2),
                                        points=int(cand.points),
                                    )
                                    any_auto = True
                                    rec = _action_to_trace_dict(self.lanes[env_i].catalog, chosen_act, int(g.round), int(g.tick))
                                    pending_records.append((env_i, float(v.core.choices[ci].cost), rec))
                                    break
                    auto_acts.append(chosen_act)
                    auto_ticks.append(0)
                if any_auto:
                    try:
                        batch.step_actions(auto_acts, auto_ticks, until_idle=True)
                        for env_i, cost, rec in pending_records:
                            spend_deltas[env_i] += cost
                            meta = self.lanes[env_i]
                            if meta.trace is not None and rec is not None:
                                meta.trace.decisions.append(rec)
                    except RuntimeError:
                        for l_idx in range(batch.count):
                            if batch.lane_error(l_idx) is not None:
                                errored_envs.add(b_idx * self.lanes_per_catalog + l_idx)
                                new_seed = int(self._rng.integers(1, 2**30))
                                batch.reset(l_idx, new_seed)

        rewards = np.zeros(self.num_envs, dtype=np.float32)
        dones = np.zeros(self.num_envs, dtype=bool)
        round_deltas = np.zeros(self.num_envs, dtype=np.float32)
        infos: list[dict[str, Any]] = []

        for env_i, meta in enumerate(self.lanes):
            batch = self.batches[meta.batch_idx]
            if env_i in errored_envs:
                # Lane was already reset above; mark terminal cleanly without saving a corrupted trace
                dones[env_i] = True
                rewards[env_i] = -0.2
                nv = batch.view(meta.local_lane)
                meta.last_round = int(nv.core.global_.round)
                meta.last_lives = float(nv.core.global_.lives)
                meta.last_cash = float(nv.core.global_.cash)
                meta.total_spent = 0.0
                meta.zero_tick_streak = 0
                meta.micro_actions = 0
                meta.steps = 0
                if self.record_traces:
                    meta.trace = EpisodeTrace(meta.catalog.map_name, str(meta.catalog.path), meta.seed)
                infos.append({})
                continue
            v = batch.view(meta.local_lane)
            g = v.core.global_
            meta.steps += 1
            # REMOVE advances zero ticks. Measure the actual debit, including
            # map-specific prices, without counting any round income.
            if env_i in removal_cash:
                spend_deltas[env_i] = max(0.0, removal_cash[env_i] - float(g.cash))
            meta.total_spent += float(spend_deltas[env_i])

            cur_round = int(g.round)
            phase = int(g.phase)  # 0=playing, 1=victory, 2=defeat
            round_delta = max(0, cur_round - meta.last_round)
            round_deltas[env_i] = float(round_delta)
            lives_lost = max(0.0, meta.last_lives - float(g.lives))
            meta.last_round = cur_round
            meta.last_lives = float(g.lives)
            meta.last_cash = float(g.cash)

            # Well-scaled progressive round reward (total R6->R100 return in [-0.5, +22])
            round_weight = 0.05 + 0.0015 * max(0, cur_round - 6)
            r = (
                float(round_delta) * round_weight
                - float(spend_deltas[env_i]) / 100000.0 * self.spend_penalty
                - float(action_costs[env_i])
            )
            if lives_lost > 0:
                r -= min(0.2, lives_lost * 0.01)

            victory = (phase == 1) or (cur_round > self.target_round and phase == 0)
            defeat = (phase == 2) or (meta.steps >= 30000)
            info: dict[str, Any] = {}

            if victory or defeat:
                dones[env_i] = True
                opening_pops = 0
                if victory:
                    max_econ = 178909.0 if self.target_round >= 90 else max(20000.0, meta.budget)
                    cash_saved_frac = float(np.clip((max_econ - meta.total_spent) / max_econ, 0.0, 1.0))
                    r += 4.0 + 8.0 * cash_saved_frac
                    if meta.total_spent <= meta.budget:
                        r += 2.0
                else:
                    r -= 0.5
                    # On all-loss CHIMPS maps, distinguish partial defenses.
                    # Only penalize unpopped R6 layers, never pay for losing.
                    if cur_round == 6 and phase == 2:
                        opening_pops = sum(t.pops for t in v.core.towers[:v.core.tower_count])
                        if meta.opening_rbe > 0:
                            r -= self.opening_loss_penalty * max(0.0, 1.0 - opening_pops / meta.opening_rbe)

                n_twr = int(v.core.tower_count)
                max_tier = 0
                for ti in range(n_twr):
                    tr = v.core.towers[ti]
                    if tr.hero_level < 0:
                        max_tier = max(max_tier, int(round(tr.top)), int(round(tr.middle)), int(round(tr.bottom)))

                self.update_budget_curriculum(meta.catalog.map_name, victory, meta.total_spent)
                finished_trace = meta.trace
                if finished_trace is not None:
                    finished_trace.total_spent = meta.total_spent
                    finished_trace.final_round = cur_round
                    finished_trace.victory = victory

                info = {
                    "map": meta.catalog.map_name,
                    "victory": victory,
                    "final_round": cur_round,
                    "total_spent": meta.total_spent,
                    "budget": meta.budget,
                    "micro_actions": meta.micro_actions,
                    "opening_loss_pops": opening_pops,
                    "tower_count": n_twr,
                    "max_tier": max_tier,
                    "steps": meta.steps,
                    "trace": finished_trace,
                }

                # Auto-reset lane with fresh seed and updated curriculum budget
                new_seed = int(self._rng.integers(1, 2**30))
                batch.reset(meta.local_lane, new_seed)
                meta.seed = new_seed
                meta.budget = self.map_budgets[meta.catalog.map_name]
                nv = batch.view(meta.local_lane)
                meta.last_round = int(nv.core.global_.round)
                meta.last_lives = float(nv.core.global_.lives)
                meta.last_cash = float(nv.core.global_.cash)
                meta.total_spent = 0.0
                meta.zero_tick_streak = 0
                meta.micro_actions = 0
                meta.steps = 0
                if self.record_traces:
                    meta.trace = EpisodeTrace(meta.catalog.map_name, str(meta.catalog.path), new_seed)

            rewards[env_i] = r
            infos.append(info)

        obs = self.observe()
        obs["_round_deltas"] = round_deltas
        return obs, rewards, dones, infos

    def verify_zero_spend_round(self, env_i: int, max_ticks: int = 60000) -> bool:
        """Counterfactual check via pc_env_fork: does the current defense survive this round with $0 spent?"""
        meta = self.lanes[env_i]
        fork: Env = self.batches[meta.batch_idx].fork_lane(meta.local_lane)
        try:
            v = fork.tactical()
            start_round = int(v.core.global_.round)
            if v.core.global_.active < 0.5:
                fork.apply_action(PcAction(op=int(Op.START), shop=PC_HOLD, id=-1, path=PC_HOLD))
            fork.step(max_ticks, until_idle=True)
            v2 = fork.tactical()
            return int(v2.core.global_.phase) != 2 and int(v2.core.global_.round) > start_round
        finally:
            fork.close()

    def close(self) -> None:
        for b in self.batches:
            b.close()
        for c in self.catalogs:
            c.close()
        self.batches.clear()
        self.catalogs.clear()
