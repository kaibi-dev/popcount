//! Compare observer fields before simulation-specific projection. Numerical
//! observations use Unity's f32 representation, not a tolerance. Preserve
//! differences in order and null/empty shape separately from value mismatches.
const std = @import("std");
const common = @import("common.zig");
const out = common.out;
const Text = common.Text;
const Node = common.Node;
const eq = common.eq;
const Allocator = common.Allocator;
pub const Section = enum { settings, shop, towers, upgrades, attacks, weapons, layers, paths, coordinates, rounds, income };
pub const Kind = enum { value, order, shape, omitted, missing, additional, unsupported };
const Counts = struct {
    records: usize = 0,
    fields: usize = 0,
    value: usize = 0,
    order: usize = 0,
    shape: usize = 0,
    omitted: usize = 0,
    missing: usize = 0,
    additional: usize = 0,
    unsupported: usize = 0,
};
const Example = struct { path: Text, observed: std.json.Value, compiled: std.json.Value };
const Group = struct {
    section: Section,
    field: Text,
    kind: Kind,
    count: usize = 0,
    examples: std.ArrayList(Example) = .empty,
};

fn same(left: Node, right: Node) bool {
    if (left.v == .integer and right.v == .integer) return left.v.integer == right.v.integer;
    if ((left.v == .integer or left.v == .float) and (right.v == .integer or right.v == .float)) {
        const x = left.number(f32) catch return false;
        const y = right.number(f32) catch return false;
        return @as(u32, @bitCast(x)) == @as(u32, @bitCast(y));
    }
    if (left.v == .array and right.v == .array) {
        const l = left.list() catch return false;
        const r = right.list() catch return false;
        if (l.len != r.len) return false;
        for (l, r) |x, y| if (!same(x, y)) return false;
        return true;
    }
    if (left.v == .object and right.v == .object) {
        if (left.v.object.count() != right.v.object.count()) return false;
        for (left.v.object.keys()) |key| if (!right.has(key) or !same(left.get(key), right.get(key))) return false;
        return true;
    }
    return common.equal(left, right);
}

pub const Report = struct {
    c: common.Context,
    detail: ?*std.Io.Writer = null,
    examples: usize = 2,
    source_view: bool = false,
    counts: [std.meta.fieldNames(Section).len]Counts = @splat(.{}),
    groups: std.StringArrayHashMapUnmanaged(Group) = .empty,

    pub fn row(r: *Report, section: Section) void {
        r.counts[@backingInt(section)].records += 1;
    }

    pub fn issue(r: *Report, section: Section, key: Text, kind: Kind, path: Text, observed: Node, compiled: Node) !void {
        const a = r.c.a;
        const counts = &r.counts[@backingInt(section)];
        switch (kind) {
            inline else => |metric| @field(counts, @tagName(metric)) += 1,
        }
        var name: [256]u8 = undefined;
        const label = try std.fmt.bufPrint(&name, "{s}.{s}.{s}", .{ @tagName(section), key, @tagName(kind) });
        const entry = try r.groups.getOrPut(a, label);
        if (!entry.found_existing) {
            entry.key_ptr.* = try a.dupe(u8, label);
            entry.value_ptr.* = .{ .section = section, .field = try a.dupe(u8, key), .kind = kind };
        }
        const group = entry.value_ptr;
        group.count += 1;
        if (r.detail) |w| try @import("../offline/rollout.zig").line(w, .{
            .section = section,
            .field = key,
            .kind = kind,
            .path = path,
            .observed = observed.v,
            .compiled = compiled.v,
        });
        // Compiler output lives in a reusable per-tower arena.
        if (group.examples.items.len < r.examples) try group.examples.append(a, .{
            .path = try a.dupe(u8, path),
            .observed = (try r.c.clone(observed)).v,
            .compiled = (try r.c.clone(compiled)).v,
        });
    }

    pub fn compare(r: *Report, section: Section, path: Text, key: Text, left: Node, right: Node) !void {
        r.counts[@backingInt(section)].fields += 1;
        if (same(left, right)) return;
        const empty = (!left.exists() and right.v == .array and !right.nonempty()) or
            (!right.exists() and left.v == .array and !left.nonempty());
        try r.issue(section, key, if (empty) .shape else .value, path, left, right);
    }

    pub fn fields(r: *Report, section: Section, path: Text, observed: Node, compiled: Node, skip: []const Text) !void {
        r.row(section);
        next: for (try observed.keys()) |key| {
            for (skip) |excluded| if (eq(excluded, key)) continue :next;
            if (!compiled.has(key)) {
                try r.issue(section, key, .omitted, path, observed.get(key), .{});
                continue;
            }
            try r.compare(section, path, key, observed.get(key), compiled.get(key));
        }
    }

    /// Pair by name and occurrence. Report reordered rows without comparing
    /// unrelated weapons or creating a cascade after one missing child.
    pub fn children(r: *Report, a: Allocator, section: Section, path: Text, observed: Node, compiled: Node, id: Text) anyerror!void {
        const rows = try observed.list();
        const others = try compiled.list();
        const used = try a.alloc(bool, others.len);
        @memset(used, false);
        for (rows, 0..) |item, i| {
            const name = try item.str(id);
            const label = try std.fmt.allocPrint(a, "{s}/{s}[{d}] {s}", .{ path, @tagName(section), i, name });
            for (others, 0..) |candidate, j| {
                if (used[j] or !candidate.get(id).is(name)) continue;
                used[j] = true;
                if (i != j) try r.issue(section, id, .order, label, try out.node(a, i), try out.node(a, j));
                const skip: []const Text = if (section == .attacks) &.{"weapons"} else &.{};
                try r.fields(section, label, item, candidate, skip);
                if (section == .attacks) try r.children(a, .weapons, label, item.get("weapons"), candidate.get("weapons"), "name");
                break;
            } else try r.issue(section, id, .missing, label, item.get(id), .{});
        }
        for (others, used) |candidate, matched| if (!matched) try r.issue(section, id, .additional, path, .{}, candidate.get(id));
    }

    pub fn write(r: *Report, meta: Node) !void {
        var counts = out.object();
        inline for (std.meta.fieldNames(Section), r.counts) |name, count| try out.put(r.c.a, &counts, name, count);
        var issues = out.array(r.c.a);
        for (r.groups.values()) |group| try out.add(r.c.a, &issues, .{
            .section = group.section,
            .field = group.field,
            .kind = group.kind,
            .count = group.count,
            .examples = group.examples.items,
        });
        try r.c.line(try out.node(r.c.a, .{ .schema = 1, .view = @as(Text, if (r.source_view) "observer-fields" else "simulation-inputs"), .preset = meta, .sections = counts, .differences = issues, .exact = r.groups.count() == 0 }));
    }
};
