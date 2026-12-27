//! WebAssembly browser playground entry point for KiranaLang (`zig build wasm`).
//! Runs the FULL KiranaLang lexer, parser, compiler, verifier, and bytecode VM
//! 100% client-side in WebAssembly with rich diagnostics, tracebacks, and captured stdout!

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
var wasm_arena_buffer: [8 * 1024 * 1024]u8 = undefined;

export fn kirana_wasm_buffer() [*]u8 {
    return &wasm_input_buffer;
}

export fn kirana_output_ptr() [*]const u8 {
    return &wasm_output_buffer;
}

export fn kirana_output_len() usize {
    return wasm_output_len;
}

fn writeOutput(msg: []const u8) void {
    const n = @min(msg.len, wasm_output_buffer.len);
    @memcpy(wasm_output_buffer[0..n], msg[0..n]);
    wasm_output_len = n;
}

fn appendOut(out: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, comptime fmt: []const u8, args: anytype) void {
    const s = std.fmt.allocPrint(allocator, fmt, args) catch return;
    defer allocator.free(s);
    out.appendSlice(allocator, s) catch {};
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

fn formatDiagnostic(allocator: std.mem.Allocator, source: []const u8, code: []const u8, message: []const u8, line: usize, col: usize, note: ?[]const u8) void {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(allocator);
    const l = @max(line, 1);
    const c = @max(col, 1);
    appendOut(&out, allocator, "main.krn:{d}:{d}: error[{s}]: {s}\n", .{ l, c, code, message });
    if (lineAt(source, l)) |excerpt| {
        if (l > 1) {
            if (lineAt(source, l - 1)) |prev| appendOut(&out, allocator, "  {d:>3} | {s}\n", .{ l - 1, prev });
        }
        appendOut(&out, allocator, "> {d:>3} | {s}\n", .{ l, excerpt });
        const pad = @min(c -| 1, excerpt.len);
        out.appendSlice(allocator, "      | ") catch {};
        var i: usize = 0;
        while (i < pad) : (i += 1) out.append(allocator, ' ') catch {};
        out.appendSlice(allocator, "^\n") catch {};
    }
    if (note) |n| appendOut(&out, allocator, "      = note: {s}\n", .{n});
    writeOutput(out.items);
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
        error.MissingSuite => .{ .msg = "MissingSuite: expected an indented block after ':'", .note = "add at least one indented statement (or 'pass') below the ':' line" },
        error.MissingName => .{ .msg = "MissingName: expected an identifier (variable, function, or parameter name)", .note = "provide a valid name after def/class/parameter separator" },
        error.UnterminatedCall => .{ .msg = "UnterminatedCall: missing closing ')' in function call", .note = "add the matching ')' to close the argument list" },
        else => .{ .msg = @errorName(err), .note = "check syntax near the highlighted line or switch language profile" },
    };
}

fn friendlyRuntimeError(err: anyerror) struct { msg: []const u8, note: []const u8 } {
    return switch (err) {
        error.DivisionByZero => .{ .msg = "ZeroDivisionError (511): division by zero", .note = "check that the divisor is not 0 before dividing" },
        error.InvalidIndex => .{ .msg = "IndexError (521): index is outside collection bounds", .note = "check .length() / .gatra() before indexing" },
        error.MissingKey => .{ .msg = "KeyError (522): dictionary key not found", .note = "verify the key exists in the dictionary before accessing it" },
        error.TypeGuardFailed => .{ .msg = "TypeError (401): value type does not match annotation or operation", .note = "pass a value matching the declared parameter/operation type" },
        error.IntegerOutOfRange => .{ .msg = "OverflowError (512): integer exceeded 48-bit signed range", .note = "KiranaLang integers range from -140737488355328 to 140737488355327" },
        error.CallStackOverflow => .{ .msg = "CallStackOverflowError (553): maximum recursion depth exceeded", .note = "verify recursive functions have a reachable base case" },
        else => .{ .msg = @errorName(err), .note = "inspect the traceback below for the failing call chain" },
    };
}

