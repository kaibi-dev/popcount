//! The metadata reader inspects the Cpp2IL stub without loading its code.
//! Recover omitted ranges by original token, checked against the listings.
const std = @import("std");
const common = @import("common.zig");
const symbols = @import("symbols.zig");
const meta = @import("metadata.zig");
const src = @import("../assets/source.zig");
const Context = common.Context;
const Allocator = common.Allocator;
const Text = common.Text;
const Io = std.Io;
const eq = common.eq;

pub const Field = struct {
    name: Text,
    type: Text,
    offset: ?u32,
    pub fn less(_: void, x: Field, y: Field) bool {
        return x.offset.? < y.offset.?;
    }
};
pub const Method = struct {
    name: Text,
    token: u32,
    rva: u32,
    offset: u32,
    size: u32,
    instance: bool,
    result: Text,
    types: []const Text,
    parameters: []const ?Text,

    fn backing(m: *const Method, image: *const meta.Image) ?u32 {
        if (!m.instance or !src.has(m.name, "get_") or m.types.len != 0 or @as(usize, m.offset) + m.size > image.bytes.len) return null;
        const bytes = image.bytes[m.offset..][0..m.size];
        for ([_]Text{ "\x48\x8b\x81", "\x8b\x81", "\x0f\xb6\x81", "\xf3\x0f\x10\x81" }) |pattern| {
            if (src.has(bytes, pattern) and bytes.len > pattern.len + 4 and bytes[pattern.len + 4] == 0xc3) return meta.get(u32, bytes, pattern.len);
        }
        // A hidden Win64 return buffer moves the object to the second argument.
        if (src.has(bytes, "\x0f\x10\x82") and bytes.len >= 10 and src.has(bytes[7..], "\x48\x8b\xc1")) return meta.get(u32, bytes, 3);
        return null;
    }
};
pub const Type = struct {
    name: Text,
    parent: Text,
    fields: []Field,
    methods: []const Method,
    pub fn isValue(t: *const Type) bool {
        return eq(t.parent, "System.ValueType");
    }
    pub fn generic(t: *const Type) bool {
        return std.mem.findScalar(u8, t.name, '`') != null;
    }
    fn fixBackingFields(t: *Type, a: Allocator, image: *const meta.Image) !void {
        if (!t.generic() or t.isValue()) return;
        var offsets: std.StringHashMapUnmanaged(u32) = .empty;
        for (t.methods) |*method| if (method.backing(image)) |offset| {
            const name = try std.fmt.allocPrint(a, "<{s}>k__BackingField", .{method.name[4..]});
            try offsets.put(a, name, offset);
        };
        for (t.fields) |*f| if (f.offset == null or f.offset.? == 0) {
            f.offset = offsets.get(f.name);
        };
    }
};
pub const Types = std.StringArrayHashMapUnmanaged(Type);
pub const Alias = struct { owner: Text, method: *const Method, selected: bool };
pub const Aliases = std.AutoHashMapUnmanaged(u32, std.ArrayList(Alias));

