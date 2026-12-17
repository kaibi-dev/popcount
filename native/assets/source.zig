//! Local, read-only access to the pinned dump and the installed bundles.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
pub const Text = []const u8;
pub const build = "27219645";
pub const version = "58.2";
pub const assembly_hash = "4ac7ccf8eae5f8cdd7d8167faeba3bb9071237036214c6cbbe247d2ae44ee836";
pub const model_hash = "75bc3072821f39acf21f2aac80de7b23c23af7f510074cb301c7ca5f99b532fc";
pub const game_data_hash = "907a192d598b29b651dd2c56c0dccf9bf4a79e4189e91d7e7907bff887f5a2f4";
pub const scripts_hash = "3dab8f449f1053cd372438335960e8684757231166ef6dde928bd9ba1c01c28a";
pub const bundles = "BloonsTD6_Data/StreamingAssets/aa/StandaloneWindows64/Full";

pub fn eq(l: Text, r: Text) bool {
    return std.mem.eql(u8, l, r);
}
pub fn has(s: Text, prefix: Text) bool {
    return std.mem.startsWith(u8, s, prefix);
}
pub fn contains(s: Text, value: Text) bool {
    return std.mem.find(u8, s, value) != null;
}
pub fn ends(s: Text, tail: Text) bool {
    return std.mem.endsWith(u8, s, tail);
}
pub fn trim(s: Text) Text {
    return std.mem.trim(u8, s, " \t\r\n");
}
pub fn bom(s: Text) Text {
    return if (has(s, "\xef\xbb\xbf")) s[3..] else s;
}

pub fn sha256(bytes: Text) [64]u8 {
    var buf: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &buf, .{});
    return std.fmt.bytesToHex(buf, .lower);
}

pub fn verify(data: Text, hash: Text) !void {
    if (!eq(&sha256(data), hash)) return error.WrongAssetBuild;
}

pub fn text(dir: Io.Dir, io: Io, a: Allocator, path: Text) !Text {
    return bom(try dir.readFileAlloc(io, path, a, .limited(16 * 1024 * 1024)));
}

pub fn checkDump(dir: Io.Dir, io: Io, a: Allocator) !void {
    const meta = try std.json.parseFromSliceLeaky(struct { steam_buildid: Text, gameassembly_dll_sha256: Text }, a, try text(dir, io, a, "dump-info.json"), .{ .ignore_unknown_fields = true });
    if (!eq(meta.steam_buildid, build) or !eq(meta.gameassembly_dll_sha256, assembly_hash)) return error.WrongEngineDump;
}

pub fn bundle(folder: Io.Dir, io: Io, a: Allocator, pattern: Text, expected: ?Text) !Text {
    var it = folder.iterate();
    var name: ?Text = null;
    while (try it.next(io)) |e| {
        if (e.kind != .file or !ends(e.name, ".bundle")) continue;
        if (if (has(pattern, "*")) std.mem.indexOf(u8, e.name, pattern[1..]) == null else !has(e.name, pattern)) continue;
        if (name != null) return error.AmbiguousBundle;
        name = try a.dupe(u8, e.name);
    }
    const data = try folder.readFileAlloc(io, name orelse return error.MissingBundle, a, .limited(256 * 1024 * 1024));
    if (expected) |hash| try verify(data, hash);
    return data;
}
