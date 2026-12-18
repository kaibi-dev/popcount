//! GyrfalconPattern.Process runs a flight controller, not Weapon.SpawnDart.
//! Path reassignment happens at pickup. MoveWithAirUnit overrides position
//! until the snatched layers are released, including across checkpoints.
const std = @import("std");
const specs = @import("../catalog/types/companions.zig");
const model = @import("../catalog/model.zig");
const Vec = @import("../core/track.zig").Vec;
const World = @import("../sim/world.zig").World;
const Contact = @import("../combat/projectile.zig").Contact;
const Bloon = @import("../bloons/bloon.zig").Bloon;
const damage = @import("../combat/damage.zig");
pub const Flight = specs.Falcon.Flight;
pub const Drop = specs.Falcon.Drop;
pub const Nest = specs.Falcon.Nest;
pub const Rules = specs.Falcon.Rules;

const Controller = struct {
    world: *World,
    slot: u32,
    launcher: *const model.Weapon,
    nest: *const Nest,
    attack: *const model.Attack,
    rules: Rules,

    fn valid(self: Controller, b: *const Bloon) bool {
        if (b.hp == 0 or b.invulnerable or b.offTrack()) return false;
        const m = self.world.data.layers[b.layer];
        if (m.camo and !self.attack.camo or !@import("../combat/eval.zig").allows(self.attack.filter, m, b, self.world)) return false;
        for (self.world.cycles[0..self.world.data.firing], 0..) |*c, i| {
            if (i != self.slot) if (c.bird) |*s| if (s.target == b.id) return false;
        }
        return true;
    }

    fn select(self: Controller, pos: Vec, follow: ?Drop, tagged: []const u32) u32 {
        var result: u32 = 0;
        var rank: f32 = -1;
        var best: f32 = std.math.inf(f32);
        for (self.world.bloons.items) |*b| {
            if (!self.valid(b) or !self.nest.contains(b.pos)) continue;
            if (follow) |d| {
                if (b.distance < d.end or b.pos.sub(pos).len2() > self.rules.chain * self.rules.chain or
                    std.mem.findScalar(u32, tagged, b.id) != null) continue;
            }
            const left = self.world.data.paths[b.path].remaining(b.distance);
            const danger = if (self.launcher.mode == .Strong) self.world.data.layers[b.layer].danger else 0;
            const score = switch (self.launcher.mode) {
                .Last => -left,
                .Close => b.pos.sub(self.launcher.pos).len2(),
                else => left,
            };
            if (rank < danger or (rank == danger and score < best)) {
                result = b.id;
                best = score;
                rank = danger;
            }
        }
        return result;
    }

    fn hit(self: Controller, index: usize) !void {
        const b = &self.world.bloons.items[index];
        const amount = @import("../combat/eval.zig").damageAgainst(self.attack, b, self.world);
        try damage.degrade(self.world, null, index, self.launcher.attack, self.slot, amount + b.bonus, &.{});
    }
};

pub const State = specs.Falcon.State;

fn release(self: *State, ctrl: Controller) void {
    const world = ctrl.world;
    for (self.carried) |id| {
        if (world.indexOf(id)) |i| world.bloons.items[i].lift = null;
    }
    self.carried = &.{};
    self.cooldown = world.tick + ctrl.attack.period;
    self.drop = null;
    self.target = 0;
    self.roam = null;
}

fn updateGrapple(self: *State, ctrl: Controller) !void {
    if (self.carried.len == 0) return;
    const world = ctrl.world;
    const due = world.tick >= self.grapple;
    var alive: usize = 0;
    for (self.carried) |id| {
        const i = world.indexOf(id) orelse continue;
        if (due) try ctrl.hit(i);
        if (world.bloons.items[i].hp > 0) alive += 1;
    }
    if (due) self.grapple = world.tick + ctrl.rules.interval;
    if (alive == 0) {
        release(self, ctrl);
    } else if (alive != self.carried.len) {
        var kept: std.ArrayList(u32) = .empty;
        for (self.carried) |id| if (world.indexOf(id) != null) try kept.append(world.alloc, id);
        self.carried = kept.items;
    }
}

fn snatch(self: *State, ctrl: Controller, i: usize, dest: ?Drop, held: *std.ArrayList(u32)) !f32 {
    const world = ctrl.world;
    const b = &world.bloons.items[i];
    const layer = world.data.layers[b.layer];
    const destroys = !layer.moab and layer.below + b.hp <= ctrl.attack.damage and (b.properties(layer) & ctrl.attack.immune) == 0;
    if (dest) |d| {
        self.grapple = world.tick + ctrl.rules.interval;
        if (!layer.unliftable and !destroys) {
            const offset = if (held.items.len == 0) Vec{} else Vec.forward(world.rng.single() * 360);
            b.lift = offset;
            b.path = d.path;
            b.distance = @max(0, d.middle - 2 * @as(f32, @floatFromInt(held.items.len)));
            b.pos = self.pos.add(offset);
            try held.append(world.alloc, b.id);
        }
    }
    try ctrl.hit(i);
    return ctrl.rules.cost(world.data.layers[world.bloons.items[i].layer]);
}

