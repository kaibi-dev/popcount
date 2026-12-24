//! Loopback-only, one request per connection, with static embedded assets.
//! Browser requests can only replay or play catalogs supplied on the CLI.
const std = @import("std");
const Io = std.Io;
const http = std.http;
const common = @import("common.zig");
const Node = common.Node;
const Text = common.Text;
const eq = common.eq;
const Scene = @import("replay.zig").Scene;
const Session = @import("session.zig").Session;
const json = "application/json; charset=utf-8";
const limit = 4 * 1024 * 1024;
const heap = std.heap.smp_allocator;

const Entry = struct {
    path: Text,
    label: Text,
};

fn readLabel(a: std.mem.Allocator, io: Io, path: Text) Text {
    const stem = std.fs.path.stem(path);
    const file = common.cwd().openFile(io, path, .{}) catch return stem;
    defer file.close(io);
    var head: [20]u8 = undefined;
    var rbuf: [4096]u8 = undefined;
    var reader = file.reader(io, &rbuf);
    reader.interface.readSliceAll(&head) catch return stem;
    if (!std.mem.startsWith(u8, &head, "PCAT")) return stem;
    const meta_len = std.mem.readInt(u32, head[16..20], .little);
    if (meta_len == 0 or meta_len > 8 * 1024 * 1024) return stem;
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    const sa = scratch.allocator();
    const raw = sa.alloc(u8, meta_len) catch return stem;
    reader.interface.readSliceAll(raw) catch return stem;
    const info = Node.parse(sa, raw) catch return stem;
    const meta = info.get("meta");
    if (!meta.exists()) return stem;
    const map = meta.str("map") catch return stem;
    const diff = meta.value(Text, "difficulty", "") catch "";
    const mode_raw = meta.value(Text, "mode", "") catch "";
    const mode = if (eq(mode_raw, "Clicks")) "CHIMPS" else mode_raw;
    const hero = meta.value(Text, "hero", "") catch "";
    const has_mk = meta.get("knowledge").nonempty();
    const custom = meta.value(Text, "customMapCode", "") catch "";
    var buf: Io.Writer.Allocating = .init(a);
    buf.writer.print("{s}", .{map}) catch return stem;
    if (diff.len > 0 or mode.len > 0) {
        buf.writer.print(" · {s}", .{if (diff.len > 0) diff else mode}) catch return stem;
        if (diff.len > 0 and mode.len > 0 and !eq(diff, mode)) buf.writer.print(" {s}", .{mode}) catch return stem;
    }
    if (has_mk) buf.writer.writeAll(" · MK") catch return stem;
    if (hero.len > 0) buf.writer.print(" ({s})", .{hero}) catch return stem;
    if (custom.len > 0) buf.writer.print(" [{s}]", .{custom}) catch return stem;
    return buf.written();
}

fn scanDir(a: std.mem.Allocator, io: Io, dir_path: Text, out_list: *std.ArrayList(Entry)) !void {
    const dir = try common.cwd().openDir(io, dir_path, .{ .iterate = true });
    defer dir.close(io);
    var names: std.ArrayList(Text) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |e| {
        if (e.kind != .file or !std.mem.endsWith(u8, e.name, ".pcat")) continue;
        try names.append(a, try a.dupe(u8, e.name));
    }
    std.mem.sort(Text, names.items, {}, struct {
        fn less(_: void, lhs: Text, rhs: Text) bool {
            return std.mem.order(u8, lhs, rhs) == .lt;
        }
    }.less);
    for (names.items) |name| {
        const full = try std.fs.path.join(a, &.{ dir_path, name });
        try out_list.append(a, .{ .path = full, .label = readLabel(a, io, full) });
    }
}

fn isDir(io: Io, path: Text) bool {
    const dir = common.cwd().openDir(io, path, .{}) catch return false;
    dir.close(io);
    return true;
}

const Loaded = struct {
    arena: std.heap.ArenaAllocator,
    scene: Scene,
    session: Session,
    first: ?[]u8 = null,
    index: usize,

    fn open(io: Io, path: Text, index: usize) !*Loaded {
        const slot = try heap.create(Loaded);
        errdefer heap.destroy(slot);
        slot.arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        errdefer slot.arena.deinit();
        const bytes = try common.cwd().readFileAlloc(io, path, std.heap.page_allocator, .limited(512 * 1024 * 1024));
        defer std.heap.page_allocator.free(bytes);
        slot.scene = try Scene.open(slot.arena.allocator(), bytes);
        errdefer slot.scene.catalog.release();
        slot.session = try Session.init(&slot.scene);
        slot.first = null;
        slot.index = index;
        return slot;
    }

    fn destroy(slot: *Loaded) void {
        if (slot.first) |buf| heap.free(buf);
        slot.session.deinit();
        slot.scene.catalog.release();
        slot.arena.deinit();
        heap.destroy(slot);
    }
};

