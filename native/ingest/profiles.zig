//! Combine the ordinary weapon list with support, economy, upgrade and
//! ability data. All cross-references are resolved before catalog validation.
const std = @import("std");
const json = @import("json.zig");
const Node = json.Node;
const Text = json.Text;
const graph = @import("../catalog/catalog.zig");
const model = @import("../catalog/model.zig");
const units = @import("units.zig");
const terrain = @import("terrain.zig");
const temple = @import("../catalog/types/temple.zig");
const forest = @import("../catalog/types/forest.zig");
const scrapper = @import("../catalog/types/scrapper.zig");
const Farm = @import("../catalog/types/economy.zig").Farm;
const Builder = @import("attacks.zig").Builder;

pub const Profiles = struct {
    groups: @import("support.zig").Groups = .{},
    farms: std.ArrayList(Farm) = .empty,

    pub fn load(self: *Profiles, b: *Builder) ![]const graph.Profile {
        const rows = try b.a.alloc(graph.Profile, b.shop.profiles.len);
        const workers = @min(12, std.Thread.getCpuCount() catch 1, rows.len / 128);
        if (workers > 1 and try parallel(self, b, rows, workers)) return rows;
        try self.compileRange(b, 0, rows);
        return rows;
    }

    fn compileRange(self: *Profiles, b: *Builder, first: usize, rows: []graph.Profile) !void {
        for (b.shop.profiles[first..][0..rows.len], rows) |item, *p| {
            errdefer std.log.err("Cannot compile profile {s}", .{item.key});
            p.* = try self.profile(b, item.key, item.family);
        }
    }

    pub fn profile(self: *Profiles, b: *Builder, key: Text, family: u32) !graph.Profile {
        const r = b.shop.rows.get(key);
        const t = r.get("traits");
        const weapons = try b.weapons(r);
        // An unfiltered ally-targeted brew has no FilterInvisible at all.
        // Only an explicitly inactive filter contributes a positive result.
        const secondary_camo = for (try r.items("additional")) |extra| {
            if (try extra.flag("inactiveCamoFilter") or
                (try extra.get("filters").hasString("FilterInvisibleModel") and try extra.flag("seesCamo"))) break true;
        } else false;
        const targets = if (r.get("targets").exists()) try r.get("targets").decode(b.a, []const model.Target) else &.{};
        const random_target = weapons.len == 1 and r.get("trojan").exists();
        if (((targets.len == 0 and !random_target) or t.get("drones").exists()) != try r.flag("unarmed")) return error.InvalidTargets;
        for (targets, 0..) |mode, i| if (std.mem.findScalar(model.Target, targets[0..i], mode) != null) return error.InvalidTargets;
        const range = try r.read(f32, "range");
        const grid = try r.value(f32, "gridRange", 0);
        var p = graph.Profile{
            .flanking = try t.value(f32, "flanking", 0),
            .name = key,
            .shop = family,
            .upgrades = try b.shop.upgrades(r),
            .weapons = weapons,
            .targets = targets,
            .range = range,
            .camo = try r.flag("camo"),
            .secondary_camo = secondary_camo,
            .provider = if (grid == 0) try r.value(f32, "attackRange", range) else grid,
            .supplies = try r.value(bool, "suppliesRange", true),
            .through = try r.flag("throughWalls"),
            .height = try r.value(f32, "ejectZ", 0),
            .marks = json.eq(b.shop.shop[family].name, "Desperado"),
            .remaining = try r.get("remainingBehaviors").strings(b.a),
        };
        try t.assign(b.a, &p, .{
            .hero = "hero",
            .paragon_delay = "paragonDelay",
            .heal = "heal",
            .blowback = "blowback",
            .grants_mark_priority = "markPriority",
            .collect_trap = "collectTrap",
            .clear_turbo = "clearTurbo",
            .switch_to = "targetOnUpgrade",
            .sky = "sky",
            .skim = "skim",
            .regeneration = "regeneration",
            .ascension = "ascension",
            .sync_priority = "syncPriority",
            .restock = "restock",
            .terrain_height = "terrainHeight",
            .reset_angle = "resetAngle",
            .central = "central",
            .collector = "collectCash",
            .collection = "collection",
            .farmer = "farmer",
            .round_cash = "roundCash",
            .cash_per_occupant = "cashPerOccupant",
            .ignore_mutators = "ignoreMutators",
            .tech = "tech",
            .beacon = "beacon",
            .round_lives = "roundLives",
        });
        const book = t.get("corvus");
        if (book.exists()) {
            const spells = @import("../catalog/types/spells.zig");
            const list = try book.items("spells");
            const compiled = try b.a.alloc(spells.Spell, list.len);
            for (list, compiled) |s, *field| field.* = try s.record(b.a, spells.Spell, .{
                .attack = try b.register(s.get("shot"), .payload),
            });
            p.corvus = try book.record(b.a, spells.Book, .{
                .main = try b.register(book.get("main"), .payload),
                .spells = compiled,
            });
        }
        if (p.hero) |*h| if (t.get("form").exists()) {
            h.form = try b.shop.find(try t.str("form"));
            h.masked = try t.flag("masked");
        };
        for (weapons) |w| if (b.attacks.items[w.attack].has(.trap)) {
            p.trap = true;
        };
        if (t.get("scrapper").exists()) p.scrapper = try machine(b, t.get("scrapper"));
        if (t.get("focusWeapon").exists()) {
            var sky = p.sky orelse @import("../catalog/types/sky.zig").Config{};
            sky.long = try b.register(t.get("focusWeapon"), .weapon);
            p.sky = sky;
        }
        const farm = t.get("farm");
        if (farm.exists()) {
            p.farm = @intCast(self.farms.items.len);
            try self.farms.append(b.a, try farm.record(b.a, Farm, .{ .arrival = try @import("travel.zig").arrival(b.a, farm.get("arrival")) }));
        }
        try t.assign(b.a, &p, .{ .round_rate = "roundRate", .streak = "streak" });
        if (t.get("magus").exists()) p.magus = try t.get("magus").decode(b.a, @import("../catalog/types/weapons.zig").Magus.Config);
        if (t.get("crates").exists()) p.crates = try t.get("crates").decode(b.a, @import("../catalog/types/income.zig").Resupply.Burst);
        const pool = t.get("hookPool");
        if (pool.exists()) p.hooks = try pool.record(b.a, @import("../catalog/types/weapons.zig").Grapple.Pool, .{
            .spec = try @import("abilities.zig").grapple(b, try pool.need("spec")),
        });
        if (t.get("preemptive").exists()) {
            p.preemptive = try b.register(t.get("preemptive"), .payload);
            b.attacks.items[p.preemptive].follow_target = true;
        }
        const shove = t.get("shove");
        if (shove.exists()) p.shove = try shove.record(b.a, @import("../catalog/types/aircraft.zig").Comanche.Shove, .{
            .exclude = try b.layers.mask(shove.get("exclude")),
            .small = try b.layers.tag("Moab"),
            .medium = try b.layers.tag("Bfb"),
            .large = try b.layers.tag("Ddt") | try b.layers.tag("Zomg"),
        });
        const reinforcements = t.get("reinforcements");
        if (reinforcements.exists()) p.reinforcements = try reinforcements.record(b.a, @import("../catalog/types/aircraft.zig").Comanche.Config, .{ .unit = try units.unit(b, reinforcements.get("unit")) });
        const vig = t.get("vigilante");
        if (vig.exists()) {
            const highest = vig.get("highest");
            p.vigilante = try vig.record(b.a, @import("../catalog/types/heroes.zig").Vigilante.Spec, .{ .highest = if (highest.nonempty()) b.layers.layers[try b.layers.index(try highest.string())].number else null });
        }
        p.support = try self.groups.buffs(b, t);
        const parts = try t.items("platforms");
        const platforms = try b.a.alloc(@import("../catalog/types/placement.zig").Platform, parts.len);
        for (parts, platforms) |q, *v| v.* = try q.record(b.a, @import("../catalog/types/placement.zig").Platform, .{
            .local = try terrain.ring(b.a, q.get("points")),
            .targets = try terrain.allowed(q, b.shop.rules),
        });
        p.platforms = platforms;
        if (t.get("temple").exists()) p.temple = try self.sacrifices(b, t.get("temple"));
        p.commerce = try self.groups.trade(b, t.get("commerce"));
        p.handler = try units.handler(b, t);
        if (t.get("forest").exists()) p.forest = try vines(b, t.get("forest"));
        p.abilities = try @import("abilities.zig").load(b, t);
        for (p.abilities) |spec| for (spec.effects) |effect| {
            if (effect != .attack) continue;
            for (effect.attack.group) |part| {
                const attack = b.attacks.items[part.attack];
                if (attack.has(.trap)) p.trap = true;
                if (attack.get(.supply)) |supply| {
                    if (supply.point_only) p.aim_ability = true;
                }
            }
        };
        const momentum = t.get("momentum");
        if (momentum.exists()) p.momentum = try momentum.record(b.a, @import("../catalog/types/timing.zig").Momentum, .{ .amount = 0, .pending = 0, .quiet = 0, .stacks = 0 });
        p.aircraft = try units.aircraft(b, t.get("air"));
        if (t.get("drones").exists()) p.drones = try units.drones(b, t.get("drones"));
        if (t.get("permanent").exists()) p.permanent = try units.unit(b, t.get("permanent"));
        const fleets = try t.items("fleet");
        const squadrons = try b.a.alloc(graph.Squadron, fleets.len);
        for (squadrons, fleets) |*v, q| v.* = try units.squadron(b, q);
        p.fleet = squadrons;
        return p;
    }

    fn sacrifices(self: *Profiles, b: *Builder, r: Node) !temple.Spec {
        const rows = try r.items("rules");
        const rules = try b.a.alloc(temple.Rule, rows.len);
        for (rules, rows) |*out, q| {
            out.* = .{ .category = try q.read(u32, "category"), .minimum = try q.read(f32, "minimum"), .maximum = try q.read(?f32, "maximum") };
            const kind = q.get("kind");
            const value = q.get("value");
            if (kind.is("attack")) {
                const parts = try b.weapons(value);
                if (parts.len != 1) return error.InvalidTempleWeapon;
                var part = parts[0];
                part.local = try q.flag("local");
                part.inherit = try q.flag("inherit");
                out.weapon = part;
            } else if (kind.is("support")) {
                out.support = try self.groups.buffs(b, value);
                out.cash = try value.value(f32, "roundCash", 0);
            } else if (kind.is("carrier")) {
                out.carrier = try units.squadron(b, value);
            } else {
                out.modifier = try kind.scalar(@import("../catalog/types/variants.zig").Kind);
                out.value = try value.number(f32);
            }
        }
        return r.record(b.a, temple.Spec, .{ .rules = rules });
    }
};