pub fn load(c: Context, dump: Io.Dir, dir: Io.Dir, opts: symbols.Options, image: *const meta.Image) !Types {
    const stub = "input/cpp2il_dlls/Assembly-CSharp.dll";
    const reader = "tools/ReadIl2Cpp.cs";
    _ = try meta.checked(c, dump, stub, meta.stub_hash);
    const sha = src.sha256(try toolsFile(c, reader));
    const cache = try std.fmt.allocPrint(c.a, "metadata-{s}.jsonl", .{sha[0..12]});
    if (!try c.exists(dir, cache)) {
        const path = try c.absolute(opts.output.?);
        const stub_path = try c.absolute(try std.fs.path.join(c.a, &.{ opts.dump, stub }));
        var nonce: [8]u8 = undefined;
        c.io.random(&nonce);
        const temp = try std.fmt.allocPrint(c.a, "metadata-{x}.pending", .{&nonce});
        errdefer dir.deleteFile(c.io, temp) catch {};
        const output = try std.fs.path.join(c.a, &.{ path, temp });
        var env = try c.env.clone(c.a);
        try env.put("DOTNET_CLI_TELEMETRY_OPTOUT", "1");
        try env.put("NuGetAudit", "false");
        const cmd: Text = if (@import("builtin").os.tag == .windows) "dotnet.exe" else "dotnet";
        var proc = std.process.spawn(c.io, .{ .environ_map = &env, .argv = &.{ cmd, "run", "--file", try c.absolute(reader), "--", stub_path, output }, .stdin = .ignore, .stdout = .ignore, .create_no_window = true }) catch |err| {
            std.log.err("Could not start metadata reader with {s}", .{cmd});
            return err;
        };
        defer proc.kill(c.io);
        const status = try proc.wait(c.io);
        if (status != .exited or status.exited != 0) return error.MetadataReaderFailed;
        try dir.renamePreserve(temp, dir, cache, c.io);
    }
    var result = Types.empty;
    const bytes = try c.read(dir, cache, 128 * 1024 * 1024);
    var lines = std.mem.tokenizeAny(u8, bytes, "\r\n");
    while (lines.next()) |line| {
        var t = try std.json.parseFromSliceLeaky(Type, c.a, line, .{});
        if (result.contains(t.name)) return error.DuplicateType;
        try t.fixBackingFields(c.a, image);
        try result.put(c.a, t.name, t);
    }
    return result;
}
fn toolsFile(c: Context, path: Text) !Text {
    return common.cwd().readFileAlloc(c.io, path, c.a, .limited(1024 * 1024));
}

pub fn indexRanges(a: Allocator, index: *symbols.Index, types: *const Types, image: *const meta.Image) !Aliases {
    var aliases = Aliases.empty;
    var distinct: std.AutoHashMapUnmanaged(u32, void) = .empty;
    var recovered: u32 = 0;
    for (types.values()) |*t| for (t.methods) |*m| {
        var buf: [16]u8 = undefined;
        const token = try std.fmt.bufPrint(&buf, "0x{x}", .{m.token});
        const listed = index.methods.map.getPtr(token);
        if (listed) |row| {
            if (!eq(row.type, t.name) or !eq(row.method, m.name)) return error.MethodIdentityMismatch;
            if (try row.range()) |known| {
                if (known.rva != m.rva or known.offset != m.offset or known.size != m.size) return error.RangeMismatch;
            } else recovered += 1;
            if (m.size == 0 or m.offset == 0 or @as(usize, m.offset) + m.size > image.bytes.len) return error.InvalidMethodRange;
            row.rva = try std.fmt.allocPrint(a, "0x{X}", .{m.rva});
            row.offset = m.offset;
            row.size = m.size;
            row.pseudocode = try symbols.fileName(a, m.rva);
            try distinct.put(a, m.rva, {});
        }
        const group = try aliases.getOrPut(a, m.rva);
        if (!group.found_existing) group.value_ptr.* = .empty;
        try group.value_ptr.append(a, .{ .owner = t.name, .method = m, .selected = listed != null });
    };
    for (index.methods.map.values()) |m| if (m.rva == null and m.kind != .abstract) return error.MissingConcreteRange;
    if (recovered != (index.summary.withoutAddress orelse 0)) return error.RecoveryMismatch;
    index.binaryChecked = true;
    index.summary.recoveredAddresses = recovered;
    index.summary.withoutAddress = null;
    index.summary.distinctBodies = distinct.count();
    return aliases;
}

pub fn identifier(a: Allocator, name: Text) !Text {
    const output = try a.alloc(u8, name.len);
    var n: usize = 0;
    for (name) |ch| {
        if (ch & 0xc0 == 0x80) continue;
        output[n] = if (std.ascii.isAlphanumeric(ch)) ch else '_';
        n += 1;
    }
    const s = std.mem.trim(u8, output[0..n], "_");
    return if (s.len == 0) "unnamed" else s;
}
pub fn short(a: Allocator, name: Text) !Text {
    return identifier(a, if (std.mem.cutScalarLast(u8, name, '.')) |pair| pair[1] else name);
}