pub fn run(c: common.Context, args: []const Text) !void {
    var it = common.Args{ .list = args };
    var entries: std.ArrayList(Entry) = .empty;
    var trace: ?Text = null;
    var port: ?u16 = null;
    var output: ?Text = null;
    while (it.next()) |arg| {
        if (eq(arg, "--port")) {
            port = try std.fmt.parseInt(u16, try it.value(), 10);
        } else if (eq(arg, "--out")) {
            output = try it.value();
        } else if (eq(arg, "--dir")) {
            try scanDir(c.a, c.io, try it.value(), &entries);
        } else if (!std.mem.startsWith(u8, arg, "--")) {
            if (isDir(c.io, arg)) {
                try scanDir(c.a, c.io, arg, &entries);
            } else if (std.mem.endsWith(u8, arg, ".pcat") or entries.items.len == 0) {
                try entries.append(c.a, .{ .path = arg, .label = readLabel(c.a, c.io, arg) });
            } else if (trace == null) {
                trace = arg;
            } else return error.InvalidArguments;
        } else return error.InvalidArguments;
    }
    if (entries.items.len == 0) return error.InvalidArguments;
    if (output) |path| {
        if (port != null or entries.items.len != 1) return error.InvalidArguments;
        if (try c.exists(common.cwd(), path)) return error.PathAlreadyExists;
        // createDirPath rejects a final symlink such as /tmp on macOS.
        // Existing parents need no creation. save still opens exclusively.
        if (std.fs.path.dirname(path)) |parent| {
            if (!try c.exists(common.cwd(), parent)) try common.cwd().createDirPath(c.io, parent);
        }
    }
    const labels = try c.a.alloc(Text, entries.items.len);
    for (entries.items, labels) |e, *l| l.* = e.label;

    var app = App{
        .entries = entries.items,
        .labels = labels,
        .loaded = try Loaded.open(c.io, entries.items[0].path, 0),
        .origin = "",
    };
    defer if (app.loaded) |cur| cur.destroy();

    if (output) |path| {
        var first: Io.Writer.Allocating = .init(heap);
        defer first.deinit();
        var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer scratch.deinit();
        const a = scratch.allocator();
        var body = common.out.object();
        if (trace) |tpath| try common.out.put(a, &body, "trace", try parse(a, try c.read(common.cwd(), tpath, limit)));
        try app.currentScene().renderWithScenarios(a, body, 0, labels, &first.writer);
        try @import("../assets.zig").save(c.io, path, first.written());
        return c.line(.{ .view = path, .bytes = first.written().len });
    }
    if (trace) |tpath| {
        var first: Io.Writer.Allocating = .init(heap);
        errdefer first.deinit();
        var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer scratch.deinit();
        const a = scratch.allocator();
        var body = common.out.object();
        try common.out.put(a, &body, "trace", try parse(a, try c.read(common.cwd(), tpath, limit)));
        try app.currentScene().renderWithScenarios(a, body, 0, labels, &first.writer);
        app.loaded.?.first = try first.toOwnedSlice();
    }

    const address = try Io.net.IpAddress.parse("127.0.0.1", port orelse 0);
    var server = try address.listen(c.io, .{ .reuse_address = true });
    defer server.deinit(c.io);
    app.origin = try std.fmt.allocPrint(c.a, "http://127.0.0.1:{d}", .{server.socket.address.getPort()});
    var group: Io.Group = .init;
    defer group.cancel(c.io);
    try c.w.print("Popcount viewer  {s}/   ({d} map{s})  (Ctrl+C to stop)\n", .{
        app.origin,
        entries.items.len,
        if (entries.items.len == 1) "" else "s",
    });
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
    entries: []const Entry = &.{},
    labels: []const Text = &.{},
    loaded: ?*Loaded = null,
    // Test-only borrowed scene/session (when loaded == null).
    scene_ref: ?*const Scene = null,
    session_ref: ?*Session = null,
    first_ref: Text = "",
    origin: Text,
    slots: Io.Semaphore = .{ .permits = 8 },
    simulation: Io.Semaphore = .{ .permits = 1 },

    fn currentScene(app: *const App) *const Scene {
        return if (app.loaded) |l| &l.scene else app.scene_ref.?;
    }

    fn currentSession(app: *const App) *Session {
        return if (app.loaded) |l| &l.session else app.session_ref.?;
    }

    fn currentIndex(app: *const App) usize {
        return if (app.loaded) |l| l.index else 0;
    }

    fn scenarioLabels(app: *const App, fallback: *[1]Text) []const Text {
        if (app.labels.len > 0) return app.labels;
        fallback.* = .{app.currentScene().name};
        return fallback;
    }

    fn switchTo(app: *App, io: Io, idx: usize) !void {
        if (idx >= app.entries.len) return error.UnknownScenario;
        if (app.loaded) |cur| {
            if (cur.index == idx) return;
            const next = try Loaded.open(io, app.entries[idx].path, idx);
            cur.destroy();
            app.loaded = next;
            return;
        }
        if (idx != 0) return error.UnknownScenario;
    }

    fn ensureFirst(app: *App, a: std.mem.Allocator) !Text {
        if (app.loaded) |l| {
            if (l.first) |buf| return buf;
            var out_buf: Io.Writer.Allocating = .init(heap);
            errdefer out_buf.deinit();
            var fallback: [1]Text = undefined;
            try l.scene.renderWithScenarios(a, common.out.object(), l.index, app.scenarioLabels(&fallback), &out_buf.writer);
            l.first = try out_buf.toOwnedSlice();
            return l.first.?;
        }
        return app.first_ref;
    }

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
            if (eq(path, "/api") or eq(path, "/live/init") or eq(path, "/live/trace")) {
                var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
                defer arena.deinit();
                const a = arena.allocator();
                try app.simulation.wait(io);
                defer app.simulation.post(io);
                if (eq(path, "/api")) {
                    const bytes = app.ensureFirst(a) catch |err| return badRequest(r, err);
                    return reply(r, .ok, json, bytes);
                }
                var response: Io.Writer.Allocating = .init(heap);
                defer response.deinit();
                if (eq(path, "/live/init")) {
                    var fallback: [1]Text = undefined;
                    app.currentSession().writeInitWithScenarios(a, app.currentIndex(), app.scenarioLabels(&fallback), &response.writer) catch |err| return badRequest(r, err);
                } else {
                    app.currentSession().writeTrace(a, &response.writer) catch |err| return badRequest(r, err);
                }
                return reply(r, .ok, json, response.written());
            }
            if (eq(path, "/")) return reply(r, .ok, "text/html; charset=utf-8", @embedFile("web/index.html"));
            if (eq(path, "/viewer.css")) return reply(r, .ok, "text/css; charset=utf-8", @embedFile("web/viewer.css"));
            if (eq(path, "/viewer.js")) return reply(r, .ok, "text/javascript; charset=utf-8", @embedFile("web/viewer.js"));
            if (eq(path, "/board.js")) return reply(r, .ok, "text/javascript; charset=utf-8", @embedFile("web/board.js"));
            if (eq(path, "/sprites.js")) return reply(r, .ok, "text/javascript; charset=utf-8", @embedFile("web/sprites.js"));
            if (eq(path, "/upgrades.js")) return reply(r, .ok, "text/javascript; charset=utf-8", @embedFile("web/upgrades.js"));
            return reply(r, .not_found, json, "{}");
        }
        const mime = std.mem.sliceTo(r.head.content_type orelse "", ';');
        const live_post = eq(path, "/live/reset") or eq(path, "/live/step") or eq(path, "/live/action") or eq(path, "/live/preview") or eq(path, "/live/undo") or eq(path, "/live/switch");
        if (r.head.method != .POST or (!eq(path, "/api") and !live_post) or !std.ascii.eqlIgnoreCase(mime, "application/json"))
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
        var response: Io.Writer.Allocating = .init(heap);
        defer response.deinit();
        if (eq(path, "/api")) {
            if (request.has("scenario")) {
                const idx = request.read(usize, "scenario") catch |err| return badRequest(r, err);
                app.switchTo(io, idx) catch |err| return badRequest(r, err);
            }
            var fallback: [1]Text = undefined;
            app.currentScene().renderWithScenarios(a, request, app.currentIndex(), app.scenarioLabels(&fallback), &response.writer) catch |err| return badRequest(r, err);
        } else if (eq(path, "/live/switch")) {
            const idx = request.read(usize, "scenario") catch |err| return badRequest(r, err);
            app.switchTo(io, idx) catch |err| return badRequest(r, err);
            var fallback: [1]Text = undefined;
            app.currentSession().writeInitWithScenarios(a, app.currentIndex(), app.scenarioLabels(&fallback), &response.writer) catch |err| return badRequest(r, err);
        } else if (eq(path, "/live/preview")) {
            app.currentSession().preview(request, &response.writer) catch |err| return badRequest(r, err);
        } else {
            const sess = app.currentSession();
            if (eq(path, "/live/reset")) {
                sess.reset(a, request) catch |err| return badRequest(r, err);
            } else if (eq(path, "/live/step")) {
                sess.step(request) catch |err| return badRequest(r, err);
            } else if (eq(path, "/live/action")) {
                sess.applyAction(request) catch |err| return badRequest(r, err);
            } else if (eq(path, "/live/undo")) {
                sess.undo(a) catch |err| return badRequest(r, err);
            }
            sess.writeSnapshot(a, &response.writer) catch |err| return badRequest(r, err);
        }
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

