//! WebAssembly browser playground entry point for KiranaLang (`zig build wasm`).
//! Runs the FULL KiranaLang lexer, parser, compiler, verifier, and bytecode VM
//! 100% client-side in WebAssembly with rich diagnostics, tracebacks, and captured stdout!

const std = @import("std");
const config = @import("kirana_config");
const Lexer = @import("kirana_lexer").Lexer;
const Parser = @import("kirana_parser").Parser;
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

fn friendlyCompileError(err: anyerror) struct { msg: []const u8, note: []const u8 } {
    return switch (err) {
        error.ArgumentCountMismatch => .{ .msg = "ArgumentCountMismatch: wrong number of arguments passed to function or method", .note = "check the function/method parameter list and pass the required arguments" },
        error.UnknownMethod => .{ .msg = "UnknownMethod: method does not exist on this class or object", .note = "verify the method name and make sure it is declared cleanly (e.g. 'public def', not a typo like 'publich')" },
        error.InvalidName => .{ .msg = "InvalidName: undefined variable, function, or class name", .note = "check spelling or define the variable before using it" },
        error.PrivateAccess => .{ .msg = "PrivateAccess: cannot call a private method from outside its class", .note = "change 'private' to 'public' ('sarva' / 'ಸಾರ್ವ') if external callers need it" },
        error.BreakOutsideLoop => .{ .msg = "BreakOutsideLoop: 'break' used outside a loop", .note = "place 'break' inside a while or for loop" },
        error.ContinueOutsideLoop => .{ .msg = "ContinueOutsideLoop: 'continue' used outside a loop", .note = "place 'continue' inside a while or for loop" },
        error.UnexpectedKeywordArgument => .{ .msg = "UnexpectedKeywordArgument: function does not accept keyword arguments", .note = "pass positional arguments or add **kwargs to the function signature" },
        else => .{ .msg = @errorName(err), .note = "check variable names, method signatures, or type annotations" },
    };
}

/// Tokenizes, parses, compiles, verifies, and EXECUTES KiranaLang source in-browser!
/// Returns emitted bytecode instruction count (>= 0) on success, or negative error code.
/// Captured program output (or rich diagnostic + traceback) is available via kirana_output_ptr/len.
export fn kirana_run(ptr: [*]const u8, len: usize, english: u32) i32 {
    wasm_output_len = 0;
    var fba = std.heap.FixedBufferAllocator.init(wasm_arena_buffer[0..]);
    const allocator = fba.allocator();
    const source = ptr[0..len];
    const lang: config.SourceLanguage = if (english != 0) .en else (config.languageFromHeader(source) catch {
        formatDiagnostic(allocator, source, "KIRANA-HEADER-001", "Invalid language header", 1, 1, "use `# kirana: language=en` or `# kirana: language=kn`");
        return -1;
    }) orelse .kn;
    var lexer = Lexer.initWithLanguage(allocator, source, lang) catch {
        writeOutput("error[KIRANA-LEX-000]: Lexer initialization failed\n");
        return -2;
    };
    defer lexer.deinit();
    const tokens = lexer.tokenize() catch |err| {
        formatDiagnostic(allocator, source, "KIRANA-LEX-001", @errorName(err), lexer.error_line, lexer.error_column, "check quotes, indentation, or numeric literals near this line");
        return -3;
    };
    var parser = Parser.initWithLanguage(allocator, tokens, lang);
    var module = parser.parseRecovering() catch |err| {
        const tok = tokens[@min(parser.index, tokens.len - 1)];
        formatDiagnostic(allocator, source, "KIRANA-PARSE-001", @errorName(err), tok.line, tok.column, "check syntax or switch the language profile (Kannada/Kanglish vs English)");
        return -4;
    };
    defer module.deinit();
    if (module.diagnostics.items.len != 0) {
        const d = module.diagnostics.items[0];
        const tok = if (d.span.first < tokens.len) tokens[d.span.first] else tokens[tokens.len - 1];
        formatDiagnostic(allocator, source, "KIRANA-PARSE-002", d.message, tok.line, tok.column, "fix the syntax near the highlighted token");
        return -5;
    }
    var compiler = Compiler.initWithLanguage(allocator, lang);
    var chunk = compiler.lowerModule(&module) catch |err| {
        const info = friendlyCompileError(err);
        formatDiagnostic(allocator, source, "KIRANA-COMPILE-001", info.msg, compiler.last_location.line, compiler.last_location.column, info.note);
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
        appendOut(&out, allocator, "main.krn:{d}:{d}: error[KIRANA-RUNTIME-001]: {s}\n", .{ err_line, err_col, @errorName(err) });
        if (lineAt(source, err_line)) |excerpt| {
            appendOut(&out, allocator, "> {d:>3} | {s}\n", .{ err_line, excerpt });
        }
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
