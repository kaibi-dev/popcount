//! Sparse action mask and contiguous f32 observations at round boundaries.
//! Model inputs reference tower slots. Only the separate execution table has live IDs.
const std = @import("std");
const sim = @import("../sim/match.zig");
const model = @import("../catalog/model.zig");
const graph = @import("../catalog/catalog.zig");
const none = model.none;

pub const Global = extern struct {
    round: f32,
    end: f32,
    cash: f32,
    lives: f32,
    shield: f32,
    tick: f32,
    phase: f32,
    active: f32,
    covered: f32,
};

pub const Tower = extern struct {
    shop: f32,
    profile: f32,
    top: f32,
    middle: f32,
    bottom: f32,
    x: f32,
    y: f32,
    target: f32,
    range: f32,
    camo: f32,
    worth: f32,
    sale: f32,
    damage: f32,
    pops: f32,
    earned: f32,
    bank: f32,
    upgrade_top: f32,
    upgrade_middle: f32,
    upgrade_bottom: f32,
    hero_level: f32,
    hero_xp: f32,
    hero_required: f32,
    hero_price: f32,
};

pub const Group = extern struct {
    layer: f32,
    count: f32,
    start: f32,
    end: f32,
    hp: f32,
    speed: f32,
    leak: f32,
    camo: f32,
    moab: f32,
    lead: f32,
    regrow: f32,
};

pub const Shop = extern struct {
    profile: f32,
    price: f32,
    available: f32,
    free: f32,
    remaining: f32,
    range: f32,
    camo: f32,
    radius: f32,
};

pub const Choice = extern struct {
    op: f32,
    slot: f32 = -1,
    shop: f32 = -1,
    path: f32 = -1,
    previous: f32 = 0,
    x: f32 = 0,
    y: f32 = 0,
    cost: f32 = 0,
    coverage: f32 = 0,
};

pub const Candidate = struct { action: sim.Action, choice: Choice };

pub fn num(value: anytype) f32 {
    return switch (@typeInfo(@TypeOf(value))) {
        .bool => @floatFromInt(@intFromBool(value)),
        .@"enum" => @floatFromInt(@backingInt(value)),
        .float => @floatCast(value),
        else => @floatFromInt(value),
    };
}

