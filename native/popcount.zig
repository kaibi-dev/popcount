//! Versioned C interface. Catalogs own immutable game data shared by matches.
const std = @import("std");
const track = @import("core/track.zig");
const Catalog = @import("catalog/catalog.zig").Catalog;
const heap = std.heap.page_allocator;

pub const external_archive = @import("builtin").output_mode == .Obj;

export fn pc_measure_path(json: [*]const u8, size: usize, out: *[3]f32) ?[*:0]const u8 {
    var arena = std.heap.ArenaAllocator.init(heap);
    defer arena.deinit();
    out.* = @import("ingest/routes.zig").measure(arena.allocator(), json[0..size]) catch |err| return @errorName(err);
    return null;
}

export fn pc_placement_grid(json: [*]const u8, size: usize, out: [*]u8, length: usize) ?[*:0]const u8 {
    var arena = std.heap.ArenaAllocator.init(heap);
    defer arena.deinit();
    @import("ingest/terrain.zig").grid(arena.allocator(), json[0..size], out[0..length]) catch |err| return @errorName(err);
    return null;
}

export fn pc_catalog_drop(c: *Catalog) void {
    c.release();
}

const archive = @import("catalog/archive.zig");
extern fn popcount_compile_bytes(snapshot: [*]const u8, n_snapshot: usize, models: [*]const u8, n_models: usize, bytes: *[*]u8, length: *usize) ?[*:0]const u8;

export fn pc_catalog_compile(snapshot: [*]const u8, n_snapshot: usize, models: [*]const u8, n_models: usize, bytes: *[*]u8, length: *usize) ?[*:0]const u8 {
    const compile = if (@import("builtin").output_mode == .Obj) popcount_compile_bytes else @import("ingest.zig").compileBytes;
    return compile(snapshot, n_snapshot, models, n_models, bytes, length);
}

export fn pc_env_sweep(m: *Match, frames: u32, checkpoint: u32, shops: [*]const u32, count: usize, jobs: u32, bytes: *[*]const u8, length: *usize) ?[*:0]const u8 {
    const report = @import("offline/sweep.zig").run(m, .{ .frames = frames, .checkpoint = checkpoint, .shops = shops[0..count], .jobs = jobs }) catch |err| return @errorName(err);
    bytes.* = report.json.ptr;
    length.* = report.json.len;
    return null;
}

export fn pc_env_plan(m: *Match, bytes: *[*]const u8, length: *usize) ?[*:0]const u8 {
    const raw = @import("offline/planner.zig").json(m) catch |err| return @errorName(err);
    bytes.* = raw.ptr;
    length.* = raw.len;
    return null;
}

export fn pc_env_coverage(m: *Match, bytes: *[*]const u8, length: *usize) ?[*:0]const u8 {
    const raw = @import("offline/potential.zig").coverage(m) catch |err| return @errorName(err);
    bytes.* = raw.ptr;
    length.* = raw.len;
    return null;
}

export fn pc_env_actions(m: *Match, all: bool, bytes: *[*]const u8, length: *usize) ?[*:0]const u8 {
    const encoded = @import("actions/command.zig").choices(m, all) catch |err| return @errorName(err);
    bytes.* = encoded.ptr;
    length.* = encoded.len;
    return null;
}

const decisions = @import("actions/decisions.zig");
const Batch = decisions.Batch;
const tactical = @import("offline/tactical.zig");
const raster = @import("offline/raster.zig");

export fn pc_env_tactical(m: *Match, opts: ?*const tactical.Options, result: *tactical.View) ?[*:0]const u8 {
    const config = tactical.Options.config(opts) catch |err| return @errorName(err);
    result.* = tactical.View.read(m, config) catch |err| return @errorName(err);
    return null;
}

export fn pc_env_power_view(m: *Match, result: *tactical.PowerView) ?[*:0]const u8 {
    result.* = tactical.PowerView.read(m) catch |err| return @errorName(err);
    return null;
}

export fn pc_batch_power_view(b: *const Batch, lane: usize, result: *tactical.PowerView) ?[*:0]const u8 {
    if (lane >= b.matches.len) return @errorName(error.InvalidLane);
    if (b.errors[lane]) |err| return @errorName(err);
    return pc_env_power_view(b.matches[lane], result);
}

export fn pc_env_tactical_actions(m: *Match, opts: ?*const tactical.Options, bytes: *[*]const u8, length: *usize) ?[*:0]const u8 {
    const config = tactical.Options.config(opts) catch |err| return @errorName(err);
    const raw = tactical.actions(m, config) catch |err| return @errorName(err);
    bytes.* = raw.ptr;
    length.* = raw.len;
    return null;
}

