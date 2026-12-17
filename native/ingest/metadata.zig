//! The small adapter payload lets the external viewer and recorded-capture
//! tools work directly from the same archive. Simulation skips this section.
const std = @import("std");
const json = @import("json.zig");
const Compiled = @import("../ingest.zig").Compiled;
const Allocator = std.mem.Allocator;
const Text = json.Text;

pub fn encode(a: Allocator, c: *const Compiled) !Text {
    var buf = std.Io.Writer.Allocating.init(a);
    var j = std.json.Stringify{ .writer = &buf.writer };
    const d = &c.data;
    const s = c.snapshot;
    const meta = s.get("meta");
    try j.beginObject();
    try j.objectField("meta");
    try j.beginObject();
    for (try meta.keys()) |name| {
        if (json.eq(name, "backend") or json.eq(name, "captureHash") or json.eq(name, "modelsHash")) continue;
        try j.objectField(name);
        try j.write(meta.get(name).v);
    }
    try j.objectField("backend");
    try j.write("popcount-sim-v2");
    try j.objectField("captureHash");
    try j.write(d.snapshot_hash);
    try j.objectField("modelsHash");
    try j.write(d.models_hash);
    try j.endObject();
    try j.objectField("items");
    try j.beginArray();
    for (c.items) |q| try j.write(q.v);
    try j.endArray();
    try j.objectField("shops");
    try j.beginObject();
    for (d.shop, 0..) |q, i| {
        try j.objectField(q.name);
        try j.write(i);
    }
    try j.endObject();
    try j.objectField("names");
    try j.beginArray();
    for (d.info) |l| try j.write(l.name);
    try j.endArray();
    try j.objectField("bases");
    try j.beginObject();
    for (d.info) |l| {
        try j.objectField(l.name);
        try j.write(l.base);
    }
    try j.endObject();
    try j.objectField("lanes");
    try j.write(d.lanes);
    try j.objectField("lengths");
    try j.beginArray();
    for (d.setup.paths) |p| try j.write(@as(f64, p.length));
    try j.endArray();
    try j.objectField("leaks");
    try j.beginObject();
    for (d.lanes, d.setup.paths) |name, p| {
        try j.objectField(name);
        try j.write(@as(f64, p.leak));
    }
    try j.endObject();
    try j.objectField("last");
    try j.write(d.start + d.rounds.len - 1);
    for ([_]Text{ "sites", "grid" }, 0..) |field, index| {
        try j.objectField(field);
        try j.beginObject();
        for (d.shop) |q| {
            if (!s.get("placements").has(q.name)) continue;
            try j.objectField(q.name);
            try j.beginArray();
            for (try s.get("placements").items(q.name)) |p| {
                if (index == 0 and !try p.flag("valid")) continue;
                try j.beginArray();
                try j.write(p.get("x").v);
                try j.write(p.get("y").v);
                try j.endArray();
            }
            try j.endArray();
        }
        try j.endObject();
    }
    try j.objectField("profiles");
    try j.beginObject();
    for (d.profiles) |p| {
        try j.objectField(p.name);
        try j.beginObject();
        for (p.upgrades) |u| {
            try j.objectField(try json.decimal(a, u.path));
            try j.write(d.profiles[u.next].name);
        }
        try j.endObject();
    }
    try j.endObject();
    try j.objectField("stats");
    try j.beginObject();
    for (d.profiles) |p| {
        try j.objectField(p.name);
        const first = if (p.weapons.len == 0) null else &d.setup.attacks[p.weapons[0].attack];
        try j.write(.{ .damage = if (first) |w| w.damage else 0, .period = if (first) |w| w.period else 0, .pierce = if (first) |w| @as(f64, w.pierce) else 0 });
    }
    try j.endObject();
    try j.objectField("groups");
    try j.beginObject();
    for ((try s.items("rounds"))[0..d.rounds.len]) |row| {
        try j.objectField(try json.decimal(a, try row.read(u32, "round")));
        try j.write(row.get("groups").v);
    }
    try j.endObject();
    try j.objectField("layout");
    try j.write(s.get("geometry").v);
    try j.endObject();
    return buf.written();
}
