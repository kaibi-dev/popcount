//! Deterministic planning baseline. Rank every reachable upgrade by the
//! threats it covers, then by approximate damage per frame per dollar.
//! Purchase decisions still use the match's pricing and placement rules.
const std = @import("std");
const graph = @import("../catalog/catalog.zig");
const sim = @import("../sim/match.zig");
const model = @import("../catalog/model.zig");
const canHit = @import("potential.zig").canHit;
const Vec = @import("../core/track.zig").Vec;
const Allocator = std.mem.Allocator;

fn estimate(d: *const graph.Definition, id: u32, depth: u32) f64 {
    if (id == model.none or depth > 32) return 0;
    const a = &d.setup.attacks[id];
    var damage: f64 = @floatFromInt(a.damage);
    if (a.get(.rules)) |r| if (r.critical) |crit| {
        const extra = @as(f64, @floatFromInt(d.setup.attacks[crit.payload].damage)) - damage;
        damage += extra * 2 / @as(f64, @floatFromInt(@max(1, crit.lower +| crit.upper)));
    };
    // Saturate wide area attacks. Only a fraction of their pierce is
    // normally used when targets are spread over the track.
    var result = damage * @sqrt(@as(f64, @floatFromInt(a.count)) * @min(a.pierce, 24));
    if (a.value(.paired) != model.none) result += estimate(d, a.value(.paired), depth + 1);
    for (a.triggers) |t| {
        const chains = @min(@as(f64, @floatFromInt(t.count)), @floor(@as(f64, a.pierce) / @as(f64, @floatFromInt(t.every))));
        result += estimate(d, t.child, depth + 1) * @sqrt(chains);
    }
    return result;
}

fn rate(d: *const graph.Definition, profile: u32, submerged: bool) f64 {
    var sum: f64 = 0;
    for (d.profiles[profile].weapons) |w| {
        const a = &d.setup.attacks[w.attack];
        if (a.value(.requires) != 0 or (a.has(.submerged) and a.get(.submerged).? != submerged)) continue;
        var n = estimate(d, w.attack, 0);
        if (a.value(.alternate) != model.none) n += (estimate(d, a.value(.alternate), 0) - n) / @as(f64, @floatFromInt(a.value(.swap_every)));
        sum += (n / @as(f64, @floatFromInt(@max(1, a.period)))) * @as(f64, if (a.value(.turn) != 0) 0.2 else 1);
    }
    return sum;
}

const Threat = struct {
    layer: u32,
    immediate: bool,
    strength: f64 = 0,
};

fn threats(m: *const sim.Match, alloc: Allocator) ![]const Threat {
    const d = m.data();
    var list: std.ArrayList(Threat) = .empty;
    for (d.rounds[m.number - d.start ..], 0..) |r, ahead| {
        groups: for (r.groups) |g| {
            if (g.count == 0) continue;
            const b = &d.setup.layers[g.layer];
            for (list.items) |t| {
                const other = &d.setup.layers[t.layer];
                if (other.camo == b.camo and other.properties == b.properties and other.moab == b.moab) continue :groups;
            }
            try list.append(alloc, .{ .layer = g.layer, .immediate = ahead == 0 });
        }
    }
    for (m.towers.items) |t| {
        const sub = t.mode == .Submerge;
        const value = rate(d, t.profile, sub);
        for (list.items) |*risk| {
            if (canHit(d, t.profile, risk.layer, sub)) risk.strength += value;
        }
    }
    return list.items;
}

const Score = struct {
    profile: u32 = model.none,
    free: bool = false,
    coverage: []const bool = &.{},
    utility: f64 = 0,

    // Newly covered threats compare in order of appearance in the rounds.
    fn better(x: Score, y: Score) bool {
        if (y.profile == model.none) return x.profile != model.none;
        if (x.free != y.free) return x.free;
        for (x.coverage, y.coverage) |a, b| if (a != b) return a;
        return x.utility > y.utility;
    }
};

