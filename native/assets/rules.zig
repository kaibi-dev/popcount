//! UI.LoadGameEnumerator passes difficulty and mode to GameModel.CreateModded
//! in order. The companion can also send a repeated difficulty string.
const std = @import("std");
const src = @import("source.zig");
const data = @import("data.zig");
const out = @import("output.zig");
const graph = @import("graph.zig");
const eq = src.eq;
const Text = src.Text;
const Node = out.Node;
const Allocator = std.mem.Allocator;

pub fn shopPrice(value: f32) i32 {
    return @intFromFloat(@max(0, @import("../catalog/model.zig").roundEven(value / 5) * 5));
}

pub fn valid(d: Text, mode: Text) bool {
    const options: []const Text = if (eq(d, "Easy")) &.{ "PrimaryOnly", "Deflation" } else if (eq(d, "Medium")) &.{ "MilitaryOnly", "Reverse", "Apopalypse" } else if (eq(d, "Hard")) &.{ "MagicOnly", "DoubleMoabHealth", "HalfCash", "AlternateBloonsRounds", "Impoppable", "Clicks" } else return false;
    if (eq(mode, "Standard") or eq(d, mode)) return true;
    for (options) |v| if (eq(mode, v)) return true;
    return false;
}

const Scale = struct {
    multiplier: f32,
    addition: f32,
    fn read(r: Node) !Scale {
        return .{ .multiplier = try r.read(f32, "multiplier"), .addition = try r.read(f32, "addition") };
    }
    fn apply(s: Scale, value: f32) f32 {
        return value * s.multiplier + s.addition;
    }
};
const Health = struct { tag: Text, multiplier: f32 };

