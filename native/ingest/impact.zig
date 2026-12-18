//! Translate on-contact effects and precompute the damage schedule for
//! balance-dependent attacks. Higher thresholds suppress lower stack peers.
const std = @import("std");
const json = @import("json.zig");
const Text = json.Text;
const Node = json.Node;
const Allocator = std.mem.Allocator;
const Builder = @import("attacks.zig").Builder;
const model = @import("../catalog/model.zig");
const impact = @import("../catalog/types/impact.zig");

pub fn cashRules(a: Allocator, inputs: []const Node) ![]const impact.Cash {
    if (inputs.len > 128) return error.InvalidCashScale;
    const Rule = struct { threshold: f64, group: Text, multiplier: f32, add: f32 };
    const rows = try a.alloc(Rule, inputs.len);
    const levels = try a.alloc(f64, inputs.len);
    for (inputs, rows, levels) |q, *row, *threshold| {
        threshold.* = try (try q.at(0)).number(f64);
        row.* = .{ .threshold = threshold.*, .group = try (try q.at(1)).string(), .multiplier = try (try q.at(2)).number(f32), .add = try (try q.at(3)).number(f32) };
    }
    std.mem.sortUnstable(f64, levels, {}, std.sort.desc(f64));
    var out: std.ArrayList(impact.Cash) = .empty;
    for (levels, 0..) |level, i| {
        if (i > 0 and levels[i - 1] == level) continue;
        var list: std.ArrayList(model.Modifier) = .empty;
        next: for (rows) |r| {
            if (r.threshold > level) continue;
            if (r.group.len != 0) for (rows) |other| {
                if (other.threshold > r.threshold and other.threshold <= level and json.eq(other.group, r.group)) continue :next;
            };
            try list.append(a, .{ .tags = 0, .no_tags = true, .every = true, .invert = false, .multiplier = r.multiplier, .add = r.add, .uncapped = false });
        }
        try out.append(a, .{ .threshold = level, .modifiers = list.items });
    }
    return out.items;
}

// RemoveBloonModifiers.Collide (ffb6a0) only calls WillDamageBloon
// when a Damage behavior exists. A zero-damage DamageModel still counts.
// Preserve the older gate for inputs that omit the behavior list.
fn requiresDamage(projectile: Node, rule: Node) !bool {
    const behaviors = projectile.get("behaviors");
    return try rule.flag("onDamage") and (!behaviors.exists() or try behaviors.hasString("DamageModel"));
}

test "cleansing distinguishes absent damage from zero base damage" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rule = try Node.parse(a,
        \\{"onDamage":true}
    );
    const sticky = try Node.parse(a,
        \\{"damage":0,"behaviors":["RemoveBloonModifiersModel"]}
    );
    const hit = try Node.parse(a,
        \\{"damage":0,"behaviors":["DamageModel","RemoveBloonModifiersModel"]}
    );
    try std.testing.expect(!try requiresDamage(sticky, rule));
    try std.testing.expect(try requiresDamage(hit, rule));
    try std.testing.expect(try requiresDamage(.{}, rule));
}

fn cleanse(b: *Builder, projectile: Node, r: Node) !impact.Cleanse {
    const flags = r.get("clear");
    const lead = try flags.hasString("cleanseLead");
    const regrow = try flags.hasString("cleanseRegen");
    const fortified = try flags.hasString("cleanseFortified");
    const camo = try flags.hasString("cleanseCamo");
    if (!camo and !regrow and !fortified and !lead) return error.InvalidCleanse;
    const t = b.layers;
    const ids = try replacements(b, camo, regrow, fortified);
    return .{ .layers = ids, .damage = try requiresDamage(projectile, r), .exclude = try t.mask(r.get("exclude")) | try t.tag("Reanimated"), .require = try t.mask(r.get("explicit")), .lead = if (lead) try t.tag("Lead") else 0, .pop = if (lead) try b.periodic(1, 0, false, &.{}) else model.none };
}

