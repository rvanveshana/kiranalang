//! WebAssembly browser playground entry point for KiranaLang (`zig build wasm`).
//! Runs the FULL KiranaLang lexer, parser, module loader/linker, semantic analyzer,
//! compiler, verifier, and bytecode VM 100% client-side in WebAssembly with:
//! - Rich human diagnostics with multi-char carets, context lines, and call-site tracebacks
//! - Structured JSON diagnostics (`kirana_diag_ptr`/`kirana_diag_len`) for inline editor squiggles
//! - Fast live syntax/type checking (`kirana_check`) without execution
//! - Virtual multi-file filesystem (`kirana_vfs_clear`/`kirana_vfs_set`) for multi-file projects

const std = @import("std");
const config = @import("kirana_config");
const ast = @import("kirana_ast");
const Lexer = @import("kirana_lexer").Lexer;
const Parser = @import("kirana_parser").Parser;
const ModuleLoader = @import("kirana_loader").Loader;
const Linker = @import("kirana_linker").Linker;
const embedded_stdlib = @import("kirana_embedded_stdlib");
const Analyzer = @import("kirana_semantic").Analyzer;
const Compiler = @import("kirana_compiler").Compiler;
const Vm = @import("kirana_vm").Vm;

var wasm_input_buffer: [256 * 1024]u8 = undefined;
var wasm_output_buffer: [256 * 1024]u8 = undefined;
var wasm_output_len: usize = 0;
var wasm_diag_buffer: [64 * 1024]u8 = undefined;
var wasm_diag_len: usize = 0;
var wasm_arena_buffer: [8 * 1024 * 1024]u8 = undefined;

// Virtual multi-file project storage (up to 32 files, 512 KB total)
const max_vfs_files = 32;
var vfs_name_buf: [max_vfs_files][128]u8 = undefined;
var vfs_name_len: [max_vfs_files]usize = @splat(0);
var vfs_data_pool: [512 * 1024]u8 = undefined;
var vfs_data_off: [max_vfs_files]usize = @splat(0);
var vfs_data_len: [max_vfs_files]usize = @splat(0);
var vfs_pool_used: usize = 0;
var vfs_count: usize = 0;
var wasm_vfs_scratch_name: [128]u8 = undefined;

export fn kirana_wasm_buffer() [*]u8 {
    return &wasm_input_buffer;
}

export fn kirana_vfs_name_buffer() [*]u8 {
    return &wasm_vfs_scratch_name;
}

export fn kirana_output_ptr() [*]const u8 {
    return &wasm_output_buffer;
}

export fn kirana_output_len() usize {
    return wasm_output_len;
}

export fn kirana_diag_ptr() [*]const u8 {
    return &wasm_diag_buffer;
}

export fn kirana_diag_len() usize {
    return wasm_diag_len;
}

export fn kirana_vfs_clear() void {
    vfs_count = 0;
    vfs_pool_used = 0;
}

export fn kirana_vfs_set(name_ptr: [*]const u8, name_len: usize, content_ptr: [*]const u8, content_len: usize) i32 {
    if (name_len == 0 or name_len > 128) return -1;
    if (vfs_count >= max_vfs_files) return -2;
    if (vfs_pool_used + content_len > vfs_data_pool.len) return -3;
    const idx = vfs_count;
    @memcpy(vfs_name_buf[idx][0..name_len], name_ptr[0..name_len]);
    vfs_name_len[idx] = name_len;
    @memcpy(vfs_data_pool[vfs_pool_used .. vfs_pool_used + content_len], content_ptr[0..content_len]);
    vfs_data_off[idx] = vfs_pool_used;
    vfs_data_len[idx] = content_len;
    vfs_pool_used += content_len;
    vfs_count += 1;
    return @intCast(idx);
}

fn vfsLookup(target: []const u8) ?[]const u8 {
    var norm = target;
    if (std.mem.startsWith(u8, norm, "./")) norm = norm[2..];
    if (std.mem.startsWith(u8, norm, "lib/")) norm = norm[4..];
    for (0..vfs_count) |i| {
        const name = vfs_name_buf[i][0..vfs_name_len[i]];
        if (std.mem.eql(u8, name, target) or std.mem.eql(u8, name, norm) or std.mem.endsWith(u8, target, name)) {
            return vfs_data_pool[vfs_data_off[i] .. vfs_data_off[i] + vfs_data_len[i]];
        }
    }
    return null;
}

