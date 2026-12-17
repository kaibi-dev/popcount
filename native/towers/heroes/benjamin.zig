//! Spawn-time income, temporary downgrades and targeted support.
const std = @import("std");
const World = @import("../../sim/world.zig").World;
const Match = @import("../../sim/match.zig").Match;
const Tower = @import("../../sim/match.zig").Tower;
const Bloon = @import("../../bloons/bloon.zig").Bloon;
const grants = @import("../grants.zig");

pub const Biohack = struct {
    towers: u64,
    duration: u32,
    count: u32,
    damage: f32,
    shutoff: u32,

    // FilterTower (114a890) lets Primary Expertise participate.
    pub fn accepts(q: Biohack, m: *const Match, t: *const Tower) bool {
        if (t.lifted or std.mem.endsWith(u8, m.profile(t).name, "-Paragon") or grants.find(m, t.id, .biohack) != null) return false;
        if (std.mem.eql(u8, m.data().shop[t.shop].name, "MonkeyVillage")) return t.tiers[0] == 5;
        return !grants.included(q.towers, t);
    }
};

pub const Syphon = struct { multiplier: f32, ignore: u64, duration: u32 };

pub const Regen = struct { amount: f32, extra: f32 };

pub const Entry = struct {
    owner: i64,
    skim: f32,
    until: u32 = 0,
    rule: ?Syphon = null,

    // SkimBloons.OnBloonCreate (10c0e60) pays on entry. Syphon
    // (10d1530) selects the first child before any targeting.
    pub fn spawn(entry: Entry, w: *World, b: *Bloon) void {
        if (w.primordial == null and entry.skim > 0) w.economy.credit(w, entry.owner, entry.skim);
        if (entry.until < w.clock) return;
        const q = entry.rule orelse return;
        const layer = w.data.layers[b.layer];
        if (layer.tags & q.ignore != 0) return;
        if (layer.children.len != 0) {
            b.changeLayer(w.data.layers, layer.children[0], false);
            const next = w.data.layers[b.layer];
            b.hp = next.hp;
            b.affect(w.data.paths[b.path], next);
        }
        if (w.primordial == null) b.payout += q.multiplier - 1;
    }
};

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
