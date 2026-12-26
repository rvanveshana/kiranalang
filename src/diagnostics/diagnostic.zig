const std = @import("std");
const source_mod = @import("kirana_source");

pub const SourceId = source_mod.SourceId;
pub const Severity = enum { info, warning, err };

pub const Span = struct {
    source: SourceId = @fromBackingInt(@intCast(0)),
    start_offset: usize,
    end_offset: usize,
    line: usize,
    column: usize,
};

pub const Fix = struct {
    span: Span,
    replacement: []const u8,
};

pub const Diagnostic = struct {
    code: []const u8,
    severity: Severity,
    message: []const u8,
    primary: Span,
    note: ?[]const u8 = null,
    fix: ?Fix = null,
};

pub fn severityName(severity: Severity) []const u8 {
    return switch (severity) {
        .info => "info",
        .warning => "warning",
        .err => "error",
    };
}

fn lineSlice(source: []const u8, target_line: usize) ?[]const u8 {
    if (target_line == 0) return null;
    var current: usize = 1;
    var start: usize = 0;
    while (start <= source.len) {
        const end = std.mem.indexOfScalarPos(u8, source, start, '\n') orelse source.len;
        if (current == target_line) {
            return std.mem.trimEnd(u8, source[start..end], "\r");
        }
        if (end >= source.len) break;
        start = end + 1;
        current += 1;
    }
    return null;
}

fn digitWidth(n: usize) usize {
    var value = @max(n, 1);
    var digits: usize = 0;
    while (value > 0) : (value /= 10) digits += 1;
    return @max(digits, 2);
}

/// Produces a Rust/Python-grade source diagnostic with line-numbered context
/// gutter, multi-character span underline, CRLF-safe excerpts, and notes.
pub fn renderHuman(allocator: std.mem.Allocator, source_name: []const u8, source: []const u8, diagnostic: Diagnostic) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(allocator);
    const line = @max(diagnostic.primary.line, 1);
    const col = @max(diagnostic.primary.column, 1);
    const gutter = digitWidth(line + 1);

    try appendFmt(&out, allocator, "{s}:{d}:{d}: {s}[{s}]: {s}\n", .{
        source_name,
        line,
        col,
        severityName(diagnostic.severity),
        diagnostic.code,
        diagnostic.message,
    });

    const excerpt = lineSlice(source, line) orelse "";
    if (source.len > 0) {
        try appendGutterBlank(&out, allocator, gutter);
        if (line > 1) {
            if (lineSlice(source, line - 1)) |prev| {
                try appendGutterLine(&out, allocator, gutter, line - 1, prev, false);
            }
        }
        try appendGutterLine(&out, allocator, gutter, line, excerpt, true);

        const caret_col = @min(col -| 1, excerpt.len);
        const raw_span = diagnostic.primary.end_offset -| diagnostic.primary.start_offset;
        const max_span = @max(excerpt.len -| caret_col, 1);
        const span_len = @min(@max(raw_span, 1), max_span);

        try appendSpaces(&out, allocator, gutter + 2);
        try out.appendSlice(allocator, " | ");
        try appendSpaces(&out, allocator, caret_col);
        try out.append(allocator, '^');
        var i: usize = 1;
        while (i < span_len) : (i += 1) try out.append(allocator, '~');
        try out.append(allocator, '\n');

        if (lineSlice(source, line + 1)) |next| {
            if (next.len > 0) try appendGutterLine(&out, allocator, gutter, line + 1, next, false);
        }
    }

    if (diagnostic.note) |note| {
        try appendSpaces(&out, allocator, gutter + 2);
        try appendFmt(&out, allocator, " = note: {s}\n", .{note});
    }
    return out.toOwnedSlice(allocator);
}

fn appendFmt(out: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, comptime fmt: []const u8, args: anytype) !void {
    const text = try std.fmt.allocPrint(allocator, fmt, args);
    defer allocator.free(text);
    try out.appendSlice(allocator, text);
}

fn appendSpaces(out: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, count: usize) !void {
    var i: usize = 0;
    while (i < count) : (i += 1) try out.append(allocator, ' ');
}

fn appendGutterBlank(out: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, width: usize) !void {
    try appendSpaces(out, allocator, width + 2);
    try out.appendSlice(allocator, " |\n");
}

fn appendGutterLine(out: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, width: usize, line_no: usize, text: []const u8, highlight: bool) !void {
    var num_buf: [32]u8 = undefined;
    const num_str = std.fmt.bufPrint(&num_buf, "{d}", .{line_no}) catch "?";
    try out.appendSlice(allocator, if (highlight) "> " else "  ");
    if (width > num_str.len) try appendSpaces(out, allocator, width - num_str.len);
    try out.appendSlice(allocator, num_str);
    try out.appendSlice(allocator, " | ");
    try out.appendSlice(allocator, text);
    try out.append(allocator, '\n');
}

pub fn renderCompact(allocator: std.mem.Allocator, source_name: []const u8, diagnostic: Diagnostic) ![]u8 {
    return std.fmt.allocPrint(
        allocator,
        "{s}:{d}:{d}: {s}[{s}]: {s}\n",
        .{ source_name, diagnostic.primary.line, diagnostic.primary.column, severityName(diagnostic.severity), diagnostic.code, diagnostic.message },
    );
}

