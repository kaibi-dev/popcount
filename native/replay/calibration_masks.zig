//! Compare a sparse policy view to the independent TowerInfo rows from
//! NativeGame.cs. A missing signal is unknown. An explicit empty offer list
//! is evidence that no path is available.
const std = @import("std");
const sim = @import("../sim/match.zig");
const Node = @import("../ingest.zig").Node;
const Ids = @import("evidence.zig").Ids;
const decisions = @import("../actions/decisions.zig");
const num = decisions.num;
const towerSlot = @import("../actions/candidates.zig").towerSlot;
const Leashed = @import("../sim/binding.zig").Leashed;
const Plane = @import("../towers/air/carrier.zig").Plane;
const Phoenix = @import("../towers/subtower.zig").Phoenix;

pub fn checkChildTargets(row: Node, modes: []const @import("../catalog/model.zig").Target) !void {
    if (row.get("targets").exists() != (modes.len != 0)) return error.TargetModesMismatch;
    if (modes.len == 0) return;
    const targets = try row.items("targets");
    if (targets.len != modes.len) return error.TargetModesMismatch;
    for (targets, modes) |actual, mode| if (!actual.is(@tagName(mode))) return error.TargetModesMismatch;
}

const Mask = struct {
    upgrades: [3]bool = @splat(false),
    sell: bool = false,
    level: bool = false,
    target: [2]bool = @splat(false),

    fn record(self: *Mask, tower: decisions.Tower, q: sim.Action, choice: decisions.Choice) !void {
        const op: sim.Op = @fromBackingInt(q.op);
        const bit = switch (op) {
            .upgrade => blk: {
                if (q.path >= 3 or choice.path != num(q.path)) return error.InvalidUpgradePath;
                const costs = prices(tower);
                if (choice.cost != costs[q.path] or choice.cost < 0) return error.UpgradePriceMismatch;
                break :blk &self.upgrades[q.path];
            },
            .sell => blk: {
                if (choice.cost != -tower.sale or tower.sale < 0) return error.SalePriceMismatch;
                break :blk &self.sell;
            },
            .level => blk: {
                if (choice.cost != tower.hero_price or choice.cost < 0) return error.LevelPriceMismatch;
                break :blk &self.level;
            },
            .target => blk: {
                if (q.previous > 1 or choice.previous != num(q.previous)) return error.InvalidTargetDirection;
                break :blk &self.target[q.previous];
            },
            else => return error.UnexpectedMaskAction,
        };
        if (bit.*) return error.DuplicateMaskAction;
        bit.* = true;
    }
};

fn prices(tower: decisions.Tower) [3]f32 {
    return .{ tower.upgrade_top, tower.upgrade_middle, tower.upgrade_bottom };
}

fn upgrades(row: Node, m: *const sim.Match, t: *const sim.Tower, tower: decisions.Tower, mask: Mask, cash: f64, decide: bool) !void {
    if (!row.get("upgrades").exists()) return;
    var seen: [3]bool = @splat(false);
    const costs = prices(tower);
    for (try row.items("upgrades")) |offer| {
        const path = try offer.read(u32, "path");
        if (path >= 3 or seen[path]) return error.InvalidRecordedUpgradePath;
        seen[path] = true;
        errdefer std.log.err("upgrade path {d}, simulated cost {d}, available cash {d}", .{ path, costs[path], cash });
        if (offer.get("tier").exists() and try offer.read(u32, "tier") != t.tiers[path] + 1) return error.UpgradeTierMismatch;
        const blocked = try offer.read(?bool, "blocked");
        const unlocked = try offer.read(?bool, "unlocked");
        const disabled = blocked == true or unlocked == false or (t.tiers[path] + 1 == 5 and !m.tierAllowed(t.shop, path));
        if (disabled) {
            if (costs[path] >= 0 or mask.upgrades[path]) return error.DisabledUpgradeOffered;
            continue;
        }
        if (blocked == false and unlocked == true and costs[path] < 0) return error.MissingUpgradeOffer;
        if (try offer.read(?f32, "cost")) |price| {
            if (costs[path] >= 0 and costs[path] != price) return error.UpgradePriceMismatch;
            if (costs[path] >= 0 and mask.upgrades[path] != (decide and price <= cash)) return error.UpgradeMaskMismatch;
        }
    }
    for (seen, costs, mask.upgrades) |present, cost, enabled| {
        if (!present and (cost >= 0 or enabled)) return error.UnrecordedUpgradeOffered;
    }
}

// TechBot's zero-weapon selector is exposed through the ambush action.
pub fn ambushSelector(row: Node, t: *const sim.Tower) !bool {
    const device = t.techbot orelse return false;
    if (device.radius <= 0) return false;
    if (!row.get("target").is("AmbushPoints")) return error.TargetModeMismatch;
    const targets = try row.items("targets");
    if (targets.len != 2 or !targets[0].is("AmbushPoints") or !targets[1].is("NoAmbushPoints")) return error.TargetModesMismatch;
    return true;
}