fn vines(b: *Builder, r: Node) !forest.Config {
    const rows = try r.items("areas");
    const areas = try b.a.alloc(forest.Area, rows.len);
    for (areas, rows) |*out, q| out.* = try q.record(b.a, forest.Area, .{ .effect = try b.effect(q.get("effect")) });
    return r.record(b.a, forest.Config, .{ .areas = areas });
}

fn machine(b: *Builder, m: Node) !scrapper.Setup {
    const hit = try m.need("hit");
    const wind = m.get("wind");
    const id = try b.periodic(try hit.read(u32, "damage"), try hit.read(u32, "immune"), try hit.flag("distribute"), try @import("effects.zig").modifiers(b.layers, hit.get("modifiers")));
    if (hit.has("projectile")) b.attacks.items[id].projectile_name = try b.a.dupe(u8, try hit.str("projectile"));
    const pierce = try hit.value(f32, "hitPierce", 1);
    // Projectile.Initialise (fb2a40) clamps the starting pierce to one.
    b.attacks.items[id].pierce = @max(1, pierce);
    return m.record(b.a, scrapper.Setup, .{
        .weapon = 0,
        .hit = id,
        .interval = try hit.read(u32, "interval"),
        .per_deposit = try m.value(f32, "scrapPerDeposit", 0),
        .moab_limit = try m.read(u32, "moabLimit"),
        .damage_cap = try m.read(f32, "damageCap"),
        .max_scrap = try m.read(f32, "maxScrap"),
        .conversion = try m.value(f32, "conversion", try m.value(f32, "value", 0)),
        .cash_multiplier = try m.value(f32, "cashMultiplier", 1),
        .round_end = try m.value(bool, "roundEnd", true),
        .wind = try wind.record(b.a, @FieldType(scrapper.Setup, "wind"), .{ .tags = try b.layers.mask(wind.get("tags")) }),
        .initial = scrapper.Snapshot{ .queue = &.{}, .direction = .{ .x = 0, .y = 1 }, .scrap = 0 },
    });
}

