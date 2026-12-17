//! Read UnityFS 8 archives for this build. All offsets stay relative to a
//! bounded slice. Only the serialized-file entries reach the object reader.
const std = @import("std");
const mem = std.mem;
const src = @import("source.zig");
const Allocator = mem.Allocator;
const Text = src.Text;

pub const Cursor = struct {
    data: Text,
    pos: usize = 0,

    pub fn take(c: *Cursor, len: usize) !Text {
        if (len > c.data.len - c.pos) return error.TruncatedBundle;
        defer c.pos += len;
        return c.data[c.pos..][0..len];
    }
    pub fn big(c: *Cursor, comptime T: type) !T {
        return mem.readInt(T, (try c.take(@sizeOf(T)))[0..@sizeOf(T)], .big);
    }
    pub fn le(c: *Cursor, comptime T: type) !T {
        return mem.readInt(T, (try c.take(@sizeOf(T)))[0..@sizeOf(T)], .little);
    }
    pub fn count(c: *Cursor, max: usize) !usize {
        const n = try c.le(u32);
        if (n > max) return error.InvalidCollectionSize;
        return n;
    }
    pub fn pad(c: *Cursor, comptime alignment: usize) !void {
        _ = try c.take(mem.alignForward(usize, c.pos, alignment) - c.pos);
    }
    pub fn string(c: *Cursor) !Text {
        const len = mem.findScalar(u8, c.data[c.pos..], 0) orelse return error.UnterminatedString;
        const s = (try c.take(len + 1))[0..len];
        if (!std.unicode.utf8ValidateSlice(s)) return error.InvalidString;
        return s;
    }
    pub fn range(data: Text, base: u64, len: u64) !Text {
        if (base > data.len or len > data.len - base) return error.InvalidFileRange;
        return data[base..][0..len];
    }
};

fn run(c: *Cursor, len: usize) !usize {
    var n = len;
    if (n == 15) while (true) {
        const v = try c.le(u8);
        n += v;
        if (v != 255) break;
    };
    return n;
}

fn unpack(raw: Text, out: []u8, flags: u32) !void {
    switch (flags & 63) {
        0 => {
            if (out.len != raw.len) return error.InvalidUncompressedSize;
            @memcpy(out, raw);
            return;
        },
        2, 3 => {},
        else => return error.UnsupportedCompression,
    }
    var c = Cursor{ .data = raw };
    var written: usize = 0;
    while (c.pos < raw.len) {
        const token = try c.le(u8);
        const n = try run(&c, token >> 4);
        if (n > out.len - written) return error.InvalidLiteralLength;
        @memcpy(out[written..][0..n], try c.take(n));
        written += n;
        if (c.pos == raw.len) break;
        const distance = try c.le(u16);
        if (distance == 0 or distance > written) return error.InvalidBackReference;
        var length = 4 + try run(&c, token & 15);
        if (length > out.len - written) return error.InvalidMatchLength;
        // A run can repeat its own output. Grow the available prefix after
        // each copy so no individual memcpy overlaps.
        const source: usize = written - distance;
        while (length > 0) {
            const step = @min(length, written - source);
            @memcpy(out[written..][0..step], out[source..][0..step]);
            length -= step;
            written += step;
        }
    }
    if (written != out.len) return error.IncompleteBlock;
}

pub const File = struct { name: Text, data: Text };
pub fn files(a: Allocator, bytes: Text) ![]const File {
    var source = Cursor{ .data = bytes };
    if (!src.eq(try source.string(), "UnityFS") or try source.big(u32) != 8) return error.UnsupportedBundle;
    _ = try source.string();
    if (!src.eq(try source.string(), "6000.3.28f1")) return error.UnsupportedUnityVersion;
    if (try source.big(u64) != bytes.len) return error.InvalidBundleLength;
    const compressed = try source.big(u32);
    const uncompressed = try source.big(u32);
    const flags = try source.big(u32);
    if (uncompressed > 16 * 1024 * 1024 or flags & 0xc0 != 0x40) return error.UnsupportedBlockLayout;
    try source.pad(16);
    const table = try a.alloc(u8, uncompressed);
    try unpack(try source.take(compressed), table, flags);
    if (flags & 0x200 != 0) try source.pad(16);
    var c = Cursor{ .data = table };
    _ = try c.take(16);
    const count = try c.big(u32);
    if (count > 16384) return error.TooManyBlocks;
    const Block = struct { len: u32, stored: u32, flags: u16 };
    const blocks = try a.alloc(Block, count);
    var total: usize = 0;
    for (blocks) |*blk| {
        blk.* = .{ .len = try c.big(u32), .stored = try c.big(u32), .flags = try c.big(u16) };
        total += blk.len;
        if (total > 256 * 1024 * 1024) return error.BundleTooLarge;
    }
    const output = try a.alloc(u8, total);
    var at: usize = 0;
    for (blocks) |blk| {
        try unpack(try source.take(blk.stored), output[at..][0..blk.len], blk.flags);
        at += blk.len;
    }
    const entries = try c.big(u32);
    if (entries > 4096) return error.TooManyFiles;
    var list: std.ArrayList(File) = .empty;
    for (0..entries) |_| {
        const off = try c.big(u64);
        const size = try c.big(u64);
        const mask = try c.big(u32);
        const name = try c.string();
        const data = try Cursor.range(output, off, size);
        if (mask & 4 != 0) try list.append(a, .{ .name = name, .data = data });
    }
    if (c.pos != table.len or list.items.len == 0) return error.InvalidBundleDirectory;
    return list.items;
}