pub const View = extern struct {
    global: Global,
    towers: [*]const Tower,
    groups: [*]const Group,
    shop: [*]const Shop,
    choices: [*]const Choice,
    actions: [*]const sim.Action,
    tower_count: u32,
    group_count: u32,
    shop_count: u32,
    count: u32 = 0,
    build_count: u32 = 0,
    greedy: u32 = none,

    // Views borrow Match.output until the next observation, decision or reset.
    pub fn read(m: *sim.Match) !View {
        _ = m.output.reset(.retain_capacity);
        return prepare(m, false, &.{});
    }

    // Caller owns m.output for this read. The tactical interface reserves
    // its tail in the same arrays to avoid a second copy of the build mask.
    pub fn prepare(m: *sim.Match, tactical: bool, extra: []const Candidate) !View {
        const a = m.output.allocator();
        const d = m.data();
        const covered = m.phase == .playing and m.number - d.start < d.rounds.len;
        const decide = covered and (tactical or !m.active);
        const site_prices = m.has_discounts or d.maps.buffed;
        const preview = if (covered) d.rounds[m.number - d.start].groups else &.{};
        const groups = try a.alloc(Group, preview.len);
        for (groups, preview) |*row, g| {
            const b = &d.setup.layers[g.layer];
            row.* = .{
                .layer = num(g.layer),
                .count = num(g.count),
                .start = g.offset + g.start,
                .end = g.offset + g.end,
                .hp = num(if (g.hp == 0) b.hp else g.hp),
                .speed = b.speed,
                .leak = b.leak,
                .camo = num(b.camo),
                .moab = num(b.moab),
                .lead = num(b.lead),
                .regrow = num(b.grow_frames > 0),
            };
        }
        const towers = try a.alloc(Tower, m.towers.items.len);
        const shop = try a.alloc(Shop, d.shop.len);
        const base_capacity = if (decide) 1 + 6 * towers.len + extra.len else 0;
        var capacity = base_capacity;
        for (shop, d.shop, m.stock, m.catalog.grid, 0..) |*row, *s, stock, grid, i| {
            const p = &d.profiles[s.base];
            const available = s.available and stock.remaining != 0 and towers.len < graph.max_towers;
            row.* = .{ .profile = num(s.base), .price = m.price(@intCast(i), .{}), .available = num(available), .free = num(stock.free), .remaining = if (stock.remaining) |r| num(r) else -1, .range = p.range, .camo = num(p.camo), .radius = s.shape.radius };
            if (decide and available and (site_prices or row.price <= m.cash)) capacity += grid.len;
        }
        const actions = try a.alloc(sim.Action, capacity);
        const choices = try a.alloc(Choice, capacity);
        var out = View{
            .global = .{ .round = num(m.number), .end = num(d.end), .cash = num(m.cash), .lives = num(m.lives), .shield = num(m.shield), .tick = num(m.tick), .phase = num(m.phase), .active = num(m.active), .covered = num(covered) },
            .towers = towers.ptr,
            .groups = groups.ptr,
            .shop = shop.ptr,
            .tower_count = @intCast(towers.len),
            .group_count = @intCast(groups.len),
            .shop_count = @intCast(shop.len),
            .actions = actions.ptr,
            .choices = choices.ptr,
        };
        for (m.towers.items, towers, 0..) |*t, *row, slot| {
            const p = m.profile(t);
            const level = @import("../towers/heroes/hero.zig").price(m, t);
            if (level) |cost| if (decide and cost <= m.cash) {
                actions[out.count] = .{ .op = @backingInt(sim.Op.level), .id = t.id };
                choices[out.count] = .{ .op = num(sim.Op.level), .slot = num(slot), .shop = num(t.shop), .cost = cost };
                out.count += 1;
            };
            var costs: [3]f32 = @splat(-1);
            for (p.upgrades) |u| {
                const q = m.upgradeOffer(t, u.path) orelse continue;
                costs[q.path] = q.cost;
                if (!decide or q.cost > m.cash) continue;
                actions[out.count] = .{ .op = @backingInt(sim.Op.upgrade), .id = t.id, .path = q.path };
                choices[out.count] = .{ .op = num(sim.Op.upgrade), .slot = num(slot), .shop = num(t.shop), .path = num(q.path), .cost = q.cost };
                out.count += 1;
            }
            row.* = .{ .shop = num(t.shop), .profile = num(t.profile), .top = num(t.tiers[0]), .middle = num(t.tiers[1]), .bottom = num(t.tiers[2]), .x = t.pos.x, .y = t.pos.y, .target = if (t.mode) |v| num(v) else -1, .range = m.effectiveRange(t), .camo = num(m.canTargetCamo(t)), .worth = t.worth, .sale = if (@import("../boss/towers.zig").canSell(m, t)) t.sale(d.sell) else -1, .damage = num(t.damage), .pops = num(t.pops), .earned = num(t.earned), .bank = t.bank, .upgrade_top = costs[0], .upgrade_middle = costs[1], .upgrade_bottom = costs[2], .hero_level = if (p.hero) |h| num(h.level) else -1, .hero_xp = if (p.hero != null) t.experience else -1, .hero_required = if (p.hero) |h| num(h.next) else -1, .hero_price = level orelse -1 };
        }
        if (!decide) return out;
        const upgrade = out.count > 0;
        var best: f32 = -1;
        if (!m.active) out.greedy = 0;
        const dynamic = m.dynamicTerrain();
        const footprints = if (dynamic or capacity == base_capacity) null else try m.gridFootprints(a);
        for (shop, m.catalog.grid, 0..) |item, grid, i| {
            if (item.available == 0 or (!site_prices and item.price > m.cash)) continue;
            const id: u32 = @intCast(i);
            sites: for (grid) |site| {
                if (dynamic) {
                    if (m.location(id, site.pos, -1) == null) continue;
                } else {
                    if (!site.valid) continue;
                    if (footprints) |obstacles| {
                        const shape = d.shop[i].shape;
                        for (obstacles) |other| if (shape.overlaps(site.pos, other.shape, other.pos)) continue :sites;
                    } else if (m.occupied(id, site.pos, -1)) continue;
                }
                const cost = if (site_prices) m.price(id, site.pos) else item.price;
                if (cost > m.cash) continue;
                actions[out.count] = .{ .op = @backingInt(sim.Op.place), .shop = id, .pos = site.pos, .points = 1 };
                choices[out.count] = .{ .op = num(sim.Op.place), .shop = num(i), .x = site.pos.x, .y = site.pos.y, .cost = cost, .coverage = site.coverage };
                if (!m.active and !upgrade) {
                    const score = site.coverage / @max(1, cost);
                    if (score > best) {
                        best = score;
                        out.greedy = out.count;
                    }
                }
                out.count += 1;
            }
        }
        if (!m.active) {
            actions[out.count] = .{ .op = @backingInt(sim.Op.start) };
            choices[out.count] = .{ .op = num(sim.Op.start) };
            out.count += 1;
        }
        out.build_count = out.count;
        for (m.towers.items, towers, 0..) |*t, row, slot| {
            const modes = t.modesFor(m.profile(t));
            if (!t.lifted and modes.len > 1 and t.mode != null and std.mem.findScalar(model.Target, modes, t.mode.?) != null) {
                for (0..2) |back| {
                    actions[out.count] = .{ .op = @backingInt(sim.Op.target), .id = t.id, .previous = @intCast(back) };
                    choices[out.count] = .{ .op = num(sim.Op.target), .shop = row.shop, .slot = num(slot), .previous = num(back) };
                    out.count += 1;
                }
            }
            if (row.sale >= 0) {
                actions[out.count] = .{ .op = @backingInt(sim.Op.sell), .id = t.id };
                choices[out.count] = .{ .op = num(sim.Op.sell), .shop = row.shop, .slot = num(slot), .cost = -row.sale };
                out.count += 1;
            }
        }
        for (extra) |q| {
            actions[out.count] = q.action;
            choices[out.count] = q.choice;
            out.count += 1;
        }
        return out;
    }

    pub fn step(v: View, m: *sim.Match, index: u32) !View {
        if (index >= v.count) return error.InvalidChoice;
        try m.apply(v.actions[index]);
        if (m.active) {
            try m.advance(model.max_frames, true);
            if (m.active) return error.RoundLimit;
        }
        return read(m);
    }
};