fn writeOutput(msg: []const u8) void {
    const n = @min(msg.len, wasm_output_buffer.len);
    @memcpy(wasm_output_buffer[0..n], msg[0..n]);
    wasm_output_len = n;
}

fn writeDiagJson(msg: []const u8) void {
    const n = @min(msg.len, wasm_diag_buffer.len);
    @memcpy(wasm_diag_buffer[0..n], msg[0..n]);
    wasm_diag_len = n;
}

fn appendOut(out: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, comptime fmt: []const u8, args: anytype) void {
    const s = std.fmt.allocPrint(allocator, fmt, args) catch return;
    defer allocator.free(s);
    out.appendSlice(allocator, s) catch {};
}

fn appendJsonEscaped(out: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, value: []const u8) void {
    for (value) |byte| switch (byte) {
        '"' => out.appendSlice(allocator, "\\\"") catch {},
        '\\' => out.appendSlice(allocator, "\\\\") catch {},
        '\n' => out.appendSlice(allocator, "\\n") catch {},
        '\r' => out.appendSlice(allocator, "\\r") catch {},
        '\t' => out.appendSlice(allocator, "\\t") catch {},
        0...8, 11...12, 14...0x1f => appendOut(out, allocator, "\\u{x:0>4}", .{byte}),
        else => out.append(allocator, byte) catch {},
    };
}

const DiagItem = struct {
    file: []const u8 = "main.krn",
    code: []const u8,
    message: []const u8,
    note: ?[]const u8 = null,
    line: usize,
    column: usize,
    end_column: usize,
};

fn emitDiagJsonList(allocator: std.mem.Allocator, items: []const DiagItem) void {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(allocator);
    out.append(allocator, '[') catch {};
    for (items, 0..) |item, idx| {
        if (idx > 0) out.append(allocator, ',') catch {};
        out.appendSlice(allocator, "{\"file\":\"") catch {};
        appendJsonEscaped(&out, allocator, item.file);
        out.appendSlice(allocator, "\",\"code\":\"") catch {};
        appendJsonEscaped(&out, allocator, item.code);
        out.appendSlice(allocator, "\",\"severity\":\"error\",\"message\":\"") catch {};
        appendJsonEscaped(&out, allocator, item.message);
        out.appendSlice(allocator, "\",\"note\":") catch {};
        if (item.note) |n| {
            out.append(allocator, '"') catch {};
            appendJsonEscaped(&out, allocator, n);
            out.append(allocator, '"') catch {};
        } else {
            out.appendSlice(allocator, "null") catch {};
        }
        appendOut(&out, allocator, ",\"line\":{d},\"column\":{d},\"endColumn\":{d}}}", .{
            @max(item.line, 1),
            @max(item.column, 1),
            @max(item.end_column, @max(item.column, 1) + 1),
        });
    }
    out.append(allocator, ']') catch {};
    writeDiagJson(out.items);
}

fn lineAt(source: []const u8, target: usize) ?[]const u8 {
    if (target == 0) return null;
    var cur: usize = 1;
    var start: usize = 0;
    while (start <= source.len) {
        const end = std.mem.indexOfScalarPos(u8, source, start, '\n') orelse source.len;
        if (cur == target) return std.mem.trimEnd(u8, source[start..end], "\r");
        if (end >= source.len) break;
        start = end + 1;
        cur += 1;
    }
    return null;
}

