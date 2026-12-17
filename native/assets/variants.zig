//! GameData constructs additional BloonModels after it loads the base graph.
//! Resolve the linked ScriptableObjects once, then generate only reachable
//! models. Never infer an effect from the spelling of a requested bloon.
const std = @import("std");
const bin = @import("serialized.zig");
const graph = @import("graph.zig");
const out = @import("output.zig");
const eq = @import("source.zig").eq;
const Node = out.Node;
const Text = out.Text;
const Allocator = std.mem.Allocator;

fn linked(a: Allocator, file: bin.File, ref: Node) !Node {
    if (try ref.read(i32, "m_FileID") != 0) return error.ExternalVariantReference;
    const id = try ref.read(i64, "m_PathID");
    for (file.objects) |o| if (o.path == id and o.class() == 114) return .{ .v = try file.decode(a, o) };
    return error.MissingVariantReference;
}

fn behavior(row: Node, ref: Node) !Node {
    const id = try ref.read(i64, "rid");
    for (try row.get("references").items("RefIds")) |entry| if (try entry.read(i64, "rid") == id) return entry;
    return error.MissingVariantBehavior;
}

pub const Definition = struct {
    name: Text,
    prefix: Text,
    types: i32,
    properties: i32,
    legend_types: []const i32,
    legend_ids: []const Text,
    inherited: bool,
    extra_tags: []const Text,
    behaviors: []const Text,
    overlays: []const []const i32,
    speed: f32 = 1,
    shield_hits: u8 = 0,
    revive_frames: u16 = 0,

    // BloonVariantData.BloonVariantModel (1675e20) overwrites stale nested
    // IDs, affected Legends bloons and overlay names from the outer asset.
    pub fn read(a: Allocator, file: bin.File, row: Node) !Definition {
        const spec = try row.need("bloonVariantModel");
        const refs = try row.items("affectedLegendsBloons");
        const ids = try a.alloc(Text, refs.len);
        for (refs, ids) |ref, *id| id.* = try (try linked(a, file, ref)).str("m_Name");
        const displays = try row.items("overlaysToAdd");
        const overlays = try a.alloc([]const i32, displays.len);
        for (displays, overlays) |ref, *keys| {
            const overlay = try linked(a, file, ref);
            keys.* = try overlay.get("assets").get("keys").decode(a, []const i32);
        }
        if (spec.get("addBloonTriggerModels").nonempty() or spec.get("addBloonActionModels").nonempty())
            return error.UnsupportedVariantBehavior;
        const added = try spec.items("addBloonBehaviorModels");
        const names = try a.alloc(Text, added.len);
        const name = try row.str("m_Name");
        const prefix = try spec.str("bloonIdPrefix");
        var def = Definition{
            .name = name,
            .prefix = if (prefix.len != 0) prefix else name,
            .types = try spec.read(i32, "affectedBasicTypes"),
            .properties = try spec.read(i32, "affectedProperties"),
            .legend_types = try spec.get("affectedBloonsInLegend").decode(a, []const i32),
            .legend_ids = ids,
            .inherited = try @import("data.zig").truth(spec, "applyToChildren"),
            .extra_tags = try spec.get("addTags").strings(a),
            .behaviors = names,
            .overlays = overlays,
        };
        for (added, names) |ref, *kind| {
            const item = try behavior(row, ref);
            kind.* = try item.get("type").str("class");
            const params = try item.need("data");
            if (eq(kind.*, "CapReceivedDamageModel")) {
                if (try params.read(f32, "cap") != 0 or params.get("damageTypes").nonempty()) return error.UnsupportedVariantCap;
                def.shield_hits = try params.read(u8, "maxHits");
                if (def.shield_hits == 0) return error.UnsupportedVariantCap;
            } else if (eq(kind.*, "ZombieBloonBehaviorModel")) {
                const frames = out.ticks(try params.read(f32, "timeUntilRevive"), 0);
                if (frames <= 0) return error.InvalidRevival;
                def.revive_frames = std.math.cast(u16, frames) orelse return error.InvalidRevival;
            } else return error.UnsupportedVariantBehavior;
        }
        for (try spec.items("addMutators")) |ref| {
            const item = try behavior(row, ref);
            if (!item.get("type").get("class").is("SlowModel/SlowMutator")) return error.UnsupportedVariantMutator;
            def.speed *= try item.get("data").read(f32, "multiplier");
        }
        return def;
    }

    // BloonVariantModel.CanApplyToBloonModel (14ba420).
    pub fn eligible(d: *const Definition, b: graph.Record) !bool {
        if (b.value("variantName").truth()) return false;
        for (d.legend_ids) |id| if (b.value("id").is(id)) return true;
        for (d.legend_types) |kind| if (try b.int("legendsType") == kind) return true;
        const properties = try b.int("propertyFlags");
        return (try b.int("basicTypeFlags")) & d.types != 0 and
            (properties == 0 or properties & d.properties != 0);
    }

    pub fn generatedName(d: *const Definition, a: Allocator, name: Text) !Text {
        return std.mem.concat(a, u8, &.{ d.prefix, name });
    }

    fn inherit(d: *const Definition, a: Allocator, index: *const graph.Index, child: *Node) !void {
        const name = try child.string();
        const b = index.by_name.get(name) orelse return;
        if (try d.eligible(b)) child.* = try out.node(a, try d.generatedName(a, name));
    }

    // ApplyVariantToBloonModel (14b9f00), ApplyBloonVariantsToGameModel
    // (160db00), SlowMutator.Mutate (154c560). Preserve the baseId.
    pub fn apply(d: *const Definition, a: Allocator, index: *const graph.Index, b: graph.Record, name: Text, row: *Node) !void {
        try out.extend(a, row, .{ .name = name, .id = name, .variantName = d.name, .variantPrefix = d.prefix });
        if (d.speed != 1) {
            const speed = (try row.read(f32, "speed")) * d.speed;
            try out.extend(a, row, .{ .speed = speed, .speedFrames = speed * @as(f32, 1.0 / 60.0) });
        }
        if (d.shield_hits != 0) try out.put(a, row, "shieldHits", d.shield_hits);
        if (d.revive_frames != 0) try out.extend(a, row, .{ .reviveFrames = d.revive_frames, .reviveAs = b.name() });
        if (!(try row.get("tags").hasString("Variant"))) try out.append(a, row, "tags", "Variant");
        for (d.extra_tags) |tag| {
            if (!(try row.get("tags").hasString(tag))) try out.append(a, row, "tags", tag);
        }
        if (!row.get("behaviors").exists()) try out.put(a, row, "behaviors", out.array(a));
        for (d.behaviors) |kind| try out.append(a, row, "behaviors", kind);
        const class = try b.int("overlayClass");
        for (d.overlays) |keys| {
            if (std.mem.indexOfScalar(i32, keys, class) != null) try out.append(a, row, "behaviors", "DisplayModel");
        }
        if (d.inherited) {
            for (try out.rows(row, "children")) |*child| try d.inherit(a, index, child);
            if (row.get("growTo").nonempty()) try d.inherit(a, index, try out.field(row, "growTo"));
        }
    }
};

pub const Match = struct {
    base: graph.Record,
    variant: ?*const Definition = null,

    pub fn resolve(index: *const graph.Index, defs: []const Definition, name: Text) !?Match {
        if (index.by_name.get(name)) |b| return .{ .base = b };
        for (defs) |*d| {
            if (!std.mem.startsWith(u8, name, d.prefix)) continue;
            const base = index.by_name.get(name[d.prefix.len..]) orelse continue;
            if (try d.eligible(base)) return .{ .base = base, .variant = d };
        }
        return null;
    }
};
