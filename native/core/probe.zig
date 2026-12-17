//! Isolated initial conditions shared by local assembly and private runs.
const std = @import("std");

pub const Probe = struct {
    first: u32,
    last: u32,
    cash: u32,
    lives: u32,

    pub fn parse(node: @import("../ingest/json.zig").Node) !Probe {
        var result: Probe = undefined;
        if ((try node.keys()).len != 4) return error.InvalidProbe;
        inline for (@typeInfo(Probe).@"struct".field_names) |key| @field(result, key) = try node.read(u32, key);
        if (result.first == 0 or result.last < result.first or result.last > 9999 or
            result.lives == 0 or result.lives > 1 << 24 or result.cash > 1 << 24) return error.InvalidProbe;
        return result;
    }
};

test "private probes need valid rounds and exactly representable starting balances" {
    const Node = @import("../ingest/json.zig").Node;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const valid = try Probe.parse(try Node.parse(arena.allocator(),
        \\{"first":500,"last":500,"cash":0,"lives":16777216}
    ));
    try std.testing.expectEqual(500, valid.first);
    for ([_][]const u8{
        \\{"first":0,"last":1,"cash":1,"lives":1}
        ,
        \\{"first":501,"last":500,"cash":1,"lives":1}
        ,
        \\{"first":1,"last":10000,"cash":1,"lives":1}
        ,
        \\{"first":1,"last":2,"cash":1,"lives":0}
        ,
        \\{"first":1,"last":2,"cash":16777217,"lives":1}
        ,
    }) |json| try std.testing.expectError(error.InvalidProbe, Probe.parse(try Node.parse(arena.allocator(), json)));
}