// Attack trees assign indices recursively, including implicit variants and
// periodic effects. Run the same builder to size independent ranges, then
// compile into exact prefix offsets. This avoids maintaining a second tree
// walker or relocating indices embedded in dozens of behavior types.
const Chunk = struct {
    first: usize,
    rows: []graph.Profile,
    arena: std.heap.ArenaAllocator,
    layers: @import("layers.zig").Table,
    shop: @import("shop.zig").Index,
    builder: Builder,
    models: Profiles = .{},
    result: anyerror!void = undefined,

    fn init(c: *Chunk, b: *Builder, a: std.mem.Allocator) !void {
        c.layers = b.layers.*;
        c.layers.a = a;
        c.layers.tags = try b.layers.tags.clone(a);
        c.shop = b.shop.*;
        c.shop.a = a;
        c.builder = .{ .a = a, .shop = &c.shop, .layers = &c.layers, .scene = b.scene };
        c.models = .{};
    }

    fn work(c: *Chunk) void {
        c.result = c.models.compileRange(&c.builder, c.first, c.rows);
    }

    fn run(chunks: []Chunk) !void {
        var threads: [11]std.Thread = undefined;
        var n: usize = 0;
        for (chunks[1..]) |*c| {
            threads[n] = std.Thread.spawn(.{ .stack_size = 8 * 1024 * 1024 }, work, .{c}) catch {
                c.work();
                continue;
            };
            n += 1;
        }
        chunks[0].work();
        for (threads[0..n]) |t| t.join();
        for (chunks) |*c| try c.result;
    }
};

