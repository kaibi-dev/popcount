//! Loopback-only, one request per connection, with static embedded assets.
//! Browser requests can only replay the already-opened offline catalog.
const std = @import("std");
const Io = std.Io;
const http = std.http;
const common = @import("common.zig");
const Node = common.Node;
const Text = common.Text;
const eq = common.eq;
const Scene = @import("replay.zig").Scene;
const json = "application/json; charset=utf-8";
const limit = 4 * 1024 * 1024;

pub fn run(c: common.Context, args: []const Text) !void {
    var it = common.Args{ .list = args };
    const catalog = try it.value();
    var trace: ?Text = null;
    var port: ?u16 = null;
    var output: ?Text = null;
    while (it.next()) |arg| {
        if (eq(arg, "--port")) {
            port = try std.fmt.parseInt(u16, try it.value(), 10);
        } else if (eq(arg, "--out")) {
            output = try it.value();
        } else if (!std.mem.startsWith(u8, arg, "--") and trace == null) {
            trace = arg;
        } else return error.InvalidArguments;
    }
    if (output) |path| {
        if (port != null) return error.InvalidArguments;
        try c.checkNew(path);
    }
    const scene = blk: {
        const bytes = try common.cwd().readFileAlloc(c.io, catalog, std.heap.page_allocator, .limited(512 * 1024 * 1024));
        defer std.heap.page_allocator.free(bytes);
        break :blk try Scene.open(c.a, bytes);
    };
    defer scene.catalog.release();
    var first: Io.Writer.Allocating = .init(std.heap.smp_allocator);
    defer first.deinit();
    {
        var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer scratch.deinit();
        const a = scratch.allocator();
        var body = common.out.object();
        if (trace) |path| try common.out.put(a, &body, "trace", try parse(a, try c.read(common.cwd(), path, limit)));
        try scene.render(a, body, &first.writer);
    }
    if (output) |path| {
        try @import("../assets.zig").save(c.io, path, first.written());
        return c.line(.{ .view = path, .bytes = first.written().len });
    }
    const address = try Io.net.IpAddress.parse("127.0.0.1", port orelse 0);
    var server = try address.listen(c.io, .{});
    defer server.deinit(c.io);
    const origin = try std.fmt.allocPrint(c.a, "http://127.0.0.1:{d}", .{server.socket.address.getPort()});
    var app = App{ .scene = &scene, .origin = origin, .first = first.written() };
    var group: Io.Group = .init;
    defer group.cancel(c.io);
    try c.w.print("Popcount viewer  {s}/   (Ctrl+C to stop)\n", .{origin});
    try c.w.flush();
    while (true) {
        const stream = try server.accept(c.io);
        errdefer stream.close(c.io);
        try app.slots.wait(c.io);
        try group.concurrent(c.io, App.handle, .{ &app, c.io, stream });
    }
}

fn parse(a: std.mem.Allocator, bytes: Text) !Node {
    var scanner = std.json.Scanner.initCompleteInput(a, bytes);
    defer scanner.deinit();
    while (try scanner.next() != .end_of_document) {
        if (scanner.stackHeight() > 64) return error.RequestTooDeep;
    }
    return Node.parse(a, bytes);
}

const App = struct {
    scene: *const Scene,
    origin: Text,
    first: Text,
    slots: Io.Semaphore = .{ .permits = 8 },
    simulation: Io.Semaphore = .{ .permits = 1 },

    fn handle(app: *App, io: Io, stream: Io.net.Stream) void {
        defer app.slots.post(io);
        defer stream.close(io);
        var input: [16 * 1024]u8 = undefined;
        var output: [16 * 1024]u8 = undefined;
        var reader = stream.reader(io, &input);
        var writer = stream.writer(io, &output);
        var server = http.Server.init(&reader.interface, &writer.interface);
        var r = server.receiveHead() catch return;
        app.serve(io, &r) catch return;
    }

    fn allowed(app: *const App, r: *const http.Server.Request) bool {
        var headers = r.iterateHeaders();
        var host = false;
        while (headers.next()) |header| {
            if (std.ascii.eqlIgnoreCase(header.name, "host")) {
                if (host or !eq(header.value, app.origin["http://".len..])) return false;
                host = true;
            } else if (std.ascii.eqlIgnoreCase(header.name, "origin") and !eq(header.value, app.origin)) return false;
        }
        return host;
    }

    fn serve(app: *App, io: Io, r: *http.Server.Request) !void {
        if (!app.allowed(r)) return reply(r, .forbidden, json, "{}");
        const path = r.head.target;
        if (r.head.method == .GET) {
            if (eq(path, "/api")) return reply(r, .ok, json, app.first);
            if (eq(path, "/")) return reply(r, .ok, "text/html; charset=utf-8", @embedFile("web/index.html"));
            if (eq(path, "/viewer.css")) return reply(r, .ok, "text/css; charset=utf-8", @embedFile("web/viewer.css"));
            if (eq(path, "/viewer.js")) return reply(r, .ok, "text/javascript; charset=utf-8", @embedFile("web/viewer.js"));
            if (eq(path, "/board.js")) return reply(r, .ok, "text/javascript; charset=utf-8", @embedFile("web/board.js"));
            return reply(r, .not_found, json, "{}");
        }
        const mime = std.mem.sliceTo(r.head.content_type orelse "", ';');
        if (r.head.method != .POST or !eq(path, "/api") or !std.ascii.eqlIgnoreCase(mime, "application/json"))
            return reply(r, .forbidden, json, "{}");
        const n = r.head.content_length orelse 0;
        if (n == 0 or n > limit or r.head.transfer_encoding != .none) {
            return reply(r, .payload_too_large, json, "{\"error\":\"Expected a JSON request up to 4 MiB.\"}");
        }
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const buf = try a.alloc(u8, @intCast(n));
        const body = try r.readerExpectContinue(&.{});
        try body.readSliceAll(buf);
        try app.simulation.wait(io);
        defer app.simulation.post(io);
        const request = parse(a, buf) catch |err| return badRequest(r, err);
        var response: Io.Writer.Allocating = .init(std.heap.smp_allocator);
        defer response.deinit();
        app.scene.render(a, request, &response.writer) catch |err| return badRequest(r, err);
        return reply(r, .ok, json, response.written());
    }
};

