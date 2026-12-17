//! Reuse a decoded catalog across adjacent recordings, but never carry
//! a match, tower ID mapping or evidence reader into the next replay.
const std = @import("std");
const calibration = @import("calibration.zig");
const Catalog = @import("../catalog/catalog.zig").Catalog;
const line = @import("../offline/rollout.zig").line;
const Text = []const u8;
const Io = std.Io;
const Case = struct {
    catalog: Text,
    trace: Text,
    frames: ?Text = null,
    reference: ?Text = null,
    level: @import("reference.zig").Level = .standard,
    continuity: ?bool = null,
    collect: ?bool = null,
};

fn open(io: Io, path: Text, metadata: *Text) !*Catalog {
    const bytes = try Io.Dir.cwd().readFileAlloc(io, path, std.heap.page_allocator, .limited(512 * 1024 * 1024));
    defer std.heap.page_allocator.free(bytes);
    return @import("../catalog/archive.zig").openWithMetadata(bytes, metadata);
}

pub fn run(a: std.mem.Allocator, io: Io, path: Text, w: *Io.Writer) !void {
    const bytes = try Io.Dir.cwd().readFileAlloc(io, path, a, .limited(4 * 1024 * 1024));
    const cases = try std.json.parseFromSliceLeaky([]const Case, a, bytes, .{});
    if (cases.len == 0) return error.EmptySuite;
    var failed: usize = 0;
    var i: usize = 0;
    while (i < cases.len) {
        const file = cases[i].catalog;
        const begin = i;
        while (i < cases.len and std.mem.eql(u8, cases[i].catalog, file)) i += 1;
        var meta: Text = "";
        const catalog = open(io, file, &meta) catch |err| {
            for (cases[begin..i]) |case| try line(w, .{ .case = case, .failure = @errorName(err) });
            failed += i - begin;
            continue;
        };
        defer catalog.release();
        for (cases[begin..i]) |case| {
            var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer scratch.deinit();
            var progress = calibration.Progress{ .audit = if (case.collect orelse false) .{} else null };
            const report = calibration.compare(scratch.allocator(), io, catalog, meta, case.trace, case.frames, null, &progress, null, .{ .level = case.level, .reference = case.reference, .continuity = case.continuity orelse false }) catch |err| {
                failed += 1;
                try line(w, .{ .case = case, .failure = @errorName(err), .at = progress });
                continue;
            };
            try line(w, .{ .case = case, .report = report });
        }
    }
    try line(w, .{ .passed = cases.len - failed, .failed = failed });
    try w.flush();
    if (failed != 0) return error.ComparisonFailed;
}
