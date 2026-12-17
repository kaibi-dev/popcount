//! One decoded catalog per path. Only immutable catalog data crosses
//! worker boundaries. Results are published in manifest order after join.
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

const Group = struct {
    mutex: Io.Mutex = .init,
    remaining: usize = 0,
    loaded: ?anyerror!*Catalog = null,
    meta: Text = "",

    // Transfer the cache's reference to the last caller. Earlier callers
    // own independent references, so they can finish in any order.
    fn acquire(g: *Group, io: Io, path: Text) !*Catalog {
        g.mutex.lockUncancelable(io);
        defer g.mutex.unlock(io);
        if (g.loaded == null) g.loaded = open(io, path, &g.meta);
        g.remaining -= 1;
        const catalog = try g.loaded.?;
        if (g.remaining != 0) catalog.retain();
        return catalog;
    }
};

const Job = struct {
    case: Case,
    group: *Group,
    output: Io.Writer.Allocating = .init(std.heap.smp_allocator),
    passed: Io.Writer.Error!bool = undefined,

    fn compare(job: *Job, io: Io, a: std.mem.Allocator) Io.Writer.Error!bool {
        const case = job.case;
        const w = &job.output.writer;
        const catalog = job.group.acquire(io, case.catalog) catch |err| {
            try line(w, .{ .case = case, .failure = @errorName(err) });
            return false;
        };
        defer catalog.release();
        var progress = calibration.Progress{ .audit = if (case.collect orelse false) .{} else null };
        // The default std.log handler locks stderr for each complete diagnostic.
        const report = calibration.compare(a, io, catalog, job.group.meta, case.trace, case.frames, null, &progress, null, .{
            .level = case.level,
            .reference = case.reference,
            .continuity = case.continuity orelse false,
        }) catch |err| {
            try line(w, .{ .case = case, .failure = @errorName(err), .at = progress });
            return false;
        };
        try line(w, .{ .case = case, .report = report });
        return true;
    }
};

const Queue = struct {
    io: Io,
    jobs: []Job,
    next: std.atomic.Value(usize) = .init(0),

    fn work(q: *Queue) void {
        var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer scratch.deinit();
        while (true) {
            const i = q.next.fetchAdd(1, .monotonic);
            if (i >= q.jobs.len) return;
            const job = &q.jobs[i];
            job.passed = job.compare(q.io, scratch.allocator());
            _ = scratch.reset(.retain_capacity);
        }
    }
};

pub fn run(a: std.mem.Allocator, io: Io, path: Text, concurrency: usize, w: *Io.Writer) !void {
    const bytes = try Io.Dir.cwd().readFileAlloc(io, path, a, .limited(4 * 1024 * 1024));
    const cases = try std.json.parseFromSliceLeaky([]const Case, a, bytes, .{});
    if (cases.len == 0) return error.EmptySuite;
    var groups: std.StringHashMapUnmanaged(*Group) = .empty;
    const jobs = try a.alloc(Job, cases.len);
    for (cases, jobs) |case, *job| {
        const entry = try groups.getOrPut(a, case.catalog);
        if (!entry.found_existing) {
            entry.value_ptr.* = try a.create(Group);
            entry.value_ptr.*.* = .{};
        }
        const group = entry.value_ptr.*;
        group.remaining += 1;
        job.* = .{ .case = case, .group = group };
    }
    defer for (jobs) |*job| job.output.deinit();

    var queue = Queue{ .io = io, .jobs = jobs };
    const threads = try a.alloc(std.Thread, @min(concurrency, cases.len) - 1);
    var spawned: usize = 0;
    for (threads) |*thread| {
        thread.* = std.Thread.spawn(.{ .stack_size = 8 * 1024 * 1024 }, Queue.work, .{&queue}) catch break;
        spawned += 1;
    }
    queue.work();
    for (threads[0..spawned]) |thread| thread.join();

    var failed: usize = 0;
    for (jobs) |*job| {
        if (!try job.passed) failed += 1;
        try w.writeAll(job.output.written());
    }
    try line(w, .{ .passed = cases.len - failed, .failed = failed });
    try w.flush();
    if (failed != 0) return error.ComparisonFailed;
}
