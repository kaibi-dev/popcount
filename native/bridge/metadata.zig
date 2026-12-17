//! Build-specific v39 metadata tables and Windows PE address translation.
//! Only operate on the pinned pair. Files are data, never loaded as code.
const std = @import("std");
const common = @import("common.zig");
const src = @import("../assets/source.zig");
const Text = common.Text;
const Context = common.Context;
const Allocator = common.Allocator;
const global_hash = "627bad3e9c18de68d672220e366a50248e6b09854c8be0ce5a8e90a88356dc58";
pub const stub_hash = "622c5a20006af30df597e0c933fd2e946e4031f2336441fc052750122eced0cb";

pub fn checked(c: Context, dir: std.Io.Dir, path: Text, hash: Text) !Text {
    const data = try dir.readFileAlloc(c.io, path, c.a, .limited(256 * 1024 * 1024));
    try src.verify(data, hash);
    return data;
}
pub fn get(comptime T: type, bytes: Text, offset: usize) T {
    return std.mem.readInt(T, bytes[offset..][0..@sizeOf(T)], .little);
}
pub const Table = struct {
    bytes: Text,
    count: u32,
    pub fn row(self: Table, index: usize) !Text {
        if (index >= self.count or self.bytes.len % self.count != 0) return error.InvalidMetadataRow;
        const n = self.bytes.len / self.count;
        return self.bytes[index * n ..][0..n];
    }
};

pub const Blob = struct {
    tables: [31]Table = undefined,
    by_type: std.AutoHashMapUnmanaged(u32, u32) = .empty,
    first: u32,
    end: u32,

    pub fn load(c: Context, dump: std.Io.Dir) !Blob {
        const info = try c.json(dump, "dump-info.json", 1024 * 1024);
        if (!info.get("steam_buildid").is(src.build) or try info.read(u32, "il2cpp_metadata_version") != 39) return error.UnsupportedDump;
        const bytes = try checked(c, dump, "input/metadata/global-metadata.dat", global_hash);
        var b = Blob{ .first = 0, .end = 0 };
        for (&b.tables, 0..) |*table, i| {
            const offset = 8 + i * 12;
            const pos = get(u32, bytes, offset);
            table.* = .{ .bytes = bytes[pos..][0..get(u32, bytes, offset + 4)], .count = get(u32, bytes, offset + 8) };
        }
        const image = try b.tables[20].row(0);
        if (!src.eq(b.string(get(u32, image, 0)), "Assembly-CSharp.dll")) return error.WrongImage;
        b.first = get(u16, image, 8);
        b.end = b.first + get(u16, image, 10);
        try b.by_type.ensureTotalCapacity(c.a, b.tables[19].count);
        for (0..b.tables[19].count) |i| {
            const d = try b.tables[19].row(i);
            b.by_type.putAssumeCapacityNoClobber(get(u32, d, 8), @intCast(i));
        }
        return b;
    }
    pub fn string(b: *const Blob, offset: u32) Text {
        return std.mem.sliceTo(b.tables[2].bytes[offset..], 0);
    }
    pub fn typeName(b: *const Blob, a: Allocator, index: u32, qualified: bool) !Text {
        const d = try b.tables[19].row(index);
        const name = b.string(get(u32, d, 0));
        const declaring = get(u32, d, 12);
        if (declaring == 0xffffffff) {
            if (!qualified) return name;
            return std.fmt.allocPrint(a, "{s}.{s}", .{ b.string(get(u32, d, 4)), name });
        }
        const parent = try b.typeName(a, b.by_type.get(declaring) orelse return error.MissingDeclaringType, qualified);
        return std.fmt.allocPrint(a, "{s}{c}{s}", .{ parent, @as(u8, if (qualified) '+' else '.'), name });
    }
};

pub const Image = struct {
    bytes: Text,
    sections: Text,
    unwind: Text,
    registration: [16]u64 = undefined,
    pub const base: u64 = 0x180000000;

    pub fn load(c: Context, path: Text) !Image {
        const game = try common.cwd().openDir(c.io, path, .{});
        defer game.close(c.io);
        const bytes = try checked(c, game, "GameAssembly.dll", src.assembly_hash);
        const pe = get(u32, bytes, 60);
        const opt = pe + 24;
        if (get(u64, bytes, opt + 24) != base) return error.UnknownImageBase;
        const start = opt + get(u16, bytes, pe + 20);
        const count: usize = get(u16, bytes, pe + 6);
        var result = Image{ .bytes = bytes, .sections = bytes[start..][0 .. count * 40], .unwind = undefined };
        for (&result.registration, 0..) |*word, i| word.* = get(u64, bytes, 0x4f67300 + 8 * i);
        const at = try result.offset(base + get(u32, bytes, opt + 136));
        result.unwind = bytes[at..][0..get(u32, bytes, opt + 140)];
        return result;
    }
    pub fn offset(self: *const Image, addr: u64) !usize {
        if (addr < base) return error.UnknownPePointer;
        const rva = addr - base;
        var i: usize = 12;
        while (i < self.sections.len) : (i += 40) {
            const first = get(u32, self.sections, i);
            if (rva >= first and rva - first < get(u32, self.sections, i + 4)) return get(u32, self.sections, i + 8) + (rva - first);
        }
        return error.UnknownPePointer;
    }
    pub fn read(self: *const Image, comptime T: type, addr: u64) !T {
        const pos = try self.offset(addr);
        if (pos + @sizeOf(T) > self.bytes.len) return error.UnknownPePointer;
        return get(T, self.bytes, pos);
    }
    pub fn end(self: *const Image, rva: u32) ?u32 {
        var lo: usize = 0;
        var hi = self.unwind.len / 12;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            const key = get(u32, self.unwind, mid * 12);
            if (rva == key) return get(u32, self.unwind, mid * 12 + 4);
            if (rva < key) hi = mid else lo = mid + 1;
        }
        return null;
    }
};
