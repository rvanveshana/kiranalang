//! Standalone KiranaLang Language Server (`kirana-lsp` via `zig build lsp`).
//! Speaks standard LSP JSON-RPC 2.0 over stdio:
//! - Live diagnostics on open/change (lex + parse + compile)
//! - Trilingual completions (Kannada Unicode, Kanglish, English, stdlib)
//! - Hover documentation
//! - Document formatting via `kirana_formatter`

const std = @import("std");
const config = @import("kirana_config");
const Lexer = @import("kirana_lexer").Lexer;
const Parser = @import("kirana_parser").Parser;
const Compiler = @import("kirana_compiler").Compiler;
const formatter = @import("kirana_formatter");
const cli_diagnostics = @import("diagnostics/cli.zig");

const DocumentStore = std.StringHashMapUnmanaged([]u8);

pub fn main(init: std.process.Init) !void {
    const allocator = std.heap.smp_allocator;
    var docs: DocumentStore = .empty;
    defer {
        var it = docs.iterator();
        while (it.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            allocator.free(entry.value_ptr.*);
        }
        docs.deinit(allocator);
    }

    var stdin_file = std.Io.File.stdin();
    var stdin_buf: [8192]u8 = undefined;
    var reader = stdin_file.reader(init.io, &stdin_buf);

    var stdout_file = std.Io.File.stdout();
    var stdout_buf: [8192]u8 = undefined;
    var writer = stdout_file.writer(init.io, &stdout_buf);

    while (true) {
        const body = readMessage(allocator, &reader.interface) catch |err| switch (err) {
            error.EndOfStream => break,
            else => break,
        };
        defer allocator.free(body);

        const parsed = std.json.parseFromSlice(std.json.Value, allocator, body, .{}) catch continue;
        defer parsed.deinit();
        if (parsed.value != .object) continue;
        const root = parsed.value.object;
        const method_val = root.get("method") orelse continue;
        if (method_val != .string) continue;
        const method = method_val.string;
        const id_val = root.get("id");

        if (std.mem.eql(u8, method, "initialize")) {
            const resp =
                \\{"jsonrpc":"2.0","id":
            ;
            var out: std.ArrayListUnmanaged(u8) = .empty;
            defer out.deinit(allocator);
            try out.appendSlice(allocator, resp);
            try appendJsonId(&out, allocator, id_val);
            try out.appendSlice(allocator,
                \\,"result":{"capabilities":{"textDocumentSync":1,"completionProvider":{"triggerCharacters":["."]},"hoverProvider":true,"documentFormattingProvider":true},"serverInfo":{"name":"kirana-lsp","version":"0.2.0"}}}
            );
            try writeMessage(&writer.interface, out.items);
        } else if (std.mem.eql(u8, method, "shutdown")) {
            var out: std.ArrayListUnmanaged(u8) = .empty;
            defer out.deinit(allocator);
            try out.appendSlice(allocator, "{\"jsonrpc\":\"2.0\",\"id\":");
            try appendJsonId(&out, allocator, id_val);
            try out.appendSlice(allocator, ",\"result\":null}");
            try writeMessage(&writer.interface, out.items);
        } else if (std.mem.eql(u8, method, "exit")) {
            break;
        } else if (std.mem.eql(u8, method, "textDocument/didOpen")) {
            if (root.get("params")) |p| if (p == .object) {
                if (p.object.get("textDocument")) |td| if (td == .object) {
                    const uri = (td.object.get("uri") orelse continue).string;
                    const text = (td.object.get("text") orelse continue).string;
                    try storeDoc(allocator, &docs, uri, text);
                    try publishDiagnostics(allocator, &writer.interface, uri, text);
                };
            };
        } else if (std.mem.eql(u8, method, "textDocument/didChange")) {
            if (root.get("params")) |p| if (p == .object) {
                const td = (p.object.get("textDocument") orelse continue).object;
                const uri = (td.get("uri") orelse continue).string;
                const changes = (p.object.get("contentChanges") orelse continue).array;
                if (changes.items.len > 0 and changes.items[0] == .object) {
                    const text = (changes.items[0].object.get("text") orelse continue).string;
                    try storeDoc(allocator, &docs, uri, text);
                    try publishDiagnostics(allocator, &writer.interface, uri, text);
                }
            };
        } else if (std.mem.eql(u8, method, "textDocument/completion")) {
            var out: std.ArrayListUnmanaged(u8) = .empty;
            defer out.deinit(allocator);
            try out.appendSlice(allocator, "{\"jsonrpc\":\"2.0\",\"id\":");
            try appendJsonId(&out, allocator, id_val);
            try out.appendSlice(allocator, ",\"result\":[");
            const items = [_]struct { label: []const u8, kind: u8, detail: []const u8 }{
                .{ .label = "def", .kind = 14, .detail = "define function (kriya / ಕ್ರಿಯೆ)" },
                .{ .label = "class", .kind = 14, .detail = "define class (roopa / ರೂಪ)" },
                .{ .label = "public", .kind = 14, .detail = "public visibility (sarva / ಸಾರ್ವ)" },
                .{ .label = "private", .kind = 14, .detail = "private visibility (khasagi / ಖಾಸಗಿ)" },
                .{ .label = "async", .kind = 14, .detail = "colorless async call (asama / ಅಸಮ)" },
                .{ .label = "await", .kind = 14, .detail = "await async task (kaayu / ಕಾಯು)" },
                .{ .label = "kriya", .kind = 14, .detail = "def (Kanglish)" },
                .{ .label = "roopa", .kind = 14, .detail = "class (Kanglish)" },
                .{ .label = "mudrisu", .kind = 3, .detail = "print (Kanglish)" },
                .{ .label = "ಕ್ರಿಯೆ", .kind = 14, .detail = "def (Kannada Unicode)" },
                .{ .label = "ರೂಪ", .kind = 14, .detail = "class (Kannada Unicode)" },
                .{ .label = "ಮುದ್ರಿಸು", .kind = 3, .detail = "print (Kannada Unicode)" },
                .{ .label = "kirana.math", .kind = 9, .detail = "Checked math stdlib" },
                .{ .label = "kirana.collections", .kind = 9, .detail = "Collections stdlib" },
                .{ .label = "kirana.json", .kind = 9, .detail = "Native JSON codec" },
                .{ .label = "kirana.http", .kind = 9, .detail = "Timeout-enforced HTTP client" },
                .{ .label = "kirana.testing", .kind = 9, .detail = "Unit test framework" },
                .{ .label = "kirana.tasks", .kind = 9, .detail = "Channels & concurrency" },
            };
            for (items, 0..) |item, i| {
                if (i > 0) try out.append(allocator, ',');
                const entry = try std.fmt.allocPrint(allocator, "{{\"label\":\"{s}\",\"kind\":{d},\"detail\":\"{s}\"}}", .{ item.label, item.kind, item.detail });
                defer allocator.free(entry);
                try out.appendSlice(allocator, entry);
            }
            try out.appendSlice(allocator, "]}");
            try writeMessage(&writer.interface, out.items);
        } else if (std.mem.eql(u8, method, "textDocument/hover")) {
            var out: std.ArrayListUnmanaged(u8) = .empty;
            defer out.deinit(allocator);
            try out.appendSlice(allocator, "{\"jsonrpc\":\"2.0\",\"id\":");
            try appendJsonId(&out, allocator, id_val);
            try out.appendSlice(allocator, ",\"result\":{\"contents\":{\"kind\":\"markdown\",\"value\":\"**KiranaLang** — Trilingual (Kannada Unicode, Kanglish & English) compiled bytecode & native AOT language.\"}}}");
            try writeMessage(&writer.interface, out.items);
        } else if (std.mem.eql(u8, method, "textDocument/formatting")) {
            var out: std.ArrayListUnmanaged(u8) = .empty;
            defer out.deinit(allocator);
            try out.appendSlice(allocator, "{\"jsonrpc\":\"2.0\",\"id\":");
            try appendJsonId(&out, allocator, id_val);
            if (root.get("params")) |p| if (p == .object) {
                const td = (p.object.get("textDocument") orelse continue).object;
                const uri = (td.get("uri") orelse continue).string;
                if (docs.get(uri)) |text| {
                    if (formatter.format(allocator, text)) |formatted| {
                        defer allocator.free(formatted);
                        const escaped = try escapeJson(allocator, formatted);
                        defer allocator.free(escaped);
                        const edit = try std.fmt.allocPrint(allocator, ",\"result\":[{{\"range\":{{\"start\":{{\"line\":0,\"character\":0}},\"end\":{{\"line\":999999,\"character\":0}}}},\"newText\":\"{s}\"}}]}}", .{escaped});
                        defer allocator.free(edit);
                        try out.appendSlice(allocator, edit);
                        try writeMessage(&writer.interface, out.items);
                        continue;
                    } else |_| {}
                }
            };
            try out.appendSlice(allocator, ",\"result\":[]}");
            try writeMessage(&writer.interface, out.items);
        }
    }
}

