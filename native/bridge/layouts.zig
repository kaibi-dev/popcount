//! Build readable Ghidra data types and dispatch tables for one namespace.
//! Unknown or ambiguous value types remain opaque.
const std = @import("std");
const tools = @import("common.zig");
const src = @import("../assets/source.zig");
const symbols = @import("symbols.zig");
const metadata = @import("metadata.zig");
const signatures = @import("signatures.zig");
const Allocator = tools.Allocator;
const Text = tools.Text;
const Writer = std.Io.Writer;
const eq = tools.eq;
const allocPrint = std.fmt.allocPrint;
const identifier = signatures.identifier;
const base = 0x138;
const Labels = std.StringHashMapUnmanaged(Text);

fn primitive(s: Text) ?Text {
    const list = .{ .Boolean = "bool", .Byte = "u8", .SByte = "i8", .Char = "u16", .UInt16 = "u16", .Int16 = "i16", .Int32 = "i32", .UInt32 = "u32", .Int64 = "i64", .UInt64 = "u64", .Double = "f64", .Single = "f32", .IntPtr = "void*", .UIntPtr = "void*", .Void = "void" };
    inline for (comptime std.meta.fieldNames(@TypeOf(list))) |name| if (eq(s, "System." ++ name)) return @field(list, name);
    return null;
}