fn collect(self: *State, ctrl: Controller, first: usize) !void {
    const world = ctrl.world;
    const victim = world.bloons.items[first];
    const initial = world.data.layers[victim.layer];
    var dest = self.drop orelse ctrl.nest.selected;
    if (initial.unliftable or dest != null and victim.distance < dest.?.end) dest = null;
    var held: std.ArrayList(u32) = .empty;
    try held.appendSlice(world.alloc, self.carried);
    var tagged: std.ArrayList(u32) = .empty;
    try tagged.append(world.alloc, victim.id);
    var remaining = ctrl.attack.pierce - try snatch(self, ctrl, first, dest, &held);
    for (self.carried) |id| {
        if (world.indexOf(id)) |i| remaining -= ctrl.rules.cost(world.data.layers[world.bloons.items[i].layer]);
    }
    if (remaining > 0) {
        world.contacts.clearRetainingCapacity();
        for (world.bloons.items, 0..) |*b, i| {
            if (i == first or !ctrl.valid(b)) continue;
            const distance = b.pos.sub(victim.pos).len2();
            if (distance > ctrl.attack.radius * ctrl.attack.radius) continue;
            try world.contacts.append(world.alloc, .{ .index = i, .distance = distance });
        }
        @import("../core/stable_sort.zig").sort(Contact, world.contacts.items, {}, Contact.less);
        for (world.contacts.items) |candidate| {
            // UpdateMovement compares remaining capacity to the *initial*
            // layer, then spends the candidate's post-damage cost.
            if (remaining < ctrl.rules.cost(initial)) break;
            const i = candidate.index;
            try tagged.append(world.alloc, world.bloons.items[i].id);
            remaining -= try snatch(self, ctrl, i, dest, &held);
        }
    }
    self.carried = held.items;
    self.target = 0;
    if (dest != null and remaining > 0 and ctrl.rules.chain > 0) {
        self.target = ctrl.select(self.pos, dest, tagged.items);
    }
    self.drop = if (held.items.len != 0) dest else null;
    if (self.target == 0 and self.drop == null) release(self, ctrl);
}

fn fly(self: *State, ctrl: Controller, to: Vec) bool {
    const delta = to.sub(self.pos);
    const length = @sqrt(delta.len2());
    const snap = ctrl.rules.snap;
    if (length > 0 and !((self.hover or self.cooldown > 0) and length <= snap)) {
        var speed = ctrl.rules.speed;
        if (self.target != 0 and self.carried.len == 0) speed *= ctrl.rules.pursue;
        for (self.carried) |id| {
            if (ctrl.world.indexOf(id)) |i| {
                if (ctrl.world.data.layers[ctrl.world.bloons.items[i].layer].moab) {
                    speed *= ctrl.rules.heavy;
                    break;
                }
            }
        }
        const direction = Vec{ .x = delta.x / length, .y = delta.y / length };
        self.pos = self.pos.add(direction.scaled(speed * (1.0 / 60.0)));
    }
    self.cooldown = 0;
    self.hover = false;
    for (self.carried) |id| {
        if (ctrl.world.indexOf(id)) |i| {
            const b = &ctrl.world.bloons.items[i];
            if (b.lift) |offset| b.pos = self.pos.add(offset);
        }
    }
    return self.pos.sub(to).len2() <= snap * snap;
}

fn idle(self: *State, ctrl: Controller) void {
    const world = ctrl.world;
    const home = ctrl.nest.home;
    if (self.hover) {
        if (self.next_idle == 0) self.next_idle = world.tick + world.rng.between(ctrl.rules.idle_min, ctrl.rules.idle_max);
        if (self.next_idle > world.tick) return;
        const direction = Vec.forward(world.rng.single() * 360);
        const to = home.pos.add(direction.scaled(world.rng.single() * home.reach));
        self.roam = .{ .x = std.math.clamp(to.x, -150, 150), .y = std.math.clamp(to.y, -116, 116) };
    }
    self.next_idle = 0;
    if (fly(self, ctrl, self.roam orelse home.pos)) {
        self.hover = true;
        self.roam = null;
    }
}

pub fn advance(self: *State, world: *World, slot: u32) !void {
    var w = world.data.weapons[slot];
    if (w.variants) |variants| w.attack = variants[world.data.allies[w.recipient].state.mask()];
    const attack = world.attack(w.attack);
    const ctrl = Controller{ .world = world, .slot = slot, .launcher = &w, .nest = &w.nest.?, .attack = attack, .rules = attack.get(.falcon) orelse return error.InvalidFalcon };
    try updateGrapple(self, ctrl);
    if (world.tick < self.cooldown) return;
    if (self.target != 0) {
        const index = world.indexOf(self.target);
        if (index == null or !ctrl.valid(&world.bloons.items[index.?])) self.target = 0;
    }
    if (self.target == 0 and self.drop == null) self.target = ctrl.select(self.pos, null, &.{});
    if (self.target != 0) {
        self.next_idle = 0;
        self.roam = null;
        const i = world.indexOf(self.target) orelse return;
        if (fly(self, ctrl, world.bloons.items[i].pos)) try collect(self, ctrl, i);
    } else if (self.drop) |d| {
        if (fly(self, ctrl, d.point)) release(self, ctrl);
    } else idle(self, ctrl);
}