fn appendFormattedDiagnostic(out: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, file_name: []const u8, source: []const u8, code: []const u8, message: []const u8, line: usize, col: usize, span_width: usize, note: ?[]const u8) void {
    const l = @max(line, 1);
    const c = @max(col, 1);
    appendOut(out, allocator, "{s}:{d}:{d}: error[{s}]: {s}\n", .{ file_name, l, c, code, message });
    if (lineAt(source, l)) |excerpt| {
        if (l > 1) {
            if (lineAt(source, l - 1)) |prev| appendOut(out, allocator, "  {d:>3} | {s}\n", .{ l - 1, prev });
        }
        appendOut(out, allocator, "> {d:>3} | {s}\n", .{ l, excerpt });
        const pad = @min(c -| 1, excerpt.len);
        const width = @max(@min(span_width, @max(excerpt.len -| pad, 1)), 1);
        out.appendSlice(allocator, "      | ") catch {};
        var i: usize = 0;
        while (i < pad) : (i += 1) out.append(allocator, ' ') catch {};
        out.append(allocator, '^') catch {};
        var w: usize = 1;
        while (w < width) : (w += 1) out.append(allocator, '~') catch {};
        out.append(allocator, '\n') catch {};
        if (lineAt(source, l + 1)) |next| {
            if (next.len > 0) appendOut(out, allocator, "  {d:>3} | {s}\n", .{ l + 1, next });
        }
    }
    if (note) |n| appendOut(out, allocator, "      = note: {s}\n", .{n});
}

fn reportSingleDiagnostic(allocator: std.mem.Allocator, file_name: []const u8, source: []const u8, code: []const u8, message: []const u8, line: usize, col: usize, span_width: usize, note: ?[]const u8) void {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(allocator);
    appendFormattedDiagnostic(&out, allocator, file_name, source, code, message, line, col, span_width, note);
    writeOutput(out.items);
    const l = @max(line, 1);
    const c = @max(col, 1);
    const single = [_]DiagItem{.{
        .file = file_name,
        .code = code,
        .message = message,
        .note = note,
        .line = l,
        .column = c,
        .end_column = c + @max(span_width, 1),
    }};
    emitDiagJsonList(allocator, &single);
}

fn friendlyLexError(err: anyerror) struct { msg: []const u8, note: []const u8 } {
    return switch (err) {
        error.InvalidIndentation => .{ .msg = "InvalidIndentation: dedent does not match any outer block indentation level", .note = "align this line with an enclosing block (e.g. 0, 4, or 8 spaces)" },
        error.TabIndentation => .{ .msg = "TabIndentation: tabs are not allowed for indentation", .note = "replace leading tabs with spaces (4 spaces per level recommended)" },
        error.UnterminatedString => .{ .msg = "UnterminatedString: string literal was not closed before end of line/file", .note = "add the closing quote (\" or ') or triple-quote (\"\"\")" },
        error.InvalidNumber => .{ .msg = "InvalidNumber: malformed numeric literal", .note = "check digits, decimal point, or underscore placement in the number" },
        error.MixedLanguageKeyword => .{ .msg = "MixedLanguageKeyword: keyword belongs to a different language profile", .note = "switch the Profile dropdown (English `en`, Kanglish `kn`, or Kannada Unicode `knu`) or add `# kirana: language=en|kn|knu`" },
        else => .{ .msg = @errorName(err), .note = "check characters or syntax near the highlighted column" },
    };
}

fn friendlyParseError(err: anyerror) struct { msg: []const u8, note: []const u8 } {
    return switch (err) {
        error.UnexpectedToken => .{ .msg = "UnexpectedToken: unexpected syntax token here", .note = "check for typos (e.g. 'public def'), missing ':' or parentheses, or wrong language profile" },
        error.ExpectedColon => .{ .msg = "ExpectedColon: expected ':' at the end of block header", .note = "add ':' after if/elif/else/while/for/def/class/try/with headers" },
        error.ExpectedIndent, error.MissingSuite => .{ .msg = "ExpectedIndent: expected an indented block after ':'", .note = "add at least one indented statement (or 'pass') below the ':' line" },
        error.MissingName => .{ .msg = "MissingName: expected an identifier (variable, function, or parameter name)", .note = "provide a valid name after def/class/parameter separator" },
        error.UnterminatedCall => .{ .msg = "UnterminatedCall: missing closing ')' in function call", .note = "add the matching ')' to close the argument list" },
        else => .{ .msg = @errorName(err), .note = "check syntax near the highlighted line or switch language profile" },
    };
}