/// Stable, one-record-per-line representation for editors and build tools.
/// Offsets are byte offsets and the end offset is exclusive.
pub fn renderJson(allocator: std.mem.Allocator, source_name: []const u8, diagnostic: Diagnostic) ![]u8 {
    const escaped_source = try escapeJson(allocator, source_name);
    defer allocator.free(escaped_source);
    const escaped_code = try escapeJson(allocator, diagnostic.code);
    defer allocator.free(escaped_code);
    const escaped_message = try escapeJson(allocator, diagnostic.message);
    defer allocator.free(escaped_message);
    const escaped_note = if (diagnostic.note) |note| try escapeJson(allocator, note) else try allocator.dupe(u8, "");
    defer allocator.free(escaped_note);
    const escaped_replacement = if (diagnostic.fix) |fix| try escapeJson(allocator, fix.replacement) else try allocator.dupe(u8, "");
    defer allocator.free(escaped_replacement);
    const prefix_args = .{ escaped_source, escaped_code, severityName(diagnostic.severity), escaped_message, @backingInt(diagnostic.primary.source), diagnostic.primary.start_offset, diagnostic.primary.end_offset, diagnostic.primary.line, diagnostic.primary.column };
    if (diagnostic.fix) |fix| {
        const quoted_note = if (diagnostic.note != null)
            try std.fmt.allocPrint(allocator, "\"{s}\"", .{escaped_note})
        else
            try allocator.dupe(u8, "null");
        defer allocator.free(quoted_note);
        return std.fmt.allocPrint(
            allocator,
            "{{\"schema\":1,\"source\":\"{s}\",\"code\":\"{s}\",\"severity\":\"{s}\",\"message\":\"{s}\",\"span\":{{\"source_id\":{d},\"start\":{d},\"end\":{d},\"line\":{d},\"column\":{d}}},\"note\":{s},\"fix\":{{\"start\":{d},\"end\":{d},\"replacement\":\"{s}\"}}}}\n",
            prefix_args ++ .{ quoted_note, fix.span.start_offset, fix.span.end_offset, escaped_replacement },
        );
    }
    if (diagnostic.note != null) return std.fmt.allocPrint(
        allocator,
        "{{\"schema\":1,\"source\":\"{s}\",\"code\":\"{s}\",\"severity\":\"{s}\",\"message\":\"{s}\",\"span\":{{\"source_id\":{d},\"start\":{d},\"end\":{d},\"line\":{d},\"column\":{d}}},\"note\":\"{s}\"}}\n",
        prefix_args ++ .{escaped_note},
    );
    return std.fmt.allocPrint(
        allocator,
        "{{\"schema\":1,\"source\":\"{s}\",\"code\":\"{s}\",\"severity\":\"{s}\",\"message\":\"{s}\",\"span\":{{\"source_id\":{d},\"start\":{d},\"end\":{d},\"line\":{d},\"column\":{d}}},\"note\":null}}\n",
        prefix_args,
    );
}

fn escapeJson(allocator: std.mem.Allocator, value: []const u8) ![]u8 {
    var output: std.ArrayListUnmanaged(u8) = .empty;
    errdefer output.deinit(allocator);
    for (value) |byte| switch (byte) {
        '"' => try output.appendSlice(allocator, "\\\""),
        '\\' => try output.appendSlice(allocator, "\\\\"),
        '\n' => try output.appendSlice(allocator, "\\n"),
        '\r' => try output.appendSlice(allocator, "\\r"),
        '\t' => try output.appendSlice(allocator, "\\t"),
        0...8, 11...12, 14...0x1f => {
            var encoded: [6]u8 = undefined;
            const slice = try std.fmt.bufPrint(&encoded, "\\u{x:0>4}", .{byte});
            try output.appendSlice(allocator, slice);
        },
        else => try output.append(allocator, byte),
    };
    return output.toOwnedSlice(allocator);
}

test "human diagnostics include gutter, context, span underline, and note" {
    const diagnostic = Diagnostic{
        .code = "KIRANA-PARSE-001",
        .severity = .err,
        .message = "expected expression",
        .primary = .{ .start_offset = 10, .end_offset = 13, .line = 2, .column = 5 },
        .note = "add a value after '='",
    };
    const rendered = try renderHuman(std.testing.allocator, "sample.krn", "a = 1\r\nx = foo\r\nb = 2\r\n", diagnostic);
    defer std.testing.allocator.free(rendered);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "KIRANA-PARSE-001") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "sample.krn:2:5") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, ">  2 | x = foo") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "^~~") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "= note:") != null);
}

test "compact and JSON diagnostics are deterministic and escaped" {
    const diagnostic = Diagnostic{
        .code = "KIRANA-LEX-001",
        .severity = .err,
        .message = "bad \"token\"",
        .primary = .{ .start_offset = 2, .end_offset = 3, .line = 2, .column = 1 },
        .note = "use\ntext",
    };
    const compact = try renderCompact(std.testing.allocator, "sample.krn", diagnostic);
    defer std.testing.allocator.free(compact);
    try std.testing.expectEqualStrings("sample.krn:2:1: error[KIRANA-LEX-001]: bad \"token\"\n", compact);
    const json = try renderJson(std.testing.allocator, "sample.krn", diagnostic);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"schema\":1") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "bad \\\"token\\\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "use\\ntext") != null);
}

test "JSON diagnostics preserve fix-it actions" {
    const diagnostic = Diagnostic{
        .code = "KIRANA-PARSE-002",
        .severity = .err,
        .message = "missing name",
        .primary = .{ .start_offset = 0, .end_offset = 1, .line = 1, .column = 1 },
        .fix = .{
            .span = .{ .start_offset = 0, .end_offset = 1, .line = 1, .column = 1 },
            .replacement = "name\"value",
        },
    };
    const json = try renderJson(std.testing.allocator, "sample.krn", diagnostic);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"fix\":") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "name\\\"value") != null);
}
