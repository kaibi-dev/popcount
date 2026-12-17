//! TargetWererabbit chooses with Geraldo's target priority. The animal
//! jumps onto the victim, retreats after one period, then resumes after two.
const World = @import("../sim/world.zig").World;
const Match = @import("../sim/match.zig").Match;
pub const State = @import("../sim/state/rabbit.zig").State;

pub fn bind(w: *World, m: *const Match, old: ?*const World) !void {
    for (m.geraldo.units.items) |*u| {
        if (u.kind != .PetRabbit) continue;
        const hero = m.tower(u.owner) orelse continue;
        for (w.data.weapons[0..w.data.firing], 0..) |*part, i| {
            if (part.owner != u.owner or part.slot != u.key) continue;
            var r = State{ .id = u.id, .slot = @intCast(i), .pos = u.pos, .previous = u.pos, .idle = m.data().geraldo.?.rabbitIdle, .home = hero.pos, .min = m.data().shop[hero.shop].shape.radius * 1.5, .max = hero.range * 0.5 };
            if (old) |source| if (source.rabbit) |previous| if (previous.id == r.id) {
                r.previous = previous.previous;
                r.pos = previous.pos;
                r.retreat_at = previous.retreat_at;
                r.next = previous.next;
                r.return_at = previous.return_at;
            };
            w.rabbit = r;
            return;
        }
        if (!hero.lifted) return error.MissingRabbit;
    }
}
