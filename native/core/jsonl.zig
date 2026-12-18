const std = @import("std");

pub fn line(w: *std.Io.Writer, value: anytype) !void {
    try std.json.Stringify.value(value, .{ .emit_null_optional_fields = false }, w);
    try w.writeByte('\n');
}