fn friendlyRuntimeError(err: anyerror) struct { msg: []const u8, note: []const u8 } {
    return switch (err) {
        error.DivisionByZero => .{ .msg = "ZeroDivisionError (511): division by zero", .note = "check that the divisor is not 0 before dividing" },
        error.InvalidIndex => .{ .msg = "IndexError (521): index is outside collection bounds", .note = "check .length() / .gatra() before indexing" },
        error.MissingKey => .{ .msg = "KeyError (522): dictionary key not found", .note = "verify the key exists with .contains(key) before accessing it" },
        error.TypeGuardFailed => .{ .msg = "TypeError (401): value type does not match annotation or operation", .note = "pass a value matching the declared parameter/operation type" },
        error.IntegerOutOfRange => .{ .msg = "OverflowError (512): integer exceeded 48-bit signed range", .note = "KiranaLang integers range from -140737488355328 to 140737488355327" },
        error.CallStackOverflow => .{ .msg = "CallStackOverflowError (553): maximum recursion depth exceeded", .note = "verify recursive functions have a reachable base case" },
        else => .{ .msg = @errorName(err), .note = "inspect the traceback below for the failing call chain" },
    };
}

fn friendlyCompileError(err: anyerror) struct { msg: []const u8, note: []const u8 } {
    return switch (err) {
        error.ArgumentCountMismatch => .{ .msg = "ArgumentCountMismatch: wrong number of arguments passed to function or method", .note = "check the function/method parameter list and pass the required arguments" },
        error.UnknownMethod => .{ .msg = "UnknownMethod: method does not exist on this class or object", .note = "verify the method name and make sure it is declared with 'public def'" },
        error.InvalidName => .{ .msg = "InvalidName: undefined variable, function, or class name", .note = "check spelling or define the variable before using it" },
        error.PrivateAccess => .{ .msg = "PrivateAccess: cannot call a private method from outside its class", .note = "change 'private' to 'public' ('saarva' / 'ಸಾರ್ವ') if external callers need it" },
        error.BreakOutsideLoop => .{ .msg = "BreakOutsideLoop: 'break' used outside a loop", .note = "place 'break' inside a while or for loop" },
        error.ContinueOutsideLoop => .{ .msg = "ContinueOutsideLoop: 'continue' used outside a loop", .note = "place 'continue' inside a while or for loop" },
        error.UnexpectedKeywordArgument => .{ .msg = "UnexpectedKeywordArgument: function does not accept keyword arguments", .note = "pass positional arguments or add **kwargs to the function signature" },
        else => .{ .msg = @errorName(err), .note = "check variable names, method signatures, or type annotations" },
    };
}

