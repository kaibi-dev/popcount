//! The private host's deterministic solo benchmark uses only the live
//! shop, upgrade offers and queried placement points. It never opens a pipe.
const common = @import("common.zig");
const Session = @import("private.zig").Session;
const Text = common.Text;
const Node = common.Node;
const out = common.out;

const Goal = struct { tower: Text, target: [3]u32 };
const goals = [_]Goal{
    .{ .tower = "DartMonkey", .target = .{ 0, 0, 0 } },
    .{ .tower = "NinjaMonkey", .target = .{ 1, 0, 0 } },
    .{ .tower = "", .target = .{ 0, 0, 0 } },
    .{ .tower = "NinjaMonkey", .target = .{ 3, 0, 1 } },
    .{ .tower = "Alchemist", .target = .{ 3, 0, 0 } },
    .{ .tower = "NinjaMonkey", .target = .{ 4, 0, 2 } },
    .{ .tower = "Alchemist", .target = .{ 4, 2, 0 } },
    .{ .tower = "WizardMonkey", .target = .{ 0, 2, 4 } },
    .{ .tower = "SniperMonkey", .target = .{ 4, 0, 2 } },
    .{ .tower = "WizardMonkey", .target = .{ 0, 2, 5 } },
    .{ .tower = "SniperMonkey", .target = .{ 5, 0, 2 } },
    .{ .tower = "DartMonkey", .target = .{ 0, 2, 5 } },
};

fn own(s: Node, name: Text) !?Node {
    var t: ?Node = null;
    for (try s.items("towers")) |u| if (u.get("tower").is(name) and common.equal(s.get("player"), u.get("owner"))) {
        t = u;
    };
    return t;
}
fn place(session: *Session, stock: Node, name: Text) !Node {
    const a = session.c.a;
    const grid = try common.grid(a);
    const points = try session.channel.call(session.c, .{ .op = "placements", .tower = name, .points = grid });
    const support = if (common.eq(name, "Alchemist")) try own(session.state, "NinjaMonkey") else null;
    const radius = try stock.read(f64, "range");
    var best: ?Node = null;
    var covered: usize = 0;
    var closest: f64 = 0;
    for (try points.items("points")) |p| {
        if (!try p.read(bool, "valid")) continue;
        const x = try p.read(f64, "x");
        const y = try p.read(f64, "y");
        var distance: f64 = 0;
        if (support) |target| {
            const dx = x - try target.read(f64, "x");
            const dy = y - try target.read(f64, "y");
            distance = dx * dx + dy * dy;
            if (best != null and distance > closest) continue;
        }
        var score: usize = 0;
        for (try session.snapshot.get("geometry").items("paths")) |lane| {
            for (try lane.items("points")) |q| {
                const dx = x - try (try q.at(0)).number(f64);
                const dy = y - try (try q.at(1)).number(f64);
                if (dx * dx + dy * dy <= radius * radius) score += 1;
            }
        }
        if (best == null or distance < closest or score > covered) {
            best = p;
            covered = score;
            closest = distance;
        }
    }
    const point = best orelse return error.NoPlacement;
    return out.node(a, .{ .op = "place", .tower = name, .x = point.get("x"), .y = point.get("y") });
}
pub fn choose(session: *Session) !Node {
    const s = session.state;
    const a = session.c.a;
    const shop = try session.channel.call(session.c, .{ .op = "shop" });
    const cash = try s.read(f64, "availableCash");
    const start = try out.node(a, .{ .op = "start" });
    for (goals) |goal| {
        const name = if (goal.tower.len == 0) session.meta.str("hero") catch continue else goal.tower;
        const t = try own(s, name) orelse {
            const entry = for (try shop.list()) |item| {
                if (item.get("tower").is(name) and try item.read(bool, "available")) break item;
            } else continue;
            const free = out.truth(entry.get("free"));
            if (!free and common.eq(name, "DartMonkey")) continue;
            if (!free and try entry.read(f64, "price") > cash) return start;
            return place(session, entry, name);
        };
        for (goal.target, 0..) |tier, path| {
            if (tier == 0 or try (try t.get("tiers").at(path)).number(u32) >= tier) continue;
            for (try t.items("upgrades")) |offer| {
                if (try offer.read(u32, "path") != path or try offer.read(bool, "blocked") or !try offer.read(bool, "unlocked")) continue;
                if (try offer.read(f64, "cost") > cash) return start;
                return out.node(a, .{ .op = "upgrade", .id = try t.read(u32, "id"), .path = path });
            }
        }
    }
    return start;
}