fn mergeIds(a: std.mem.Allocator, dest: anytype, source: anytype, offset: usize) !bool {
    var it = source.iterator();
    while (it.next()) |entry| {
        const slot = try dest.getOrPut(a, entry.key_ptr.*);
        if (slot.found_existing) return false;
        slot.value_ptr.* = @intCast(offset + entry.value_ptr.*);
    }
    return true;
}

// Local tables number keys in encounter order. Replay that order, never
// the hash map's iteration order, and keep previously encountered IDs.
fn mergeNames(a: std.mem.Allocator, dest: anytype, source: anytype, comptime bits: bool) !bool {
    var ordered: [64]Text = undefined;
    var it = source.iterator();
    while (it.next()) |entry| {
        const v = entry.value_ptr.*;
        ordered[if (bits) @ctz(v) else v] = entry.key_ptr.*;
    }
    for (ordered[0..source.count()]) |key| {
        if (dest.contains(key)) continue;
        const n = dest.count();
        if (n == 64) return false;
        try dest.put(a, key, if (bits) @as(u64, 1) << @intCast(n) else @intCast(n));
    }
    return true;
}

fn prefix(list: anytype, offset: *usize, count: usize) @TypeOf(list) {
    const start = offset.*;
    offset.* += count;
    var result = @TypeOf(list).initBuffer(list.items[0..offset.*]);
    result.items.len = start;
    return result;
}