const Search = struct {
    alloc: Allocator,
    d: *const graph.Definition,
    risks: []const Threat,
    exposed: bool,
    scores: []Score,
    visited: []Visit,
    traversal: usize = 0,

    fn init(m: *sim.Match, a: Allocator) !Search {
        const d = m.data();
        const risks = try threats(m, a);
        var exposed = m.towers.items.len == 0;
        for (risks) |risk| if (risk.immediate and risk.strength == 0) {
            exposed = true;
        };
        const scores = try a.alloc(Score, d.profiles.len);
        @memset(scores, .{});
        const visited = try a.alloc(Visit, d.profiles.len);
        @memset(visited, .{});
        return .{ .alloc = a, .d = d, .risks = risks, .exposed = exposed, .scores = scores, .visited = visited };
    }

    const Visit = struct { traversal: usize = 0, cost: f64 = 0 };

    fn helps(s: *const Search, profile: u32) bool {
        if (!s.exposed) return true;
        for (s.risks) |risk| {
            if (risk.immediate and risk.strength == 0 and canHit(s.d, profile, risk.layer, null)) return true;
        }
        return false;
    }

    fn project(s: *Search, id: u32) !Score {
        if (s.scores[id].profile != model.none) return s.scores[id];
        const sub = std.mem.findScalar(model.Target, s.d.profiles[id].targets, .Submerge) != null;
        const hits = try s.alloc.alloc(bool, s.risks.len);
        var utility: f64 = 0;
        for (hits, s.risks) |*hit, risk| {
            const can = canHit(s.d, id, risk.layer, sub);
            hit.* = can and risk.strength == 0;
            if (can) utility += 1 / (0.01 + risk.strength);
        }
        s.scores[id] = .{ .profile = id, .coverage = hits, .utility = utility * rate(s.d, id, sub) };
        return s.scores[id];
    }

    // Many paths converge to the same profile. Visit each destination
    // again only if the new route is cheaper for this first action.
    fn best(s: *Search, root: u32, price: f64, free: bool) !Score {
        const Node = struct { id: u32, cost: f64 };
        var stack: std.ArrayList(Node) = .empty;
        try stack.append(s.alloc, .{ .id = root, .cost = price });
        s.traversal += 1;
        var winner: Score = .{};
        while (stack.pop()) |node| {
            const seen = &s.visited[node.id];
            if (seen.traversal == s.traversal and seen.cost <= node.cost) continue;
            seen.* = .{ .traversal = s.traversal, .cost = node.cost };
            var score = try s.project(node.id);
            score.free = free;
            score.utility /= @max(1, node.cost);
            if (score.better(winner)) winner = score;
            if (s.d.profiles[node.id].hero != null) continue;
            const edges = s.d.profiles[node.id].upgrades;
            var i = edges.len;
            while (i > 0) {
                i -= 1;
                const edge = edges[i];
                try stack.append(s.alloc, .{ .id = edge.next, .cost = node.cost + edge.cost });
            }
        }
        return winner;
    }
};

fn choosePoint(m: *const sim.Match, shop: u32, id: u32, affordable: bool) ?Vec {
    const d = m.data();
    const p = &d.profiles[id];
    const global = p.weapons.len != 0 and d.setup.attacks[p.weapons[0].attack].global;
    var best: ?Vec = null;
    var most: usize = 0;
    for (m.catalog.grid[shop]) |q| {
        if (m.dynamicTerrain()) {
            if (m.location(shop, q.pos, -1) == null) continue;
        } else if (!q.valid or m.occupied(shop, q.pos, -1)) continue;
        if (affordable and m.price(shop, q.pos) > m.cash) continue;
        if (global) return q.pos;
        var covered: usize = 0;
        for (d.path_points) |v| {
            const x = @as(f64, q.pos.x) - v.x;
            const y = @as(f64, q.pos.y) - v.y;
            covered += @intFromBool(x * x + y * y <= @as(f64, p.range) * p.range);
        }
        if (best == null or covered > most) {
            most = covered;
            best = q.pos;
        }
    }
    return best;
}

pub fn choose(m: *sim.Match) !sim.Action {
    if (m.active or m.phase != .playing or m.number - m.data().start >= m.data().rounds.len) return error.NoDecision;
    _ = m.output.reset(.retain_capacity);
    var search = try Search.init(m, m.output.allocator());
    const start = sim.Action{ .op = @backingInt(sim.Op.start) };
    var action = start;
    var winner: Score = .{};
    var cost: f32 = 0;
    for (m.towers.items) |*t| {
        for (m.profile(t).upgrades) |u| {
            const offer = m.upgradeOffer(t, u.path) orelse continue;
            if ((search.exposed and offer.cost > m.cash) or !search.helps(u.next)) continue;
            const score = try search.best(u.next, @as(f64, t.worth) + u.cost, false);
            if (!score.better(winner)) continue;
            winner = score;
            action = .{ .op = @backingInt(sim.Op.upgrade), .id = t.id, .path = u.path };
            cost = offer.cost;
        }
    }
    if (m.towers.items.len < graph.max_towers) for (m.data().shop, m.stock, 0..) |item, stock, i| {
        if (!item.available or stock.remaining == 0 or !search.helps(item.base)) continue;
        const shop: u32 = @intCast(i);
        const score = try search.best(item.base, m.price(shop, .{}), stock.free > 0);
        if (!score.better(winner)) continue;
        const pos = choosePoint(m, shop, score.profile, search.exposed) orelse continue;
        action = .{ .op = @backingInt(sim.Op.place), .shop = shop, .pos = pos, .points = 1 };
        cost = m.price(shop, pos);
        winner = score;
    };
    return if (cost <= m.cash) action else start;
}

pub fn json(m: *sim.Match) ![]const u8 {
    const q = try choose(m);
    const command = @import("../actions/command.zig").Decision.from(m.data(), q);
    return std.json.Stringify.valueAlloc(m.output.allocator(), command, .{ .emit_null_optional_fields = false });
}
