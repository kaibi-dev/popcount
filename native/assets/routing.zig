//! Resolve spawn order separately from the physical path graph. A path
//! may appear repeatedly in a group or only downstream of a junction.
const std = @import("std");
const src = @import("source.zig");
const out = @import("output.zig");
const data = @import("data.zig");
const Map = @import("scene.zig").Map;
const Node = out.Node;
const Text = out.Text;
const eq = src.eq;
const id = data.id;
const flag = data.truth;

pub fn edges(m: *Map, key: i64) !Node {
    if (key == 0) return .{};
    const kind = m.scene.kind(key);
    if (!eq(kind, "Splitter") and !eq(kind, "ToggleSplitter") and !eq(kind, "MoabOnlySplitter")) try m.issue(kind);
    const rule = try m.scene.get(key);
    var result = out.array(m.a);
    const moab = try rule.items("moabOnlyPath");
    const paths = try rule.items("paths");
    if (moab.len != 0 and moab.len != paths.len) return error.InvalidSplitter;
    for (paths, 0..) |ref, i| {
        const group: Text = if (moab.len == 0) "all" else if (try moab[i].number(u32) != 0) "moab" else "bloon";
        try out.add(m.a, &result, .{ .name = try m.objectName(try id(ref)), .group = group });
    }
    return result;
}

pub fn split(m: *Map, spawner: Node, reverse: bool) !Node {
    const a = m.a;
    var key: i64 = 0;
    if (spawner.exists()) {
        if (reverse) key = try id(spawner.get("reverseSplitter"));
        if (key == 0) key = try id(spawner.get("forwardSplitter"));
    }
    const rule = if (key != 0) try m.scene.get(key) else Node{};
    const kind = if (key != 0) m.scene.kind(key) else "AlternateBloonSplitter";
    var order: std.ArrayList(Text) = .empty;
    var authored = out.array(a);
    var moab = out.array(a);
    var bosses = out.array(a);
    var prime: ?Text = null;
    const per_round = eq(kind, "AlternateRoundSplitter");
    const multi = eq(kind, "AlternateRoundMultiPathSplitter");
    const typed = eq(kind, "MoabOnlySplitter");
    const tags = eq(kind, "BloonTagOnlySplitter");
    const tagged = eq(kind, "BloonTagSplitter");
    const rules = eq(kind, "RuleSplitter");
    if (!per_round and !multi and !typed and !tags and !tagged and !rules and !eq(kind, "Splitter") and !eq(kind, "ToggleSplitter") and !eq(kind, "AlternateBloonSplitter")) try m.issue(kind);
    var switchable = eq(kind, "ToggleSplitter") or tagged;
    for (m.rows.items) |row| if (eq(m.scene.kind(row), "ShipCaptureController")) {
        switchable = true;
        break;
    };
    if (rule.has("paths")) {
        const list = try rule.items("paths");
        for (list, 0..) |ref, i| {
            const k = try id(ref);
            if (k == 0) continue;
            const name = try m.objectName(k);
            try out.add(a, &authored, name);
            if (typed) {
                const tag = try rule.get("moabOnlyPath").at(i);
                try out.add(a, &moab, try tag.number(u32) != 0);
            } else if (tags or tagged) {
                const tag = if (tags) try rule.get("tagOnlyPath").at(i) else (try rule.get("pathTagPairs").at(i)).get("tag");
                if (tag.is("Boss")) {
                    try out.add(a, &bosses, name);
                    continue;
                }
                if (!tag.is("") and !tag.is("Moabs")) try m.issue("Tagged paths");
                if (tagged) try out.add(a, &moab, tag.is("Moabs"));
            } else if (rules) {
                const conditions = try rule.items("pathsRules");
                if (i < conditions.len) {
                    const condition = m.scene.kind(try id(conditions[i]));
                    if (eq(condition, "RuleBossBloon")) {
                        try out.add(a, &bosses, name);
                        continue;
                    }
                    if (eq(condition, "RulePrimeNumberRound")) {
                        prime = name;
                        continue;
                    }
                    try m.issue(condition);
                }
            }
            try order.append(a, name);
        }
    } else {
        for (m.rows.items) |row| if (eq(m.scene.kind(row), "ToggleSplitterAction")) {
            switchable = true;
            break;
        };
        for (m.lanes.items) |lane| if (!lane.previous.nonempty() and (switchable or (lane.active and !lane.hidden))) {
            try order.append(a, lane.name);
        };
    }
    if (order.items.len == 0) try m.issue("Unavailable path");
    // The observer exposes the authored splitter, including any boss-only
    // root. Ordinary routing below keeps these lanes out of its rotation.
    if (authored.nonempty()) {
        const model_name = if (eq(kind, "AlternateBloonSplitter")) "AlternateBloonsSplitterModel" else try std.fmt.allocPrint(a, "{s}Model", .{kind});
        m.authored_split = try out.node(a, .{ .name = model_name, .order = authored });
    }
    var result = try out.node(a, .{
        .type = @as(Text, if (per_round) "AlternateRound" else if (multi) "AlternateRoundMultiPath" else if (typed or tagged) "MoabOnly" else if (rules) "Rule" else "AlternateBloons"),
        .order = order.items,
        .roundsPerPath = rule.get("roundsPerPath"),
        .currentRoundOffset = rule.get("currentRoundOffset"),
        .doesNotLoop = if (rule.has("doesNotLoop")) try flag(rule, "doesNotLoop") else null,
    });
    if (multi) try out.put(a, &result, "groups", rule.get("groupPaths"));
    if (moab.nonempty()) try out.put(a, &result, "moab", moab);
    if (prime) |name| try out.put(a, &result, "prime", name);
    // Spawner.Emit resolves overrideBossPath before asking for the
    // splitter's tag or rule choice. Some overrides sit outside paths.
    const forced = if (rule.has("overrideBossPath")) try id(rule.get("overrideBossPath")) else 0;
    if (forced != 0) try out.put(a, &result, "bossOverride", try m.objectName(forced));
    if (bosses.nonempty()) try out.put(a, &result, "bossTags", bosses);
    const root = try m.scene.get(m.scene.root);
    const distance = try root.value(f32, "overrideBossSpawnDistance", 0);
    if (distance > 0) try out.put(a, &result, "bossSpawn", distance);
    if (switchable) try out.put(a, &result, "switchable", true);
    return result;
}

