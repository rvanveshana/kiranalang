//! Standalone KiranaLang Language Server (`kirana-lsp` via `zig build lsp`).
//! Speaks standard LSP JSON-RPC 2.0 over stdio:
//! - Live diagnostics on open/change (lex + parse + semantic + compile), cleared on close
//! - Context-aware trilingual completions (English, Kanglish, Kannada Unicode, dot-methods, stdlib, local symbols)
//! - Symbol-aware hover documentation (keywords, types, builtins, methods, local defs/classes)
//! - Document formatting via `kirana_formatter`

const std = @import("std");
const config = @import("kirana_config");
const Lexer = @import("kirana_lexer").Lexer;
const Parser = @import("kirana_parser").Parser;
const Analyzer = @import("kirana_semantic").Analyzer;
const Compiler = @import("kirana_compiler").Compiler;
const builtin_methods = @import("kirana_compiler").builtin_methods;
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
        const method = getString(root, "method") orelse continue;
        const id_val = root.get("id");

        if (std.mem.eql(u8, method, "initialize")) {
            var out: std.ArrayListUnmanaged(u8) = .empty;
            defer out.deinit(allocator);
            try out.appendSlice(allocator, "{\"jsonrpc\":\"2.0\",\"id\":");
            try appendJsonId(&out, allocator, id_val);
            try out.appendSlice(allocator,
                \\,"result":{"capabilities":{"textDocumentSync":1,"completionProvider":{"triggerCharacters":["."]},"hoverProvider":true,"definitionProvider":true,"referencesProvider":true,"documentSymbolProvider":true,"signatureHelpProvider":{"triggerCharacters":["(",","]},"documentFormattingProvider":true},"serverInfo":{"name":"kirana-lsp","version":"0.3.0"}}}
            );
            try writeMessage(&writer.interface, out.items);
        } else if (std.mem.eql(u8, method, "initialized") or std.mem.eql(u8, method, "$/cancelRequest")) {
            // Notifications requiring no response.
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
            if (getObject(root, "params")) |p| {
                if (getObject(p, "textDocument")) |td| {
                    if (getString(td, "uri")) |uri| {
                        if (getString(td, "text")) |text| {
                            try storeDoc(allocator, &docs, uri, text);
                            try publishDiagnostics(allocator, &writer.interface, uri, text);
                        }
                    }
                }
            }
        } else if (std.mem.eql(u8, method, "textDocument/didChange")) {
            if (getObject(root, "params")) |p| {
                if (getObject(p, "textDocument")) |td| {
                    if (getString(td, "uri")) |uri| {
                        if (getArray(p, "contentChanges")) |changes| {
                            if (changes.items.len > 0 and changes.items[changes.items.len - 1] == .object) {
                                if (getString(changes.items[changes.items.len - 1].object, "text")) |text| {
                                    try storeDoc(allocator, &docs, uri, text);
                                    try publishDiagnostics(allocator, &writer.interface, uri, text);
                                }
                            }
                        }
                    }
                }
            }
        } else if (std.mem.eql(u8, method, "textDocument/didClose")) {
            if (getObject(root, "params")) |p| {
                if (getObject(p, "textDocument")) |td| {
                    if (getString(td, "uri")) |uri| {
                        if (docs.fetchRemove(uri)) |removed| {
                            allocator.free(removed.key);
                            allocator.free(removed.value);
                        }
                        try clearDiagnostics(allocator, &writer.interface, uri);
                    }
                }
            }
        } else if (std.mem.eql(u8, method, "textDocument/completion")) {
            try handleCompletion(allocator, &writer.interface, &docs, root, id_val);
        } else if (std.mem.eql(u8, method, "textDocument/hover")) {
            try handleHover(allocator, &writer.interface, &docs, root, id_val);
        } else if (std.mem.eql(u8, method, "textDocument/formatting")) {
            try handleFormatting(allocator, &writer.interface, &docs, root, id_val);
        } else if (std.mem.eql(u8, method, "textDocument/definition")) {
            try handleDefinition(allocator, &writer.interface, &docs, root, id_val);
        } else if (std.mem.eql(u8, method, "textDocument/documentSymbol")) {
            try handleDocumentSymbol(allocator, &writer.interface, &docs, root, id_val);
        } else if (std.mem.eql(u8, method, "textDocument/references")) {
            try handleReferences(allocator, &writer.interface, &docs, root, id_val);
        } else if (std.mem.eql(u8, method, "textDocument/signatureHelp")) {
            try handleSignatureHelp(allocator, &writer.interface, &docs, root, id_val);
        } else if (id_val != null) {
            var out: std.ArrayListUnmanaged(u8) = .empty;
            defer out.deinit(allocator);
            try out.appendSlice(allocator, "{\"jsonrpc\":\"2.0\",\"id\":");
            try appendJsonId(&out, allocator, id_val);
            try out.appendSlice(allocator, ",\"error\":{\"code\":-32601,\"message\":\"Method not found\"}}");
            try writeMessage(&writer.interface, out.items);
        }
    }
}

