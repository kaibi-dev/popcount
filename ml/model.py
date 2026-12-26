"""Spatial CNN + Entity Transformer + Factorized Autoregressive Policy for Popcount LCC."""
from __future__ import annotations

from dataclasses import dataclass
import math
from typing import Optional

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F
from torch.distributions import Categorical, Normal

from .env import (
    ABILITY_DIM,
    AgentOp,
    GLOBAL_DIM,
    GROUP_DIM,
    MAX_ABILITIES,
    MAX_GROUPS,
    MAX_SHOP,
    MAX_TOWERS,
    NUM_OPS,
    SHOP_DIM,
    TOWER_DIM,
)
from .popcount_ffi import (
    PC_DYNAMIC_CHANNELS,
    PC_GRID_CELLS,
    PC_GRID_H,
    PC_GRID_W,
    PC_STATIC_CHANNELS,
    TOWER_VOCAB_SIZE,
)

GRID_IN_CHANNELS = PC_STATIC_CHANNELS + PC_DYNAMIC_CHANNELS  # 18


class ResBlock(nn.Module):
    def __init__(self, ch: int):
        super().__init__()
        self.conv1 = nn.Conv2d(ch, ch, 3, padding=1, bias=False)
        self.gn1 = nn.GroupNorm(8, ch)
        self.conv2 = nn.Conv2d(ch, ch, 3, padding=1, bias=False)
        self.gn2 = nn.GroupNorm(8, ch)

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        h = F.silu(self.gn1(self.conv1(x)))
        h = self.gn2(self.conv2(h))
        return F.silu(x + h)


