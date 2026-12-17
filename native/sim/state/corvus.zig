const Haunt = @import("../../catalog/types/heroes.zig").Corvus.Haunt;
const Kind = magic.Kind;
const magic = @import("../../towers/heroes/spells.zig");
const Spirit = @import("spirit.zig").State;
const Vec = @import("../../core/track.zig").Vec;
const model = @import("../../catalog/model.zig");

pub const Manager = struct {
    id: i64,
    slot: u32 = 0,
    book: *const magic.Book,
    mode: model.Target = .First,
    reach: f32 = 0,
    camo: bool = false,
    spirits: [2]Spirit,
    spells: magic.State = .{},
    haunted_mana: ?u32 = null,
    parent_ready: [2]u32 = @splat(0),

    pub fn init(book: *const magic.Book, id: i64, pos: Vec, tick: u32) Manager {
        return .{ .id = id, .book = book, .spirits = @splat(Spirit.start(pos, tick, book.motion)) };
    }

    pub fn count(self: *const Manager) usize {
        return if (self.spells.active(.Echo)) 2 else 1;
    }

    pub fn sight(self: *const Manager) bool {
        return self.camo or self.spells.active(.Vision);
    }

    pub fn add(self: *Manager, amount: u32) void {
        self.spells.gain(self.book, amount);
    }

    pub fn attach(self: *Manager, layer: model.Layer, haunt: Haunt) void {
        if (self.haunted_mana == null) self.haunted_mana = layer.number *| haunt.mana;
    }

    pub fn absorbed(self: *const Manager) bool {
        for ([_]Kind{ .Recovery, .AncestralMight, .Malevolence }) |kind| {
            if (!self.spells.active(kind)) continue;
            if (self.spells.timers[kind.index()].elapsed >= self.book.lookup(kind).?.absorb) return true;
        }
        return false;
    }
};