fn getObject(obj: std.json.ObjectMap, key: []const u8) ?std.json.ObjectMap {
    const val = obj.get(key) orelse return null;
    return if (val == .object) val.object else null;
}

fn getString(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const val = obj.get(key) orelse return null;
    return if (val == .string) val.string else null;
}

fn getArray(obj: std.json.ObjectMap, key: []const u8) ?std.json.Array {
    const val = obj.get(key) orelse return null;
    return if (val == .array) val.array else null;
}

fn getUsize(obj: std.json.ObjectMap, key: []const u8) ?usize {
    const val = obj.get(key) orelse return null;
    if (val != .integer or val.integer < 0) return null;
    return @intCast(val.integer);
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

fn handleCompletion(allocator: std.mem.Allocator, writer: anytype, docs: *const DocumentStore, root: std.json.ObjectMap, id_val: ?std.json.Value) !void {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(allocator);
    try out.appendSlice(allocator, "{\"jsonrpc\":\"2.0\",\"id\":");
    try appendJsonId(&out, allocator, id_val);
    try out.appendSlice(allocator, ",\"result\":[");

    var doc_text: []const u8 = "";
    var cursor_line: usize = 0;
    var cursor_char: usize = 0;
    if (getObject(root, "params")) |p| {
        if (getObject(p, "textDocument")) |td| {
            if (getString(td, "uri")) |uri| {
                if (docs.get(uri)) |text| doc_text = text;
            }
        }
        if (getObject(p, "position")) |pos| {
            cursor_line = getUsize(pos, "line") orelse 0;
            cursor_char = getUsize(pos, "character") orelse 0;
        }
    }

    const lang = (config.languageFromHeader(doc_text) catch null) orelse config.default_language;
    const is_dot = isAfterDot(doc_text, cursor_line, cursor_char);
    var count: usize = 0;

    if (is_dot) {
        for (builtin_methods.methods) |m| {
            const label = switch (lang) {
                .kn => m.kannada,
                .knu => m.kannada_unicode,
                .en => m.english,
            };
            const detail = try std.fmt.allocPrint(allocator, "{s} / {s} / {s} ({d} args)", .{ m.english, m.kannada, m.kannada_unicode, m.arguments });
            defer allocator.free(detail);
            try appendCompletionItem(&out, allocator, &count, label, 2, detail);
        }
    } else {
        // Dynamically generated from config/constants.zig (single source of truth)
        for (config.keywordsFor(lang)) |entry| {
            const detail = try std.fmt.allocPrint(allocator, "keyword ({s})", .{entry[1]});
            defer allocator.free(detail);
            try appendCompletionItem(&out, allocator, &count, entry[0], 14, detail);
        }
        for (config.core_builtins) |b| {
            if (lang == .kn) {
                try appendCompletionItem(&out, allocator, &count, b.kanglish, 3, b.doc);
                try appendCompletionItem(&out, allocator, &count, b.kannada, 3, b.doc);
            } else {
                try appendCompletionItem(&out, allocator, &count, b.english, 3, b.doc);
            }
        }
        for (config.receiver_names) |r| {
            try appendCompletionItem(&out, allocator, &count, r, 6, "current class instance receiver");
        }
        for (config.super_names) |s| {
            try appendCompletionItem(&out, allocator, &count, s, 6, "parent class receiver");
        }
        const stdlib_items = [_]struct { label: []const u8, detail: []const u8 }{
            .{ .label = "kirana.math", .detail = "Checked math helpers (abs, clamp, gcd, pow_int)" },
            .{ .label = "kirana.collections", .detail = "Collection helpers (sum, sum_from, all, any)" },
            .{ .label = "kirana.json", .detail = "Strict RFC 8259 JSON encode/decode" },
            .{ .label = "kirana.files", .detail = "UTF-8 files, paths, and env_get" },
            .{ .label = "kirana.time", .detail = "Monotonic/wall clocks and sleep_ms" },
            .{ .label = "kirana.tasks", .detail = "Multi-core tasks, channels, shared_int, shared_dict" },
            .{ .label = "kirana.testing", .detail = "Assertions and TestSuite runner" },
            .{ .label = "kirana.http", .detail = "HTTP/HTTPS client, serve, and CGI helpers" },
            .{ .label = "kirana.process", .detail = "Cross-platform OS process execution & interactive I/O" },
            .{ .label = "kirana.buffers", .detail = "Contiguous typed buffers (u8, i32, i64, f32, f64)" },
            .{ .label = "kirana.ffi", .detail = "Dynamic C-ABI shared library FFI" },
            .{ .label = "kirana.inspect", .detail = "Runtime function reflection (fn_meta)" },
        };
        for (stdlib_items) |item| try appendCompletionItem(&out, allocator, &count, item.label, 9, item.detail);
        try appendDocumentSymbols(&out, allocator, &count, doc_text, lang);
    }

    try out.appendSlice(allocator, "]}");
    try writeMessage(writer, out.items);
}

fn appendCompletionItem(out: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, count: *usize, label: []const u8, kind: u8, detail: []const u8) !void {
    if (count.* > 0) try out.append(allocator, ',');
    const esc_label = try escapeJson(allocator, label);
    defer allocator.free(esc_label);
    const esc_detail = try escapeJson(allocator, detail);
    defer allocator.free(esc_detail);
    const entry = try std.fmt.allocPrint(allocator, "{{\"label\":\"{s}\",\"kind\":{d},\"detail\":\"{s}\"}}", .{ esc_label, kind, esc_detail });
    defer allocator.free(entry);
    try out.appendSlice(allocator, entry);
    count.* += 1;
}

fn appendDocumentSymbols(out: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, count: *usize, source: []const u8, lang: config.SourceLanguage) !void {
    var it = std.mem.splitScalar(u8, source, '\n');
    while (it.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (extractDeclName(line, lang)) |decl| {
            try appendCompletionItem(out, allocator, count, decl.name, if (decl.is_class) 7 else 3, if (decl.is_class) "class in current file" else "function in current file");
        }
    }
}

fn extractDeclName(line: []const u8, lang: config.SourceLanguage) ?struct { name: []const u8, is_class: bool } {
    var words = std.mem.tokenizeAny(u8, line, " \t(:");
    var first = words.next() orelse return null;
    const first_canon = config.keywordCanonicalFor(lang, first) orelse return null;
    if (std.mem.eql(u8, first_canon, "public") or std.mem.eql(u8, first_canon, "private") or std.mem.eql(u8, first_canon, "protected") or std.mem.eql(u8, first_canon, "internal")) {
        first = words.next() orelse return null;
    }
    const decl_canon = config.keywordCanonicalFor(lang, first) orelse return null;
    const is_class = std.mem.eql(u8, decl_canon, "class");
    if (!is_class and !std.mem.eql(u8, decl_canon, "function")) return null;
    const name = words.next() orelse return null;
    return if (name.len > 0) .{ .name = name, .is_class = is_class } else null;
}

fn handleHover(allocator: std.mem.Allocator, writer: anytype, docs: *const DocumentStore, root: std.json.ObjectMap, id_val: ?std.json.Value) !void {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(allocator);
    try out.appendSlice(allocator, "{\"jsonrpc\":\"2.0\",\"id\":");
    try appendJsonId(&out, allocator, id_val);

    var hover_md: ?[]u8 = null;
    defer if (hover_md) |h| allocator.free(h);

    if (getObject(root, "params")) |p| {
        if (getObject(p, "textDocument")) |td| {
            if (getString(td, "uri")) |uri| {
                if (docs.get(uri)) |text| {
                    if (getObject(p, "position")) |pos| {
                        const line = getUsize(pos, "line") orelse 0;
                        const ch = getUsize(pos, "character") orelse 0;
                        if (wordAtPosition(text, line, ch)) |word| {
                            hover_md = try describeSymbol(allocator, text, word);
                        }
                    }
                }
            }
        }
    }

    if (hover_md) |md| {
        const esc = try escapeJson(allocator, md);
        defer allocator.free(esc);
        const payload = try std.fmt.allocPrint(allocator, ",\"result\":{{\"contents\":{{\"kind\":\"markdown\",\"value\":\"{s}\"}}}}}}", .{esc});
        defer allocator.free(payload);
        try out.appendSlice(allocator, payload);
    } else {
        try out.appendSlice(allocator, ",\"result\":null}");
    }
    try writeMessage(writer, out.items);
}

fn describeSymbol(allocator: std.mem.Allocator, source: []const u8, word: []const u8) !?[]u8 {
    if (config.keywordCanonicalFor(.en, word)) |canonical| {
        return try std.fmt.allocPrint(allocator, "**Keyword `{s}`** (canonical: `{s}`)", .{ word, canonical });
    }
    if (config.keywordCanonicalFor(.kn, word)) |canonical| {
        return try std.fmt.allocPrint(allocator, "**Kanglish Keyword `{s}`** -> `{s}`", .{ word, canonical });
    }
    if (config.keywordCanonicalFor(.knu, word)) |canonical| {
        return try std.fmt.allocPrint(allocator, "**Kannada Unicode Keyword `{s}`** -> `{s}`", .{ word, canonical });
    }
    if (config.findCoreBuiltin(word)) |b| {
        return try std.fmt.allocPrint(allocator, "**`{s}()`** (`{s}` / `{s}`) — {s}", .{ b.english, b.kanglish, b.kannada, b.doc });
    }
    if (config.isReceiverName(word)) {
        return try allocator.dupe(u8, "**`self`** (`tanna` / `ತನ್ನ`) — Current class instance receiver inside methods.");
    }
    if (config.isSuperName(word)) {
        return try allocator.dupe(u8, "**`super`** (`guru`) — Dispatches a method call to the parent class.");
    }
    for (builtin_methods.methods) |m| {
        if (std.mem.eql(u8, word, m.english) or std.mem.eql(u8, word, m.kannada) or std.mem.eql(u8, word, m.kannada_unicode)) {
            return try std.fmt.allocPrint(allocator, "**Built-in method `.{s}()`** — Kanglish: `.{s}()` · Kannada: `.{s}()` ({d} arg{s})", .{ m.english, m.kannada, m.kannada_unicode, m.arguments, if (m.arguments == 1) "" else "s" });
        }
    }
    const lang = (config.languageFromHeader(source) catch null) orelse config.default_language;
    var it = std.mem.splitScalar(u8, source, '\n');
    while (it.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (extractDeclName(line, lang)) |decl| {
            if (std.mem.eql(u8, decl.name, word)) {
                return try std.fmt.allocPrint(allocator, "```kirana\n{s}\n```", .{line});
            }
        }
    }
    return null;
}

fn handleFormatting(allocator: std.mem.Allocator, writer: anytype, docs: *const DocumentStore, root: std.json.ObjectMap, id_val: ?std.json.Value) !void {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(allocator);
    try out.appendSlice(allocator, "{\"jsonrpc\":\"2.0\",\"id\":");
    try appendJsonId(&out, allocator, id_val);
    if (getObject(root, "params")) |p| {
        if (getObject(p, "textDocument")) |td| {
            if (getString(td, "uri")) |uri| {
                if (docs.get(uri)) |text| {
                    if (formatter.format(allocator, text)) |formatted| {
                        defer allocator.free(formatted);
                        const end_pos = documentEndPosition(text);
                        const escaped = try escapeJson(allocator, formatted);
                        defer allocator.free(escaped);
                        const edit = try std.fmt.allocPrint(allocator, ",\"result\":[{{\"range\":{{\"start\":{{\"line\":0,\"character\":0}},\"end\":{{\"line\":{d},\"character\":{d}}}}},\"newText\":\"{s}\"}}]}}", .{ end_pos.line, end_pos.character, escaped });
                        defer allocator.free(edit);
                        try out.appendSlice(allocator, edit);
                        try writeMessage(writer, out.items);
                        return;
                    } else |_| {}
                }
            }
        }
    }
    try out.appendSlice(allocator, ",\"result\":[]}");
    try writeMessage(writer, out.items);
}

fn documentEndPosition(text: []const u8) struct { line: usize, character: usize } {
    var line: usize = 0;
    var last_line_start: usize = 0;
    for (text, 0..) |b, i| {
        if (b == '\n') {
            line += 1;
            last_line_start = i + 1;
        }
    }
    return .{ .line = line, .character = utf16Len(text[last_line_start..]) };
}

fn clearDiagnostics(allocator: std.mem.Allocator, writer: anytype, uri: []const u8) !void {
    const esc_uri = try escapeJson(allocator, uri);
    defer allocator.free(esc_uri);
    const payload = try std.fmt.allocPrint(allocator, "{{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\",\"params\":{{\"uri\":\"{s}\",\"diagnostics\":[]}}}}", .{esc_uri});
    defer allocator.free(payload);
    try writeMessage(writer, payload);
}

fn publishDiagnostics(allocator: std.mem.Allocator, writer: anytype, uri: []const u8, source: []const u8) !void {
    const DiagItem = struct { line: usize, col: usize, end_col: usize, message: []const u8 };
    var diags: std.ArrayListUnmanaged(DiagItem) = .empty;
    defer diags.deinit(allocator);

    const lang: config.SourceLanguage = (config.languageFromHeader(source) catch blk: {
        try diags.append(allocator, .{ .line = 0, .col = 0, .end_col = 1, .message = "Invalid language header (use `# kirana: language=en` or `# kirana: language=kn`)" });
        break :blk config.default_language;
    }) orelse config.default_language;

    if (diags.items.len == 0) {
        var lexer = try Lexer.initWithLanguage(allocator, source, lang);
        defer lexer.deinit();
        if (lexer.tokenize()) |tokens| {
            var parser = Parser.initWithLanguage(allocator, tokens, lang);
            if (parser.parseRecovering()) |*module_val| {
                var module = module_val.*;
                defer module.deinit();
                if (module.diagnostics.items.len != 0) {
                    for (module.diagnostics.items) |d| {
                        const tok = if (d.span.first < tokens.len) tokens[d.span.first] else tokens[tokens.len - 1];
                        const line_idx = tok.line -| 1;
                        const col_u16 = byteColToUtf16(source, line_idx, tok.column -| 1);
                        const tok_u16 = @max(utf16Len(tok.lexeme), 1);
                        try diags.append(allocator, .{ .line = line_idx, .col = col_u16, .end_col = col_u16 + tok_u16, .message = d.message });
                    }
                } else {
                    // Only run single-file semantic/compiler checks when there are no external imports.
                    var has_imports = false;
                    for (module.statements.items) |stmt| {
                        if (stmt.kind == .import) {
                            has_imports = true;
                            break;
                        }
                    }
                    if (!has_imports) {
                        var analyzer = Analyzer.init(allocator);
                        defer analyzer.deinit();
                        if (analyzer.analyzeModule(&module)) |_| {
                            var compiler = Compiler.initWithLanguage(allocator, lang);
                            if (compiler.lowerModule(&module)) |*chunk_val| {
                                var chunk = chunk_val.*;
                                defer chunk.deinit();
                            } else |err| {
                                const line_idx = compiler.last_location.line -| 1;
                                const col_u16 = byteColToUtf16(source, line_idx, compiler.last_location.column -| 1);
                                try diags.append(allocator, .{ .line = line_idx, .col = col_u16, .end_col = col_u16 + 1, .message = cli_diagnostics.compilerErrorMessage(err) });
                            }
                        } else |err| {
                            const line_idx = if (analyzer.last_span) |sp| sp.line -| 1 else 0;
                            try diags.append(allocator, .{ .line = line_idx, .col = 0, .end_col = 1, .message = cli_diagnostics.compilerErrorMessage(err) });
                        }
                    }
                }
            } else |err| {
                const tok = tokens[@min(parser.index, tokens.len - 1)];
                const line_idx = tok.line -| 1;
                const col_u16 = byteColToUtf16(source, line_idx, tok.column -| 1);
                try diags.append(allocator, .{ .line = line_idx, .col = col_u16, .end_col = col_u16 + @max(utf16Len(tok.lexeme), 1), .message = cli_diagnostics.parseErrorMessage(err) });
            }
        } else |err| {
            const line_idx = lexer.error_line -| 1;
            const col_u16 = byteColToUtf16(source, line_idx, lexer.error_column -| 1);
            try diags.append(allocator, .{ .line = line_idx, .col = col_u16, .end_col = col_u16 + 1, .message = cli_diagnostics.lexErrorMessage(err) });
        }
    }

    const esc_uri = try escapeJson(allocator, uri);
    defer allocator.free(esc_uri);
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(allocator);
    try out.appendSlice(allocator, "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\",\"params\":{\"uri\":\"");
    try out.appendSlice(allocator, esc_uri);
    try out.appendSlice(allocator, "\",\"diagnostics\":[");
    for (diags.items, 0..) |d, i| {
        if (i > 0) try out.append(allocator, ',');
        const esc_msg = try escapeJson(allocator, d.message);
        defer allocator.free(esc_msg);
        const item = try std.fmt.allocPrint(allocator, "{{\"range\":{{\"start\":{{\"line\":{d},\"character\":{d}}},\"end\":{{\"line\":{d},\"character\":{d}}}}},\"severity\":1,\"source\":\"kirana-lsp\",\"message\":\"{s}\"}}", .{ d.line, d.col, d.line, d.end_col, esc_msg });
        defer allocator.free(item);
        try out.appendSlice(allocator, item);
    }
    try out.appendSlice(allocator, "]}}");
    try writeMessage(writer, out.items);
}

fn lineSlice(source: []const u8, line_idx: usize) []const u8 {
    var cur: usize = 0;
    var start: usize = 0;
    while (start <= source.len) {
        const end = std.mem.indexOfScalarPos(u8, source, start, '\n') orelse source.len;
        if (cur == line_idx) return std.mem.trimEnd(u8, source[start..end], "\r");
        if (end >= source.len) break;
        start = end + 1;
        cur += 1;
    }
    return "";
}

fn utf16Len(slice: []const u8) usize {
    var units: usize = 0;
    var i: usize = 0;
    while (i < slice.len) {
        const seq_len = std.unicode.utf8ByteSequenceLength(slice[i]) catch 1;
        const next_i = @min(i + seq_len, slice.len);
        const cp = std.unicode.utf8Decode(slice[i..next_i]) catch 0xFFFD;
        units += if (cp > 0xFFFF) 2 else 1;
        i = next_i;
    }
    return units;
}

fn byteColToUtf16(source: []const u8, line_idx: usize, byte_col: usize) usize {
    const line = lineSlice(source, line_idx);
    return utf16Len(line[0..@min(byte_col, line.len)]);
}

fn utf16ColToByte(line: []const u8, utf16_col: usize) usize {
    var units: usize = 0;
    var i: usize = 0;
    while (i < line.len and units < utf16_col) {
        const seq_len = std.unicode.utf8ByteSequenceLength(line[i]) catch 1;
        const next_i = @min(i + seq_len, line.len);
        const cp = std.unicode.utf8Decode(line[i..next_i]) catch 0xFFFD;
        units += if (cp > 0xFFFF) 2 else 1;
        i = next_i;
    }
    return i;
}

fn isIdentByte(b: u8) bool {
    return std.ascii.isAlphanumeric(b) or b == '_' or b >= 0x80;
}

fn wordAtPosition(source: []const u8, line_idx: usize, utf16_col: usize) ?[]const u8 {
    const line = lineSlice(source, line_idx);
    if (line.len == 0) return null;
    const byte_pos = @min(utf16ColToByte(line, utf16_col), line.len);
    var start = byte_pos;
    while (start > 0 and isIdentByte(line[start - 1])) : (start -= 1) {}
    var end = byte_pos;
    while (end < line.len and isIdentByte(line[end])) : (end += 1) {}
    if (start == end) return null;
    return line[start..end];
}

fn isAfterDot(source: []const u8, line_idx: usize, utf16_col: usize) bool {
    const line = lineSlice(source, line_idx);
    var pos = @min(utf16ColToByte(line, utf16_col), line.len);
    while (pos > 0 and isIdentByte(line[pos - 1])) : (pos -= 1) {}
    return pos > 0 and line[pos - 1] == '.';
}

fn readMessage(allocator: std.mem.Allocator, reader: anytype) ![]u8 {
    var content_length: usize = 0;
    while (true) {
        const line_raw = try reader.takeDelimiterExclusive('\n');
        _ = reader.takeByte() catch {};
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
        0x08 => try out.appendSlice(allocator, "\\b"),
        0x0C => try out.appendSlice(allocator, "\\f"),
        else => if (byte < 0x20) {
            const esc = try std.fmt.allocPrint(allocator, "\\u{x:0>4}", .{byte});
            defer allocator.free(esc);
            try out.appendSlice(allocator, esc);
        } else try out.append(allocator, byte),
    };
    return out.toOwnedSlice(allocator);
}

fn findDeclInSource(source: []const u8, target: []const u8) ?struct { line: usize, start_col: usize, end_col: usize, full_line: []const u8 } {
    const lang = (config.languageFromHeader(source) catch null) orelse config.default_language;
    var it = std.mem.splitScalar(u8, source, '\n');
    var line_idx: usize = 0;
    while (it.next()) |raw| : (line_idx += 1) {
        const trimmed = std.mem.trim(u8, raw, " \t\r");
        if (extractDeclName(trimmed, lang)) |decl| {
            if (std.mem.eql(u8, decl.name, target)) {
                const pos = std.mem.indexOf(u8, raw, target) orelse 0;
                return .{
                    .line = line_idx,
                    .start_col = byteColToUtf16(source, line_idx, pos),
                    .end_col = byteColToUtf16(source, line_idx, pos + target.len),
                    .full_line = trimmed,
                };
            }
        }
    }
    return null;
}

fn handleDefinition(allocator: std.mem.Allocator, writer: anytype, docs: *const DocumentStore, root: std.json.ObjectMap, id_val: ?std.json.Value) !void {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(allocator);
    try out.appendSlice(allocator, "{\"jsonrpc\":\"2.0\",\"id\":");
    try appendJsonId(&out, allocator, id_val);

    var req_uri: []const u8 = "";
    var cursor_line: usize = 0;
    var cursor_char: usize = 0;
    if (getObject(root, "params")) |p| {
        if (getObject(p, "textDocument")) |td| req_uri = getString(td, "uri") orelse "";
        if (getObject(p, "position")) |pos| {
            cursor_line = getUsize(pos, "line") orelse 0;
            cursor_char = getUsize(pos, "character") orelse 0;
        }
    }

    const doc_text = docs.get(req_uri) orelse "";
    const word = wordAtPosition(doc_text, cursor_line, cursor_char);
    if (word) |target| {
        // 1. Search current document first
        if (findDeclInSource(doc_text, target)) |hit| {
            const esc_uri = try escapeJson(allocator, req_uri);
            defer allocator.free(esc_uri);
            const loc = try std.fmt.allocPrint(allocator, ",\"result\":{{\"uri\":\"{s}\",\"range\":{{\"start\":{{\"line\":{d},\"character\":{d}}},\"end\":{{\"line\":{d},\"character\":{d}}}}}}}}}", .{ esc_uri, hit.line, hit.start_col, hit.line, hit.end_col });
            defer allocator.free(loc);
            try out.appendSlice(allocator, loc);
            try writeMessage(writer, out.items);
            return;
        }
        // 2. Search across all other open workspace documents
        var it = docs.iterator();
        while (it.next()) |entry| {
            if (std.mem.eql(u8, entry.key_ptr.*, req_uri)) continue;
            if (findDeclInSource(entry.value_ptr.*, target)) |hit| {
                const esc_uri = try escapeJson(allocator, entry.key_ptr.*);
                defer allocator.free(esc_uri);
                const loc = try std.fmt.allocPrint(allocator, ",\"result\":{{\"uri\":\"{s}\",\"range\":{{\"start\":{{\"line\":{d},\"character\":{d}}},\"end\":{{\"line\":{d},\"character\":{d}}}}}}}}}", .{ esc_uri, hit.line, hit.start_col, hit.line, hit.end_col });
                defer allocator.free(loc);
                try out.appendSlice(allocator, loc);
                try writeMessage(writer, out.items);
                return;
            }
        }
    }
    try out.appendSlice(allocator, ",\"result\":null}");
    try writeMessage(writer, out.items);
}

fn handleDocumentSymbol(allocator: std.mem.Allocator, writer: anytype, docs: *const DocumentStore, root: std.json.ObjectMap, id_val: ?std.json.Value) !void {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(allocator);
    try out.appendSlice(allocator, "{\"jsonrpc\":\"2.0\",\"id\":");
    try appendJsonId(&out, allocator, id_val);
    try out.appendSlice(allocator, ",\"result\":[");

    var req_uri: []const u8 = "";
    if (getObject(root, "params")) |p| {
        if (getObject(p, "textDocument")) |td| req_uri = getString(td, "uri") orelse "";
    }
    const doc_text = docs.get(req_uri) orelse "";
    const lang = (config.languageFromHeader(doc_text) catch null) orelse config.default_language;
    var it = std.mem.splitScalar(u8, doc_text, '\n');
    var line_idx: usize = 0;
    var count: usize = 0;
    while (it.next()) |raw| : (line_idx += 1) {
        const trimmed = std.mem.trim(u8, raw, " \t\r");
        if (extractDeclName(trimmed, lang)) |decl| {
            if (count > 0) try out.append(allocator, ',');
            const esc_name = try escapeJson(allocator, decl.name);
            defer allocator.free(esc_name);
            const pos = std.mem.indexOf(u8, raw, decl.name) orelse 0;
            const start_c = byteColToUtf16(doc_text, line_idx, pos);
            const end_c = byteColToUtf16(doc_text, line_idx, pos + decl.name.len);
            const kind: u8 = if (decl.is_class) 5 else 12; // 5=Class, 12=Function
            const entry = try std.fmt.allocPrint(allocator, "{{\"name\":\"{s}\",\"kind\":{d},\"range\":{{\"start\":{{\"line\":{d},\"character\":0}},\"end\":{{\"line\":{d},\"character\":{d}}}}},\"selectionRange\":{{\"start\":{{\"line\":{d},\"character\":{d}}},\"end\":{{\"line\":{d},\"character\":{d}}}}}}}", .{ esc_name, kind, line_idx, line_idx, utf16Len(raw), line_idx, start_c, line_idx, end_c });
            defer allocator.free(entry);
            try out.appendSlice(allocator, entry);
            count += 1;
        }
    }
    try out.appendSlice(allocator, "]}");
    try writeMessage(writer, out.items);
}

fn handleReferences(allocator: std.mem.Allocator, writer: anytype, docs: *const DocumentStore, root: std.json.ObjectMap, id_val: ?std.json.Value) !void {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(allocator);
    try out.appendSlice(allocator, "{\"jsonrpc\":\"2.0\",\"id\":");
    try appendJsonId(&out, allocator, id_val);
    try out.appendSlice(allocator, ",\"result\":[");

    var req_uri: []const u8 = "";
    var cursor_line: usize = 0;
    var cursor_char: usize = 0;
    if (getObject(root, "params")) |p| {
        if (getObject(p, "textDocument")) |td| req_uri = getString(td, "uri") orelse "";
        if (getObject(p, "position")) |pos| {
            cursor_line = getUsize(pos, "line") orelse 0;
            cursor_char = getUsize(pos, "character") orelse 0;
        }
    }
    const doc_text = docs.get(req_uri) orelse "";
    if (wordAtPosition(doc_text, cursor_line, cursor_char)) |target| {
        var count: usize = 0;
        var doc_it = docs.iterator();
        while (doc_it.next()) |entry| {
            const uri = entry.key_ptr.*;
            const src = entry.value_ptr.*;
            const esc_uri = try escapeJson(allocator, uri);
            defer allocator.free(esc_uri);
            var lines = std.mem.splitScalar(u8, src, '\n');
            var line_idx: usize = 0;
            while (lines.next()) |raw| : (line_idx += 1) {
                var search_pos: usize = 0;
                while (std.mem.indexOfPos(u8, raw, search_pos, target)) |hit| {
                    const left_ok = hit == 0 or !isIdentByte(raw[hit - 1]);
                    const right_pos = hit + target.len;
                    const right_ok = right_pos >= raw.len or !isIdentByte(raw[right_pos]);
                    if (left_ok and right_ok) {
                        if (count > 0) try out.append(allocator, ',');
                        const start_c = byteColToUtf16(src, line_idx, hit);
                        const end_c = byteColToUtf16(src, line_idx, right_pos);
                        const loc = try std.fmt.allocPrint(allocator, "{{\"uri\":\"{s}\",\"range\":{{\"start\":{{\"line\":{d},\"character\":{d}}},\"end\":{{\"line\":{d},\"character\":{d}}}}}}}", .{ esc_uri, line_idx, start_c, line_idx, end_c });
                        defer allocator.free(loc);
                        try out.appendSlice(allocator, loc);
                        count += 1;
                    }
                    search_pos = hit + 1;
                }
            }
        }
    }
    try out.appendSlice(allocator, "]}");
    try writeMessage(writer, out.items);
}

fn handleSignatureHelp(allocator: std.mem.Allocator, writer: anytype, docs: *const DocumentStore, root: std.json.ObjectMap, id_val: ?std.json.Value) !void {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(allocator);
    try out.appendSlice(allocator, "{\"jsonrpc\":\"2.0\",\"id\":");
    try appendJsonId(&out, allocator, id_val);

    var req_uri: []const u8 = "";
    var cursor_line: usize = 0;
    var cursor_char: usize = 0;
    if (getObject(root, "params")) |p| {
        if (getObject(p, "textDocument")) |td| req_uri = getString(td, "uri") orelse "";
        if (getObject(p, "position")) |pos| {
            cursor_line = getUsize(pos, "line") orelse 0;
            cursor_char = getUsize(pos, "character") orelse 0;
        }
    }
    const doc_text = docs.get(req_uri) orelse "";
    const line = lineSlice(doc_text, cursor_line);
    const byte_pos = @min(utf16ColToByte(line, cursor_char), line.len);
    const prefix = line[0..byte_pos];
    // Find enclosing '(' and count commas for activeParameter
    var depth: usize = 0;
    var commas: usize = 0;
    var open_paren: ?usize = null;
    var i = prefix.len;
    while (i > 0) {
        i -= 1;
        const ch = prefix[i];
        if (ch == ')') {
            depth += 1;
        } else if (ch == '(') {
            if (depth == 0) {
                open_paren = i;
                break;
            }
            depth -= 1;
        } else if (ch == ',' and depth == 0) {
            commas += 1;
        }
    }
    if (open_paren) |paren_idx| {
        var name_end = paren_idx;
        while (name_end > 0 and (prefix[name_end - 1] == ' ' or prefix[name_end - 1] == '\t')) name_end -= 1;
        var name_start = name_end;
        while (name_start > 0 and isIdentByte(prefix[name_start - 1])) name_start -= 1;
        if (name_end > name_start) {
            const callee = prefix[name_start..name_end];
            var found_line: ?[]const u8 = null;
            if (findDeclInSource(doc_text, callee)) |hit| {
                found_line = hit.full_line;
            } else {
                var doc_it = docs.iterator();
                while (doc_it.next()) |entry| {
                    if (findDeclInSource(entry.value_ptr.*, callee)) |hit| {
                        found_line = hit.full_line;
                        break;
                    }
                }
            }
            if (found_line) |sig| {
                const esc_sig = try escapeJson(allocator, sig);
                defer allocator.free(esc_sig);
                const res = try std.fmt.allocPrint(allocator, ",\"result\":{{\"signatures\":[{{\"label\":\"{s}\"}}],\"activeSignature\":0,\"activeParameter\":{d}}}}}", .{ esc_sig, commas });
                defer allocator.free(res);
                try out.appendSlice(allocator, res);
                try writeMessage(writer, out.items);
                return;
            }
        }
    }
    try out.appendSlice(allocator, ",\"result\":null}");
    try writeMessage(writer, out.items);
}
