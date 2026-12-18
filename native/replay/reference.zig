//! Compare only after the corresponding transition. Native samples must
//! never supply state or random draws to the independent simulation.
const std = @import("std");
const data = @import("../ingest.zig");
const digest = @import("../ingest/digest.zig").digest;
const Text = []const u8;

pub const Level = enum { standard, ordered, internal };
pub const Options = struct {
    reference: ?Text = null,
    cache_dir: ?Text = null,
    level: Level = .standard,
    continuity: bool = false,
};

pub const Reference = struct {
    samples: []const data.Node,
    frame_hash: ?Text,

    pub fn load(a: std.mem.Allocator, io: std.Io, file: Text, trace: data.Node, frames: bool) !Reference {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, file, a, .limited(16 * 1024 * 1024));
        const report = try data.parse(a, bytes);
        if (!trace.get("meta").get("backend").is("popcount-headless-v1") or
            !report.get("resultHash").is(try digest(a, trace))) return error.ReferenceBinding;
        const count = (try trace.items("steps")).len;
        const samples = try report.get("profile").items("rng");
        if (try report.read(usize, "decisions") != count or samples.len != count + 1) return error.IncompleteRngEvidence;
        return .{ .samples = samples, .frame_hash = if (frames) try report.get("frames").str("sha256") else null };
    }

    pub fn check(self: Reference, index: usize, tick: u32, pending: i32) !void {
        const sample = self.samples[index];
        const clock = try sample.read(u32, "tick");
        const expected = try sample.read(i32, "synced");
        if (clock != tick or expected != pending) {
            std.log.err("decision {d} synced RNG at tick {d}: simulated {d}, observed {d} at tick {d}", .{ index, tick, pending, expected, clock });
            return error.RngBoundaryMismatch;
        }
    }
};