pub const Layout = struct {
    a: Allocator,
    types: *const signatures.Types,
    slots: *const symbols.Types,
    blob: *const metadata.Blob,
    labels: Labels = .empty,
    tables: Labels = .empty,
    cache: Labels = .empty,

    fn verify(v: *const Layout, owner: Text, offset: u32, expected: Text) !void {
        const t = v.slots.get(owner) orelse return error.MissingVirtualType;
        for (0..t.count) |i| {
            const f = try t.method(v.blob, @intCast(i));
            if (f.slot != null and f.slot.? == (offset - base) / 16 and eq(f.name, expected)) return;
        }
        return error.WrongVirtualMethod;
    }
    fn select(v: *Layout, ns: symbols.Namespace) ![]const Text {
        try v.verify("Assets.Scripts.Simulation.Towers.Tower", 0x2a8, "AddMutator");
        try v.verify("Assets.Scripts.Simulation.Towers.Projectiles.Projectile", 0x7e8, "set_target");
        try v.verify("Assets.Scripts.Simulation.Objects.CommonBehaviorProxy`1", 0x828, "get_Position");
        const prefix = try allocPrint(v.a, "Assets.Scripts.{s}.", .{@tagName(ns)});
        var counts: std.StringHashMapUnmanaged(usize) = .empty;
        var all: std.ArrayList(Text) = .empty;
        for (v.types.values()) |*t| {
            if (!eq(t.name, "Assets.Scripts.ObjectId")) {
                if (t.generic() or eq(t.parent, "System.Enum")) continue;
                if (!src.has(t.name, "Assets.Scripts.Simulation.") and !src.has(t.name, "Assets.Scripts.Models.") and !src.has(t.name, prefix)) continue;
            }
            const label = try signatures.short(v.a, t.name);
            const n = try counts.getOrPut(v.a, label);
            n.value_ptr.* = if (n.found_existing) n.value_ptr.* + 1 else 1;
            try v.labels.put(v.a, t.name, label);
            try all.append(v.a, t.name);
        }
        var it = v.labels.iterator();
        while (it.next()) |pair| if (counts.get(pair.value_ptr.*).? > 1) {
            pair.value_ptr.* = try identifier(v.a, pair.key_ptr.*);
        };
        std.mem.sortUnstable(Text, all.items, {}, @import("../ingest/digest.zig").less);
        return all.items;
    }

    pub fn resolve(v: *Layout, key: Text) anyerror!Text {
        if (v.cache.get(key)) |result| return result;
        const result: Text = blk: {
            if (src.ends(key, "*")) break :blk try allocPrint(v.a, "{s}*", .{try v.resolve(key[0 .. key.len - 1])});
            if (primitive(key)) |value| break :blk value;
            const t = v.types.getPtr(key) orelse break :blk "void*";
            if (t.generic()) break :blk "void*";
            if (eq(t.parent, "System.Enum")) {
                if (t.fields.len == 0 or eq(t.fields[0].type, key)) return error.InvalidEnum;
                break :blk try v.resolve(t.fields[0].type);
            }
            const name = v.labels.get(key) orelse break :blk "void*";
            if (t.isValue()) break :blk name;
            break :blk try allocPrint(v.a, "{s}*", .{name});
        };
        try v.cache.put(v.a, key, result);
        return result;
    }
    const Virtual = std.AutoArrayHashMapUnmanaged(u16, Text);
    fn table(v: *Layout, a: Allocator, w: *Writer, slots: *const Virtual) !Text {
        const keys = try a.dupe(u16, slots.keys());
        std.mem.sortUnstable(u16, keys, {}, std.sort.asc(u16));
        var buf: Writer.Allocating = .init(a);
        for (keys) |slot| {
            const pos: usize = base + 16 * @as(usize, slot);
            const name = slots.get(slot).?;
            try buf.writer.print("\t{d}\tvoid*\t{s}_{d}\t{d}\tvoid*\t{s}_{d}_info", .{ pos, name, slot, pos + 8, name, slot });
        }
        if (v.tables.get(buf.written())) |id| return id;
        const id = try allocPrint(v.a, "VirtualMethods_{d}", .{v.tables.count()});
        try w.print("{s}\t0{s}\n", .{ id, buf.written() });
        try v.tables.put(v.a, try v.a.dupe(u8, buf.written()), id);
        return id;
    }
    fn write(v: *Layout, a: Allocator, w: *Writer, owner: Text) !void {
        var inherited: std.ArrayList(signatures.Field) = .empty;
        var virtual = Virtual.empty;
        var key = owner;
        var depth: u32 = 0;
        while (v.types.getPtr(key)) |t| {
            depth += 1;
            if (depth > 256) return error.InheritanceCycle;
            if (v.slots.get(key)) |group| {
                for (0..group.count) |i| {
                    const method = try group.method(v.blob, @intCast(i));
                    const slot = method.slot orelse continue;
                    if (!virtual.contains(slot)) try virtual.put(a, slot, try identifier(a, method.name));
                }
            }
            for (t.fields) |f| if (f.offset != null) try inherited.append(a, f);
            key = t.parent;
        }
        @import("../core/stable_sort.zig").sort(signatures.Field, inherited.items, {}, signatures.Field.less);
        const value = v.types.getPtr(owner).?.isValue();
        const klass = if (!value and virtual.count() != 0) try v.table(a, w, &virtual) else null;
        var used: std.StringHashMapUnmanaged(void) = .empty;
        try w.print("{s}\t{d}", .{ v.labels.get(owner).?, @intFromBool(value) });
        if (klass) |id| {
            try w.print("\t0\t{s}*\tklass", .{id});
            try used.put(a, "klass", {});
        }
        for (inherited.items) |f| {
            const key_name = try identifier(a, try std.mem.replaceOwned(u8, a, f.name, "k__BackingField", ""));
            if (used.contains(key_name)) continue;
            try used.put(a, key_name, {});
            try w.print("\t{d}\t{s}\t{s}", .{ f.offset.?, try v.resolve(f.type), key_name });
        }
        try w.writeByte('\n');
    }
    pub fn fields(v: *Layout, ns: symbols.Namespace) !Text {
        const names = try v.select(ns);
        var buf: Writer.Allocating = .init(v.a);
        var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer scratch.deinit();
        for (names) |owner| {
            _ = scratch.reset(.retain_capacity);
            try v.write(scratch.allocator(), &buf.writer, owner);
        }
        return buf.written();
    }
};