fn friendlyCompileError(err: anyerror) struct { msg: []const u8, note: []const u8 } {
    return switch (err) {
        error.ArgumentCountMismatch => .{ .msg = "ArgumentCountMismatch: wrong number of arguments passed to function or method", .note = "check the function/method parameter list and pass the required arguments" },
        error.UnknownMethod => .{ .msg = "UnknownMethod: method does not exist on this class or object", .note = "verify the method name and make sure it is declared cleanly (e.g. 'public def', not a typo like 'publich')" },
        error.InvalidName => .{ .msg = "InvalidName: undefined variable, function, or class name", .note = "check spelling or define the variable before using it" },
        error.PrivateAccess => .{ .msg = "PrivateAccess: cannot call a private method from outside its class", .note = "change 'private' to 'public' ('saarva' / 'ಸಾರ್ವ') if external callers need it" },
        error.BreakOutsideLoop => .{ .msg = "BreakOutsideLoop: 'break' used outside a loop", .note = "place 'break' inside a while or for loop" },
        error.ContinueOutsideLoop => .{ .msg = "ContinueOutsideLoop: 'continue' used outside a loop", .note = "place 'continue' inside a while or for loop" },
        error.UnexpectedKeywordArgument => .{ .msg = "UnexpectedKeywordArgument: function does not accept keyword arguments", .note = "pass positional arguments or add **kwargs to the function signature" },
        else => .{ .msg = @errorName(err), .note = "check variable names, method signatures, or type annotations" },
    };
}

