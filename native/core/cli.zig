const std = @import("std");
const Io = std.Io;

// Only the original OS argument and environment vectors cross the object
// boundary. Each object owns its I/O, allocator, and Zig error set.
const windows = @import("builtin").os.tag == .windows;
pub const Arg = if (windows) u16 else [*:0]const u8;
pub const Env = ?[*:null]const ?[*:0]const u8;

const Entry = fn (usize, [*]const Arg, Env) callconv(.c) ?[*:0]const u8;
const Command = fn (std.process.Init, []const [:0]const u8, *Io.Writer) anyerror!void;

pub fn invoke(init: std.process.Init, entry: *const Entry) void {
    const raw = init.minimal.args.vector;
    const env = if (windows) null else init.minimal.environ.block.slice.ptr;
    if (entry(raw.len, raw.ptr, env)) |message| {
        std.debug.print("error: {s}\n", .{message});
        std.process.exit(1);
    }
}

pub fn entryPoint(comptime command: Command) Entry {
    return struct {
        fn call(len: usize, argv: [*]const Arg, env: Env) callconv(.c) ?[*:0]const u8 {
            run(command, .{
                .args = .{ .vector = argv[0..len] },
                .environ = .{ .block = if (windows) .global else .{ .slice = std.mem.span(env.?) } },
            }) catch |err| return @errorName(err);
            return null;
        }
    }.call;
}

fn run(comptime command: Command, raw: std.process.Init.Minimal) !void {
    const heap = std.heap.page_allocator;
    var arena = std.heap.ArenaAllocator.init(heap);
    defer arena.deinit();
    const a = arena.allocator();
    var threaded: Io.Threaded = .init(heap, .{ .argv0 = .init(raw.args), .environ = raw.environ });
    defer threaded.deinit();
    var environ = try raw.environ.createMap(a);
    const io = threaded.io();
    var buffer: [65536]u8 = undefined;
    var file: Io.File.Writer = .init(.stdout(), io, &buffer);
    return command(.{
        .minimal = raw,
        .arena = &arena,
        .gpa = heap,
        .io = io,
        .environ_map = &environ,
        .preopens = try std.process.Preopens.init(a),
    }, try raw.args.toSlice(a), &file.interface);
}