fn executePipeline(ptr: [*]const u8, len: usize, profile_id: u32, execute_vm: bool) i32 {
    wasm_output_len = 0;
    wasm_diag_len = 0;
    writeDiagJson("[]");
    var fba = std.heap.FixedBufferAllocator.init(wasm_arena_buffer[0..]);
    const allocator = fba.allocator();
    const source = ptr[0..len];
    const selected: config.SourceLanguage = switch (profile_id) {
        1 => .kn,
        2 => .knu,
        else => .en,
    };
    const lang: config.SourceLanguage = (config.languageFromHeader(source) catch {
        reportSingleDiagnostic(allocator, "main.krn", source, "KIRANA-HEADER-001", "Invalid language header", 1, 1, 1, "use `# kirana: language=en`, `# kirana: language=kn`, or `# kirana: language=knu`");
        return -1;
    }) orelse selected;
    var lexer = Lexer.initWithLanguage(allocator, source, lang) catch {
        writeOutput("error[KIRANA-LEX-000]: Lexer initialization failed\n");
        return -2;
    };
    defer lexer.deinit();
    const tokens = lexer.tokenize() catch |err| {
        const info = friendlyLexError(err);
        reportSingleDiagnostic(allocator, "main.krn", source, "KIRANA-LEX-001", info.msg, lexer.error_line, lexer.error_column, 1, info.note);
        return -3;
    };
    var parser = Parser.initWithLanguage(allocator, tokens, lang);
    var module = parser.parseRecovering() catch |err| {
        const tok = tokens[@min(parser.index, tokens.len - 1)];
        const info = friendlyParseError(err);
        reportSingleDiagnostic(allocator, "main.krn", source, "KIRANA-PARSE-001", info.msg, tok.line, tok.column, @max(tok.lexeme.len, 1), info.note);
        return -4;
    };
    defer module.deinit();
    if (module.diagnostics.items.len != 0) {
        var out: std.ArrayListUnmanaged(u8) = .empty;
        defer out.deinit(allocator);
        var json_items: std.ArrayListUnmanaged(DiagItem) = .empty;
        defer json_items.deinit(allocator);
        for (module.diagnostics.items) |d| {
            const tok = if (d.span.first < tokens.len) tokens[d.span.first] else tokens[tokens.len - 1];
            const width = @max(tok.lexeme.len, 1);
            const note = d.note orelse "check syntax near the highlighted token";
            appendFormattedDiagnostic(&out, allocator, "main.krn", source, "KIRANA-PARSE-002", d.message, tok.line, tok.column, width, note);
            json_items.append(allocator, .{
                .file = "main.krn",
                .code = "KIRANA-PARSE-002",
                .message = d.message,
                .note = note,
                .line = tok.line,
                .column = tok.column,
                .end_column = tok.column + width,
            }) catch {};
        }
        writeOutput(out.items);
        emitDiagJsonList(allocator, json_items.items);
        return -5;
    }
    var has_imports = false;
    for (module.statements.items) |st| {
        if (st.kind == .import) {
            has_imports = true;
            break;
        }
    }
    var linked: ?ast.Module = null;
    defer if (linked) |*v| v.deinit();
    if (has_imports) {
        const WasmCtx = struct { root_src: []const u8 };
        var ctx = WasmCtx{ .root_src = source };
        const WasmProvider = struct {
            fn read(raw: *anyopaque, a: std.mem.Allocator, target: []const u8) anyerror![]u8 {
                const c: *WasmCtx = @ptrCast(@alignCast(raw));
                if (std.mem.eql(u8, target, "main.krn") or std.mem.endsWith(u8, target, "/main.krn")) return a.dupe(u8, c.root_src);
                if (vfsLookup(target)) |vsrc| return a.dupe(u8, vsrc);
                if (embedded_stdlib.lookup(target)) |src| return a.dupe(u8, src);
                return error.FileNotFound;
            }
        };
        var loader = ModuleLoader.init(allocator, WasmProvider.read, @ptrCast(&ctx));
        defer loader.deinit();
        loader.root_language = lang;
        loader.addSearchPath("lib") catch {};
        const order = loader.load("main.krn") catch |err| {
            const line = if (loader.error_span.line > 0) loader.error_span.line else 1;
            const col = if (loader.error_column > 0) loader.error_column else 1;
            reportSingleDiagnostic(allocator, loader.error_path orelse "main.krn", source, "KIRANA-MODULE-001", @errorName(err), line, col, 1, "check import path (local playground files or kirana.math, kirana.json, kirana.buffers, kirana.inspect, kirana.collections, kirana.testing, kirana.time, kirana.tasks)");
            return -5;
        };
        defer allocator.free(order);
        var linker = Linker{ .allocator = allocator };
        defer linker.deinit();
        linked = linker.link(&loader, order) catch |err| {
            reportSingleDiagnostic(allocator, "main.krn", source, "KIRANA-MODULE-002", @errorName(err), 1, 1, 1, "check exported symbol name in imported module");
            return -5;
        };
    }
    const target_mod = if (linked) |*v| v else &module;
    var analyzer = Analyzer.init(allocator);
    defer analyzer.deinit();
    analyzer.analyzeModule(target_mod) catch |err| {
        const info = friendlyCompileError(err);
        const line_no = if (analyzer.last_span) |sp| sp.line else 1;
        const col_no = if (analyzer.last_span) |sp| sp.column else 1;
        const width = if (analyzer.last_span) |sp| @max(sp.end_offset -| sp.start_offset, 1) else 1;
        reportSingleDiagnostic(allocator, "main.krn", source, "KIRANA-SEMANTIC-001", info.msg, line_no, col_no, width, info.note);
        return -6;
    };
    var compiler = Compiler.initWithLanguage(allocator, lang);
    var chunk = compiler.lowerModule(target_mod) catch |err| {
        const info = friendlyCompileError(err);
        var msg_buf: [256]u8 = undefined;
        const msg = if (compiler.last_error_detail) |sym|
            std.fmt.bufPrint(&msg_buf, "{s}: '{s}'", .{ info.msg, sym }) catch info.msg
        else
            info.msg;
        const width = @max(compiler.last_location.end_offset -| compiler.last_location.start_offset, 1);
        reportSingleDiagnostic(allocator, "main.krn", source, "KIRANA-COMPILE-001", msg, compiler.last_location.line, compiler.last_location.column, width, info.note);
        return -6;
    };
    defer chunk.deinit();
    chunk.verify() catch |err| {
        reportSingleDiagnostic(allocator, "main.krn", source, "KIRANA-VERIFY-001", @errorName(err), 1, 1, 1, null);
        return -7;
    };
    if (!execute_vm) return 0;

    var vm = Vm.init(allocator) catch {
        writeOutput("error[KIRANA-VM-000]: VM initialization failed\n");
        return -8;
    };
    defer vm.deinit();
    var captured: std.ArrayListUnmanaged(u8) = .empty;
    defer captured.deinit(allocator);
    vm.output_buffer = &captured;
    const result = vm.runValue(&chunk) catch |err| {
        const Loc = @TypeOf(chunk.current_location);
        const loc: Loc = if (vm.fault_ip < chunk.source_map.items.len) chunk.source_map.items[vm.fault_ip] else .{ .start_offset = 0, .end_offset = 1, .line = 1, .column = 1 };
        const err_line = @max(loc.line, 1);
        const err_col = @max(loc.column, 1);
        const err_width = @max(loc.end_offset -| loc.start_offset, 1);
        var out: std.ArrayListUnmanaged(u8) = .empty;
        defer out.deinit(allocator);
        if (captured.items.len > 0) {
            out.appendSlice(allocator, captured.items) catch {};
            out.append(allocator, '\n') catch {};
        }
        const info = friendlyRuntimeError(err);
        appendFormattedDiagnostic(&out, allocator, "main.krn", source, "KIRANA-RUNTIME-001", info.msg, err_line, err_col, err_width, info.note);
        if (vm.trace_count > 0) {
            out.appendSlice(allocator, "Traceback (most recent call last):\n") catch {};
            var idx: usize = 0;
            while (idx < vm.trace_count) : (idx += 1) {
                const f = vm.trace[idx];
                const fl = if (f.instruction < chunk.source_map.items.len) chunk.source_map.items[f.instruction] else loc;
                appendOut(&out, allocator, "  File \"main.krn\", line {d}, in {s}\n", .{ @max(fl.line, 1), f.function });
                if (lineAt(source, @max(fl.line, 1))) |line_text| {
                    const trimmed = std.mem.trim(u8, line_text, " \t\r");
                    if (trimmed.len > 0) appendOut(&out, allocator, "    {s}\n", .{trimmed});
                }
            }
        }
        writeOutput(out.items);
        const single = [_]DiagItem{.{
            .file = "main.krn",
            .code = "KIRANA-RUNTIME-001",
            .message = info.msg,
            .note = info.note,
            .line = err_line,
            .column = err_col,
            .end_column = err_col + err_width,
        }};
        emitDiagJsonList(allocator, &single);
        return -9;
    };
    if (captured.items.len > 0) {
        writeOutput(captured.items);
    } else if (result.isInt()) {
        var buf: [64]u8 = undefined;
        writeOutput(std.fmt.bufPrint(&buf, "{d}\n", .{result.asInt()}) catch "");
    } else if (result.isBool()) {
        writeOutput(if (result.asBool()) "true\n" else "false\n");
    } else if (vm.stringSlice(result)) |s| {
        writeOutput(s);
    }
    return @intCast(chunk.code.items.len);
}

/// Fast live check (lex + parse + link + semantic + compile + verify) without running VM.
export fn kirana_check(ptr: [*]const u8, len: usize, profile_id: u32) i32 {
    return executePipeline(ptr, len, profile_id, false);
}

/// Tokenizes, parses, compiles, verifies, and EXECUTES KiranaLang source in-browser!
export fn kirana_run(ptr: [*]const u8, len: usize, profile_id: u32) i32 {
    return executePipeline(ptr, len, profile_id, true);
}