export fn pc_env_decision(m: *Match, result: *decisions.View) ?[*:0]const u8 {
    result.* = decisions.View.read(m) catch |err| return @errorName(err);
    return null;
}

export fn pc_batch_create(c: *Catalog, seeds: [*]const i32, count: usize, result: **Batch) ?[*:0]const u8 {
    result.* = Batch.create(c, seeds[0..count]) catch |err| return @errorName(err);
    return null;
}

export fn pc_batch_create_tactical(c: *Catalog, seeds: [*]const i32, count: usize, opts: ?*const tactical.Options, result: **Batch) ?[*:0]const u8 {
    const config = tactical.Options.config(opts) catch |err| return @errorName(err);
    result.* = Batch.init(c, seeds[0..count], config) catch |err| return @errorName(err);
    return null;
}

export fn pc_batch_tactical_views(b: *const Batch) ?[*]const tactical.View {
    return if (b.tactical) |views| views.ptr else null;
}

export fn pc_batch_step_timed(b: *Batch, indices: [*]const u32, ticks: [*]const u32, count: usize, until_idle: bool) ?[*:0]const u8 {
    b.stepTimed(indices[0..count], ticks[0..count], until_idle) catch |err| return @errorName(err);
    return null;
}

export fn pc_batch_step_actions(b: *Batch, actions: [*]const match.Action, ticks: [*]const u32, count: usize, until_idle: bool) ?[*:0]const u8 {
    b.stepActions(actions[0..count], ticks[0..count], until_idle) catch |err| return @errorName(err);
    return null;
}

export fn pc_batch_fork_lane(b: *const Batch, lane: usize, result: **Match) ?[*:0]const u8 {
    if (lane >= b.matches.len) return @errorName(error.InvalidLane);
    if (b.errors[lane]) |err| return @errorName(err);
    result.* = b.matches[lane].fork() catch |err| return @errorName(err);
    return null;
}

export fn pc_batch_site(b: *const Batch, lane: usize, shop: u32, x: f32, y: f32, exclude: i64, price: *f32) bool {
    if (lane >= b.matches.len or b.errors[lane] != null) return false;
    return pc_env_site(b.matches[lane], shop, x, y, exclude, price);
}

export fn pc_env_static_raster(m: *const Match, out: [*]f32, length: usize) ?[*:0]const u8 {
    raster.fillStatic(m, out[0..length]) catch |err| return @errorName(err);
    return null;
}

export fn pc_env_dynamic_raster(m: *const Match, out: [*]f32, length: usize) ?[*:0]const u8 {
    raster.fillDynamic(m, out[0..length]) catch |err| return @errorName(err);
    return null;
}

export fn pc_env_site_mask(m: *const Match, shop: u32, mask: [*]u8, prices: ?[*]f32, length: usize) ?[*:0]const u8 {
    raster.fillSiteMask(m, shop, mask[0..length], if (prices) |p| p[0..length] else null) catch |err| return @errorName(err);
    return null;
}

export fn pc_batch_static_raster(b: *const Batch, lane: usize, out: [*]f32, length: usize) ?[*:0]const u8 {
    if (lane >= b.matches.len) return @errorName(error.InvalidLane);
    if (b.errors[lane]) |err| return @errorName(err);
    raster.fillStatic(b.matches[lane], out[0..length]) catch |err| return @errorName(err);
    return null;
}

export fn pc_batch_dynamic_raster(b: *const Batch, out: [*]f32, length: usize) ?[*:0]const u8 {
    const stride = raster.dynamic_len;
    if (length != b.matches.len * stride) return @errorName(error.InvalidBufferLength);
    for (b.matches, b.errors, 0..) |m, err, i| {
        if (err) |e| return @errorName(e);
        raster.fillDynamic(m, out[i * stride ..][0..stride]) catch |e| return @errorName(e);
    }
    return null;
}

export fn pc_batch_site_mask(b: *const Batch, lane: usize, shop: u32, mask: [*]u8, prices: ?[*]f32, length: usize) ?[*:0]const u8 {
    if (lane >= b.matches.len) return @errorName(error.InvalidLane);
    if (b.errors[lane]) |err| return @errorName(err);
    raster.fillSiteMask(b.matches[lane], shop, mask[0..length], if (prices) |p| p[0..length] else null) catch |err| return @errorName(err);
    return null;
}

export fn pc_batch_set_jobs(b: *Batch, jobs: u32) ?[*:0]const u8 {
    b.setJobs(jobs) catch |err| return @errorName(err);
    return null;
}

