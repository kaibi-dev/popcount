//! Per-seed immutable freeplay previews shared by match forks.
const std = @import("std");
const graph = @import("../catalog/catalog.zig");
const Round = @import("../catalog/types/schedule.zig").Round;
const heap = std.heap.page_allocator;
pub const Entry = @import("../catalog/types/freeplay.zig").Entry;
pub const Program = @import("../catalog/types/freeplay.zig").Program;
pub const fill = @import("../catalog/rounds.zig").fill;

// A catalog already has the preview for its default seed. A different
// episode seed gets an immutable round table shared only by its forks.
// The catalog outlives every such view through the match's own reference.
pub const Preview = struct {
    data: graph.Definition,
    arena: std.heap.ArenaAllocator,
    refs: std.atomic.Value(usize) = .init(1),

    pub fn create(d: *const graph.Definition, seed: ?i32) !?*Preview {
        if (d.freeplay.first == 0 or seed == null or seed.? == d.setup.seed) return null;
        const self = try heap.create(Preview);
        self.* = .{ .data = d.*, .arena = .init(heap) };
        errdefer self.release();
        const a = self.arena.allocator();
        const rounds = try a.dupe(Round, d.rounds);
        try fill(&d.freeplay, a, d.start, rounds, seed.?);
        self.data.rounds = rounds;
        self.data.setup.seed = seed.?;
        return self;
    }

    pub fn retain(self: *Preview) void {
        _ = self.refs.fetchAdd(1, .monotonic);
    }

    pub fn release(self: *Preview) void {
        if (self.refs.fetchSub(1, .acq_rel) == 1) {
            self.arena.deinit();
            heap.destroy(self);
        }
    }
};
