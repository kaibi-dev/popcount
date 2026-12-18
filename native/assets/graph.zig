//! Borrowed references into the installed GameModel. Primitive integers
//! remain integers until a caller requests a specific reference field.
const std = @import("std");
const src = @import("source.zig");
const Text = src.Text;
const Allocator = std.mem.Allocator;

pub const Value = union(enum) {
    none,
    int: i32,
    float: f32,
    boolean: bool,
    string: Text,
    tuple: []const Value,

    pub fn is(v: Value, expected: Text) bool {
        return v == .string and src.eq(v.string, expected);
    }
    pub fn text(v: Value) !Text {
        return if (v == .string) v.string else error.ExpectedString;
    }
    pub fn number(v: Value) !f32 {
        return switch (v) {
            .int => |i| @floatFromInt(i),
            .float => |f| f,
            else => error.ExpectedNumber,
        };
    }
    pub fn integer(v: Value) !i32 {
        return if (v == .int) v.int else error.ExpectedInteger;
    }
    pub fn flag(v: Value) !bool {
        return if (v == .boolean) v.boolean else error.ExpectedBoolean;
    }
    pub fn index(v: Value) !u32 {
        const n = try v.integer();
        if (n < 0) return error.InvalidReference;
        return @intCast(n);
    }
    pub fn truth(v: Value) bool {
        return switch (v) {
            .none => false,
            .int => |n| n != 0,
            .float => |n| n != 0,
            .string => |s| s.len != 0,
            .tuple => |xs| xs.len != 0,
            .boolean => |b| b,
        };
    }
    pub fn pair(v: Value) ![2]Value {
        if (v != .tuple or v.tuple.len != 2) return error.ExpectedPair;
        return v.tuple[0..2].*;
    }
    pub fn jsonStringify(v: Value, w: *std.json.Stringify) std.json.Stringify.Error!void {
        switch (v) {
            .none => try w.write(null),
            .float => |f| try w.write(@as(f64, f)),
            inline else => |x| try w.write(x),
        }
    }
};

pub const Class = struct {
    name: Text,
    names: []const Text,
    links: []const bool,
    offsets: std.StringHashMapUnmanaged(u32) = .empty,
    pub fn init(a: Allocator, spec: @import("layout.zig").Record) !Class {
        var n: usize = 0;
        for (spec.passes) |fields| n += fields.len;
        const names = try a.alloc(Text, n);
        const links = try a.alloc(bool, n);
        var class = Class{ .name = spec.name, .names = names, .links = links };
        try class.offsets.ensureTotalCapacity(a, @intCast(n));
        var i: u32 = 0;
        for (spec.passes) |fields| for (fields) |field| {
            const entry = class.offsets.getOrPutAssumeCapacity(field.name);
            if (entry.found_existing) return error.DuplicateField;
            entry.value_ptr.* = i;
            names[i] = field.name;
            // Collection and record links share the integer encoding used
            // for scalar ids, enums and counters. Follow declarations only.
            const t = field.declared;
            links[i] = src.eq(field.fmt, "i") and
                (std.mem.endsWith(u8, t, "Model") or std.mem.endsWith(u8, t, "[]") or
                    std.mem.startsWith(u8, t, "List<") or std.mem.startsWith(u8, t, "Dictionary<") or
                    src.eq(t, "Curve") or src.eq(t, "AnimationCurve"));
            i += 1;
        };
        return class;
    }
};

pub const Slot = struct {
    class: ?*const Class = null,
    values: []Value = &.{},
    kind: enum { empty, record, array, list, dictionary } = .empty,
    refs: bool = false,
};

