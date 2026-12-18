//! Spawn-time income, temporary downgrades and targeted support.
const std = @import("std");
const specs = @import("../../catalog/types/heroes.zig");
const World = @import("../../sim/world.zig").World;
const Match = @import("../../sim/match.zig").Match;
const Tower = @import("../../sim/match.zig").Tower;
const Bloon = @import("../../bloons/bloon.zig").Bloon;
const grants = @import("../grants.zig");

pub const Biohack = specs.Benjamin.Biohack;

// FilterTower (114a890) lets Primary Expertise participate.
pub fn accepts(q: Biohack, m: *const Match, t: *const Tower) bool {
    if (t.lifted or std.mem.endsWith(u8, m.profile(t).name, "-Paragon") or grants.find(m, t.id, .biohack) != null) return false;
    if (std.mem.eql(u8, m.data().shop[t.shop].name, "MonkeyVillage")) return t.tiers[0] == 5;
    return !grants.included(q.towers, t);
}

pub const Syphon = specs.Benjamin.Syphon;
pub const Regen = specs.Benjamin.Regen;
pub const Entry = @import("../../sim/state/heroes.zig").Benjamin.Entry;

// SkimBloons.OnBloonCreate (10c0e60) pays on entry. Syphon
// (10d1530) selects the first child before any targeting.
pub fn spawn(entry: Entry, w: *World, b: *Bloon) void {
    if (w.primordial == null and entry.skim > 0) w.economy.credit(w, entry.owner, entry.skim);
    if (entry.until < w.clock) return;
    const q = entry.rule orelse return;
    const layer = w.data.layers[b.layer];
    if (layer.tags & q.ignore != 0) return;
    if (layer.children.len != 0) {
        // UpdatedModel (12f6220) keeps the spawn position until the
        // first Bloon.Process (12f42b0), even across a MOAB downgrade.
        const next = w.data.layers[layer.children[0]];
        if (layer.moab != next.moab) b.altitude = @import("../../bloons/geometry.zig").height(b, w);
        b.changeLayer(w.data.layers, layer.children[0], false);
        b.hp = next.hp;
        b.affect(w.data.paths[b.path], next);
    }
    if (w.primordial == null) b.payout += q.multiplier - 1;
}

pub fn bind(m: *const Match, w: *World) !void {
    var entries: std.ArrayList(Entry) = .empty;
    for (m.towers.items) |*t| {
        const skim = m.profile(t).skim;
        // CHIMPS zeros Skim and leaves the Syphon layer downgrade active.
        var entry = Entry{ .owner = t.id, .skim = skim };
        for (m.abilities.slots.items) |*s| {
            if (s.owner != t.id or s.timer.until <= m.clock) continue;
            if (s.effect(.syphon)) |e| {
                entry.rule = e.syphon;
                entry.until = s.timer.until;
            }
        }
        if (skim != 0 or entry.rule != null) try entries.append(w.alloc, entry);
    }
    w.benjamin = entries.items;
}
