//! Map.CanPlace, surface precedence, and full-size tower collisions.
const specs = @import("../catalog/types/placement.zig");
const track = @import("../core/track.zig");
const Vec = track.Vec;
pub const Shape = specs.Shape;
pub const Surface = specs.Surface;
pub const Site = specs.Site;
pub const Location = specs.Location;
pub const Zones = specs.Zones;
pub const Coating = specs.Coating;
pub const Platform = specs.Platform;
pub const location = specs.location;

// The asset importer asks the same geometry code as the runtime for the
// initial shop grid. Input and output are row-major by shop, then point.
pub const Grid = struct {
    areas: []const track.Area,
    surfaces: []const Surface,
    shapes: []const Shape,
    points: []const Vec,
    forced_slot: ?usize = null,
    occupied: []const struct { pos: Vec, shape: Shape } = &.{},
};

pub fn grid(input: Grid, out: []u8) !void {
    if (input.shapes.len > 64 or input.areas.len != input.surfaces.len or
        input.shapes.len * input.points.len != out.len) return error.InvalidPlacementGrid;
    var index: usize = 0;
    for (input.shapes, 0..) |shape, i| {
        // A forced-release, zero-radius sub-tower has no legal grid sites.
        if (input.forced_slot == i) {
            @memset(out[index..][0..input.points.len], 0);
            index += input.points.len;
            continue;
        }
        if (shape.radius <= 0 or shape.width < 0 or shape.height < 0) return error.InvalidFootprint;
        for (input.points) |point| {
            var valid = location(input.areas, input.surfaces, @intCast(i), shape, &.{}, point, .{}) != null;
            if (valid) for (input.occupied) |site| {
                if (shape.overlaps(point, site.shape, site.pos)) {
                    valid = false;
                    break;
                }
            };
            out[index] = @intFromBool(valid);
            index += 1;
        }
    }
}
