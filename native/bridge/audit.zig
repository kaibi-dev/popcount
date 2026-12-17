//! Static inventory of the sibling MCP tool declarations. Only literal
//! operation names are accepted, and the source is never imported.
const std = @import("std");
const common = @import("common.zig");
const src = @import("../assets/source.zig");
const Op = @import("commands.zig").Op;
const Node = common.Node;
const Text = common.Text;
const out = common.out;
const Context = common.Context;
const eq = common.eq;
const micro_fields = [_]Text{ "op", "id", "previous", "target", "points", "tower", "path", "item", "spell", "x", "y", "round", "frame", "delay", "timeout", "cash", "bloon", "wait_ready" };

fn discover(c: Context) !Text {
    var found: ?Text = null;
    for ([_]Text{ "../btd6-mcp", "../btd6-tool" }) |dir| {
        if (!try c.exists(common.cwd(), try std.fs.path.join(c.a, &.{ dir, "agent_mcp.py" }))) continue;
        if (found != null) return error.MultipleCheckoutsSpecifyTool;
        found = dir;
    }
    return found orelse error.MissingCheckoutSpecifyTool;
}
// The pinned tool uses ordinary def declarations, multiline annotations and
// Literal strings. Stop when their shape changes instead of guessing an op.
fn group(s: Text, left: u8, right: u8) !Text {
    var depth: usize = 0;
    var quote: u8 = 0;
    var escaped = false;
    var comment = false;
    for (s, 0..) |byte, i| {
        if (comment) {
            if (byte == '\n') comment = false;
            continue;
        }
        if (escaped) {
            escaped = false;
            continue;
        }
        if (quote != 0) {
            if (byte == '\\') escaped = true else if (byte == quote) quote = 0;
            continue;
        }
        if (byte == '#') {
            comment = true;
            continue;
        }
        if (byte == '\'' or byte == '"') {
            quote = byte;
            continue;
        }
        if (byte == left) depth += 1;
        if (byte == right) {
            if (depth == 0) return error.InvalidDeclaration;
            depth -= 1;
            if (depth == 0) return s[1..i];
        }
    }
    return error.UnclosedDeclaration;
}

fn compact(a: common.Allocator, s: Text) !Text {
    var dst: std.ArrayList(u8) = .empty;
    var space = false;
    var quote: u8 = 0;
    for (src.trim(s)) |byte| {
        if (quote != 0) {
            try dst.append(a, if (byte == quote) '\'' else byte);
            if (byte == quote) quote = 0;
        } else if (std.ascii.isWhitespace(byte)) space = true else {
            if (space and byte != '=' and dst.items.len > 0 and dst.items[dst.items.len - 1] != '=') try dst.append(a, ' ');
            space = false;
            if (byte == '"' or byte == '\'') quote = byte;
            try dst.append(a, if (quote != 0) '\'' else byte);
        }
    }
    return dst.items;
}

pub fn inspect(a: common.Allocator, s: Text) !Node {
    var tools = out.object();
    var micro = out.object();
    var fields = out.object();
    var lines = std.mem.splitScalar(u8, s, '\n');
    var expect_def = false;
    var in_class = false;
    while (lines.next()) |raw| {
        const line = src.trim(raw);
        if (line.len == 0 or line[0] == '#') continue;
        if (src.has(raw, "class MicroStep(") or src.has(raw, "class MicroStep:")) {
            in_class = true;
            continue;
        }
        if (!std.ascii.isWhitespace(raw[0])) in_class = false;
        if (in_class) if (std.mem.findScalar(u8, line, ':')) |i| {
            const field = src.trim(line[0..i]);
            if (field.len == 0 or fields.has(field)) return error.InvalidMicroField;
            try out.put(a, &fields, field, true);
        };
        const full = raw.ptr[0 .. s.len - (@intFromPtr(raw.ptr) - @intFromPtr(s.ptr))];
        if (in_class and src.has(line, "op:")) {
            if (!src.has(src.trim(line[3..]), "Literal[")) return error.ExpectedMicroLiteral;
            const start = std.mem.findScalar(u8, raw, '[') orelse return error.ExpectedMicroLiteral;
            var tokens = std.mem.splitScalar(u8, try group(full[start..], '[', ']'), ',');
            while (tokens.next()) |v| {
                const lit = src.trim(v);
                if (lit.len == 0) continue;
                if (lit.len < 3 or (lit[0] != '"' and lit[0] != '\'') or lit[0] != lit[lit.len - 1]) return error.InvalidMicroLiteral;
                const key = lit[1 .. lit.len - 1];
                for (key) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '_') return error.InvalidMicroLiteral;
                if (micro.has(key)) return error.DuplicateMicroOperation;
                try out.put(a, &micro, key, true);
            }
            continue;
        }
        if (src.has(raw, "@mcp.tool()")) {
            expect_def = true;
            continue;
        }
        if (!expect_def) continue;
        if (!src.has(raw, "def ")) return error.UnexpectedToolDeclaration;
        expect_def = false;
        const start = std.mem.findScalar(u8, raw, '(') orelse return error.InvalidDeclaration;
        const key = src.trim(raw[4..start]);
        if (key.len == 0 or tools.has(key)) return error.InvalidToolName;
        try out.put(a, &tools, key, try compact(a, try group(full[start..], '(', ')')));
    }
    if (expect_def or !tools.nonempty() or !micro.nonempty()) return error.MissingInterface;
    const less = @import("../ingest/digest.zig").less;
    const ops = try a.dupe(Text, try micro.keys());
    std.mem.sortUnstable(Text, ops, {}, less);
    var added: std.ArrayList(Text) = .empty;
    var missing: std.ArrayList(Text) = .empty;
    for (ops) |op| if (std.meta.stringToEnum(Op, op) == null) try added.append(a, op);
    for (std.meta.fieldNames(Op)) |op| if (!micro.has(op)) try missing.append(a, op);
    std.mem.sortUnstable(Text, missing.items, {}, less);
    var field_drift: std.ArrayList(Text) = .empty;
    for (micro_fields) |name| if (!fields.has(name)) try field_drift.append(a, name);
    for (try fields.keys()) |name| {
        for (micro_fields) |expected| {
            if (eq(name, expected)) break;
        } else try field_drift.append(a, name);
    }
    return out.node(a, .{ .tool_count = tools.v.object.count(), .tools = tools, .interface_hash = try common.digest(a, tools), .micro = ops, .added = added.items, .missing = missing.items, .micro_fields = try fields.keys(), .field_drift = field_drift.items });
}
pub fn check(c: Context, root: ?Text, display: bool) !void {
    const path = try std.fs.path.join(c.a, &.{ root orelse try discover(c), "agent_mcp.py" });
    const result = try inspect(c.a, try c.read(common.cwd(), path, 4 * 1024 * 1024));
    if (display) try c.line(result);
    if (result.get("added").nonempty() or result.get("missing").nonempty()) return error.MicroOperationDrift;
    if (result.get("field_drift").nonempty()) return error.MicroFieldDrift;
}
pub fn run(c: Context, args: []const Text) !void {
    if (args.len != 0 and (args.len != 2 or !eq(args[0], "--tool"))) return error.InvalidArguments;
    try check(c, if (args.len == 2) args[1] else null, true);
}