fn replacements(b: *Builder, camo: bool, regrow: bool, fortified: bool) ![]const u32 {
    const t = b.layers;
    const ids = try b.a.alloc(u32, t.info.len);
    for (t.info, ids) |q, *i| {
        var name = q.name;
        if (camo) name = try std.mem.replaceOwned(u8, b.a, name, "Camo", "");
        if (regrow) name = try std.mem.replaceOwned(u8, b.a, name, "Regrow", "");
        if (fortified) name = try std.mem.replaceOwned(u8, b.a, name, "Fortified", "");
        i.* = t.lookup(name) orelse model.none;
    }
    return ids;
}

pub fn apply(b: *Builder, r: Node, slots: *model.AttackBehavior.Builder) !void {
    const t = b.layers;
    const capture = r.get("scrapper");
    if (capture.exists()) slots.capture = .{ .ignore = try t.mask(capture.get("ignore")), .storage = try capture.read(bool, "scrap"), .per_layer = try capture.read(u32, "perLayer"), .on_damage = try capture.read(bool, "onDamage") };
    if (slots.capture) |c| if (c.storage) {
        slots.scrap_collection = .{ .spread = try r.read(?f32, "scrapSpread"), .layers = try replacements(b, true, true, false) };
    };
    const scrap = r.get("scrapShot");
    if (scrap.exists()) slots.scrap = .{
        .threshold = try (try scrap.at(0)).number(f32),
        .radius = try (try scrap.at(1)).number(f32),
        .damage = try (try scrap.at(2)).number(f32),
        .kill = try (try scrap.at(3)).number(f32),
        .exclude = try t.mask(try scrap.at(4)),
        .preload = try (try scrap.at(5)).number(f32),
    };
    const extra = r.get("extraPierce");
    const list = if (extra.v == .object) &[_]Node{extra} else try extra.list();
    const costs = try b.a.alloc(impact.Cost, list.len);
    for (list, costs) |q, *v| v.* = .{ .tags = try t.mask(q.get("tags")), .amount = try q.read(u32, "amount"), .exhaust = try q.flag("destroy") };
    slots.costs = costs;
    slots.cash_scale = try cashRules(b.a, try r.items("cashScale"));
    const state = r.get("statePierce");
    if (state.exists()) slots.refund = try state.record(b.a, impact.Refund, .{ .names = try state.get("states").strings(b.a) });
    const health = r.get("healthDamage");
    if (health.exists()) slots.health = .{ .percent = try (try health.at(0)).number(f32), .tags = try t.mask(try health.at(1)), .spawn_only = try (try health.at(2)).scalar(bool) };
    const clean = r.get("cleanse");
    if (clean.nonempty()) {
        const rules = if (clean.v == .object) &[_]Node{clean} else try clean.list();
        const table = try b.a.alloc(impact.Cleanse, rules.len);
        for (table, rules) |*item, rule| item.* = try cleanse(b, r, rule);
        slots.cleanses = table;
    }
    const push = r.get("push");
    if (push.exists()) {
        const mult = push.get("multipliers");
        const names = try mult.keys();
        const tags = try b.a.alloc(impact.Scale, names.len);
        const key = try push.value(Text, "tag", "");
        const tag = if (key.len == 0) 0 else try t.tag(key);
        for (names, tags) |n, *q| q.* = .{ .tag = try t.tag(n), .factor = try mult.read(f32, n) };
        slots.push = try push.record(b.a, impact.Push, .{ .tag = tag, .scales = tags });
    }
    const wind = r.get("wind");
    if (wind.exists()) {
        const additional = try r.items("windExtra");
        const rules = try b.a.alloc(impact.Wind, 1 + additional.len);
        for (rules, 0..) |*rule, i| {
            const q = if (i == 0) wind else additional[i - 1];
            rule.* = try q.record(b.a, impact.Wind, .{
                .tags = try t.mask(q.get("tags")),
                .moab = try q.flag("moabs"),
                .match = try t.mask(q.get("match")),
            });
        }
        slots.winds = rules;
    }
}