fn storeDoc(allocator: std.mem.Allocator, docs: *DocumentStore, uri: []const u8, text: []const u8) !void {
    const owned_text = try allocator.dupe(u8, text);
    if (docs.getEntry(uri)) |entry| {
        allocator.free(entry.value_ptr.*);
        entry.value_ptr.* = owned_text;
    } else {
        const owned_uri = try allocator.dupe(u8, uri);
        try docs.put(allocator, owned_uri, owned_text);
    }
}

fn publishDiagnostics(allocator: std.mem.Allocator, writer: anytype, uri: []const u8, source: []const u8) !void {
    var line: usize = 0;
    var col: usize = 0;
    var msg: ?[]const u8 = null;

    const lang: config.SourceLanguage = (config.languageFromHeader(source) catch blk: {
        msg = "Invalid language header (use `# kirana: language=en` or `kn`)";
        break :blk .kn;
    }) orelse .kn;

    if (msg == null) {
        var lexer = try Lexer.initWithLanguage(allocator, source, lang);
        defer lexer.deinit();
        if (lexer.tokenize()) |tokens| {
            var parser = Parser.initWithLanguage(allocator, tokens, lang);
            if (parser.parseRecovering()) |*module_val| {
                var module = module_val.*;
                defer module.deinit();
                if (module.diagnostics.items.len != 0) {
                    const d = module.diagnostics.items[0];
                    line = d.span.line -| 1;
                    msg = d.message;
                } else {
                    var compiler = Compiler.initWithLanguage(allocator, lang);
                    if (compiler.lowerModule(&module)) |*chunk_val| {
                        var chunk = chunk_val.*;
                        defer chunk.deinit();
                    } else |err| {
                        line = compiler.last_location.line -| 1;
                        col = compiler.last_location.column -| 1;
                        msg = cli_diagnostics.compilerErrorMessage(err);
                    }
                }
            } else |err| {
                const tok = tokens[@min(parser.index, tokens.len - 1)];
                line = tok.line -| 1;
                col = tok.column -| 1;
                msg = cli_diagnostics.parseErrorMessage(err);
            }
        } else |err| {
            line = lexer.error_line -| 1;
            col = lexer.error_column -| 1;
            msg = cli_diagnostics.lexErrorMessage(err);
        }
    }

    const esc_uri = try escapeJson(allocator, uri);
    defer allocator.free(esc_uri);
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(allocator);
    if (msg) |m| {
        const esc_msg = try escapeJson(allocator, m);
        defer allocator.free(esc_msg);
        const payload = try std.fmt.allocPrint(allocator, "{{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\",\"params\":{{\"uri\":\"{s}\",\"diagnostics\":[{{\"range\":{{\"start\":{{\"line\":{d},\"character\":{d}}},\"end\":{{\"line\":{d},\"character\":{d}}}}},\"severity\":1,\"source\":\"kirana-lsp\",\"message\":\"{s}\"}}]}}}}", .{ esc_uri, line, col, line, col + 1, esc_msg });
        defer allocator.free(payload);
        try out.appendSlice(allocator, payload);
    } else {
        const payload = try std.fmt.allocPrint(allocator, "{{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\",\"params\":{{\"uri\":\"{s}\",\"diagnostics\":[]}}}}", .{esc_uri});
        defer allocator.free(payload);
        try out.appendSlice(allocator, payload);
    }
    try writeMessage(writer, out.items);
}