fn exchangePath(app: *App, a: std.mem.Allocator, method: Text, path: Text, origin: Text, value: anytype, expected_status: Text) !Node {
    const has_body = !eq(method, "GET");
    const body = if (has_body) try std.json.Stringify.valueAlloc(a, value, .{ .emit_null_optional_fields = false }) else "";
    const bytes = if (has_body)
        try std.fmt.allocPrint(a, "{s} {s} HTTP/1.1\r\nHost: 127.0.0.1:8000\r\nOrigin: {s}\r\nContent-Type: application/json\r\nContent-Length: {d}\r\n\r\n{s}", .{ method, path, origin, body.len, body })
    else
        try std.fmt.allocPrint(a, "GET {s} HTTP/1.1\r\nHost: 127.0.0.1:8000\r\nOrigin: {s}\r\n\r\n", .{ path, origin });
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

fn exchange(app: *App, a: std.mem.Allocator, origin: Text, value: anytype, expected_status: Text) !Node {
    return exchangePath(app, a, "POST", "/api", origin, value, expected_status);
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
    var session = try Session.init(&scene);
    defer session.deinit();
    var app = App{ .scene_ref = &scene, .session_ref = &session, .origin = "http://127.0.0.1:8000" };
    const film = try exchange(&app, a, app.origin, .{ .trace = source }, "HTTP/1.1 200 ");
    const layers = try film.items("layers");
    try std.testing.expect(layers.len != 0);
    try std.testing.expectEqual(6, try film.get("towers").get("Needle").get("shape").read(f64, "radius"));
    try std.testing.expectEqual(-100, try (try film.get("layout").get("bounds").at(0)).number(f64));
    var saw_unit = false;
    for (try film.items("frames")) |frame| {
        for (try frame.items("units")) |unit| {
            saw_unit = true;
            try std.testing.expect(try (try unit.at(4)).number(usize) < layers.len);
        }
        for (try frame.items("projectiles")) |shot| try std.testing.expectEqual(4, (try shot.list()).len);
    }
    try std.testing.expect(saw_unit);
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

    // Live session endpoints: init, preview, action, mid-wave step, undo, trace export.
    const live_init = try exchangePath(&app, a, "GET", "/live/init", app.origin, .{}, "HTTP/1.1 200 ");
    try std.testing.expect(live_init.has("live"));
    const prev = try exchangePath(&app, a, "POST", "/live/preview", app.origin, .{ .op = "place", .tower = "Needle", .x = 36, .y = 0 }, "HTTP/1.1 200 ");
    try std.testing.expect(try prev.flag("valid"));
    const placed = try exchangePath(&app, a, "POST", "/live/action", app.origin, .{ .action = .{ .op = "place", .tower = "Needle", .x = 36, .y = 0 } }, "HTTP/1.1 200 ");
    try std.testing.expectEqual(1, (try placed.get("state").items("towers")).len);
    const started = try exchangePath(&app, a, "POST", "/live/action", app.origin, .{ .action = .{ .op = "start" } }, "HTTP/1.1 200 ");
    try std.testing.expect(try started.get("state").flag("active"));
    const stepped = try exchangePath(&app, a, "POST", "/live/step", app.origin, .{ .ticks = 30 }, "HTTP/1.1 200 ");
    try std.testing.expect(try stepped.get("state").read(u32, "tick") > try started.get("state").read(u32, "tick"));
    const exported = try exchangePath(&app, a, "GET", "/live/trace", app.origin, .{}, "HTTP/1.1 200 ");
    try std.testing.expectEqual(2, (try exported.items("steps")).len);
    const undone = try exchangePath(&app, a, "POST", "/live/undo", app.origin, .{}, "HTTP/1.1 200 ");
    try std.testing.expect(!try undone.get("state").flag("active"));
    try std.testing.expectEqual(1, (try undone.get("state").items("towers")).len);
}
