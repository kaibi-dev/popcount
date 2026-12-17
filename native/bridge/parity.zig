//! Join audited rules to native identities. A shared body, a source comment
//! or a passing replay cannot confer a review on another method.
const std = @import("std");
const common = @import("common.zig");
const src = @import("../assets/source.zig");
const symbols = @import("symbols.zig");
const Text = common.Text;
const Context = common.Context;
const eq = common.eq;

const Review = struct {
    namespace: symbols.Namespace,
    token: Text,
    rva: Text,
    name: Text,
    owner: Text,
    rule: Text,
    evidence: Text,
    remaining: Text,
};
const Ledger = struct { build: Text, reviews: []const Review };
const Export = enum { ok, warning, review, incomplete, failed, missing, abstract };
const Counts = struct {
    methods: usize = 0,
    abstract: usize = 0,
    missing: usize = 0,
    partial: usize = 0,
    unreviewed: usize = 0,
};

fn validate(review: Review, method: symbols.Method) !void {
    if (!eq(review.name, method.method) or !eq(review.rva, method.rva orelse return error.AbstractReview))
        return error.MethodIdentityMismatch;
    for ([_]Text{ review.owner, review.rule, review.evidence, review.remaining }) |field| {
        if (std.mem.trim(u8, field, " \r\n\t").len == 0) return error.IncompleteReview;
    }
}

fn inventory(c: Context, root: Text, ns: symbols.Namespace, reviews: []const Review) !Counts {
    const suffix = if (ns == .Simulation) "" else try std.fmt.allocPrint(c.a, "-{s}", .{try std.ascii.allocLowerString(c.a, @tagName(ns))});
    const path = try std.fmt.allocPrint(c.a, "{s}/ghidra-{s}{s}", .{ root, src.build, suffix });
    const dir = try common.cwd().openDir(c.io, path, .{});
    defer dir.close(c.io);
    const index = try symbols.Index.load(c, dir, ns);
    if (!index.binaryChecked) return error.UnverifiedBinary;
    var audited = std.StringHashMapUnmanaged(Review).empty;
    for (reviews) |review| {
        if (review.namespace != ns) continue;
        const method = index.methods.map.get(review.token) orelse return error.UnknownReviewToken;
        try validate(review, method);
        if (!try c.exists(common.cwd(), review.owner)) return error.MissingImplementation;
        if ((try audited.fetchPut(c.a, review.token, review)) != null) return error.DuplicateReview;
    }
    var statuses = std.AutoHashMapUnmanaged(u32, Export).empty;
    var lines = std.mem.tokenizeAny(u8, try c.read(dir, "report.tsv", 16 * 1024 * 1024), "\r\n");
    while (lines.next()) |line| {
        const fields = std.mem.cutScalar(u8, line, '\t') orelse return error.MalformedReport;
        const addr = try std.fmt.parseInt(u32, fields[0], 16);
        const status = std.meta.stringToEnum(Export, std.mem.sliceTo(fields[1], '\t')) orelse return error.InvalidStatus;
        if (status == .abstract or status == .missing or try statuses.fetchPut(c.a, addr, status) != null)
            return error.MalformedReport;
    }
    const folder = try dir.openDir(c.io, "c", .{ .iterate = true });
    defer folder.close(c.io);
    var files = std.AutoHashMapUnmanaged(u32, void).empty;
    var it = folder.iterate();
    while (try it.next(c.io)) |file| {
        if (file.kind != .file or file.name.len != 10 or !src.ends(file.name, ".c")) continue;
        const addr = std.fmt.parseInt(u32, file.name[0..8], 16) catch continue;
        try files.put(c.a, addr, {});
    }
    var counts = Counts{};
    for (index.methods.map.keys(), index.methods.map.values()) |token, method| {
        const review = audited.get(token);
        const status: Export = if (method.kind == .abstract) .abstract else if (method.rva) |rva| blk: {
            const addr = try symbols.hex(rva);
            break :blk if (files.contains(addr)) statuses.get(addr) orelse .missing else .missing;
        } else .missing;
        counts.methods += 1;
        switch (status) {
            .abstract => counts.abstract += 1,
            .missing, .failed, .incomplete => counts.missing += 1,
            else => if (review != null) {
                counts.partial += 1;
            } else {
                counts.unreviewed += 1;
            },
        }
        try c.line(.{
            .namespace = ns,
            .token = token,
            .type = method.type,
            .method = method.method,
            .rva = method.rva,
            .listing = method.listing,
            .ordinal = method.ordinal,
            .pseudocode = method.pseudocode,
            .decompilation = status,
            .review = review,
        });
    }
    return counts;
}

pub fn run(c: Context, args: []const Text) !void {
    if (args.len < 1 or args.len > 2) return error.InvalidArguments;
    const ledger = try std.json.parseFromSliceLeaky(Ledger, c.a, try c.read(common.cwd(), args[0], 16 * 1024 * 1024), .{});
    if (!eq(ledger.build, src.build)) return error.UnrelatedLedger;
    var missing: usize = 0;
    for (std.enums.values(symbols.Namespace)) |ns| {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        var local = c;
        local.a = arena.allocator();
        const counts = try inventory(local, if (args.len == 2) args[1] else "runs", ns, ledger.reviews);
        try c.line(.{ .build = src.build, .namespace = ns, .summary = counts });
        missing += counts.missing;
    }
    if (missing != 0) return error.MissingNativeBodies;
}

test "an address and a matching name are both required for a review" {
    var review = Review{ .namespace = .Simulation, .name = "Process", .token = "0x6000001", .rva = "0x123", .owner = "a.zig", .rule = "order", .evidence = "probe", .remaining = "fork" };
    const method = symbols.Method{ .type = "A", .method = "Process", .rva = "0x123", .listing = "A.txt", .ordinal = 0, .kind = .method, .instructions = 1, .unresolved = 0 };
    try validate(review, method);
    review.rva = "0x124";
    try std.testing.expectError(error.MethodIdentityMismatch, validate(review, method));
    review.rva = "0x123";
    review.name = "Initialise";
    try std.testing.expectError(error.MethodIdentityMismatch, validate(review, method));
}