fn badRequest(r: *http.Server.Request, err: anyerror) !void {
    var buf: [512]u8 = undefined;
    const message = try std.fmt.bufPrint(&buf, "{{\"error\":\"{s}\"}}", .{@errorName(err)});
    return reply(r, .bad_request, json, message);
}

fn reply(r: *http.Server.Request, status: http.Status, mime: Text, bytes: Text) !void {
    return r.respond(bytes, .{
        .status = status,
        .keep_alive = false,
        .extra_headers = &.{
            .{ .name = "Content-Type", .value = mime },
            .{ .name = "Cache-Control", .value = "no-store" },
            .{ .name = "X-Content-Type-Options", .value = "nosniff" },
            .{ .name = "Content-Security-Policy", .value = "default-src 'self'; style-src 'self' 'unsafe-inline'; frame-ancestors 'none'; object-src 'none'; base-uri 'none'" },
        },
    });
}

fn exchange(app: *App, a: std.mem.Allocator, origin: Text, value: anytype, expected_status: Text) !Node {
    const body = try std.json.Stringify.valueAlloc(a, value, .{ .emit_null_optional_fields = false });
    const bytes = try std.fmt.allocPrint(a, "POST /api HTTP/1.1\r\nHost: 127.0.0.1:8000\r\nOrigin: {s}\r\nContent-Type: application/json\r\nContent-Length: {d}\r\n\r\n{s}", .{ origin, body.len, body });
    var input: Io.Reader = .fixed(bytes);
    var output: Io.Writer.Allocating = .init(a);
    var http_server = http.Server.init(&input, &output.writer);
    var request = try http_server.receiveHead();
    try app.serve(std.testing.io, &request);
    const response = output.written();
    try std.testing.expect(std.mem.startsWith(u8, response, expected_status));
    const start = std.mem.find(u8, response, "\r\n\r\n") orelse return error.BadResponse;
    return Node.parse(a, response[start + 4 ..]);
}

test "a tactical episode survives browser replay and isolated branching while forged state and cross-origin requests fail" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cwd = common.cwd();
    const io = std.testing.io;
    const limit_bytes: Io.Limit = .limited(limit);
    const packed_bytes = try @import("../ingest.zig").pack(
        try cwd.readFileAlloc(io, "examples/observation.json", a, limit_bytes),
        try cwd.readFileAlloc(io, "examples/models.json", a, limit_bytes),
    );
    defer std.heap.page_allocator.free(packed_bytes);
    const scene = try Scene.open(a, packed_bytes);
    defer scene.catalog.release();
    const source = try @import("../offline/rollout.zig").Trace.timed(scene.catalog, a, try cwd.readFileAlloc(io, "examples/tactical.json", a, limit_bytes));
    var app = App{ .scene = &scene, .origin = "http://127.0.0.1:8000", .first = "" };
    const film = try exchange(&app, a, app.origin, .{ .trace = source }, "HTTP/1.1 200 ");
    const trace = film.get("trace");
    const replay = try exchange(&app, a, app.origin, .{ .trace = trace.v }, "HTTP/1.1 200 ");
    try std.testing.expect(common.equal(film, replay));
    const branch = .{ .trace = trace.v, .count = 0, .action = .{ .op = "place", .tower = "Needle", .x = 36, .y = 0 } };
    const result = try exchange(&app, a, app.origin, branch, "HTTP/1.1 200 ");
    const rows = try result.get("trace").items("steps");
    try std.testing.expectEqual(1, rows.len);
    try std.testing.expectEqual(36, try (try rows[0].get("after").items("towers"))[0].read(f64, "x"));
    _ = try exchange(&app, a, "http://other.invalid", branch, "HTTP/1.1 403 ");
    var mutated = trace;
    const steps = try common.out.rows(&mutated, "steps");
    try common.out.put(a, try common.out.field(&steps[0], "after"), "availableCash", 999999);
    const failure = try exchange(&app, a, app.origin, .{ .trace = mutated.v }, "HTTP/1.1 400 ");
    try std.testing.expect(failure.get("error").is("ReplayMismatch"));
}
