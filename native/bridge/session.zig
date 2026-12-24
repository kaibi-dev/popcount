//! Stateful live playable simulation session for the browser viewer.
//! Supports continuous placement, all 24 engine operations, mid-wave actions,
//! live telemetry (aircraft, sentries, pickups, bloon status), undo, and trace export.
const std = @import("std");
const common = @import("common.zig");
const replay = @import("replay.zig");
const Text = common.Text;
const Node = common.Node;
const out = common.out;
const Allocator = std.mem.Allocator;
const sim = @import("../sim/match.zig");
const graph = @import("../catalog/catalog.zig");
const model = @import("../catalog/model.zig");
const track = @import("../core/track.zig");
const observe = @import("../replay/observe.zig");
const Decision = @import("../actions/command.zig").Decision;
const Trace = @import("../offline/rollout.zig").Trace;
const handler = @import("../towers/handler.zig");
const activate = @import("../towers/abilities/activate.zig");
const power_inv = @import("../powers/power_inventory.zig");
const Phoenix = @import("../towers/subtower.zig").Phoenix;
const Vec = track.Vec;
const heap = std.heap.smp_allocator;

const Entry = struct {
    tick: u32,
    json: []u8,
};

fn coord(v: f32) f64 {
    return @round(@as(f64, v) * 1000.0) / 1000.0;
}

fn containsCI(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0 or needle.len > haystack.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i..][0..needle.len], needle)) return true;
    }
    return false;
}

fn projKind(a: *const model.Attack) u8 {
    // 0:dart, 1:bomb/missile, 2:boomerang/glaive, 3:shuriken/blade, 4:glue,
    // 5:ice, 6:laser/plasma, 7:magic, 8:spike/tack, 9:flame, 10:acid/potion,
    // 11:thorn/vine, 12:shell/bullet
    const p = a.projectile_name;
    const w = a.weapon_name;
    if (containsCI(p, "bomb") or containsCI(p, "missile") or containsCI(p, "rocket") or containsCI(p, "mortar") or containsCI(p, "cannon") or containsCI(p, "shell")) return 1;
    if (containsCI(p, "boomerang") or containsCI(p, "glaive") or containsCI(p, "kylie")) return 2;
    if (containsCI(p, "shuriken") or containsCI(p, "blade") or containsCI(p, "saw")) return 3;
    if (containsCI(p, "glue")) return 4;
    if (containsCI(p, "ice") or containsCI(p, "frost") or containsCI(p, "icicle") or containsCI(p, "snow")) return 5;
    if (containsCI(p, "laser") or containsCI(p, "plasma") or containsCI(p, "beam") or containsCI(p, "sun") or containsCI(p, "ray")) return 6;
    if (containsCI(p, "magic") or containsCI(p, "bolt") or containsCI(p, "arcane") or containsCI(p, "psi") or containsCI(p, "spirit") or containsCI(p, "necromancer")) return 7;
    if (containsCI(p, "spike") or containsCI(p, "tack") or containsCI(p, "caltrop") or containsCI(w, "spike")) return 8;
    if (containsCI(p, "fire") or containsCI(p, "flame") or containsCI(p, "burn") or containsCI(p, "walloffire") or containsCI(p, "molotov")) return 9;
    if (containsCI(p, "acid") or containsCI(p, "potion") or containsCI(p, "alch") or containsCI(p, "concoction")) return 10;
    if (containsCI(p, "thorn") or containsCI(p, "vine") or containsCI(p, "lightning") or containsCI(p, "tornado")) return 11;
    if (containsCI(p, "bullet") or containsCI(p, "sniper") or containsCI(p, "buckshot") or containsCI(p, "grape")) return 12;
    return 0;
}

