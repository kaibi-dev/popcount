//! Run the existing Ghidra postscript locally. Never assign success to a
//! previous export when this invocation skipped or failed a requested RVA.
const std = @import("std");
const common = @import("common.zig");
const src = @import("../assets/source.zig");
const query = @import("decompile.zig");
const Prepared = @import("prepare.zig").Prepared;
const Usage = @import("operands.zig").Usage;
const Context = common.Context;
const Text = common.Text;
const eq = common.eq;
const Io = std.Io;
const Dir = Io.Dir;
const Environ = std.process.Environ.Map;
const join = std.fs.path.join;
const windows = @import("builtin").os.tag == .windows;

fn run(c: Context, env: *const Environ, log: Io.File, cmd: []const Text) !void {
    var child = try std.process.spawn(c.io, .{ .argv = cmd, .environ_map = env, .stdin = .ignore, .stdout = .{ .file = log }, .stderr = .{ .file = log }, .create_no_window = true });
    defer child.kill(c.io);
    const status = try child.wait(c.io);
    if (status != .exited or status.exited != 0) return error.GhidraFailed;
}
fn jdk(c: Context) !?Text {
    if (c.env.get("JAVA_HOME")) |path| return path;
    const local = toolsPath();
    if (!try c.exists(common.cwd(), local)) return null;
    const dir = try common.cwd().openDir(c.io, local, .{ .iterate = true });
    defer dir.close(c.io);
    var it = dir.iterate();
    while (try it.next(c.io)) |entry| if (entry.kind == .directory and src.has(entry.name, "jdk-25")) return try join(c.a, &.{ local, entry.name });
    return null;
}
fn toolsPath() Text {
    return ".dev/decompile";
}

fn launch(c: Context, v: query.Options, dir: Dir, game: Text, progress: Text) !void {
    const dest = try c.absolute(v.input.output.?);
    const home = v.ghidra orelse c.env.get("GHIDRA_HOME") orelse ".dev/decompile/ghidra_12.2_PUBLIC";
    const launcher = try c.absolute(try join(c.a, &.{ home, "support", if (windows) "analyzeHeadless.bat" else "analyzeHeadless" }));
    if (!try c.exists(common.cwd(), launcher)) return error.MissingGhidraInstallation;
    var env = try c.env.clone(c.a);
    const jdk_home = if (v.java) |path| path else try jdk(c);
    if (jdk_home) |value| {
        const path = try c.absolute(value);
        try env.put("JAVA_HOME", path);
        const bin = try join(c.a, &.{ path, "bin" });
        try env.put("PATH", try std.fmt.allocPrint(c.a, "{s}{c}{s}", .{ bin, @as(u8, if (windows) ';' else ':'), env.get("PATH") orelse "" }));
    }
    if (windows) {
        try dir.createDirPath(c.io, "config");
        try dir.createDirPath(c.io, "cache");
        try env.put("APPDATA", try join(c.a, &.{ dest, "config" }));
        const cache = try join(c.a, &.{ dest, "cache" });
        for ([_]Text{ "LOCALAPPDATA", "TEMP", "TMP" }) |key| try env.put(key, cache);
    }
    try env.put("GHIDRA_HEADLESS_JAVA_OPTIONS", "-Djava.awt.headless=true");
    if (!env.contains("GHIDRA_HEADLESS_MAXMEM")) try env.put("GHIDRA_HEADLESS_MAXMEM", "4G");
    const log = try dir.createFile(c.io, "headless.log", .{});
    defer log.close(c.io);
    const params = [_]Text{ "-noanalysis", "-max-cpu", "2", "-log", try join(c.a, &.{ dest, "ghidra.log" }) };
    const project = [_]Text{ launcher, dest, "Popcount" };
    errdefer std.log.err("Inspect {s}/headless.log for launcher diagnostics", .{dest});
    if (!try c.exists(dir, "Popcount.gpr")) {
        const binary = try c.absolute(try join(c.a, &.{ game, "GameAssembly.dll" }));
        try run(c, &env, log, &(project ++ [_]Text{ "-import", binary } ++ params));
    }
    try run(c, &env, log, &(project ++ [_]Text{ "-process", "GameAssembly.dll", "-readOnly" } ++ params ++ [_]Text{ "-scriptPath", try c.absolute("tools/ghidra"), "-postScript", "ExportSimulation.java", dest, src.assembly_hash, progress }));
}

const Status = enum { ok, warning, review, incomplete, failed };
const Counts = struct {
    ok: u32 = 0,
    warning: u32 = 0,
    review: u32 = 0,
    incomplete: u32 = 0,
    failed: u32 = 0,
    fn add(self: *Counts, s: Status) void {
        switch (s) {
            inline else => |key| @field(self, @tagName(key)) += 1,
        }
    }
};
const Rows = std.AutoArrayHashMapUnmanaged(u32, Text);

fn report(c: Context, dir: Dir, all: bool, recent: Rows) !void {
    var rows = recent;
    if (!all and try c.exists(dir, "report.tsv")) {
        var old = std.mem.tokenizeAny(u8, try c.read(dir, "report.tsv", 16 * 1024 * 1024), "\r\n");
        while (old.next()) |line| {
            const item = std.mem.cutScalar(u8, line, '\t') orelse return error.MalformedReport;
            const rva = try std.fmt.parseInt(u32, item[0], 16);
            if (!rows.contains(rva)) try rows.put(c.a, rva, line);
        }
    }
    const addrs = try c.a.dupe(u32, rows.keys());
    std.mem.sortUnstable(u32, addrs, {}, std.sort.asc(u32));
    var contents: Io.Writer.Allocating = .init(c.a);
    for (addrs) |rva| try contents.writer.print("{s}\n", .{rows.get(rva).?});
    try c.replace(dir, "report.tsv", contents.written());
}

pub fn execute(c: Context, v: query.Options, dir: Dir, game: Text, p: *const Prepared, usage: *Usage) !void {
    const progress = if (v.all) "all.tsv" else "selected.tsv";
    std.log.info("Build {s}, {d} native bodies selected. Progress in {s}/{s}", .{ src.build, p.targets.count(), v.input.output.?, progress });
    try c.replace(dir, progress, "");
    try launch(c, v, dir, game, progress);
    var counters = Counts{};
    var rows = Rows.empty;
    var lines = std.mem.tokenizeAny(u8, try c.read(dir, progress, 16 * 1024 * 1024), "\r\n");
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    var temp = c;
    temp.a = scratch.allocator();
    while (lines.next()) |line| {
        const fields = std.mem.cutScalar(u8, line, '\t') orelse return error.MalformedReport;
        const rva = try std.fmt.parseInt(u32, fields[0], 16);
        const status = std.meta.stringToEnum(Status, std.mem.sliceTo(fields[1], '\t')) orelse return error.InvalidStatus;
        if (!p.targets.contains(rva) or rows.contains(rva)) return error.UnexpectedExport;
        try rows.put(c.a, rva, line);
        counters.add(status);
        if (status != .failed) {
            _ = scratch.reset(.retain_capacity);
            try usage.update(temp, dir, rva);
        }
    }
    if (rows.count() != p.targets.count()) return error.IncompleteExport;
    try report(c, dir, v.all, rows);
    try c.line(.{ .namespace = v.input.namespace, .summary = p.summary, .exported = rows.count() - counters.failed, .statuses = counters, .references = usage.counts });
    if (counters.failed != 0) return error.DecompilationFailed;
}