fn readMessage(allocator: std.mem.Allocator, reader: anytype) ![]u8 {
    var content_length: usize = 0;
    while (true) {
        const line_raw = try reader.takeDelimiterExclusive('\n');
        const line = std.mem.trim(u8, line_raw, "\r\n");
        if (line.len == 0) break;
        if (std.ascii.startsWithIgnoreCase(line, "Content-Length:")) {
            const val = std.mem.trim(u8, line["Content-Length:".len..], " \t");
            content_length = std.fmt.parseInt(usize, val, 10) catch 0;
        }
    }
    if (content_length == 0) return error.EndOfStream;
    const buf = try allocator.alloc(u8, content_length);
    errdefer allocator.free(buf);
    try reader.readSliceAll(buf);
    return buf;
}

fn writeMessage(writer: anytype, body: []const u8) !void {
    try writer.print("Content-Length: {d}\r\n\r\n{s}", .{ body.len, body });
    try writer.flush();
}

fn appendJsonId(out: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, id: ?std.json.Value) !void {
    if (id) |v| switch (v) {
        .integer => |n| {
            const s = try std.fmt.allocPrint(allocator, "{d}", .{n});
            defer allocator.free(s);
            try out.appendSlice(allocator, s);
            return;
        },
        .string => |str| {
            const esc = try escapeJson(allocator, str);
            defer allocator.free(esc);
            try out.append(allocator, '"');
            try out.appendSlice(allocator, esc);
            try out.append(allocator, '"');
            return;
        },
        else => {},
    };
    try out.appendSlice(allocator, "null");
}

fn escapeJson(allocator: std.mem.Allocator, value: []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(allocator);
    for (value) |byte| switch (byte) {
        '"' => try out.appendSlice(allocator, "\\\""),
        '\\' => try out.appendSlice(allocator, "\\\\"),
        '\n' => try out.appendSlice(allocator, "\\n"),
        '\r' => try out.appendSlice(allocator, "\\r"),
        '\t' => try out.appendSlice(allocator, "\\t"),
        else => try out.append(allocator, byte),
    };
    return out.toOwnedSlice(allocator);
}