pub const Record = struct {
    graph: *const Graph,
    id: u32,
    pub fn class(r: Record) *const Class {
        return r.graph.nodes[r.id].class.?;
    }
    pub fn kind(r: Record) Text {
        return r.class().name;
    }
    pub fn is(r: Record, name_: Text) bool {
        return src.eq(r.kind(), name_);
    }
    pub fn has(r: Record, key: Text) bool {
        return r.class().offsets.contains(key);
    }
    pub fn value(r: Record, key: Text) Value {
        const off = r.class().offsets.get(key) orelse return .none;
        return r.graph.nodes[r.id].values[off];
    }
    pub fn name(r: Record) Text {
        return r.value("_name").text() catch "";
    }
    pub fn number(r: Record, key: Text) !f32 {
        return r.value(key).number();
    }
    pub fn int(r: Record, key: Text) !i32 {
        errdefer std.log.err("Expected integer at {s}[{d}].{s}", .{ r.kind(), r.id, key });
        return r.value(key).integer();
    }
    pub fn flag(r: Record, key: Text) !bool {
        return r.value(key).flag();
    }
    pub fn text(r: Record, key: Text) !Text {
        return r.value(key).text();
    }
    pub fn child(r: Record, key: Text) !?Record {
        const id = try r.value(key).index();
        if (id == 0) return null;
        return try r.graph.record(id);
    }
    pub fn values(r: Record, key: Text) ![]const Value {
        const id = try r.value(key).index();
        if (id == 0) return &.{};
        const node = try r.graph.slot(id);
        if (node.kind == .record) return error.ExpectedCollection;
        return node.values;
    }
    pub fn children(r: Record, key: Text) !Children {
        const id = try r.value(key).index();
        if (id == 0) return .{ .graph = r.graph, .items = &.{} };
        const node = try r.graph.slot(id);
        if (!node.refs or node.kind == .dictionary) return error.ExpectedReferences;
        return .{ .graph = r.graph, .items = node.values };
    }
    pub fn find(r: Record, key: Text, kind_: Text) !?Record {
        var it = try r.children(key);
        while (try it.next()) |row| if (row.is(kind_)) return row;
        return null;
    }
    pub fn behavior(r: Record, k: Text) !?Record {
        return r.find("behaviors", k);
    }
    pub fn fallback(r: Record, key: Text, default: Value) Value {
        return if (r.has(key)) r.value(key) else default;
    }
    pub fn any(r: Record, names: []const Text) bool {
        for (names) |key| if (r.is(key)) return true;
        return false;
    }
    pub fn require(r: Record, key: Text) !Record {
        return try r.child(key) orelse error.MissingChild;
    }
    pub fn list(r: Record) !Children {
        return r.children("behaviors");
    }
    pub fn only(r: Record, key: Text) !?Record {
        var it = try r.children(key);
        const first = try it.next();
        if (try it.next() != null) return null;
        return first;
    }
    pub fn contains(r: Record, key: Text, needle: Text) !bool {
        for (try r.values(key)) |v| if (v.is(needle)) return true;
        return false;
    }
    pub fn truth(r: Record, key: Text) bool {
        return r.value(key).truth();
    }
    pub fn frames(r: Record, key: Text) !i32 {
        return @import("output.zig").ticks(try r.number(key), 0);
    }
    pub fn jsonStringify(r: Record, w: *std.json.Stringify) std.json.Stringify.Error!void {
        try w.beginObject();
        try w.objectField("index");
        try w.write(r.id);
        try w.objectField("kind");
        try w.write(r.kind());
        try w.objectField("fields");
        try w.beginObject();
        for (r.class().names, r.graph.nodes[r.id].values) |key, v| {
            try w.objectField(key);
            try w.write(v);
        }
        try w.endObject();
        try w.endObject();
    }
};

pub const Children = struct {
    graph: *const Graph,
    items: []const Value,
    pub fn next(it: *Children) !?Record {
        while (it.items.len != 0) {
            const id = try it.items[0].index();
            it.items = it.items[1..];
            if (id != 0) return try it.graph.record(id);
        }
        return null;
    }
    pub fn count(it: Children) !usize {
        var iter = it;
        var total: usize = 0;
        while (try iter.next()) |_| total += 1;
        return total;
    }
};

pub const Report = struct {
    build: Text = src.build,
    source: Text = "base",
    bundleHash: Text = src.model_hash,
    slots: usize,
    records: usize,
    types: usize,
    towers: usize,
    bloons: usize,
    upgrades: usize,
    towerSet: usize,
    heroSet: usize,
    allKnowledge: usize,
    freeplayGroups: usize,
};

pub const Graph = struct {
    nodes: []const Slot,
    root_id: u32,
    records: usize,
    types: usize,

    pub fn slot(g: *const Graph, id: u32) !*const Slot {
        if (id == 0 or id >= g.nodes.len) return error.InvalidReference;
        return &g.nodes[id];
    }
    pub fn record(g: *const Graph, id: u32) !Record {
        if ((try g.slot(id)).kind != .record) return error.ExpectedRecord;
        return .{ .graph = g, .id = id };
    }
    pub fn root(g: *const Graph) Record {
        return .{ .graph = g, .id = g.root_id };
    }
    pub fn named(g: *const Graph, field: Text, key: Text) !Record {
        var it = try g.root().children(field);
        while (try it.next()) |row| if (src.eq(row.name(), key)) return row;
        return error.UnknownGameModel;
    }
    pub fn report(g: *const Graph) !Report {
        const r = g.root();
        return .{
            .slots = g.nodes.len,
            .records = g.records,
            .types = g.types,
            .towers = try (try r.children("towers")).count(),
            .bloons = try (try r.children("bloons")).count(),
            .upgrades = try (try r.children("upgrades")).count(),
            .towerSet = try (try r.children("towerSet")).count(),
            .heroSet = try (try r.children("heroSet")).count(),
            .allKnowledge = try (try r.children("allKnowledge")).count(),
            .freeplayGroups = try (try r.children("freeplayGroups")).count(),
        };
    }
};

pub const Index = struct {
    by_name: std.StringHashMapUnmanaged(Record) = .empty,
    pub fn init(a: Allocator, g: *const Graph, key: Text) !Index {
        var index = Index{};
        var it = try g.root().children(key);
        try index.by_name.ensureTotalCapacity(a, @intCast(it.items.len));
        while (try it.next()) |r| index.by_name.putAssumeCapacity(r.name(), r);
        return index;
    }
    pub fn get(index: *const Index, name: Text) !Record {
        return index.by_name.get(name) orelse error.UnknownGameModel;
    }
};
