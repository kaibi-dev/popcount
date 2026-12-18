//! Shared synchronous scheduling for batches and independent dataset episodes.
const std = @import("std");
const heap = std.heap.page_allocator;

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
        ready: std.Io.Semaphore align(64) = .{},
        finished: std.Io.Semaphore align(64) = .{},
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
                pool.ready.waitUncancelable(io);
                const work = pool.current orelse return;
                work.run();
                pool.finished.post(io);
            }
        }

        pub fn dispatch(pool: *Workers, work: *Work, active: usize) void {
            const io = pool.waits.io();
            const n = @min(pool.count, active - 1);
            pool.current = work;
            for (0..n) |_| pool.ready.post(io);
            work.run();
            for (0..n) |_| pool.finished.waitUncancelable(io);
            pool.current = null;
        }

        pub fn destroy(pool: *Workers) void {
            const io = pool.waits.io();
            for (0..pool.count) |_| pool.ready.post(io);
            for (pool.threads[0..pool.count]) |thread| thread.join();
            heap.destroy(pool);
        }
    };
}