pub const Rules = struct {
    difficulty: Text,
    mode: Text,
    first: u32 = 1,
    last: u32 = 0,
    cash: f32 = 0,
    lives: f32 = 0,
    max_lives: f32 = 5000,
    sell: f32 = 0,
    income: f32 = 1,
    round_set: Text = "DefaultRoundSet",
    reverse: bool = false,
    sabotage: f32 = 0,
    prices: std.ArrayList(f32) = .empty,
    speeds: std.ArrayList(Scale) = .empty,
    bonuses: std.ArrayList(Scale) = .empty,
    health: std.ArrayList(Health) = .empty,
    banned: std.ArrayList(Text) = .empty,
    banned_sets: std.ArrayList(i32) = .empty,
    overrides: Node,

    pub fn resolve(a: Allocator, g: *const data.Game, difficulty: Text, mode: Text) !Rules {
        if (!valid(difficulty, mode)) return error.UnsupportedMode;
        var rules = Rules{ .difficulty = difficulty, .mode = mode, .overrides = out.array(a) };
        for ([_]Text{ difficulty, mode }) |name| {
            if (eq(name, "Standard")) continue;
            for (g.mods.get(name) orelse return error.MissingMode) |modifier| try rules.apply(a, modifier);
        }
        if (rules.first == 0 or rules.first > rules.last or rules.cash <= 0 or rules.lives <= 0) return error.IncompleteMode;
        return rules;
    }

    pub fn startingCash(r: *Rules, base: f32, addition: f32, multiplier: f32) void {
        if (base > 0) r.cash = base;
        r.cash += addition;
        if (multiplier > 0) r.cash *= multiplier;
    }

    fn apply(r: *Rules, a: Allocator, modifier: data.Mutation) !void {
        const k = modifier.kind;
        const d = modifier.data;
        if (eq(k, "StartingCashModModel")) {
            r.startingCash(try d.read(f32, "changeBase"), try d.read(f32, "addition"), try d.read(f32, "multiplier"));
        } else if (eq(k, "StartingHealthModModel")) {
            r.lives = (try Scale.read(d)).apply(r.lives);
        } else if (eq(k, "MaxHealthModModel")) {
            r.max_lives = try d.read(f32, "set");
            r.lives = @min(r.max_lives, r.lives);
        } else if (eq(k, "SellMultiplierModModel")) {
            r.sell = (try Scale.read(d)).apply(r.sell);
        } else if (eq(k, "StartingRoundModModel")) {
            r.first = try d.read(u32, "round");
        } else if (eq(k, "EndRoundModModel")) {
            r.last = try d.read(u32, "round");
        } else if (eq(k, "GlobalSpeedModModel")) {
            try r.speeds.append(a, try Scale.read(d));
        } else if (eq(k, "GlobalCostModModel")) {
            try r.prices.append(a, try d.read(f32, "multiplier"));
        } else if (eq(k, "BonusCashPerRoundModModel")) {
            try r.bonuses.append(a, .{ .multiplier = try d.read(f32, "roundMultiple"), .addition = try d.read(f32, "baseCash") });
        } else if (eq(k, "ModifyAllCashModModel")) {
            r.income *= try d.read(f32, "multiplier");
        } else if (eq(k, "BloonHealthModel")) {
            try r.health.append(a, .{ .tag = try d.str("bloonTag"), .multiplier = try d.read(f32, "healthMod") });
        } else if (eq(k, "SetHealthForBloonModModel")) {
            if (d.get("gameMode").nonempty() and !d.get("gameMode").is(r.mode)) return;
            for (try r.overrides.list()) |v| {
                if (v.get("bloonId").is(try d.str("bloonId")) and try v.read(u32, "round") == try d.read(u32, "round")) return;
            }
            try out.add(a, &r.overrides, d);
        } else if (eq(k, "RoundSetModModel")) {
            r.round_set = try d.str("roundsetName");
        } else if (eq(k, "LockTowerSetModModel")) {
            try r.banned_sets.append(a, try d.read(i32, "towerSetToLock"));
        } else if (eq(k, "LockTowerModModel")) {
            try r.banned.append(a, try d.str("towerToLock"));
        } else if (eq(k, "ReverseModel")) {
            r.reverse = true;
        } else {
            for ([_]Text{ "ChimpsModModel", "DisableSellTowerModModel", "DisableContinueModModel", "DisableMonkeyKnowledgeModModel", "RemoveManaShieldModModel", "ImpoppableModel", "DeflationModel", "MonkeyMoneyModModel" }) |known| if (eq(k, known)) return;
            return error.UnknownSoloModifier;
        }
    }

    pub fn allowed(r: *const Rules, name: Text, category: i32) bool {
        for (r.banned.items) |key| if (eq(key, name)) return false;
        for (r.banned_sets.items) |mask| if (mask == category) return false;
        return true;
    }

    // The difficulty deltas each refer to the base price. Upgrade deltas
    // are truncated separately before the purchase rounds to a multiple of 5.
    pub fn towerCost(r: *const Rules, base: f32) f32 {
        var price = base;
        for (r.prices.items) |scale| price += (scale - 1) * base;
        return price;
    }
    pub fn upgradeCost(r: *const Rules, base: i32) i32 {
        var price = base;
        for (r.prices.items) |scale| price += @intFromFloat((scale - 1) * @as(f32, @floatFromInt(base)));
        return price;
    }
    pub fn speed(r: *const Rules, base: f32) f32 {
        var result = base;
        for (r.speeds.items) |s| result = s.apply(result);
        return result;
    }
    pub fn maxHp(r: *const Rules, b: graph.Record, tags: []const graph.Value) !i32 {
        var hp = try b.int("maxHealth");
        if (try b.flag("isFixedMaxHealth")) return hp;
        for (r.health.items) |mod| for (tags) |tag| if (tag.is(mod.tag)) {
            hp = @intFromFloat(@as(f32, @floatFromInt(hp)) * mod.multiplier);
            break;
        };
        if (r.sabotage > 0) {
            var it = try b.children("mods");
            while (try it.next()) |edge| if (edge.value("mod").is("BigBloonSabotage")) {
                hp = @max(1, hp - @as(i32, @intFromFloat(@as(f32, @floatFromInt(hp)) * r.sabotage)));
                break;
            };
        }
        return hp;
    }
    pub fn reward(r: *const Rules, n: u32) f32 {
        var sum: f32 = 0;
        for (r.bonuses.items) |amount| sum += amount.apply(@floatFromInt(n));
        return r.income * sum;
    }
};

