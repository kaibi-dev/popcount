//! A scenario-local copy-on-write view of GameModel slots. The decoder's
//! object identities stay stable for nested references and recursive graphs.
//! Only modified field arrays and inserted behaviors require new values.
const std = @import("std");
const graph = @import("graph.zig");
const src = @import("source.zig");
const Allocator = std.mem.Allocator;
const Record = graph.Record;
const Value = graph.Value;
const Slot = graph.Slot;
const Text = src.Text;

pub const Link = struct {
    record: Record,
    weapon: ?Record = null,
    ability: ?Record = null,
    projectile: ?Record = null,
};

pub const Editor = struct {
    a: Allocator,
    original: *const graph.Graph,
    view: *graph.Graph,
    slots: std.ArrayList(Slot),
    templates: std.StringHashMapUnmanaged(u32) = .empty,
    visited: []u32,
    links: std.ArrayList(Link) = .empty,

    pub fn init(a: Allocator, g: *const graph.Graph) !Editor {
        const view = try a.create(graph.Graph);
        view.* = g.*;
        var slots = try std.ArrayList(Slot).initCapacity(a, g.nodes.len + 4096);
        slots.appendSliceAssumeCapacity(g.nodes);
        view.nodes = slots.items;
        const visited = try a.alloc(u32, g.nodes.len);
        @memset(visited, 0);
        return .{ .original = g, .a = a, .slots = slots, .view = view, .visited = visited };
    }

    pub fn set(e: *Editor, r: Record, key: Text, v: Value) !void {
        const index = r.class().offsets.get(key) orelse return error.MissingMutationField;
        const slot = &e.slots.items[r.id];
        if (r.id < e.original.nodes.len and slot.values.ptr == e.original.nodes[r.id].values.ptr)
            slot.values = try e.a.dupe(Value, slot.values);
        slot.values[index] = v;
    }

    pub fn number(e: *Editor, r: Record, key: Text, v: f32) !void {
        if (!std.math.isFinite(v)) return error.InvalidMutationValue;
        const field = r.value(key);
        switch (field) {
            .int => {
                if (v < -2147483648 or v >= 2147483648 or @trunc(v) != v) return error.InvalidMutationValue;
                try e.set(r, key, .{ .int = @intFromFloat(v) });
            },
            .float => try e.set(r, key, .{ .float = v }),
            else => return error.MissingMutationField,
        }
    }

    pub fn add(e: *Editor, r: Record, key: Text, v: f32) !void {
        return e.number(r, key, try r.number(key) + v);
    }

    pub fn increase(e: *Editor, r: Record, key: Text, delta: f32) !void {
        const value = try r.number(key);
        // The stock graph uses NaN for the lifetime of some inert travel
        // models. Arithmetic leaves that sentinel in place.
        if (std.math.isNan(value)) return;
        return e.number(r, key, value + value * delta);
    }

    fn insert(e: *Editor, slot: Slot) !Value {
        const i = e.slots.items.len;
        try e.slots.append(e.a, slot);
        e.view.nodes = e.slots.items;
        return .{ .int = @intCast(i) };
    }

    pub fn copy(e: *Editor, r: Record) !Record {
        var slot = e.slots.items[r.id];
        slot.values = try e.a.dupe(Value, slot.values);
        const v = try e.insert(slot);
        return e.view.record(try v.index());
    }

    pub fn template(e: *Editor, kind: Text) !Record {
        const entry = try e.templates.getOrPut(e.a, kind);
        if (!entry.found_existing) {
            for (e.original.nodes, 0..) |s, i| {
                if (s.class != null and src.eq(s.class.?.name, kind)) {
                    entry.value_ptr.* = @intCast(i);
                    break;
                }
            } else return error.MissingMutationTemplate;
        }
        return e.copy(try e.original.record(entry.value_ptr.*));
    }

    pub fn array(e: *Editor, items: []const Value, refs: bool) !Value {
        return e.insert(.{ .kind = .array, .refs = refs, .values = try e.a.dupe(Value, items) });
    }

    pub fn append(e: *Editor, r: Record, field: Text, child: Record) !void {
        const prev = try r.values(field);
        const values = try e.a.alloc(Value, prev.len + 1);
        @memcpy(values[0..prev.len], prev);
        values[prev.len] = .{ .int = @intCast(child.id) };
        try e.set(r, field, try e.insert(.{ .kind = .array, .refs = true, .values = values }));
    }

    // Several templates share a subtree across different owners. For
    // example Energizer and its paragon reference the same pulse. Materialize
    // only the second and later owners' edges, before applying any upgrades.
    // Aliases within a single owner still refer to one mutable instance.
    pub fn isolateTowers(e: *Editor) !void {
        const local = try e.a.alloc(u32, e.original.nodes.len);
        defer e.a.free(local);
        var it = try e.original.root().children("towers");
        while (try it.next()) |tower| _ = try e.isolate(tower.id, tower.id, local);
        e.visited = try e.a.realloc(e.visited, e.slots.items.len);
        @memset(e.visited, 0);
    }

    fn isolate(e: *Editor, id: u32, root: u32, local: []u32) !u32 {
        if (id == 0) return 0;
        const s = try e.original.slot(id);
        if (s.kind == .record) {
            if (id != root and src.eq(s.class.?.name, "TowerModel")) return id;
        } else if (!s.refs or s.kind == .dictionary) return id;
        if (e.visited[id] == root) return local[id];
        var owner = id;
        if (e.visited[id] != 0) {
            var duplicate = s.*;
            duplicate.values = try e.a.dupe(Value, s.values);
            owner = try (try e.insert(duplicate)).index();
        }
        local[id] = owner;
        e.visited[id] = root;
        for (s.values, 0..) |v, i| {
            if (s.class) |c| if (!c.links[i] or !nested(c.names[i])) continue;
            const old = try v.index();
            const next = try e.isolate(old, root, local);
            if (old == next) continue;
            const slot = &e.slots.items[owner];
            if (s.values.ptr == slot.values.ptr) slot.values = try e.a.dupe(Value, s.values);
            slot.values[i] = .{ .int = @intCast(next) };
        }
        return owner;
    }

    fn nested(key: Text) bool {
        return !src.eq(key, "mods") and !src.eq(key, "upgrades") and !src.eq(key, "childDependants");
    }

    // A tower's own modifiers stop at a different tower. That tower has
    // its own mod list and may also be referenced by several other parents.
    pub fn descendants(e: *Editor, tower: Record) ![]const Link {
        e.links.clearRetainingCapacity();
        try e.visit(tower.id, .{ .record = tower }, tower.id);
        return e.links.items;
    }

    fn visit(e: *Editor, id: u32, parent: Link, root: u32) anyerror!void {
        if (id == 0) return;
        if (id < e.visited.len) {
            if (e.visited[id] == root) return;
            e.visited[id] = root;
        }
        const s = try e.view.slot(id);
        if (s.kind != .record) {
            if (s.refs and s.kind != .dictionary) for (s.values) |v| try e.visit(try v.index(), parent, root);
            return;
        }
        const q = try e.view.record(id);
        if (id != root and q.is("TowerModel")) return;
        var link = parent;
        link.record = q;
        if (q.is("AbilityModel")) link.ability = q;
        if (q.is("WeaponModel")) link.weapon = q;
        if (q.is("ProjectileModel")) link.projectile = q;
        try e.links.append(e.a, link);
        for (s.values, q.class().links, q.class().names) |v, is_link, key| {
            if (!is_link or !nested(key)) continue;
            try e.visit(try v.index(), link, root);
        }
    }
};
