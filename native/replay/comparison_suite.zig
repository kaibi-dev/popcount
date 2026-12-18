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
    weight: u64,
    start: i128 = undefined,
    end: i128 = undefined,
    cache_dir: ?Text,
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
            .cache_dir = job.cache_dir,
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
    jobs: []*Job,
    next: std.atomic.Value(usize) = .init(0),

    fn work(q: *Queue) void {
        var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer scratch.deinit();
        while (true) {
            const i = q.next.fetchAdd(1, .monotonic);
            if (i >= q.jobs.len) return;
            const job = q.jobs[i];
            job.start = Io.Clock.awake.now(q.io).nanoseconds;
            job.passed = job.compare(q.io, scratch.allocator());
            job.end = Io.Clock.awake.now(q.io).nanoseconds;
            _ = scratch.reset(.retain_capacity);
        }
    }
};

// A batch names the original manifests so the same strict parser handles
// both invocation styles. Only the batch summary adds per-manifest sizes.
const Batch = struct {
    manifests: []const Text,
    cache_dir: ?Text = ".zig-cache/evidence",
    timings: bool = false,
    // Optional gate hint in manifest order. It can only affect dispatch.
    durations_ns: []const u64 = &.{},
};

fn largerFirst(_: void, lhs: *Job, rhs: *Job) bool {
    return lhs.weight > rhs.weight;
}

pub fn run(a: std.mem.Allocator, io: Io, path: Text, concurrency: usize, w: *Io.Writer) !void {
    const bytes = try Io.Dir.cwd().readFileAlloc(io, path, a, .limited(4 * 1024 * 1024));
    const trimmed = std.mem.trimStart(u8, bytes, " \t\r\n");
    const is_batch = std.mem.startsWith(u8, trimmed, "{");
    const batch = if (is_batch)
        try std.json.parseFromSliceLeaky(Batch, a, bytes, .{})
    else
        Batch{ .manifests = &.{path} };
    if (batch.manifests.len == 0) return error.EmptySuite;
    const sizes = try a.alloc(usize, batch.manifests.len);
    var all: std.ArrayList(Case) = .empty;
    for (batch.manifests, sizes) |manifest, *size| {
        const input = if (!is_batch) bytes else try Io.Dir.cwd().readFileAlloc(io, manifest, a, .limited(4 * 1024 * 1024));
        const list = try std.json.parseFromSliceLeaky([]const Case, a, input, .{});
        if (list.len == 0) return error.EmptySuite;
        size.* = list.len;
        try all.appendSlice(a, list);
    }
    const cases = all.items;
    var groups: std.StringHashMapUnmanaged(*Group) = .empty;
    const jobs = try a.alloc(Job, cases.len);
    const order = try a.alloc(*Job, cases.len);
    for (cases, jobs, order, 0..) |case, *job, *slot, i| {
        const entry = try groups.getOrPut(a, case.catalog);
        if (!entry.found_existing) {
            entry.value_ptr.* = try a.create(Group);
            entry.value_ptr.*.* = .{};
        }
        const group = entry.value_ptr.*;
        group.remaining += 1;
        const weight = if (batch.durations_ns.len == cases.len) batch.durations_ns[i] else estimate: {
            // A stat failure still belongs in the comparison report. Boundary
            // traces run a full simulation despite their tiny snapshots.
            const info = Io.Dir.cwd().statFile(io, case.frames orelse case.trace, .{}) catch break :estimate 0;
            break :estimate if (case.frames == null) info.size *| 2048 else info.size;
        };
        job.* = .{ .case = case, .group = group, .weight = weight, .cache_dir = batch.cache_dir };
        slot.* = job;
    }
    defer for (jobs) |*job| job.output.deinit();

    std.mem.sort(*Job, order, {}, largerFirst);
    var queue = Queue{ .io = io, .jobs = order };
    const threads = try a.alloc(std.Thread, @min(concurrency, cases.len) - 1);
    var spawned: usize = 0;
    for (threads) |*thread| {
        thread.* = std.Thread.spawn(.{ .stack_size = 8 * 1024 * 1024 }, Queue.work, .{&queue}) catch break;
        spawned += 1;
    }
    queue.work();
    for (threads[0..spawned]) |thread| thread.join();

    // Concurrent suites overlap. Emit each span separately on stderr so
    // the deterministic comparison JSONL never contains timing data.
    if (batch.timings) {
        for (jobs, 0..) |*job, i| std.debug.print("case_span_ns {d} {d}\n", .{ i, job.end - job.start });
        var offset: usize = 0;
        for (sizes, 0..) |size, index| {
            var start = jobs[offset].start;
            var end = jobs[offset].end;
            for (jobs[offset..][0..size]) |job| {
                start = @min(start, job.start);
                end = @max(end, job.end);
            }
            std.debug.print("suite_span_ns {d} {d}\n", .{ index, end - start });
            offset += size;
        }
    }
    var failed: usize = 0;
    for (jobs) |*job| {
        if (!try job.passed) failed += 1;
        try w.writeAll(job.output.written());
    }
    if (is_batch)
        try line(w, .{ .passed = cases.len - failed, .failed = failed, .sizes = sizes })
    else
        try line(w, .{ .passed = cases.len - failed, .failed = failed });
    try w.flush();
    if (failed != 0) return error.ComparisonFailed;
}