/// Tokenizes, parses, compiles, verifies, and EXECUTES KiranaLang source in-browser!
/// Returns emitted bytecode instruction count (>= 0) on success, or negative error code.
/// Captured program output (or rich diagnostic + traceback) is available via kirana_output_ptr/len.
export fn kirana_run(ptr: [*]const u8, len: usize, profile_id: u32) i32 {
    wasm_output_len = 0;
    var fba = std.heap.FixedBufferAllocator.init(wasm_arena_buffer[0..]);
    const allocator = fba.allocator();
    const source = ptr[0..len];
    const selected: config.SourceLanguage = switch (profile_id) {
        1 => .kn,
        2 => .knu,
        else => .en,
    };
    const lang: config.SourceLanguage = (config.languageFromHeader(source) catch {
        formatDiagnostic(allocator, source, "KIRANA-HEADER-001", "Invalid language header", 1, 1, "use `# kirana: language=en`, `# kirana: language=kn`, or `# kirana: language=knu`");
        return -1;
    }) orelse selected;
    var lexer = Lexer.initWithLanguage(allocator, source, lang) catch {
        writeOutput("error[KIRANA-LEX-000]: Lexer initialization failed\n");
        return -2;
    };
    defer lexer.deinit();
    const tokens = lexer.tokenize() catch |err| {
        const info = friendlyLexError(err);
        formatDiagnostic(allocator, source, "KIRANA-LEX-001", info.msg, lexer.error_line, lexer.error_column, info.note);
        return -3;
    };
    var parser = Parser.initWithLanguage(allocator, tokens, lang);
    var module = parser.parseRecovering() catch |err| {
        const tok = tokens[@min(parser.index, tokens.len - 1)];
        const info = friendlyParseError(err);
        formatDiagnostic(allocator, source, "KIRANA-PARSE-001", info.msg, tok.line, tok.column, info.note);
        return -4;
    };
    defer module.deinit();
    if (module.diagnostics.items.len != 0) {
        const d = module.diagnostics.items[0];
        const tok = if (d.span.first < tokens.len) tokens[d.span.first] else tokens[tokens.len - 1];
        formatDiagnostic(allocator, source, "KIRANA-PARSE-002", d.message, tok.line, tok.column, "fix the syntax near the highlighted token");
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
                if (std.mem.endsWith(u8, target, "main.krn")) return a.dupe(u8, c.root_src);
                if (embedded_stdlib.lookup(target)) |src| return a.dupe(u8, src);
                return error.FileNotFound;
            }
        };
        var loader = ModuleLoader.init(allocator, WasmProvider.read, @ptrCast(&ctx));
        defer loader.deinit();
        loader.root_language = lang;
        loader.addSearchPath("lib") catch {};
        const order = loader.load("main.krn") catch |err| {
            formatDiagnostic(allocator, source, "KIRANA-MODULE-001", @errorName(err), 1, 1, "check import name (kirana.math, kirana.json, kirana.buffers, kirana.inspect, kirana.collections, kirana.testing)");
            return -5;
        };
        defer allocator.free(order);
        var linker = Linker{ .allocator = allocator };
        defer linker.deinit();
        linked = linker.link(&loader, order) catch |err| {
            formatDiagnostic(allocator, source, "KIRANA-MODULE-002", @errorName(err), 1, 1, "check exported symbol name in imported module");
            return -5;
        };
    }
    const target_mod = if (linked) |*v| v else &module;
    var analyzer = Analyzer.init(allocator);
    defer analyzer.deinit();
    analyzer.analyzeModule(target_mod) catch |err| {
        const info = friendlyCompileError(err);
        const line_no = if (analyzer.last_span) |sp| sp.line else 1;
        formatDiagnostic(allocator, source, "KIRANA-SEMANTIC-001", info.msg, line_no, 1, info.note);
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
        formatDiagnostic(allocator, source, "KIRANA-COMPILE-001", msg, compiler.last_location.line, compiler.last_location.column, info.note);
        return -6;
    };
    defer chunk.deinit();
    chunk.verify() catch |err| {
        formatDiagnostic(allocator, source, "KIRANA-VERIFY-001", @errorName(err), 1, 1, null);
        return -7;
    };
    var vm = Vm.init(allocator) catch {
        writeOutput("error[KIRANA-VM-000]: VM initialization failed\n");
        return -8;
    };
    defer vm.deinit();
    var captured: std.ArrayListUnmanaged(u8) = .empty;
    defer captured.deinit(allocator);
    vm.output_buffer = &captured;
    const result = vm.runValue(&chunk) catch |err| {
        const err_line: usize = if (vm.fault_ip < chunk.source_map.items.len) @max(chunk.source_map.items[vm.fault_ip].line, 1) else 1;
        const err_col: usize = if (vm.fault_ip < chunk.source_map.items.len) @max(chunk.source_map.items[vm.fault_ip].column, 1) else 1;
        var out: std.ArrayListUnmanaged(u8) = .empty;
        defer out.deinit(allocator);
        if (captured.items.len > 0) {
            out.appendSlice(allocator, captured.items) catch {};
            out.append(allocator, '\n') catch {};
        }
        const info = friendlyRuntimeError(err);
        appendOut(&out, allocator, "main.krn:{d}:{d}: error[KIRANA-RUNTIME-001]: {s}\n", .{ err_line, err_col, info.msg });
        if (lineAt(source, err_line)) |excerpt| {
            appendOut(&out, allocator, "> {d:>3} | {s}\n", .{ err_line, excerpt });
        }
        appendOut(&out, allocator, "      = note: {s}\n", .{info.note});
        if (vm.trace_count > 0) {
            out.appendSlice(allocator, "Traceback (most recent call last):\n") catch {};
            var idx: usize = 0;
            while (idx < vm.trace_count) : (idx += 1) {
                const f = vm.trace[idx];
                const fl_line: usize = if (f.instruction < chunk.source_map.items.len) chunk.source_map.items[f.instruction].line else 0;
                appendOut(&out, allocator, "  File \"main.krn\", line {d}, in {s}\n", .{ fl_line, f.function });
            }
        }
        writeOutput(out.items);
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
