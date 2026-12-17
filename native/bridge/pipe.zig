//! A single BloonsAgent.v1 exchange. The game waits for an acknowledgement
//! after a complete response frame. No reconnect or resubmission on timeout.
const std = @import("std");
const common = @import("common.zig");
const Context = common.Context;
const Node = common.Node;
const Text = common.Text;
const windows = std.os.windows;
const HANDLE = windows.HANDLE;
const MAX_REQUEST = 64 * 1024;
const MAX_RESPONSE = 32 * 1024 * 1024;

extern "kernel32" fn GetLastError() u32;
extern "kernel32" fn CreateFileW(name: [*:0]const u16, access: u32, share: u32, security: ?*anyopaque, create: u32, flags: u32, template: ?HANDLE) callconv(.winapi) HANDLE;
extern "kernel32" fn PeekNamedPipe(pipe: HANDLE, buf: ?*anyopaque, n: u32, bytes: ?*u32, available: *u32, left: ?*u32) callconv(.winapi) i32;
extern "kernel32" fn ReadFile(pipe: HANDLE, buf: [*]u8, n: u32, read: *u32, ov: ?*anyopaque) callconv(.winapi) i32;
extern "kernel32" fn WriteFile(pipe: HANDLE, buf: [*]const u8, n: u32, written: *u32, ov: ?*anyopaque) callconv(.winapi) i32;
extern "kernel32" fn CloseHandle(pipe: HANDLE) callconv(.winapi) i32;

pub fn packet(a: common.Allocator, request: Node) !Text {
    var bytes: std.Io.Writer.Allocating = .init(a);
    errdefer bytes.deinit();
    try bytes.writer.writeAll(&.{ 0, 0, 0, 0 });
    try std.json.Stringify.value(request.v, .{}, &bytes.writer);
    const body = bytes.written();
    if (body.len > MAX_REQUEST + 4) return error.RequestTooLarge;
    std.mem.writeInt(u32, body[0..4], @intCast(body.len - 4), .little);
    return body;
}

fn write(h: HANDLE, data: Text) !void {
    var written: u32 = 0;
    if (WriteFile(h, data.ptr, @intCast(data.len), &written, null) == 0 or written != data.len) return error.AgentDisconnected;
}

fn read(c: Context, h: HANDLE, buf: []u8, deadline: i96) !void {
    var data = buf;
    while (data.len != 0) {
        if (c.now() >= deadline) return error.AgentTimeout;
        var count: u32 = 0;
        if (PeekNamedPipe(h, null, 0, null, &count, null) == 0) return error.AgentDisconnected;
        if (count == 0) {
            try c.wait(10);
            continue;
        }
        var got: u32 = 0;
        if (ReadFile(h, data.ptr, @intCast(@min(count, data.len)), &got, null) == 0 or got == 0) return error.AgentDisconnected;
        data = data[got..];
    }
}

pub fn unwrap(value: Node) !Node {
    if (!try value.read(bool, "ok")) {
        std.log.err("BloonsAgent rejected request: {s}", .{value.str("error") catch "unknown error"});
        return error.AgentRejected;
    }
    if (!value.has("result")) return error.InvalidAgentReply;
    return value.get("result");
}

pub const Pipe = struct {
    pub fn call(_: Pipe, c: Context, q: Node) !Node {
        if (@import("builtin").os.tag != .windows) return error.RequiresWindows;
        const request = try packet(c.a, q);
        const path = std.unicode.utf8ToUtf16LeStringLiteral("\\\\.\\pipe\\BloonsAgent.v1");
        // FILE_READ_DATA | FILE_WRITE_DATA | SYNCHRONIZE. Generic write
        // includes the server's create-pipe-instance right on Windows.
        // BloonsAgent recreates the pipe after consuming the previous ACK.
        // Wait for that listener only before any request bytes are sent.
        const connect_deadline = c.now() + std.time.ns_per_s;
        const h = while (true) {
            const file = CreateFileW(path, 0x100003, 0, null, 3, 0x110000, null);
            if (file != windows.INVALID_HANDLE_VALUE) break file;
            const code = GetLastError();
            if ((code != 2 and code != 231) or c.now() >= connect_deadline) {
                std.log.err("Could not open BloonsAgent.v1 (Windows error {d})", .{code});
                return error.BloonsAgentUnavailable;
            }
            try c.wait(10);
        };
        defer _ = CloseHandle(h);
        errdefer std.log.err("Check the current game state before submitting another action", .{});
        try write(h, request);
        const deadline = c.now() + 9 * std.time.ns_per_s;
        var header: [4]u8 = undefined;
        try read(c, h, &header, deadline);
        const size = std.mem.readInt(u32, &header, .little);
        if (size == 0 or size > MAX_RESPONSE) return error.InvalidResponseLength;
        const buf = try c.a.alloc(u8, size);
        try read(c, h, buf, deadline);
        const response = try Node.parse(c.a, buf);
        try write(h, &.{1});
        return unwrap(response);
    }
};