fn compare(row: Node, m: *const sim.Match, t: *const sim.Tower, tower: decisions.Tower, mask: Mask, cash: f64, decide: bool) !void {
    try upgrades(row, m, t, tower, mask, cash, decide);
    if (try row.read(?bool, "canSell")) |allowed| {
        if ((tower.sale >= 0) != allowed or mask.sell != (decide and allowed)) return error.SaleMaskMismatch;
        if (allowed and row.get("sellFor").exists() and tower.sale != try row.read(f32, "sellFor")) return error.SalePriceMismatch;
    }
    if (try ambushSelector(row, t)) {
        if (mask.target[0] or mask.target[1] or tower.target != -1) return error.TargetMaskMismatch;
    } else if (row.get("targets").exists()) {
        const modes = t.modesFor(m.profile(t));
        const targets = try row.items("targets");
        if (targets.len != modes.len) return error.TargetModesMismatch;
        for (targets, modes) |actual, mode| if (!actual.is(@tagName(mode))) return error.TargetModesMismatch;
        if (row.has("target")) {
            const target = try row.read(?@import("../catalog/model.zig").Target, "target");
            if (tower.target != if (target) |mode| num(mode) else @as(f32, -1)) return error.TargetModeMismatch;
            const cycle = decide and !t.lifted and targets.len > 1 and target != null and try row.get("targets").hasString(@tagName(target.?));
            if (mask.target[0] != cycle or mask.target[1] != cycle) return error.TargetMaskMismatch;
        }
    }
    const hero = row.get("hero");
    if (hero.get("level").exists() and hero.get("maxLevel").exists()) {
        const maxed = try hero.read(u32, "level") >= try hero.read(u32, "maxLevel");
        if (maxed) {
            if (tower.hero_price >= 0 or mask.level) return error.MaxLevelOffered;
        } else if (try hero.read(?f32, "costToLevelUp")) |price| {
            if (tower.hero_price != price) return error.LevelPriceMismatch;
            if (mask.level != (decide and price <= cash)) return error.LevelMaskMismatch;
        }
    }
}

// TowerInventory.IsPathTierLocked (12ea5c0) rejects the duplicate fifth
// tier even if the bridge's per-upgrade blocked flag is false. The private
// input call still returns a boundary. Never offer this as a policy action.
pub fn lockedFifth(m: *const sim.Match, q: sim.Action) bool {
    if (q.op != @backingInt(sim.Op.upgrade) or q.path >= 3) return false;
    const t = m.tower(q.id) orelse return false;
    return t.tiers[q.path] == 4 and m.profile(t).offer(q.path) != null and !m.tierAllowed(t.shop, q.path);
}

pub fn check(a: std.mem.Allocator, m: *const sim.Match, ids: *const Ids, state: Node, view: decisions.View, action: ?sim.Action) !void {
    if (view.tower_count != m.towers.items.len) return error.TowerCountMismatch;
    const masks = try a.alloc(Mask, view.tower_count);
    defer a.free(masks);
    @memset(masks, .{});
    const cash = try state.read(f64, "availableCash");
    const round = try state.read(u32, "round");
    const start = m.data().start;
    const decide = state.get("phase").is("playing") and !try state.flag("active") and round >= start and round - start < m.data().rounds.len;
    var can_start = false;
    for (view.actions[0..view.count], view.choices[0..view.count]) |q, choice| {
        const op: sim.Op = @fromBackingInt(q.op);
        if (choice.op != num(op)) return error.MaskOpcodeMismatch;
        switch (op) {
            .start => {
                if (can_start) return error.DuplicateMaskAction;
                can_start = true;
            },
            .place => {
                if (choice.shop != num(q.shop) or choice.x != q.pos.x or choice.y != q.pos.y) return error.PlacementMaskMismatch;
            },
            else => {
                const slot = towerSlot(m, q.id) orelse return error.MissingTower;
                if (choice.slot != num(slot) or choice.shop != num(m.towers.items[slot].shop)) return error.MaskTowerMismatch;
                try masks[slot].record(view.towers[slot], q, choice);
            },
        }
    }
    if (can_start != decide or (!decide and view.count != 0)) return error.StartMaskMismatch;
    for (try state.items("towers")) |row| {
        const id = try row.read(i64, "id");
        const key = ids.get(id) orelse return error.UnknownRecordedTower;
        if (key >= @import("../towers/sentry.zig").key(0)) {
            // Gyrfalcon is the repositionable bottom-path pet.
            const aims = key >= Leashed.base and key < Plane.base and @mod(key - Leashed.base, 3) == 2;
            const avatar = row.get("model").is("TrueSunAvatarMini") or row.get("model").is("SunAvatarMini");
            if (towerSlot(m, key) != null or try row.flag("canSell") != (avatar and !m.data().no_sell) or try row.flag("canAim") != aims or
                (try row.items("upgrades")).len != 0) return error.MaskTowerMismatch;
            continue;
        }
        const live = Phoenix.find(m, key);
        if (row.get("model").is(Phoenix.name) or live != null) {
            // Ball of Light mirrors the parent modes without gaining
            // independent purchase, sale, upgrade or targeting choices.
            if (towerSlot(m, key) != null or try row.flag("canSell") or try row.flag("canAim") or
                (try row.items("upgrades")).len != 0) return error.MaskTowerMismatch;
            const modes = if (live != null and live.?.spec.orbit != null)
                m.profile(m.tower(live.?.owner) orelse return error.MissingAbilityOwner).targets
            else
                &.{};
            try checkChildTargets(row, modes);
            continue;
        }
        const slot = towerSlot(m, key) orelse return error.MissingTower;
        errdefer std.log.err("recorded tower {d}, simulated tower {d}, slot {d}", .{ id, key, slot });
        try compare(row, m, &m.towers.items[slot], view.towers[slot], masks[slot], cash, decide);
    }
    if (action) |q| {
        const op: sim.Op = @fromBackingInt(q.op);
        switch (op) {
            .start, .place, .upgrade, .sell, .level, .target => {},
            else => return,
        }
        if (op == .place and q.shop < m.catalog.grid.len) {
            // An arbitrary live placement outside the catalog samples can
            // still be simulated, but has no discrete policy label.
            for (m.catalog.grid[q.shop]) |site| {
                if (std.meta.eql(site.pos, q.pos)) break;
            } else return;
        }
        if (!lockedFifth(m, q)) _ = try @import("../offline/rollout.zig").Labels.lookup(view, q);
    }
}