// A batch owns every lane. The round API still advances to the next
// boundary automatically. A tactical batch takes explicit per-lane ticks.
pub const Batch = struct {
    matches: []*sim.Match,
    views: []View,
    tactical: ?[]LiveView,
    config: Config,
    errors: []?anyerror,
    workers: ?*Workers = null,
    storage: std.heap.ArenaAllocator,
    const Config = @import("candidates.zig").Config;
    const LiveView = @import("../offline/tactical.zig").View;
    const heap = std.heap.page_allocator;

    pub fn create(c: *graph.Catalog, seeds: []const i32) !*Batch {
        return init(c, seeds, null);
    }

    pub fn init(c: *graph.Catalog, seeds: []const i32, options: ?Config) !*Batch {
        if (seeds.len == 0 or seeds.len > 4096) return error.InvalidBatchSize;
        const b = try heap.create(Batch);
        errdefer heap.destroy(b);
        var storage = std.heap.ArenaAllocator.init(heap);
        errdefer storage.deinit();
        const a = storage.allocator();
        var config = options orelse Config{};
        try config.validate();
        config.anchors = try a.dupe(@import("../core/track.zig").Vec, config.anchors);
        config.investments = try a.dupe(u32, config.investments);
        const matches = try a.alloc(*sim.Match, seeds.len);
        const views = try a.alloc(View, seeds.len);
        const errors = try a.alloc(?anyerror, seeds.len);
        const tactical = if (options != null) try a.alloc(LiveView, seeds.len) else null;
        b.* = .{ .matches = matches, .views = views, .errors = errors, .storage = storage, .tactical = tactical, .config = config };
        var initialized: usize = 0;
        errdefer for (matches[0..initialized]) |m| m.destroy();
        for (matches, seeds, 0..) |*lane, seed, i| {
            lane.* = try sim.Match.create(c, seed);
            initialized += 1;
            try b.observe(i);
        }
        return b;
    }
    fn observe(b: *Batch, i: usize) !void {
        const m = b.matches[i];
        if (b.tactical) |views| {
            views[i] = try LiveView.read(m, b.config);
            b.views[i] = views[i].core;
        } else b.views[i] = try View.read(m);
        b.errors[i] = null;
    }

    pub fn jobs(b: *const Batch) usize {
        return if (b.workers) |pool| pool.count + 1 else 1;
    }

    pub fn setJobs(b: *Batch, requested: u32) !void {
        if (requested == 0 or requested > Workers.max_jobs) return error.InvalidConcurrency;
        const limit = @min(requested, b.matches.len);
        if (limit == b.jobs()) return;
        // Change ownership only after every requested worker is running.
        const pool = if (limit > 1) try Workers.create(limit - 1) else null;
        if (b.workers) |old| old.destroy();
        b.workers = pool;
    }

    pub fn destroy(b: *Batch) void {
        if (b.workers) |pool| pool.destroy();
        for (b.matches) |m| m.destroy();
        b.storage.deinit();
        heap.destroy(b);
    }

    pub fn reset(b: *Batch, i: usize, seed: i32) !void {
        if (i >= b.matches.len) return error.InvalidLane;
        errdefer b.errors[i] = error.InvalidLane;
        try b.matches[i].reset(seed);
        try b.observe(i);
    }

    pub fn step(b: *Batch, indices: []const u32) !void {
        if (b.tactical != null) return error.TicksRequired;
        try b.dispatch(indices, null, true);
    }

    pub fn stepTimed(b: *Batch, indices: []const u32, ticks: []const u32, until_idle: bool) !void {
        if (b.tactical == null) return error.TacticalBatchRequired;
        if (ticks.len != b.matches.len) return error.InvalidBatchSize;
        try b.dispatch(indices, ticks, until_idle);
    }

    pub fn stepActions(b: *Batch, actions: []const sim.Action, ticks: []const u32, until_idle: bool) !void {
        if (b.tactical == null) return error.TacticalBatchRequired;
        if (actions.len != b.matches.len or ticks.len != b.matches.len) return error.InvalidBatchSize;
        const op_count = @typeInfo(sim.Op).@"enum".field_names.len;
        var active: usize = 0;
        for (actions, ticks, b.errors, 0..) |act, n, err, i| {
            if (err != null) return error.ResetRequired;
            if (act.op != none and act.op >= op_count) return error.InvalidChoice;
            if (n > model.max_frames or n > 0x7fffffff - b.matches[i].tick) return error.ClockLimit;
            active += @intFromBool(act.op != none or n != 0);
        }
        if (active == 0) return;
        var work = Work{ .batch = b, .actions = actions, .ticks = ticks, .until_idle = until_idle };
        if (active > 1 and b.workers != null) {
            b.workers.?.dispatch(&work, active);
        } else {
            for (0..actions.len) |i| work.lane(i);
        }
        for (b.errors) |failure| if (failure) |err| return err;
    }

    fn dispatch(b: *Batch, indices: []const u32, ticks: ?[]const u32, until_idle: bool) !void {
        if (indices.len != b.matches.len) return error.InvalidBatchSize;
        var active: usize = 0;
        for (indices, b.views, b.errors, 0..) |index, *v, err, i| {
            if (err != null) return error.ResetRequired;
            if (index != none and index >= v.count) return error.InvalidChoice;
            const n = if (ticks) |ns| ns[i] else 0;
            if (n > model.max_frames or n > 0x7fffffff - b.matches[i].tick) return error.ClockLimit;
            active += @intFromBool(index != none or n != 0);
        }
        if (active == 0) return;
        var work = Work{ .batch = b, .indices = indices, .ticks = ticks, .until_idle = until_idle };
        if (active > 1 and b.workers != null) {
            b.workers.?.dispatch(&work, active);
        } else {
            for (0..indices.len) |i| work.lane(i);
        }
        // A lane can fail after accepting valid input. Other matches remain
        // usable, and the first failure is reported in stable lane order.
        for (b.errors) |failure| if (failure) |err| return err;
    }

    const Work = struct {
        batch: *Batch,
        indices: ?[]const u32 = null,
        actions: ?[]const sim.Action = null,
        ticks: ?[]const u32 = null,
        until_idle: bool = true,
        // Keep claims off the cache line shared by every reader of Work.
        next: std.atomic.Value(usize) align(64) = .init(0),

        fn lane(w: *Work, i: usize) void {
            const n = if (w.ticks) |ns| ns[i] else 0;
            if (w.actions) |acts| {
                const act = acts[i];
                if (act.op == none and n == 0) return;
                w.advanceAction(i, act, n) catch |err| {
                    w.batch.errors[i] = err;
                };
                return;
            }
            const index = w.indices.?[i];
            if (index == none and n == 0) return;
            w.advance(i, index, n) catch |err| {
                w.batch.errors[i] = err;
            };
        }

        fn advanceAction(w: *Work, i: usize, act: sim.Action, n: u32) !void {
            const b = w.batch;
            const m = b.matches[i];
            if (act.op != none) try m.apply(act);
            if (n != 0) try m.advance(n, w.until_idle);
            try b.observe(i);
        }

        fn advance(w: *Work, i: usize, index: u32, n: u32) !void {
            const b = w.batch;
            const m = b.matches[i];
            if (w.ticks == null) {
                b.views[i] = try b.views[i].step(m, index);
                return;
            }
            if (index != none) try m.apply(b.views[i].actions[index]);
            if (n != 0) try m.advance(n, w.until_idle);
            try b.observe(i);
        }

        pub fn run(w: *Work) void {
            const count = w.batch.matches.len;
            while (true) {
                const i = w.next.fetchAdd(1, .monotonic);
                if (i >= count) return;
                w.lane(i);
            }
        }
    };

    const Workers = @import("../offline/lanes.zig").Pool(Work);
};