class SpatialUNet(nn.Module):
    """Lightweight 75x58 residual UNet producing a global map embedding + per-cell spatial features."""

    def __init__(self, in_ch: int = GRID_IN_CHANNELS, base_ch: int = 48, out_ch: int = 32, global_dim: int = 128):
        super().__init__()
        self.stem = nn.Sequential(
            nn.Conv2d(in_ch, base_ch, 3, padding=1, bias=False),
            nn.GroupNorm(8, base_ch),
            nn.SiLU(),
        )
        self.enc1 = ResBlock(base_ch)
        self.down1 = nn.Conv2d(base_ch, base_ch * 2, 3, stride=2, padding=1, bias=False)
        self.enc2 = ResBlock(base_ch * 2)
        self.down2 = nn.Conv2d(base_ch * 2, base_ch * 2, 3, stride=2, padding=1, bias=False)
        self.bottleneck = ResBlock(base_ch * 2)

        self.up1 = nn.Conv2d(base_ch * 4, base_ch, 3, padding=1, bias=False)
        self.dec1 = ResBlock(base_ch)
        self.up0 = nn.Conv2d(base_ch * 2, out_ch, 3, padding=1, bias=False)
        self.out_gn = nn.GroupNorm(8, out_ch)

        self.global_proj = nn.Sequential(
            nn.Linear(base_ch * 4, global_dim),
            nn.LayerNorm(global_dim),
            nn.SiLU(),
        )

    def forward(self, grid: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
        s0 = self.enc1(self.stem(grid))                      # [B, C, 58, 75]
        s1 = self.enc2(F.silu(self.down1(s0)))               # [B, 2C, 29, 38]
        s2 = self.bottleneck(F.silu(self.down2(s1)))         # [B, 2C, 15, 19]

        pooled = torch.cat([s2.mean(dim=(2, 3)), s2.amax(dim=(2, 3))], dim=-1)
        map_emb = self.global_proj(pooled)                   # [B, global_dim]

        u1 = F.interpolate(s2, size=s1.shape[-2:], mode="bilinear", align_corners=False)
        u1 = self.dec1(F.silu(self.up1(torch.cat([u1, s1], dim=1))))
        u0 = F.interpolate(u1, size=s0.shape[-2:], mode="bilinear", align_corners=False)
        spatial_feat = F.silu(self.out_gn(self.up0(torch.cat([u0, s0], dim=1))))  # [B, out_ch, 58, 75]
        return map_emb, spatial_feat


def masked_categorical(logits: torch.Tensor, mask: torch.Tensor) -> Categorical:
    safe_mask = mask.bool()
    # Guard against an all-false row (e.g. non-selected branch during batch eval)
    empty = ~safe_mask.any(dim=-1, keepdim=True)
    safe_mask = safe_mask | empty
    masked = logits.float().masked_fill(~safe_mask, -1e9)
    return Categorical(logits=masked)


@dataclass
class ActionOutput:
    op: torch.Tensor            # [B] int64
    sub_arg: torch.Tensor       # [B] int64
    cell: torch.Tensor          # [B] int64
    offset: torch.Tensor        # [B, 2] float32 in [-2, 2]
    log_prob: torch.Tensor      # [B] float32
    entropy: torch.Tensor       # [B] float32 (op normalized entropy)
    sub_entropy: torch.Tensor   # [B] float32 (active sub-head normalized entropy)
    sub_active: torch.Tensor    # [B] bool (whether a sub-head was active)
    value: torch.Tensor         # [B] float32


class PopcountAgent(nn.Module):
    """Spatial + Entity Transformer Actor-Critic with exact legal-masked factorized actions."""

    def __init__(self, d_model: int = 128, spatial_ch: int = 32, n_heads: int = 4, n_layers: int = 2):
        super().__init__()
        self.d_model = d_model
        self.spatial_ch = spatial_ch

        self.spatial = SpatialUNet(GRID_IN_CHANNELS, base_ch=48, out_ch=spatial_ch, global_dim=d_model)
        self.global_enc = nn.Sequential(nn.Linear(GLOBAL_DIM, d_model), nn.LayerNorm(d_model), nn.SiLU())
        self.tower_enc = nn.Sequential(nn.Linear(TOWER_DIM, d_model), nn.LayerNorm(d_model), nn.SiLU())
        self.shop_enc = nn.Sequential(nn.Linear(SHOP_DIM, d_model), nn.LayerNorm(d_model), nn.SiLU())
        self.ability_enc = nn.Sequential(nn.Linear(ABILITY_DIM, d_model), nn.LayerNorm(d_model), nn.SiLU())
        self.group_enc = nn.Sequential(nn.Linear(GROUP_DIM, d_model), nn.LayerNorm(d_model), nn.SiLU())

        self.type_embed = nn.Embedding(5, d_model)  # 0=global, 1=tower, 2=shop, 3=ability, 4=group
        # Canonical tower/hero identity + per-path tier embeddings so the Transformer learns real BTD6 synergies
        self.tower_vocab_embed = nn.Embedding(TOWER_VOCAB_SIZE, d_model, padding_idx=0)
        self.tier_top_embed = nn.Embedding(6, d_model)
        self.tier_mid_embed = nn.Embedding(6, d_model)
        self.tier_bot_embed = nn.Embedding(6, d_model)

        enc_layer = nn.TransformerEncoderLayer(
            d_model=d_model, nhead=n_heads, dim_feedforward=d_model * 2,
            dropout=0.0, activation="gelu", batch_first=True, norm_first=True,
        )
        self.transformer = nn.TransformerEncoder(enc_layer, num_layers=n_layers, enable_nested_tensor=False)

        # Policy heads
        self.op_head = nn.Linear(d_model, NUM_OPS)
        self.shop_head = nn.Linear(d_model * 2, 1)
        self.upgrade_head = nn.Linear(d_model * 2, 3)
        self.target_head = nn.Linear(d_model * 2, 2)
        self.ability_head = nn.Linear(d_model * 2, 1)
        self.aim_tower_head = nn.Linear(d_model * 2, 1)
        self.hero_head = nn.Linear(d_model * 2, 1)
        self.remove_head = nn.Linear(d_model, MAX_TOWERS)

        # Spatial query projection (maps context + selected entity token -> spatial_ch dot product)
        self.spatial_query = nn.Sequential(nn.Linear(d_model * 2, spatial_ch), nn.Tanh())
        self.offset_head = nn.Linear(d_model + spatial_ch, 2)
        self.offset_log_std = nn.Parameter(torch.full((2,), -0.7))

        # Value head
        self.value_head = nn.Sequential(
            nn.Linear(d_model, d_model),
            nn.SiLU(),
            nn.Linear(d_model, 1),
        )

    def load_compatible_state_dict(self, state_dict: dict[str, torch.Tensor]) -> None:
        """Load weights seamlessly even when NUM_OPS expands (e.g. 10-op v9 -> 11-op SAVE_FOR_UPGRADE)."""
        sd = dict(state_dict)
        if "op_head.weight" in sd and sd["op_head.weight"].shape != self.op_head.weight.shape:
            old_w = sd["op_head.weight"]
            old_b = sd["op_head.bias"]
            k = min(old_w.shape[0], self.op_head.weight.shape[0])
            new_w = torch.zeros_like(self.op_head.weight)
            new_b = torch.full_like(self.op_head.bias, -1.5)
            new_w[:k] = old_w[:k].to(device=new_w.device, dtype=new_w.dtype)
            new_b[:k] = old_b[:k].to(device=new_b.device, dtype=new_b.dtype)
            sd["op_head.weight"] = new_w
            sd["op_head.bias"] = new_b
        self.load_state_dict(sd)

    def encode(self, obs: dict[str, torch.Tensor]) -> dict[str, torch.Tensor]:
        B = obs["grid"].shape[0]
        device = obs["grid"].device
        map_emb, spatial_feat = self.spatial(obs["grid"])

        g_tok = (self.global_enc(obs["globals"]) + map_emb).unsqueeze(1) + self.type_embed.weight[0]
        t_tok = (
            self.tower_enc(obs["towers"])
            + self.tower_vocab_embed(obs["tower_vocab_ids"])
            + self.tier_top_embed(obs["tower_tiers"][..., 0])
            + self.tier_mid_embed(obs["tower_tiers"][..., 1])
            + self.tier_bot_embed(obs["tower_tiers"][..., 2])
            + self.type_embed.weight[1]
        )
        s_tok = (
            self.shop_enc(obs["shop"])
            + self.tower_vocab_embed(obs["shop_vocab_ids"])
            + self.type_embed.weight[2]
        )
        a_tok = (
            self.ability_enc(obs["abilities"])
            + self.tower_vocab_embed(obs["ability_vocab_ids"])
            + self.type_embed.weight[3]
        )
        gr_tok = self.group_enc(obs["groups"]) + self.type_embed.weight[4]

        seq = torch.cat([g_tok, t_tok, s_tok, a_tok, gr_tok], dim=1)
        pad_mask = torch.cat(
            [
                torch.zeros((B, 1), dtype=torch.bool, device=device),
                ~obs["tower_mask"],
                ~obs["shop_mask"],
                ~obs["ability_mask"],
                ~obs["group_mask"],
            ],
            dim=1,
        )
        out = self.transformer(seq, src_key_padding_mask=pad_mask)
        ctx = out[:, 0]
        o_t = out[:, 1 : 1 + MAX_TOWERS]
        o_s = out[:, 1 + MAX_TOWERS : 1 + MAX_TOWERS + MAX_SHOP]
        o_a = out[:, 1 + MAX_TOWERS + MAX_SHOP : 1 + MAX_TOWERS + MAX_SHOP + MAX_ABILITIES]
        return {
            "ctx": ctx,
            "towers": o_t,
            "shop": o_s,
            "abilities": o_a,
            "spatial": spatial_feat,
            "value": self.value_head(ctx).squeeze(-1),
        }

    def _pair_logits(self, head: nn.Linear, ctx: torch.Tensor, tokens: torch.Tensor) -> torch.Tensor:
        ctx_exp = ctx.unsqueeze(1).expand(-1, tokens.shape[1], -1)
        return head(torch.cat([tokens, ctx_exp], dim=-1))

    def _spatial_logits(self, ctx: torch.Tensor, entity_tok: torch.Tensor, spatial_feat: torch.Tensor) -> torch.Tensor:
        q = self.spatial_query(torch.cat([ctx, entity_tok], dim=-1))  # [B, C]
        # Dot product with [B, C, 58, 75] -> [B, 4350]
        logits = torch.einsum("bc,bchw->bhw", q, spatial_feat)
        return logits.reshape(ctx.shape[0], PC_GRID_CELLS)

    def act_or_evaluate(
        self,
        obs: dict[str, torch.Tensor],
        env: Optional[object] = None,
        given_op: Optional[torch.Tensor] = None,
        given_sub_arg: Optional[torch.Tensor] = None,
        given_cell: Optional[torch.Tensor] = None,
        given_offset: Optional[torch.Tensor] = None,
        given_place_mask: Optional[torch.Tensor] = None,
        deterministic: bool = False,
    ) -> tuple[ActionOutput, Optional[torch.Tensor]]:
        enc = self.encode(obs)
        ctx = enc["ctx"]
        B = ctx.shape[0]
        device = ctx.device

        # 1. Sample or evaluate high-level op (normalized entropy so spatial/sub-heads never bias op selection)
        op_dist = masked_categorical(self.op_head(ctx), obs["op_mask"])
        if given_op is None:
            op = op_dist.probs.argmax(dim=-1) if deterministic else op_dist.sample()
        else:
            op = given_op
        log_prob = op_dist.log_prob(op)
        op_entropy = op_dist.entropy() / math.log(NUM_OPS)
        sub_entropy = torch.zeros(B, dtype=torch.float32, device=device)
        sub_active = torch.zeros(B, dtype=torch.bool, device=device)

        # Precompute sub-arg distributions
        shop_dist = masked_categorical(self._pair_logits(self.shop_head, ctx, enc["shop"]).squeeze(-1), obs["shop_mask"])
        upg_logits = self._pair_logits(self.upgrade_head, ctx, enc["towers"]).reshape(B, MAX_TOWERS * 3)
        upg_dist = masked_categorical(upg_logits, obs["upgrade_mask"])
        save_dist = masked_categorical(upg_logits, obs["save_mask"])
        tgt_dist = masked_categorical(
            self._pair_logits(self.target_head, ctx, enc["towers"]).reshape(B, MAX_TOWERS * 2), obs["target_mask"]
        )
        ab_dist = masked_categorical(
            self._pair_logits(self.ability_head, ctx, enc["abilities"]).squeeze(-1), obs["ability_mask"]
        )
        aim_dist = masked_categorical(self._pair_logits(self.aim_tower_head, ctx, enc["towers"]).squeeze(-1), obs["aim_mask"])
        hero_dist = masked_categorical(self._pair_logits(self.hero_head, ctx, enc["towers"]).squeeze(-1), obs["hero_mask"])
        rem_dist = masked_categorical(self.remove_head(ctx), obs["remove_mask"])

        sub_arg = torch.zeros(B, dtype=torch.long, device=device) if given_sub_arg is None else given_sub_arg.clone()

        def apply_branch(op_code: int, dist: Categorical) -> None:
            nonlocal log_prob, sub_entropy, sub_active
            mask = op == op_code
            if not mask.any():
                return
            if given_sub_arg is None:
                choice = dist.probs.argmax(dim=-1) if deterministic else dist.sample()
                sub_arg[mask] = choice[mask]
            lp = dist.log_prob(sub_arg.clamp(0, dist.probs.shape[-1] - 1))
            norm_ent = dist.entropy() / math.log(max(2, dist.probs.shape[-1]))
            log_prob = torch.where(mask, log_prob + lp, log_prob)
            sub_entropy = torch.where(mask, norm_ent, sub_entropy)
            sub_active = sub_active | mask

        apply_branch(AgentOp.PLACE, shop_dist)
        apply_branch(AgentOp.UPGRADE, upg_dist)
        apply_branch(AgentOp.TARGET_SWAP, tgt_dist)
        apply_branch(AgentOp.ABILITY, ab_dist)
        apply_branch(AgentOp.AIM_OR_CURSOR, aim_dist)
        apply_branch(AgentOp.LEVEL_HERO, hero_dist)
        apply_branch(AgentOp.REMOVE_OR_SELL, rem_dist)
        apply_branch(AgentOp.SAVE_FOR_UPGRADE, save_dist)

        # 2. Spatial coordinate selection for PLACE and AIM_OR_CURSOR
        is_place = op == AgentOp.PLACE
        is_aim = op == AgentOp.AIM_OR_CURSOR
        needs_spatial = is_place | is_aim

        cell = torch.zeros(B, dtype=torch.long, device=device) if given_cell is None else given_cell.clone()
        offset = torch.zeros((B, 2), dtype=torch.float32, device=device) if given_offset is None else given_offset.clone()
        place_mask_out: Optional[torch.Tensor] = given_place_mask

        if needs_spatial.any():
            # Select entity token for spatial query
            batch_idx = torch.arange(B, device=device)
            shop_idx = sub_arg.clamp(0, MAX_SHOP - 1)
            tower_idx = sub_arg.clamp(0, MAX_TOWERS - 1)
            ent_tok = torch.where(
                is_place.unsqueeze(-1),
                enc["shop"][batch_idx, shop_idx],
                enc["towers"][batch_idx, tower_idx],
            )
            sp_logits = self._spatial_logits(ctx, ent_tok, enc["spatial"])  # [B, 4350]
            sp_mask = torch.ones((B, PC_GRID_CELLS), dtype=torch.bool, device=device)

            if is_place.any():
                if given_place_mask is not None:
                    sp_mask = torch.where(is_place.unsqueeze(-1), given_place_mask.bool(), sp_mask)
                elif env is not None:
                    place_envs = torch.nonzero(is_place, as_tuple=False).squeeze(-1).tolist()
                    place_shops = sub_arg[is_place].tolist()
                    exact = env.query_place_masks(place_envs, place_shops)
                    exact_t = torch.from_numpy(exact).to(device=device, dtype=torch.bool)
                    full_pm = torch.ones((B, PC_GRID_CELLS), dtype=torch.bool, device=device)
                    full_pm[is_place] = exact_t
                    sp_mask = torch.where(is_place.unsqueeze(-1), full_pm, sp_mask)
                    place_mask_out = full_pm

            cell_dist = masked_categorical(sp_logits, sp_mask)
            if given_cell is None:
                c_sample = cell_dist.probs.argmax(dim=-1) if deterministic else cell_dist.sample()
                cell = torch.where(needs_spatial, c_sample, cell)
            norm_cell_ent = cell_dist.entropy() / math.log(PC_GRID_CELLS)
            log_prob = torch.where(needs_spatial, log_prob + cell_dist.log_prob(cell), log_prob)
            sub_entropy = torch.where(needs_spatial, sub_entropy + 0.25 * norm_cell_ent, sub_entropy)

            # Sub-cell continuous offset (dx, dy) in [-2, 2]
            gy = (cell // PC_GRID_W).clamp(0, PC_GRID_H - 1)
            gx = (cell % PC_GRID_W).clamp(0, PC_GRID_W - 1)
            cell_feat = enc["spatial"][batch_idx, :, gy, gx]
            mean = (torch.tanh(self.offset_head(torch.cat([ctx, cell_feat], dim=-1))) * 2.0).float()
            std = self.offset_log_std.float().clamp(-0.8, -0.3).exp().expand_as(mean)
            off_dist = Normal(mean, std)
            if given_offset is None:
                off_sample = mean if deterministic else off_dist.sample().clamp(-2.0, 2.0)
                offset = torch.where(needs_spatial.unsqueeze(-1), off_sample, offset)
            off_lp = off_dist.log_prob(offset.float()).sum(dim=-1)
            log_prob = torch.where(needs_spatial, log_prob + off_lp, log_prob)

        return (
            ActionOutput(
                op=op,
                sub_arg=sub_arg,
                cell=cell,
                offset=offset,
                log_prob=log_prob.float(),
                entropy=op_entropy.float(),
                sub_entropy=sub_entropy.float(),
                sub_active=sub_active,
                value=enc["value"].float(),
            ),
            place_mask_out,
        )