fn parallel(self: *Profiles, b: *Builder, rows: []graph.Profile, workers: usize) !bool {
    var storage: [12]Chunk = undefined;
    const chunks = storage[0..workers];
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    for (chunks, 0..) |*c, i| {
        c.first = rows.len * i / workers;
        c.rows = rows[c.first .. rows.len * (i + 1) / workers];
        c.arena = .init(scratch.allocator());
        try c.init(b, c.arena.allocator());
    }
    try Chunk.run(chunks);
    var attacks: usize = 0;
    var effects: usize = 0;
    var farms: usize = 0;
    var saved: @TypeOf(b.saved) = .empty;
    var mutations: @TypeOf(b.mutations) = .empty;
    for (chunks) |*c| {
        // A shared JSON node across ranges needs the serial builder's
        // first-use semantics. No shared state has been published yet.
        if (!try mergeIds(b.a, &saved, c.builder.saved, attacks) or
            !try mergeIds(b.a, &mutations, c.builder.mutations, effects)) return false;
        attacks += c.builder.attacks.items.len;
        effects += c.builder.effects.items.len;
        farms += c.models.farms.items.len;
        if (attacks > 250000) return error.TooManyAttacks;
    }
    var layers = b.layers.*;
    layers.tags = try layers.tags.clone(b.a);
    var groups: @TypeOf(self.groups) = .{};
    for (chunks) |*c| {
        if (!try mergeNames(b.a, &layers.tags, c.layers.tags, true)) return false;
        for (&groups.tables, c.models.groups.tables) |*dest, source| {
            if (!try mergeNames(b.a, dest, source, false)) return false;
        }
    }
    if (groups.tables[1].count() > 63) return false;
    b.saved = saved;
    b.mutations = mutations;
    b.layers.tags = layers.tags;
    self.groups = groups;
    try b.attacks.resize(b.a, attacks);
    try b.effects.resize(b.a, effects);
    try self.farms.resize(b.a, farms);
    attacks = 0;
    effects = 0;
    farms = 0;
    for (chunks) |*c| {
        const local = c.builder;
        const local_farms = c.models.farms.items.len;
        // The parent arena owns the finished graph. Each worker appends
        // only in its assigned range and uses a private node index.
        c.arena = .init(b.a);
        const a = c.arena.allocator();
        try c.init(b, a);
        for (&c.models.groups.tables, groups.tables) |*dest, source| dest.* = try source.clone(a);
        c.builder.attacks = prefix(b.attacks, &attacks, local.attacks.items.len);
        c.builder.effects = prefix(b.effects, &effects, local.effects.items.len);
        c.models.farms = prefix(self.farms, &farms, local_farms);
    }
    try Chunk.run(chunks);
    for (chunks) |*c| {
        if (c.builder.attacks.items.len != c.builder.attacks.capacity or
            c.builder.effects.items.len != c.builder.effects.capacity or
            c.models.farms.items.len != c.models.farms.capacity) return error.InconsistentProfileCounts;
    }
    return true;
}

test "parallel name merge preserves encounter order across overlapping ranges" {
    const a = std.testing.allocator;
    var first: std.StringHashMapUnmanaged(u64) = .empty;
    defer first.deinit(a);
    var second: @TypeOf(first) = .empty;
    defer second.deinit(a);
    try first.put(a, "existing", 1);
    try second.put(a, "last", 4);
    try second.put(a, "existing", 2);
    try second.put(a, "next", 1);
    try std.testing.expect(try mergeNames(a, &first, second, true));
    try std.testing.expectEqual(1, first.get("existing").?);
    try std.testing.expectEqual(2, first.get("next").?);
    try std.testing.expectEqual(4, first.get("last").?);
}
