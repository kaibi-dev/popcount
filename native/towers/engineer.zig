//! Master Builder. Creation is deferred to the projectile's arrival.
//! Pending throws, the type cursor and completed units are copied on fork.
const std = @import("std");
const model = @import("../catalog/model.zig");
const graph = @import("../catalog/catalog.zig");
const child = @import("subtower.zig");
const sim = @import("../sim/match.zig");
const casting = @import("abilities/casting.zig");
const Vec = @import("../core/track.zig").Vec;
const deployment = @import("deployment.zig");

pub const Design = struct {
    unit: child.Spec,
    explosion: u32,
};

pub const Sequence = struct {
    towers: []const Design,
    speed: f32,
    offset: f32,
    age: u32,

    pub fn validate(q: *const Sequence, d: *const graph.Definition) !void {
        if (q.speed <= 0 or q.age == 0 or q.towers.len == 0 or q.towers.len > 32) return error.InvalidSequence;
        for (q.towers) |*part| {
            try part.unit.validate(d);
            if (part.explosion >= d.setup.attacks.len or part.unit.landing == null) return error.InvalidSequence;
        }
    }

    pub fn site(q: Sequence, m: *const sim.Match, index: u32, pos: Vec) ?child.Site {
        return q.towers[index % q.towers.len].unit.landing.?.candidate(m, pos);
    }

    pub fn launch(q: Sequence, m: *sim.Match, t: *const sim.Tower, s: *casting.Slot, pos: Vec) !void {
        const site_ = q.site(m, s.sequence, pos) orelse return error.InvalidPlacement;
        const k = s.sequence % q.towers.len;
        const distance = pos.sub(t.pos);
        const angle = distance.rotation();
        const origin = t.pos.add((Vec{ .x = q.offset }).rotated(angle));
        const dz = site_.height - t.terrain.height;
        const seconds = @sqrt(pos.sub(origin).len2() + dz * dz) / q.speed;
        const delay = @max(1, @min(@as(u32, @intFromFloat(@ceil(seconds * 60))), q.age));
        s.incoming = .{ .design = &q.towers[k], .site = site_, .due = m.tick +| delay };
        s.sequence +%= 1;
        m.next_shot += 1;
    }
};

pub const Incoming = struct {
    design: *const Design,
    site: child.Site,
    due: u32,

    pub fn land(p: Incoming, m: *sim.Match, owner: i64) !void {
        const t = m.tower(owner) orelse return;
        const a = &m.abilities;
        // CreateTowersInSequence.CreateTower (faf250) destroys only the
        // previously deployed tower with the same base ID.
        for (a.children.items, 0..) |c, i| {
            if (c.owner != owner or c.spec != &p.design.unit) continue;
            try m.ensureBound();
            const w = &m.world.?;
            const slot = casting.primary(w.data.weapons[0..w.data.firing], owner) orelse return error.MissingAbilityWeapon;
            const attack = try @import("paragon.zig").payload(m, t, p.design.explosion);
            try @import("frost.zig").emit(w, slot, attack, c.site.pos, c.site.height);
            try w.flush();
            m.next_shot = w.next_shot;
            m.rng = w.rng;
            _ = a.children.orderedRemove(i);
            break;
        }
        const alloc = m.storage.allocator();
        var layouts: std.ArrayList(deployment.Pattern) = .empty;
        for (p.design.unit.weapons, 0..) |part, i| {
            const attack = m.data().setup.attacks[part.attack];
            if (attack.deployment) |layout| try layouts.append(alloc, try deployment.Pattern.create(m, p.site.pos, @intCast(i), layout));
        }
        try a.children.append(alloc, .{ .spec = &p.design.unit, .owner = owner, .site = p.site, .key = a.next_child, .birth = m.clock, .expires = model.none, .pending = false, .patterns = layouts.items });
        a.next_child +%= 64;
        if (a.next_child >= 0x80000000) a.next_child = 0x10000000;
        m.dirty = true;
    }
};