// PathManager.Init (12ab720) builds all scene paths, including
// those outside the splitter's current spawn and exit choices.
pub fn routing(m: *const Map) !Node {
    if (m.issues.items.len > 0) return error.UnsupportedMapMechanics;
    var paths = out.array(m.a);
    var connected = out.array(m.a);
    var names: std.StringHashMapUnmanaged(Node) = .empty;
    for (m.lanes.items) |l| {
        const root = try m.split.get("order").hasString(l.name);
        const item = try names.getOrPut(m.a, l.name);
        if (item.found_existing) return error.DuplicateLane;
        item.value_ptr.* = try l.route(m.a);
        if (!root) try out.add(m.a, &connected, item.value_ptr.*);
    }
    for (try m.split.items("order")) |ref| try out.add(m.a, &paths, names.get(try ref.string()) orelse return error.UnknownLane);
    var result = try out.node(m.a, .{ .type = m.split.get("type"), .paths = paths, .roundsPerPath = m.split.get("roundsPerPath"), .currentRoundOffset = m.split.get("currentRoundOffset"), .doesNotLoop = m.split.get("doesNotLoop") });
    for ([_]Text{ "groups", "moab", "prime", "switchable", "bossOverride", "bossTags", "bossSpawn" }) |field| if (m.split.has(field)) try out.put(m.a, &result, field, m.split.get(field));
    if (connected.nonempty()) try out.put(m.a, &result, "linked", connected);
    if (m.script.exists()) try out.put(m.a, &result, "script", m.script);
    return result;
}
