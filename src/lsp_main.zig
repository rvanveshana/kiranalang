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
const lsp_nav = @import("lsp_navigation.zig");
const lsp_modules = @import("lsp_modules.zig");
const lsp_types = @import("lsp_types.zig");

pub const DocumentStore = std.StringHashMapUnmanaged([]u8);

pub fn main(init: std.process.Init) !void {
    const allocator = std.heap.smp_allocator;
    const lsp_ctx = lsp_modules.Context{ .io = init.io, .environ = init.minimal.environ };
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
            try out.appendSlice(allocator, ",\"result\":{\"capabilities\":{\"textDocumentSync\":1,\"completionProvider\":{\"triggerCharacters\":[\".\",\" \",\",\"]},\"hoverProvider\":true,\"definitionProvider\":true,\"referencesProvider\":true,\"documentSymbolProvider\":true,\"signatureHelpProvider\":{\"triggerCharacters\":[\"(\",\",\"]},\"documentFormattingProvider\":true},\"serverInfo\":{\"name\":\"kirana-lsp\",\"version\":\"");
            try out.appendSlice(allocator, @import("build_options").version);
            try out.appendSlice(allocator, "\"}}}");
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
            try handleCompletion(allocator, &writer.interface, &docs, lsp_ctx, root, id_val);
        } else if (std.mem.eql(u8, method, "textDocument/hover")) {
            try handleHover(allocator, &writer.interface, &docs, lsp_ctx, root, id_val);
        } else if (std.mem.eql(u8, method, "textDocument/formatting")) {
            try handleFormatting(allocator, &writer.interface, &docs, root, id_val);
        } else if (std.mem.eql(u8, method, "textDocument/definition")) {
            try lsp_nav.handleDefinition(@This(), allocator, &writer.interface, &docs, lsp_ctx, root, id_val);
        } else if (std.mem.eql(u8, method, "textDocument/documentSymbol")) {
            try lsp_nav.handleDocumentSymbol(@This(), allocator, &writer.interface, &docs, root, id_val);
        } else if (std.mem.eql(u8, method, "textDocument/references")) {
            try lsp_nav.handleReferences(@This(), allocator, &writer.interface, &docs, root, id_val);
        } else if (std.mem.eql(u8, method, "textDocument/signatureHelp")) {
            try lsp_nav.handleSignatureHelp(@This(), allocator, &writer.interface, &docs, lsp_ctx, root, id_val);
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

pub fn getObject(obj: std.json.ObjectMap, key: []const u8) ?std.json.ObjectMap {
    const val = obj.get(key) orelse return null;
    return if (val == .object) val.object else null;
}

pub fn getString(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const val = obj.get(key) orelse return null;
    return if (val == .string) val.string else null;
}

fn getArray(obj: std.json.ObjectMap, key: []const u8) ?std.json.Array {
    const val = obj.get(key) orelse return null;
    return if (val == .array) val.array else null;
}

pub fn getUsize(obj: std.json.ObjectMap, key: []const u8) ?usize {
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

fn handleCompletion(allocator: std.mem.Allocator, writer: anytype, docs: *const DocumentStore, lsp_ctx: lsp_modules.Context, root: std.json.ObjectMap, id_val: ?std.json.Value) !void {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(allocator);
    try out.appendSlice(allocator, "{\"jsonrpc\":\"2.0\",\"id\":");
    try appendJsonId(&out, allocator, id_val);
    try out.appendSlice(allocator, ",\"result\":[");

    var doc_uri: []const u8 = "";
    var doc_text: []const u8 = "";
    var cursor_line: usize = 0;
    var cursor_char: usize = 0;
    if (getObject(root, "params")) |p| {
        if (getObject(p, "textDocument")) |td| {
            if (getString(td, "uri")) |uri| {
                doc_uri = uri;
                if (docs.get(uri)) |text| doc_text = text;
            }
        }
        if (getObject(p, "position")) |pos| {
            cursor_line = getUsize(pos, "line") orelse 0;
            cursor_char = getUsize(pos, "character") orelse 0;
        }
    }

    const lang = (config.languageFromHeader(doc_text) catch null) orelse config.default_language;
    const line_text = lineSlice(doc_text, cursor_line);
    const byte_col = @min(utf16ColToByte(line_text, cursor_char), line_text.len);
    const line_prefix = line_text[0..byte_col];
    var count: usize = 0;

    var roots = lsp_modules.collectSearchRoots(allocator, lsp_ctx, doc_uri);
    defer lsp_modules.freeRoots(allocator, &roots);

    switch (lsp_modules.detectImportContext(line_prefix)) {
        .module_path => |mp| {
            var children = lsp_modules.listChildModules(allocator, lsp_ctx, roots.items, mp.parent_pkg);
            defer {
                for (children.items) |c| allocator.free(c);
                children.deinit(allocator);
            }
            for (children.items) |mod_name| {
                const detail = if (mp.parent_pkg.len > 0)
                    try std.fmt.allocPrint(allocator, "{s}.{s} module", .{ mp.parent_pkg, mod_name })
                else
                    try std.fmt.allocPrint(allocator, "{s} module / package", .{mod_name});
                defer allocator.free(detail);
                try appendCompletionItem(&out, allocator, &count, mod_name, 9, detail);
            }
        },
        .import_symbol => |isym| {
            if (lsp_modules.resolveModuleFile(allocator, lsp_ctx, roots.items, isym.module_path)) |mod_path| {
                defer allocator.free(mod_path);
                if (std.Io.Dir.cwd().readFileAlloc(lsp_ctx.io, mod_path, allocator, .limited(2 * 1024 * 1024))) |mod_src| {
                    defer allocator.free(mod_src);
                    var exports = lsp_modules.extractModuleExports(allocator, mod_src);
                    defer lsp_modules.freeExports(allocator, &exports);
                    for (exports.items) |exp| {
                        try appendCompletionItem(&out, allocator, &count, exp.name, exp.kind, exp.signature);
                    }
                } else |_| {}
            }
        },
        .none => {
            if (lsp_types.isDunderDefContext(line_prefix, lang)) {
                for (lsp_types.dunder_hooks) |hook| {
                    try appendCompletionItem(&out, allocator, &count, hook[0], 2, hook[1]);
                }
            } else if (isAfterDot(doc_text, cursor_line, cursor_char)) {
                try lsp_types.appendDotCompletions(@This(), allocator, &out, &count, doc_text, lang, cursor_line, line_prefix, lsp_ctx, roots.items);
            } else {
                // Dynamically generated from config/constants.zig (strictly active language profile)
                for (config.keywordsFor(lang)) |entry| {
                    try appendCompletionItem(&out, allocator, &count, entry[0], 14, config.keywordDescription(entry[1]));
                }
                for (config.core_builtins) |b| {
                    const label = switch (lang) {
                        .en => b.english,
                        .kn => b.kanglish,
                        .knu => b.kannada,
                    };
                    try appendCompletionItem(&out, allocator, &count, label, 3, b.doc);
                }
                for (config.conversionItemsFor(lang)) |ci| try appendCompletionItem(&out, allocator, &count, ci[0], 3, ci[1]);
                if (isEmbeddedDocument(doc_text)) {
                    const emb_items = [_][2][]const u8{
                        .{ "Pin", "Embedded GPIO handle: Pin(\"NAME\") -> .output()/.input()/.high()/.low()/.toggle()/.read()" },
                        .{ "Uart", "Embedded UART handle: Uart(\"NAME\") -> .write_byte()/.read_byte()/.write_str()" },
                        .{ "I2c", "Embedded I2C handle: I2c(\"NAME\") -> .write_reg(addr, reg, val)/.read_reg(addr, reg)" },
                        .{ "Spi", "Embedded SPI handle: Spi(\"NAME\") -> .transfer(byte)" },
                        .{ "Pwm", "Embedded PWM handle: Pwm(\"NAME\") -> .set_duty(val)" },
                        .{ "Adc", "Embedded ADC handle: Adc(\"NAME\") -> .read() -> u16" },
                        .{ "Delay", "Embedded delay: Delay.ms(n) / Delay.us(n)" },
                        .{ "u8", "Unsigned 8-bit embedded integer (0..255)" },
                        .{ "u16", "Unsigned 16-bit embedded integer (0..65535)" },
                        .{ "u32", "Unsigned 32-bit embedded integer" },
                        .{ "i32", "Signed 32-bit embedded integer" },
                        .{ "f32", "32-bit IEEE 754 embedded float" },
                        .{ "usize", "Pointer-sized unsigned embedded integer" },
                        .{ "array", "Fixed-size stack buffer: array[T, N]" },
                    };
                    for (emb_items) |ei| try appendCompletionItem(&out, allocator, &count, ei[0], 7, ei[1]);
                }

                // Imported symbols from modules referenced by this file
                var imp_mods = lsp_modules.collectImportedModuleNames(allocator, doc_text);
                defer {
                    for (imp_mods.items) |m| allocator.free(m);
                    imp_mods.deinit(allocator);
                }
                for (imp_mods.items) |mname| {
                    if (lsp_modules.resolveModuleFile(allocator, lsp_ctx, roots.items, mname)) |mpath| {
                        defer allocator.free(mpath);
                        if (std.Io.Dir.cwd().readFileAlloc(lsp_ctx.io, mpath, allocator, .limited(2 * 1024 * 1024))) |msrc| {
                            defer allocator.free(msrc);
                            var exports = lsp_modules.extractModuleExports(allocator, msrc);
                            defer lsp_modules.freeExports(allocator, &exports);
                            for (exports.items) |exp| {
                                try appendCompletionItem(&out, allocator, &count, exp.name, exp.kind, exp.signature);
                            }
                        } else |_| {}
                    }
                }
                try appendDocumentSymbols(&out, allocator, &count, doc_text, lang);
            }
        },
    }

    try out.appendSlice(allocator, "]}");
    try writeMessage(writer, out.items);
}

pub fn appendCompletionItem(out: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, count: *usize, label: []const u8, kind: u8, detail: []const u8) !void {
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

pub fn extractDeclName(line: []const u8, lang: config.SourceLanguage) ?struct { name: []const u8, is_class: bool } {
    var words = std.mem.tokenizeAny(u8, line, " \t(:");
    const first = words.next() orelse return null;
    const decl_canon = config.keywordCanonicalFor(lang, first) orelse return null;
    const is_class = std.mem.eql(u8, decl_canon, "class");
    if (!is_class and !std.mem.eql(u8, decl_canon, "function")) return null;
    const name = words.next() orelse return null;
    return if (name.len > 0) .{ .name = name, .is_class = is_class } else null;
}

fn handleHover(allocator: std.mem.Allocator, writer: anytype, docs: *const DocumentStore, lsp_ctx: lsp_modules.Context, root: std.json.ObjectMap, id_val: ?std.json.Value) !void {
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
                            hover_md = try describeSymbol(allocator, lsp_ctx, uri, text, word);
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

fn describeSymbol(allocator: std.mem.Allocator, lsp_ctx: lsp_modules.Context, doc_uri: []const u8, source: []const u8, word: []const u8) !?[]u8 {
    if (config.keywordCanonicalFor(.en, word)) |canonical| {
        return try std.fmt.allocPrint(allocator, "**Keyword `{s}`** — {s}", .{ word, config.keywordDescription(canonical) });
    }
    if (config.keywordCanonicalFor(.kn, word)) |canonical| {
        return try std.fmt.allocPrint(allocator, "**Kanglish Keyword `{s}`** — {s}", .{ word, config.keywordDescription(canonical) });
    }
    if (config.keywordCanonicalFor(.knu, word)) |canonical| {
        return try std.fmt.allocPrint(allocator, "**Kannada Keyword `{s}`** — {s}", .{ word, config.keywordDescription(canonical) });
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
    if (describeEmbeddedSymbol(word)) |emb_doc| {
        return try allocator.dupe(u8, emb_doc);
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
    if (lsp_modules.findImportedSymbol(allocator, lsp_ctx, doc_uri, source, word)) |imp| {
        defer {
            allocator.free(imp.file_path);
            allocator.free(imp.module_name);
            allocator.free(imp.signature);
        }
        return try std.fmt.allocPrint(allocator, "```kirana\n{s}\n```\n*Imported from `{s}`*", .{ imp.signature, imp.module_name });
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
    const DiagItem = struct { line: usize, col: usize, end_col: usize, severity: u8 = 1, code: ?[]const u8 = null, message: []const u8, owned: bool = false };
    var diags: std.ArrayListUnmanaged(DiagItem) = .empty;
    defer {
        for (diags.items) |d| if (d.owned) allocator.free(d.message);
        diags.deinit(allocator);
    }

    const lang: config.SourceLanguage = (config.languageFromHeader(source) catch blk: {
        try diags.append(allocator, .{ .line = 0, .col = 0, .end_col = 1, .message = "Invalid language header — use `# kirana: language=en|kn|knu`" });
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
                        const msg_copy = if (d.note) |n|
                            try std.fmt.allocPrint(allocator, "{s}\nHint: {s}", .{ d.message, n })
                        else
                            try allocator.dupe(u8, d.message);
                        try diags.append(allocator, .{ .line = line_idx, .col = col_u16, .end_col = col_u16 + tok_u16, .message = msg_copy, .owned = true });
                    }
                } else if (!isEmbeddedDocument(source)) {
                    var has_imports = false;
                    for (module.statements.items) |stmt| {
                        if (stmt.kind == .import) {
                            has_imports = true;
                            break;
                        }
                    }
                    var analyzer = Analyzer.init(allocator);
                    defer analyzer.deinit();
                    const sem_res = analyzer.analyzeModule(&module);
                    for (analyzer.warnings.items) |w| {
                        const line_idx = w.span.line -| 1;
                        const col_u16 = byteColToUtf16(source, line_idx, w.span.column -| 1);
                        const span_u16 = if (w.span.end_offset <= source.len and w.span.start_offset < w.span.end_offset)
                            @max(utf16Len(source[w.span.start_offset..w.span.end_offset]), 1)
                        else
                            1;
                        const wmsg = if (w.note) |n|
                            try std.fmt.allocPrint(allocator, "{s}\nHint: {s}", .{ w.message, n })
                        else
                            try allocator.dupe(u8, w.message);
                        try diags.append(allocator, .{ .line = line_idx, .col = col_u16, .end_col = col_u16 + span_u16, .severity = 2, .code = w.code, .message = wmsg, .owned = true });
                    }
                    if (sem_res) |_| {
                        if (!has_imports) {
                            var compiler = Compiler.initWithLanguage(allocator, lang);
                            if (compiler.lowerModule(&module)) |*chunk_val| {
                                var chunk = chunk_val.*;
                                defer chunk.deinit();
                            } else |err| {
                                const line_idx = compiler.last_location.line -| 1;
                                const col_u16 = byteColToUtf16(source, line_idx, compiler.last_location.column -| 1);
                                const span_len = @max(compiler.last_location.end_offset -| compiler.last_location.start_offset, 1);
                                try diags.append(allocator, .{ .line = line_idx, .col = col_u16, .end_col = col_u16 + span_len, .message = cli_diagnostics.compilerErrorMessage(err) });
                            }
                        }
                    } else |err| {
                        const line_idx = if (analyzer.last_span) |sp| sp.line -| 1 else 0;
                        const col_u16 = if (analyzer.last_span) |sp| byteColToUtf16(source, line_idx, sp.column -| 1) else 0;
                        const span_len: usize = if (analyzer.last_span) |sp| @max(sp.end_offset -| sp.start_offset, 1) else 1;
                        const base_msg = analyzer.last_message orelse cli_diagnostics.compilerErrorMessage(err);
                        const full_msg = if (analyzer.last_note) |n|
                            try std.fmt.allocPrint(allocator, "{s}\nHint: {s}", .{ base_msg, n })
                        else
                            try allocator.dupe(u8, base_msg);
                        try diags.append(allocator, .{ .line = line_idx, .col = col_u16, .end_col = col_u16 + span_len, .message = full_msg, .owned = true });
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
        const item = if (d.code) |code|
            try std.fmt.allocPrint(allocator, "{{\"range\":{{\"start\":{{\"line\":{d},\"character\":{d}}},\"end\":{{\"line\":{d},\"character\":{d}}}}},\"severity\":{d},\"code\":\"{s}\",\"source\":\"kirana-lsp\",\"message\":\"{s}\"}}", .{ d.line, d.col, d.line, d.end_col, d.severity, code, esc_msg })
        else
            try std.fmt.allocPrint(allocator, "{{\"range\":{{\"start\":{{\"line\":{d},\"character\":{d}}},\"end\":{{\"line\":{d},\"character\":{d}}}}},\"severity\":{d},\"source\":\"kirana-lsp\",\"message\":\"{s}\"}}", .{ d.line, d.col, d.line, d.end_col, d.severity, esc_msg });
        defer allocator.free(item);
        try out.appendSlice(allocator, item);
    }
    try out.appendSlice(allocator, "]}}");
    try writeMessage(writer, out.items);
}

fn isEmbeddedDocument(source: []const u8) bool {
    const markers = [_][]const u8{
        "Pin(",   "Uart(",   "I2c(",   "Spi(",  "Pwm(",  "Adc(",    "Delay.ms(", "Delay.us(",
        ": u8",   ": u16",   ": u32",  ": i32", ": f32", ": usize", "-> u8",     "-> u16",
        "-> u32", "-> void", "array[",
    };
    for (markers) |m| {
        if (std.mem.indexOf(u8, source, m) != null) return true;
    }
    return false;
}

fn describeEmbeddedSymbol(word: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, word, "Pin")) return "**`Pin(\"NAME\")`** (`--embedded`) — Zero-cost GPIO handle mapped in `board.map.json`. Methods: `.output()`, `.input()`, `.high()`, `.low()`, `.write(bool)`, `.read() -> bool`, `.toggle()`.";
    if (std.mem.eql(u8, word, "Uart")) return "**`Uart(\"NAME\")`** (`--embedded`) — Zero-cost UART handle mapped in `board.map.json`. Methods: `.write_byte(u8)`, `.read_byte() -> u8`, `.write_str(str)`.";
    if (std.mem.eql(u8, word, "I2c")) return "**`I2c(\"NAME\")`** (`--embedded`) — Zero-cost I2C handle mapped in `board.map.json`. Methods: `.write_reg(addr, reg, val)`, `.read_reg(addr, reg) -> u8`.";
    if (std.mem.eql(u8, word, "Spi")) return "**`Spi(\"NAME\")`** (`--embedded`) — Zero-cost SPI handle mapped in `board.map.json`. Method: `.transfer(u8) -> u8`.";
    if (std.mem.eql(u8, word, "Pwm")) return "**`Pwm(\"NAME\")`** (`--embedded`) — Zero-cost PWM channel mapped in `board.map.json`. Method: `.set_duty(u32)`.";
    if (std.mem.eql(u8, word, "Adc")) return "**`Adc(\"NAME\")`** (`--embedded`) — Zero-cost ADC channel mapped in `board.map.json`. Method: `.read() -> u16`.";
    if (std.mem.eql(u8, word, "Delay")) return "**`Delay`** (`--embedded`) — Deterministic hardware delay (`Delay.ms(n)`, `Delay.us(n)`).";
    if (std.mem.eql(u8, word, "u8") or std.mem.eql(u8, word, "u16") or std.mem.eql(u8, word, "u32") or std.mem.eql(u8, word, "i32") or std.mem.eql(u8, word, "i64") or std.mem.eql(u8, word, "f32") or std.mem.eql(u8, word, "f64") or std.mem.eql(u8, word, "usize") or std.mem.eql(u8, word, "void")) {
        return "**Sized Embedded Primitive** (`--embedded`) — Fixed-width static type lowering directly to bare-metal machine registers with zero GC/boxing.";
    }
    return null;
}

pub fn lineSlice(source: []const u8, line_idx: usize) []const u8 {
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

pub fn utf16Len(slice: []const u8) usize {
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

pub fn byteColToUtf16(source: []const u8, line_idx: usize, byte_col: usize) usize {
    const line = lineSlice(source, line_idx);
    return utf16Len(line[0..@min(byte_col, line.len)]);
}

pub fn utf16ColToByte(line: []const u8, utf16_col: usize) usize {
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

pub fn isIdentByte(b: u8) bool {
    return std.ascii.isAlphanumeric(b) or b == '_' or b >= 0x80;
}

pub fn wordAtPosition(source: []const u8, line_idx: usize, utf16_col: usize) ?[]const u8 {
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

pub fn writeMessage(writer: anytype, body: []const u8) !void {
    try writer.print("Content-Length: {d}\r\n\r\n{s}", .{ body.len, body });
    try writer.flush();
}

pub fn appendJsonId(out: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, id: ?std.json.Value) !void {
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

pub fn escapeJson(allocator: std.mem.Allocator, value: []const u8) ![]u8 {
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