export fn pc_batch_lane_error(b: *const Batch, index: usize) ?[*:0]const u8 {
    if (index >= b.matches.len) return @errorName(error.InvalidLane);
    return if (b.errors[index]) |err| @errorName(err) else null;
}

export fn pc_batch_drop(b: *Batch) void {
    b.destroy();
}

export fn pc_batch_views(b: *const Batch) [*]const decisions.View {
    return b.views.ptr;
}

export fn pc_batch_step(b: *Batch, indices: [*]const u32, count: usize) ?[*:0]const u8 {
    b.step(indices[0..count]) catch |err| return @errorName(err);
    return null;
}

export fn pc_batch_reset(b: *Batch, index: usize, seed: i32) ?[*:0]const u8 {
    b.reset(index, seed) catch |err| return @errorName(err);
    return null;
}
export fn pc_catalog_free(bytes: [*]u8, size: usize) void {
    heap.free(bytes[0..size]);
}
export fn pc_catalog_open(bytes: [*]const u8, size: usize, result: **Catalog) ?[*:0]const u8 {
    result.* = archive.open(bytes[0..size]) catch |err| return @errorName(err);
    return null;
}

export fn pc_probe_prepare(m: *Match) ?[*:0]const u8 {
    @import("offline/probe.zig").prepare(m) catch |err| return @errorName(err);
    return null;
}

export fn pc_probe_cast(m: *Match, bytes: *[*]const u8, length: *usize) ?[*:0]const u8 {
    _ = m.output.reset(.retain_capacity);
    const a = m.output.allocator();
    const names = @import("offline/probe.zig").activate(m, a) catch |err| return @errorName(err);
    const result = std.json.Stringify.valueAlloc(a, names, .{}) catch |err| return @errorName(err);
    bytes.* = result.ptr;
    length.* = result.len;
    return null;
}

export fn pc_probe_wave(m: *Match, distance: f32, indices: [*]const u32, count: usize) ?[*:0]const u8 {
    @import("offline/probe.zig").wave(m, distance, indices[0..count]) catch |err| return @errorName(err);
    return null;
}

const match = @import("sim/match.zig");
const Match = match.Match;

export fn pc_match_abi() u32 {
    return 4;
}

export fn pc_env_create(c: *Catalog, seed: ?*const i32, result: **Match) ?[*:0]const u8 {
    result.* = Match.create(c, if (seed) |s| s.* else null) catch |err| return @errorName(err);
    return null;
}

export fn pc_env_reset(m: *Match, seed: ?*const i32) ?[*:0]const u8 {
    m.reset(if (seed) |s| s.* else null) catch |err| return @errorName(err);
    return null;
}

export fn pc_env_drop(m: *Match) void {
    m.destroy();
}

export fn pc_env_fork(m: *const Match, result: **Match) ?[*:0]const u8 {
    result.* = m.fork() catch |err| return @errorName(err);
    return null;
}

export fn pc_env_apply_json(m: *Match, bytes: [*]const u8, n: usize) ?[*:0]const u8 {
    if (n > 65536) return @errorName(error.CommandTooLarge);
    var arena = std.heap.ArenaAllocator.init(heap);
    defer arena.deinit();
    const a = arena.allocator();
    const row = @import("ingest/json.zig").Node.parse(a, bytes[0..n]) catch |err| return @errorName(err);
    const q = @import("offline/micro.zig").decode(a, m.data(), row) catch |err| return @errorName(err);
    return pc_env_apply_action(m, &q);
}

export fn pc_env_apply_action(m: *Match, q: *const match.Action) ?[*:0]const u8 {
    m.apply(q.*) catch |err| return @errorName(err);
    return null;
}

export fn pc_env_step(m: *Match, ticks: u32, until_idle: bool) ?[*:0]const u8 {
    m.advance(ticks, until_idle) catch |err| return @errorName(err);
    return null;
}

export fn pc_env_site(m: *const Match, shop: u32, x: f32, y: f32, exclude: i64, price: *f32) bool {
    if (shop >= m.data().shop.len) return false;
    const p = track.Vec{ .x = x, .y = y };
    price.* = m.price(shop, p);
    return m.location(shop, p, exclude) != null;
}

const observe = @import("replay/observe.zig");
export fn pc_env_observe(m: *Match, entities: bool, result: *observe.Frame) ?[*:0]const u8 {
    result.* = observe.Frame.read(m, entities) catch |err| return @errorName(err);
    return null;
}

export fn pc_env_state(m: *Match, bytes: *[*]const u8, length: *usize) ?[*:0]const u8 {
    const encoded = observe.state(m) catch |err| return @errorName(err);
    bytes.* = encoded.ptr;
    length.* = encoded.len;
    return null;
}
