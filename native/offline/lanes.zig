//! Shared synchronous scheduling for batches and independent dataset episodes.
const std = @import("std");
const heap = std.heap.page_allocator;

test "short dispatches return all permits before reusing the work frame" {
    const Work = struct {
        calls: std.atomic.Value(u32) = .init(0),

        pub fn run(work: *@This()) void {
            _ = work.calls.fetchAdd(1, .monotonic);
        }
    };
    const pool = try Pool(Work).create(3);
    defer pool.destroy();
    for (0..512) |i| {
        var work = Work{};
        const active = i % 5 + 1;
        pool.dispatch(&work, active);
        try std.testing.expectEqual(@min(active, 4), work.calls.load(.monotonic));
    }
}

pub fn Pool(comptime Work: type) type {
    // One owning caller per pool. Each start permit transfers a reference
    // to the current synchronous call. Its completion returns that reference
    // before the stack frame can expire. Worker threads sleep between calls.
    return struct {
        const Workers = @This();
        pub const max_jobs = 64;
        threads: [max_jobs - 1]std.Thread = undefined,
        count: usize = 0,
        current: ?*Work = null,
        // Workers consume permits while other lanes post completion. Keep
        // the two concurrently written counters off each other's cache line.
        ready: std.atomic.Value(u32) align(64) = .init(0),
        remaining: std.atomic.Value(u32) align(64) = .init(0),
        // Only the platform wait/wake operations are needed. Do not install
        // process signal handlers or a second scheduler inside a host DLL.
        waits: std.Io.Threaded = .init_single_threaded,

        pub fn create(n: usize) !*Workers {
            const pool = try heap.create(Workers);
            pool.* = .{};
            errdefer pool.destroy();
            while (pool.count < n) : (pool.count += 1) {
                pool.threads[pool.count] = try std.Thread.spawn(.{ .stack_size = 8 * 1024 * 1024 }, worker, .{pool});
            }
            return pool;
        }

        fn worker(pool: *Workers) void {
            const io = pool.waits.io();
            while (true) {
                const available = pool.ready.load(.monotonic);
                if (available == 0) {
                    io.futexWaitUncancelable(u32, &pool.ready.raw, 0);
                    continue;
                }
                if (pool.ready.cmpxchgWeak(available, available - 1, .acquire, .monotonic) != null) continue;
                const work = pool.current orelse return;
                work.run();
                // Release the lane's writes and acquire prior completions.
                // Only the last worker needs to wake the owning thread.
                if (pool.remaining.fetchSub(1, .acq_rel) == 1)
                    io.futexWake(u32, &pool.remaining.raw, 1);
            }
        }

        fn publish(pool: *Workers, n: u32) void {
            pool.ready.store(n, .release);
            pool.waits.io().futexWake(u32, &pool.ready.raw, n);
        }

        pub fn dispatch(pool: *Workers, work: *Work, active: usize) void {
            const io = pool.waits.io();
            const n: u32 = @intCast(@min(pool.count, active - 1));
            pool.current = work;
            pool.remaining.store(n, .monotonic);
            pool.publish(n);
            work.run();
            while (true) {
                const left = pool.remaining.load(.acquire);
                if (left == 0) break;
                io.futexWaitUncancelable(u32, &pool.remaining.raw, left);
            }
            pool.current = null;
        }

        pub fn destroy(pool: *Workers) void {
            pool.publish(@intCast(pool.count));
            for (pool.threads[0..pool.count]) |thread| thread.join();
            heap.destroy(pool);
        }
    };
}
