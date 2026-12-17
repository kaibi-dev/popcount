//! Resolve each projected action to catalog layer indices. A boss action
//! can reference another boss model without creating a split dependency.
const spec = @import("spec.zig");
const json = @import("../ingest/json.zig");
const Table = @import("../ingest/layers.zig").Table;
const Node = json.Node;

fn reference(t: *const Table, data: Node, key: json.Text) !u32 {
    return t.index(try data.read(json.Text, key));
}

pub fn append(t: *Table, row: Node) !u32 {
    const props = row.get("behavior");
    const behavior: spec.Behavior = switch (try row.read(spec.Family, "kind")) {
        .Bloonarius => .Bloonarius,
        .DreadRockBloon => .DreadRockBloon,
        .DiamondbackHead => .DiamondbackHead,
        .DiamondbackMiddle => .DiamondbackMiddle,
        .DiamondbackTail => .DiamondbackTail,
        .DiamondBloon => .DiamondBloon,
        .Dreadbloon => .{ .Dreadbloon = try props.record(t.a, spec.Shell, .{
            .rocks = try reference(t, props, "rocks"),
            .tags = try t.mask(props.get("tags")),
        }) },
        .Diamondback => .{ .Diamondback = try props.record(t.a, spec.Serpent, .{
            .head = try reference(t, props, "head"),
            .body = try reference(t, props, "body"),
            .tail = try reference(t, props, "tail"),
        }) },
        .Lych => .{ .Lych = try props.record(t.a, spec.Lych, .{ .tombstone = try reference(t, props, "tombstone") }) },
        .Vortex => .{ .Vortex = try props.decode(t.a, spec.Storm) },
        .Phayze => .{ .Phayze = try props.decode(t.a, spec.Portal) },
        .Blastapopoulos => .{ .Blastapopoulos = try props.decode(t.a, spec.Fire) },
        .MiniLych => .{ .MiniLych = try props.scalar(u32) },
        .Tombstone => .{ .Tombstone = try props.decode(t.a, spec.Grave) },
    };
    const actions = try row.items("spawns");
    const spawns = try t.a.alloc(spec.Spawn, actions.len);
    for (spawns, actions) |*result, action| {
        const names = try action.items("layers");
        const layers = try t.a.alloc(u32, names.len);
        for (layers, names) |*index, name| index.* = try t.index(try name.string());
        result.* = try action.record(t.a, spec.Spawn, .{ .layers = layers });
    }
    const config = try row.record(t.a, spec.Spec, .{ .behavior = behavior, .spawns = spawns });
    try config.validate(t.layers.len);
    const index: u32 = @intCast(t.encounters.items.len);
    try t.encounters.append(t.a, config);
    return index;
}
