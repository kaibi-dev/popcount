//! Normalize one numeric observer export using the same projectile,
//! upgrade and layer resolution as an installed GameModel. The input never
//! includes frame outcomes or an action trace.
const std = @import("std");
const src = @import("source.zig");
const out = @import("output.zig");
const resolve = @import("resolve.zig");
const Allocator = std.mem.Allocator;
const Text = out.Text;
const Node = out.Node;

fn routing(a: Allocator, runtime: Node) !Node {
    var paths = out.object();
    for (try runtime.items("paths")) |path| {
        const id = try path.str("pathId");
        if (paths.has(id)) return error.DuplicatePath;
        try out.put(a, &paths, id, path);
    }
    var ordered = out.array(a);
    for (try runtime.items("order")) |key| {
        const path = try paths.need(try key.string());
        if (try path.flag("entrance") or try path.flag("exit") or !try path.flag("isActive") or
            !(path.get("samples").nonempty() or path.get("rebuild").nonempty())) return error.UnsupportedPath;
        try out.add(a, &ordered, path);
    }
    if (!ordered.nonempty()) return error.MissingPathOrder;
    const splitter = runtime.get("splitter");
    const kind: Text = if (splitter.is("AlternateBloonsSplitterModel")) "AlternateBloons" else if (splitter.is("AlternateRoundSplitterModel")) "AlternateRound" else return error.UnsupportedSplitter;
    return out.node(a, .{
        .type = kind,
        .paths = ordered,
        .roundsPerPath = runtime.get("roundsPerPath"),
        .currentRoundOffset = runtime.get("currentRoundOffset"),
        .doesNotLoop = runtime.get("doesNotLoop"),
    });
}

fn resolveTowers(a: Allocator, s: Node, runtime: Node, result: *Node) !void {
    var selected = out.object();
    if (s.get("placements").exists()) for (try s.get("placements").keys()) |key| {
        try out.put(a, &selected, key, true);
    };
    for (try s.get("state").items("towers")) |q| try out.put(a, &selected, try q.str("tower"), true);
    var towers = out.object();
    var prices = out.object();
    var edges = out.object();
    for (try runtime.items("towers")) |raw| {
        if (!selected.has(try raw.str("BaseId"))) continue;
        const id = try raw.str("name");
        if (prices.has(id)) return error.DuplicateTower;
        try out.put(a, &prices, id, raw.get("cost"));
        const t = resolve.profile(a, raw) catch |e| {
            if (resolve.unsupported(e)) continue;
            std.log.err("Cannot resolve {s}: {s}", .{ id, @errorName(e) });
            return e;
        };
        try out.put(a, &towers, id, t);
        try out.put(a, &edges, id, raw.get("upgrades"));
    }
    try @import("compiler.zig").link(a, &towers, edges);
    var paid = out.object();
    for (try s.items("shop")) |item| {
        if (try item.read(u32, "free") == 0) continue;
        const id = try item.str("model");
        if (!towers.has(id)) continue;
        if (!s.get("meta").get("difficulty").is("Medium")) return error.MissingPaidPrice;
        try out.put(a, &paid, try item.str("tower"), try prices.need(id));
    }
    var excluded: std.ArrayList(Text) = .empty;
    for (try selected.keys()) |id| if (!towers.has(id)) {
        try excluded.append(a, id);
    };
    std.mem.sortUnstable(Text, excluded.items, {}, @import("../ingest/digest.zig").less);
    try out.extend(a, result, .{
        .towers = towers,
        .paidPrices = paid,
        .excludedTowers = excluded.items,
    });
}

pub fn profile(a: Allocator, s: Node, r: Node, settings: Node) !Node {
    const meta = s.get("meta");
    const state = s.get("state");
    const start = try state.read(u32, "startRound");
    const end = try state.read(u32, "endRound");
    const current = try state.read(u32, "round");
    if (try r.read(u32, "schema") != 1 or !meta.get("patch").is(src.build) or !r.get("version").is(src.version) or
        try r.read(u32, "endRound") != end or try r.read(u32, "startRound") > current) return error.IncompatibleObserver;
    for ([_]Text{ "map", "mode", "difficulty" }) |key| if (!r.get(key).is(try meta.str(key))) return error.MismatchedBinding;
    if (!(r.has("errors") and (try r.items("errors")).len == 0)) return error.IncompleteObserver;
    for (try settings.keys()) |key| {
        if (!src.eq(key, "round_cash_factor") and !src.eq(key, "ready") and !src.eq(key, "prep")) return error.UnknownObserverSetting;
    }
    const bonus = r.get("roundBonus");
    const factor: f64 = if (settings.get("round_cash_factor").exists())
        try settings.read(f64, "round_cash_factor")
    else if (!r.has("roundBonus") or !r.has("doubleCash"))
        return error.MissingRoundCashFactor
    else if (try r.flag("doubleCash")) 2 else 1;
    if (factor < 0 or factor > 1e9) return error.InvalidRoundCashFactor;
    var rounds = out.array(a);
    var cash = out.object();
    var income = out.object();
    for (try s.items("rounds")) |q| {
        const n = try q.read(u32, "round");
        if (n > end) continue;
        if (n < 1) return error.InvalidRound;
        const key = try std.fmt.allocPrint(a, "{d}", .{n});
        const award = if (bonus.exists()) try (try bonus.at(n - 1)).number(f64) else 100 + @as(f64, @floatFromInt(n));
        const amount = award * factor;
        if (amount < 0 or !std.math.isFinite(amount)) return error.InvalidRoundCash;
        if (@trunc(amount) == amount and amount < 0x1p63) {
            try out.put(a, &cash, key, @as(i64, @intFromFloat(amount)));
        } else try out.put(a, &cash, key, amount);
        try out.put(a, &income, key, try r.get("income").at(n - 1));
        try out.add(a, &rounds, q);
    }
    if (!rounds.nonempty()) return error.MissingRoundPreview;
    var prep = settings.get("prep");
    if (!prep.exists() and current == start) prep = r.get("prep");
    if (prep.exists() and current != start) return error.MidgamePrep;
    const ready = settings.get("ready");
    var result = try out.node(a, .{
        .schema = 1,
        .patch = src.build,
        .version = src.version,
        .routing = try routing(a, r),
        .binding = [_]Text{ try s.str("geometryHash"), try meta.str("difficulty"), try meta.str("mode") },
        .sellMultiplier = try r.read(f64, "sellMultiplier") * try r.read(f64, "sellValueMultiplier"),
        .readyIn = if (ready.exists()) ready else out.object(),
        .bloons = try @import("bloons.zig").capture(a, r, rounds),
        .preGamePrep = prep,
        .seed = r.get("seed"),
        .roundCash = cash,
        .popIncome = income,
    });
    try resolveTowers(a, s, r, &result);
    return result;
}