pub const Session = struct {
    scene: *const replay.Scene,
    m: *sim.Match,
    seed: i32,
    start_tick: u32,
    entries: std.ArrayList(Entry) = .empty,
    last_cursor: ?Vec = null,

    pub fn init(scene: *const replay.Scene) !Session {
        const seed = scene.catalog.data.setup.seed;
        const m = try sim.Match.create(scene.catalog, seed);
        return .{ .scene = scene, .m = m, .seed = seed, .start_tick = m.tick };
    }

    pub fn deinit(s: *Session) void {
        s.m.destroy();
        for (s.entries.items) |e| heap.free(e.json);
        s.entries.deinit(heap);
    }

    fn clearEntries(list: *std.ArrayList(Entry)) void {
        for (list.items) |e| heap.free(e.json);
        list.clearRetainingCapacity();
    }

    fn recordDecision(list: *std.ArrayList(Entry), tick: u32, decision: Decision) !void {
        const encoded = try std.json.Stringify.valueAlloc(heap, decision, .{ .emit_null_optional_fields = false });
        errdefer heap.free(encoded);
        try list.append(heap, .{ .tick = tick, .json = encoded });
    }

    pub fn reset(s: *Session, a: Allocator, request: Node) !void {
        const data = &s.scene.catalog.data;
        const source = request.get("trace");
        const native = source.has("snapshot");
        const seed = try request.value(i32, "seed", try source.value(i32, "seed", data.setup.seed));
        const m = try sim.Match.create(s.scene.catalog, seed);
        errdefer m.destroy();
        var next_entries: std.ArrayList(Entry) = .empty;
        errdefer {
            clearEntries(&next_entries);
            next_entries.deinit(heap);
        }
        var start_tick = m.tick;
        if (source.exists()) {
            const rows = try source.items("steps");
            const count = try request.value(usize, "count", rows.len);
            if (count > rows.len) return error.InvalidDecisionIndex;
            if (native) {
                const trace = try std.json.parseFromValueLeaky(Trace, a, source.v, .{});
                try trace.verify(s.scene.catalog, a);
                start_tick = trace.steps[0].tick orelse m.tick;
            } else {
                start_tick = try source.value(u32, "startTick", m.tick);
            }
            if (start_tick < m.tick) return error.InvalidTiming;
            if (start_tick != m.tick) try m.advance(start_tick - m.tick, false);
            for (rows[0..count]) |row| {
                if (row.has("tick")) {
                    const target_tick = try row.read(u32, "tick");
                    if (target_tick < m.tick) return error.InvalidTiming;
                    if (target_tick > m.tick) try m.advance(target_tick - m.tick, false);
                }
                const action_node = try row.need("action");
                const decision = try Decision.parse(action_node);
                const cmd = try decision.action(m.data());
                try m.apply(cmd);
                try recordDecision(&next_entries, m.tick, decision);
                if (!row.has("tick") and m.active) {
                    const stop = try row.read(?u32, "until");
                    if (stop) |until| {
                        if (until > m.tick) try m.advance(until - m.tick, false);
                    } else {
                        try m.advance(model.max_frames, true);
                    }
                }
            }
        }
        s.m.destroy();
        clearEntries(&s.entries);
        s.entries.deinit(heap);
        s.m = m;
        s.seed = seed;
        s.start_tick = start_tick;
        s.entries = next_entries;
        s.last_cursor = m.cursor;
    }

    pub fn undo(s: *Session, a: Allocator) !void {
        if (s.entries.items.len == 0) return error.NothingToUndo;
        const keep = s.entries.items.len - 1;
        const m = try sim.Match.create(s.scene.catalog, s.seed);
        errdefer m.destroy();
        if (s.start_tick > m.tick) try m.advance(s.start_tick - m.tick, false);
        for (s.entries.items[0..keep]) |entry| {
            if (entry.tick > m.tick) try m.advance(entry.tick - m.tick, false);
            const node = try Node.parse(a, entry.json);
            const decision = try Decision.parse(node);
            try m.apply(try decision.action(m.data()));
        }
        s.m.destroy();
        s.m = m;
        const popped = s.entries.pop().?;
        heap.free(popped.json);
        s.last_cursor = m.cursor;
    }

    fn hasFollowMouse(m: *const sim.Match) bool {
        for (m.towers.items) |*t| {
            if (t.mode == .FollowTouch or t.mode == .Normal) return true;
        }
        return false;
    }

    pub fn step(s: *Session, request: Node) !void {
        const m = s.m;
        const raw_ticks = try request.value(u32, "ticks", 2);
        const ticks = @max(1, @min(raw_ticks, 120));
        const auto_start = try request.flag("autoStart");
        if (request.has("cursor")) {
            const cur = request.get("cursor");
            if (cur.v == .array and cur.v.array.items.len == 2) {
                const pos = Vec{
                    .x = try (try cur.at(0)).number(f32),
                    .y = try (try cur.at(1)).number(f32),
                };
                if (std.math.isFinite(pos.x) and std.math.isFinite(pos.y)) {
                    const moved = if (s.last_cursor) |prev| prev.sub(pos).len2() >= 0.0625 else true;
                    if (moved) {
                        const decision = Decision{ .op = .cursor, .x = pos.x, .y = pos.y };
                        try m.apply(try decision.action(m.data()));
                        if (hasFollowMouse(m)) try recordDecision(&s.entries, m.tick, decision);
                        s.last_cursor = pos;
                    }
                }
            }
        }
        const d = m.data();
        if (!m.active and auto_start and m.phase == .playing and m.number - d.start < d.rounds.len) {
            const decision = Decision{ .op = .start };
            try m.apply(try decision.action(d));
            try recordDecision(&s.entries, m.tick, decision);
        }
        if (m.active and m.phase == .playing) {
            try m.advance(ticks, true);
        }
    }

    pub fn applyAction(s: *Session, request: Node) !void {
        const action_node = try request.need("action");
        const decision = try Decision.parse(action_node);
        const cmd = try decision.action(s.m.data());
        try s.m.apply(cmd);
        try recordDecision(&s.entries, s.m.tick, decision);
    }

    pub fn preview(s: *const Session, request: Node, w: *std.Io.Writer) !void {
        const m = s.m;
        const d = m.data();
        const op_name = try request.value(Text, "op", "place");
        if (common.eq(op_name, "place")) {
            const tower_name = try request.str("tower");
            const pos = Vec{ .x = try request.read(f32, "x"), .y = try request.read(f32, "y") };
            var shop_idx: ?u32 = null;
            for (d.shop, 0..) |*item, i| {
                if (common.eq(item.name, tower_name)) {
                    shop_idx = @intCast(i);
                    break;
                }
            }
            const id = shop_idx orelse return error.UnknownShop;
            const shop = &d.shop[id];
            const cost = m.price(id, pos);
            const affordable = cost <= m.cash + 1e-4;
            const stock_ok = shop.available and m.stock[id].remaining != 0 and m.towers.items.len < graph.max_towers;
            const loc = m.location(id, pos, -1);
            const can_place = loc != null and stock_ok;
            const valid = can_place and affordable;
            const base_range = d.profiles[shop.base].range;
            const range = base_range + (if (loc) |l| l.range_bonus else 0);
            const reason: ?Text = if (!stock_ok)
                "Unavailable or tower limit reached"
            else if (loc == null)
                if (shop.water and !shop.land) "Must place on water" else if (shop.land and !shop.water) "Blocked or invalid terrain" else "Blocked or invalid terrain"
            else if (!affordable)
                "Not enough cash"
            else
                null;
            return std.json.Stringify.value(.{
                .valid = valid,
                .canPlace = can_place,
                .affordable = affordable,
                .price = cost,
                .range = range,
                .water = if (loc) |l| l.water else false,
                .height = if (loc) |l| l.height else 0,
                .reason = reason,
            }, .{ .emit_null_optional_fields = false }, w);
        }
        if (common.eq(op_name, "aim")) {
            const id = try request.read(i64, "id");
            const t = m.tower(id) orelse return error.UnknownTower;
            var cmd = sim.Action{ .op = @backingInt(sim.Op.aim), .id = id, .pos = .{ .x = try request.read(f32, "x"), .y = try request.read(f32, "y") }, .points = 1 };
            if (request.has("x2") and request.has("y2")) {
                cmd.second = .{ .x = try request.read(f32, "x2"), .y = try request.read(f32, "y2") };
                cmd.points = 2;
            }
            const ok = if (m.aimKind(t, cmd)) |_| true else |_| false;
            return std.json.Stringify.value(.{ .valid = ok, .reason = if (ok) @as(?Text, null) else "Invalid target position" }, .{ .emit_null_optional_fields = false }, w);
        }
        if (common.eq(op_name, "pet")) {
            const id = try request.read(i64, "id");
            const path = try request.read(u32, "path");
            const pos = Vec{ .x = try request.read(f32, "x"), .y = try request.read(f32, "y") };
            const t = m.tower(id) orelse return error.UnknownTower;
            const ok = if (handler.move(m, t, path, pos)) |_| true else |_| false;
            return std.json.Stringify.value(.{ .valid = ok, .reason = if (ok) @as(?Text, null) else "Invalid beast position" }, .{ .emit_null_optional_fields = false }, w);
        }
        if (common.eq(op_name, "power")) {
            const kind = try request.read(power_inv.Kind, "power");
            const spec = power_inv.find(m, kind) orelse return error.UnknownPower;
            const pos = Vec{ .x = try request.read(f32, "x"), .y = try request.read(f32, "y") };
            const ok = if (power_inv.canUse(m, spec, pos)) |_| true else |_| false;
            return std.json.Stringify.value(.{ .valid = ok, .reason = if (ok) @as(?Text, null) else "Cannot use power here" }, .{ .emit_null_optional_fields = false }, w);
        }
        if (common.eq(op_name, "ability")) {
            const id = try request.read(i64, "id");
            var found: ?*const @import("../towers/abilities/casting.zig").Slot = null;
            for (m.abilities.slots.items) |*slot| if (slot.id == id) {
                found = slot;
                break;
            };
            const slot = found orelse return error.UnknownAbility;
            const owner = m.tower(slot.owner) orelse return error.UnknownTower;
            var cmd = sim.Action{ .op = @backingInt(sim.Op.ability), .id = id };
            if (request.has("target")) cmd.target = try request.read(i64, "target");
            if (request.has("x") and request.has("y")) {
                cmd.pos = .{ .x = try request.read(f32, "x"), .y = try request.read(f32, "y") };
                cmd.points = 1;
            }
            if (request.has("x2") and request.has("y2")) {
                cmd.second = .{ .x = try request.read(f32, "x2"), .y = try request.read(f32, "y2") };
                cmd.points = 2;
            }
            const ok = if (activate.validate(m, owner, slot, cmd)) |_| true else |_| false;
            return std.json.Stringify.value(.{ .valid = ok, .reason = if (ok) @as(?Text, null) else "Invalid ability target" }, .{ .emit_null_optional_fields = false }, w);
        }
        return std.json.Stringify.value(.{ .valid = true }, .{ .emit_null_optional_fields = false }, w);
    }

    pub fn writeInit(s: *const Session, a: Allocator, w: *std.Io.Writer) !void {
        return s.writeInitWithScenarios(a, 0, &.{s.scene.name}, w);
    }

    pub fn writeInitWithScenarios(s: *const Session, a: Allocator, scenario: usize, scenarios: []const Text, w: *std.Io.Writer) !void {
        const scene = s.scene;
        const d = &scene.catalog.data;
        var snap: std.Io.Writer.Allocating = .init(a);
        try s.writeSnapshot(a, &snap.writer);
        const snap_node = try Node.parse(a, snap.written());
        try std.json.Stringify.value(.{
            .meta = scene.meta.v,
            .scenario = scenario,
            .scenarios = scenarios,
            .layout = scene.layout.v,
            .towers = scene.towers.v,
            .models = scene.models.v,
            .layers = scene.layer_info.v,
            .grid = scene.grid.v,
            .waves = d.end,
            .previewEnd = d.start + d.rounds.len - 1,
            .live = snap_node.v,
        }, .{ .emit_null_optional_fields = false }, w);
    }

    pub fn writeTrace(s: *const Session, a: Allocator, w: *std.Io.Writer) !void {
        var steps = out.array(a);
        for (s.entries.items) |entry| {
            const action_node = try Node.parse(a, entry.json);
            try out.add(a, &steps, .{ .tick = entry.tick, .action = action_node.v });
        }
        try std.json.Stringify.value(.{
            .schema = 1,
            .meta = s.scene.meta.v,
            .seed = s.seed,
            .startTick = s.start_tick,
            .steps = steps.v,
        }, .{ .emit_null_optional_fields = false }, w);
    }

    pub fn writeSnapshot(s: *const Session, a: Allocator, w: *std.Io.Writer) !void {
        const m = s.m;
        const d = m.data();
        const state_bytes = try a.dupe(u8, try observe.state(m));
        const state_node = try Node.parse(a, state_bytes);
        const map_state = try replay.mapState(a, m, state_node);

        // Per-tower extra live fields for full 24-op controls & visual reticles.
        var extras = out.object();
        var follow_mouse = false;
        for (m.towers.items) |*t| {
            const p = m.profile(t);
            if (t.mode == .FollowTouch or t.mode == .Normal) follow_mouse = true;
            var aim_points: u8 = 0;
            if (p.support.aim_totem or p.aim_ability or p.support.grave) {
                aim_points = 1;
            } else if (p.aircraft) |cfg| {
                if (cfg.jet != null and !t.pursuit) {
                    aim_points = 1;
                } else if (t.mode) |mode| {
                    aim_points = switch (mode) {
                        .PatrolPoints => 2,
                        .LockInPlace, .Centered => 1,
                        else => 0,
                    };
                }
            } else if (t.mode == .TargetSelectedPoint or t.mode == .Locked) {
                aim_points = 1;
            }
            const can_toggle = (p.tech != null and p.tech.?.manual) or
                (p.aircraft != null and p.aircraft.?.jet != null) or
                (p.magus != null);
            const can_collect = if (p.farm) |fid| d.setup.economy.farms[fid].bank != null and t.bank > 0 else false;

            var row = out.object();
            if (aim_points > 0) try out.put(a, &row, "aimPoints", aim_points);
            if (t.mode == .TargetSelectedPoint or t.mode == .Locked or p.support.aim_totem or p.aim_ability) {
                if (t.pointer.point) |pt| try out.put(a, &row, "aim", [2]f64{ coord(pt.x), coord(pt.y) });
            }
            if (t.point_count > 0) {
                var wps = out.array(a);
                for (t.waypoints[0..t.point_count]) |wp| try out.add(a, &wps, [2]f64{ coord(wp.x), coord(wp.y) });
                try out.put(a, &row, "waypoints", wps);
            }
            if (can_toggle) try out.put(a, &row, "canToggle", true);
            if (m.canFocus(t)) try out.put(a, &row, "canFocus", true);
            if (can_collect) try out.put(a, &row, "canCollect", true);
            if (t.totem) |tot| try out.put(a, &row, "totem", [2]f64{ coord(tot.x), coord(tot.y) });
            if (t.handler) |h_state| {
                var pets = out.array(a);
                var merges = out.array(a);
                for (h_state.pets, 0..) |maybe_pet, path| {
                    if (maybe_pet) |pet| {
                        try out.add(a, &pets, .{
                            .path = path,
                            .x = coord(pet.pos.x),
                            .y = coord(pet.pos.y),
                            .power = pet.power,
                            .deployed = pet.deployed,
                            .merged = pet.parent != null,
                        });
                        var targets = out.array(a);
                        for (m.towers.items) |*other| {
                            if (other.id != t.id and handler.canMerge(m, t, other, @intCast(path))) {
                                try out.add(a, &targets, other.id);
                            }
                        }
                        if ((try targets.list()).len > 0) {
                            try out.add(a, &merges, .{ .path = path, .targets = targets.v });
                        }
                    }
                }
                if ((try pets.list()).len > 0) try out.put(a, &row, "pets", pets);
                if ((try merges.list()).len > 0) try out.put(a, &row, "merges", merges);
            }
            if (row.v.object.count() > 0) {
                const key = try std.fmt.allocPrint(a, "{d}", .{t.id});
                try out.put(a, &extras, key, row);
            }
        }

        // Live entities from world (when active or bound).
        var bloons: std.ArrayList([7]f64) = .empty;
        var projectiles: std.ArrayList([6]f64) = .empty;
        var aircraft: std.ArrayList([6]f64) = .empty;
        var sentries: std.ArrayList([5]f64) = .empty;
        var pickups: std.ArrayList([5]f64) = .empty;
        if (m.world) |*world| {
            try bloons.ensureTotalCapacity(a, world.bloons.items.len);
            for (world.bloons.items) |*b| {
                const layer = &world.data.layers[b.layer];
                const heading = if (layer.circles.len != 0) b.rotation else if (layer.moab or layer.is_boss) world.data.paths[b.path].heading(b.distance) else 90;
                var flags: u32 = 0;
                if (b.frozen) flags |= 1;
                if (b.trance != null) flags |= 32;
                if (b.shield_hits > 0) flags |= 64;
                for (b.effects) |eff| {
                    const spec = &world.data.effects[eff.spec];
                    if (spec.glue != 0) flags |= 2;
                    if (spec.dot != model.none) flags |= 4;
                    if (spec.stun) flags |= 8;
                    if (spec.block_growth) flags |= 16;
                }
                const hp = b.health();
                const max_hp = @max(layer.hp, hp);
                bloons.appendAssumeCapacity(.{
                    coord(b.pos.x),
                    coord(b.pos.y),
                    @floatFromInt(hp),
                    @floatFromInt(max_hp),
                    @floatFromInt(b.layer),
                    coord(90 - heading),
                    @floatFromInt(flags),
                });
            }
            try projectiles.ensureTotalCapacity(a, world.shots.items.len);
            for (world.shots.items) |*shot| {
                const slot = world.data.weapons[shot.weapon];
                const owner = if (world.cycles[shot.weapon].plane) |plane| plane.key else Phoenix.weaponOwner(slot, world.data.aircraft);
                const angle = 90 - shot.dir.rotation();
                const att = world.attack(shot.attack);
                projectiles.appendAssumeCapacity(.{
                    coord(shot.pos.x),
                    coord(shot.pos.y),
                    @floatFromInt(owner),
                    coord(angle),
                    @floatFromInt(projKind(att)),
                    coord(shot.radius),
                });
            }
            // Live aircraft (Ace, Heli, Comanche, Etienne Drones, Carrier Fighters, Jet, Hover)
            if (world.aircraft.len > 0) {
                const air_owners = try a.alloc(i64, world.aircraft.len);
                @memset(air_owners, -1);
                for (world.data.weapons) |slot| {
                    if (slot.air != model.none and slot.air < air_owners.len and air_owners[slot.air] == -1) {
                        air_owners[slot.air] = slot.owner;
                    }
                }
                try aircraft.ensureTotalCapacity(a, world.aircraft.len);
                for (world.aircraft, world.data.aircraft, air_owners) |*st, *cfg, owner| {
                    const kind: u8 = if (cfg.heli != null) 1 else if (cfg.drone != null) 2 else if (cfg.jet != null) 3 else if (cfg.fighter != null) 4 else if (cfg.hover != null) 5 else 0;
                    aircraft.appendAssumeCapacity(.{
                        @floatFromInt(owner),
                        coord(st.pos.x),
                        coord(st.pos.y),
                        coord(90 - st.angle),
                        @floatFromInt(kind),
                        @floatFromInt(@intFromBool(st.parked)),
                    });
                }
            }
            // Live sentries
            try sentries.ensureTotalCapacity(a, world.sentries.items.len);
            for (world.sentries.items) |*unit| {
                const owner = if (unit.spawner < world.data.weapons.len) world.data.weapons[unit.spawner].owner else -1;
                sentries.appendAssumeCapacity(.{
                    @floatFromInt(owner),
                    coord(unit.pos.x),
                    coord(unit.pos.y),
                    coord(90 - unit.rotation),
                    @floatFromInt(unit.choice),
                });
            }
            // Live economy pickups (bananas, crates, bloon traps)
            try pickups.ensureTotalCapacity(a, world.economy.pickups.items.len);
            for (world.economy.pickups.items) |*pk| {
                const kind: u8 = if (pk.trap != null) 2 else if (pk.drop != null) 1 else 0;
                pickups.appendAssumeCapacity(.{
                    coord(pk.pos.x),
                    coord(pk.pos.y),
                    @floatFromInt(kind),
                    @floatFromInt(pk.owner),
                    coord(pk.value),
                });
            }
        }

        try std.json.Stringify.value(.{
            .state = state_node.v,
            .extras = extras.v,
            .entities = .{
                .bloons = bloons.items,
                .projectiles = projectiles.items,
                .aircraft = aircraft.items,
                .sentries = sentries.items,
                .pickups = pickups.items,
            },
            .mapState = if (map_state) |ms| ms.v else null,
            .historyCount = s.entries.items.len,
            .canUndo = s.entries.items.len > 0,
            .followMouse = follow_mouse,
            .previewEnd = d.start + d.rounds.len - 1,
        }, .{ .emit_null_optional_fields = false }, w);
    }
};