pub const Waves = struct {
    rounds: Node,
    cash: Node,
    income: Node,
    freeplay: Node = .{},

    pub const Group = struct { bloon: Text, count: u32, start: f32, end: f32 };

    // ReverseModel.Mutate (27219645, 1490380) mirrors each interval
    // about the round's last end frame, preserving group order for ties.
    fn reverseGroups(groups: []Group) void {
        var last: f32 = 0;
        for (groups) |g| last = @max(last, g.end);
        for (groups) |*g| {
            const start = g.start;
            g.start = last - g.end;
            g.end = last - start;
        }
    }

    fn program(a: Allocator, graph_data: *const graph.Graph, first: usize) !Node {
        var entries = out.array(a);
        var groups = try graph_data.root().children("freeplayGroups");
        while (try groups.next()) |entry| {
            const group = try entry.require("group");
            var row = try out.fields(a, group, &.{ "bloon", "start", "end", "count" });
            try out.extend(a, &row, .{ .bounds = try entry.values("bounds"), .score = entry.value("score") });
            try out.add(a, &entries, row);
        }
        return out.node(a, .{ .first = first, .entries = entries });
    }

    // SimulationTestUtilities.CreateSimulation (beda70) installs the default
    // manager even in Apopalypse. Only the UI starts with generated rounds.
    // CheckRoundManager (12b1ec0) switches after GetMaxRound (12a48c0).
    // OnRoundEmissionEnd (bf4fc0) can start later waves while bloons
    // from the victory round remain. Keep the authored tail available.
    const Preview = struct { authored: usize, last: usize };
    fn preview(mode: Text, probe: bool, count: usize, last: u32) Preview {
        if (!eq(mode, "Apopalypse")) return .{ .authored = count, .last = last };
        if (!probe) return .{ .authored = 0, .last = last };
        return .{ .authored = count, .last = @max(last, count) };
    }

    pub fn load(a: Allocator, base: *const graph.Graph, g: *const data.Game, r: *const Rules, probe: bool) !Waves {
        const set = g.rounds.get(r.round_set) orelse return error.UnknownRoundSet;
        var w = Waves{ .rounds = out.array(a), .cash = out.object(), .income = out.object() };
        const span = preview(r.mode, probe, set.rows.len, r.last);
        if (span.last > span.authored) w.freeplay = try program(a, base, span.authored + 1);
        for (r.first..span.last + 1) |i| {
            const n: u32 = @intCast(i);
            const rows = if (i <= span.authored) try set.rows[i - 1].items("bloonGroups") else &.{};
            const groups = try a.alloc(Group, rows.len);
            for (rows, groups) |q, *group| {
                const start = try q.read(f32, "start");
                const duration = try q.read(f32, "duration");
                if (duration < 0) return error.InvalidGroupDuration;
                group.* = .{
                    .bloon = try q.str("bloon"),
                    .count = try q.read(u32, "count"),
                    .start = set.scale * start * 60,
                    .end = set.scale * (start + duration) * 60,
                };
            }
            if (r.reverse) reverseGroups(groups);
            const key = try std.fmt.allocPrint(a, "{d}", .{n});
            try out.add(a, &w.rounds, .{ .round = n, .groups = groups });
            try out.put(a, &w.income, key, try set.income(n) * r.income);
            try out.put(a, &w.cash, key, r.reward(n));
        }
        return w;
    }
};

test "Apopalypse probes keep the authored tail for overlapping emissions" {
    const Preview = Waves.Preview;
    try std.testing.expectEqual(Preview{ .authored = 140, .last = 140 }, Waves.preview("Apopalypse", true, 140, 63));
    try std.testing.expectEqual(Preview{ .authored = 140, .last = 145 }, Waves.preview("Apopalypse", true, 140, 145));
    try std.testing.expectEqual(Preview{ .authored = 0, .last = 63 }, Waves.preview("Apopalypse", false, 140, 63));
    try std.testing.expectEqual(Preview{ .authored = 140, .last = 63 }, Waves.preview("Standard", true, 140, 63));
}

test "Reverse mirrors authored frame intervals without changing emission order" {
    var groups = [_]Waves.Group{
        .{ .bloon = "ZebraRegrow", .count = 150, .start = 0, .end = 1200 },
        .{ .bloon = "Moab", .count = 5, .start = 114.999596, .end = 956.9996 },
        .{ .bloon = "Red", .count = 1, .start = 114.999596, .end = 956.9996 },
    };
    Waves.reverseGroups(&groups);
    try std.testing.expectEqual(@as(f32, 0), groups[0].start);
    try std.testing.expectEqual(@as(f32, 1200), groups[0].end);
    try std.testing.expectEqualStrings("Moab", groups[1].bloon);
    try std.testing.expectEqual(@as(f32, 243.00043), groups[1].start);
    try std.testing.expectEqual(@as(f32, 1085.0004), groups[1].end);
    try std.testing.expectEqual(groups[1].start, groups[2].start);
}
