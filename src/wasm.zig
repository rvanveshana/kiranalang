//! WebAssembly browser playground entry point for KiranaLang (`zig build wasm`).
//! Runs the FULL KiranaLang lexer, parser, compiler, verifier, and bytecode VM
//! 100% client-side in WebAssembly with captured stdout output!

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

/// Tokenizes, parses, compiles, verifies, and EXECUTES KiranaLang source in-browser!
/// Returns emitted bytecode instruction count (>= 0) on success, or negative error code.
/// Captured program output (or error message) is available via kirana_output_ptr/len.
export fn kirana_run(ptr: [*]const u8, len: usize, english: u32) i32 {
    wasm_output_len = 0;
    var fba = std.heap.FixedBufferAllocator.init(wasm_arena_buffer[0..]);
    const allocator = fba.allocator();
    const source = ptr[0..len];
    const lang: config.SourceLanguage = if (english != 0) .en else (config.languageFromHeader(source) catch {
        writeOutput("Error: Invalid language header (use `# kirana: language=en` or `kn`)");
        return -1;
    }) orelse .kn;
    var lexer = Lexer.initWithLanguage(allocator, source, lang) catch {
        writeOutput("Error: Lexer init failed");
        return -2;
    };
    defer lexer.deinit();
    const tokens = lexer.tokenize() catch |err| {
        var buf: [160]u8 = undefined;
        writeOutput(std.fmt.bufPrint(&buf, "LexError at line {d}:{d}: {s}", .{ lexer.error_line, lexer.error_column, @errorName(err) }) catch "LexError");
        return -3;
    };
    var parser = Parser.initWithLanguage(allocator, tokens, lang);
    var module = parser.parseRecovering() catch |err| {
        var buf: [160]u8 = undefined;
        writeOutput(std.fmt.bufPrint(&buf, "ParseError: {s}", .{@errorName(err)}) catch "ParseError");
        return -4;
    };
    defer module.deinit();
    if (module.diagnostics.items.len != 0) {
        var buf: [200]u8 = undefined;
        const d = module.diagnostics.items[0];
        writeOutput(std.fmt.bufPrint(&buf, "SyntaxError at line {d}: {s}", .{ d.span.line, d.message }) catch "SyntaxError");
        return -5;
    }
    var compiler = Compiler.initWithLanguage(allocator, lang);
    var chunk = compiler.lowerModule(&module) catch |err| {
        var buf: [160]u8 = undefined;
        writeOutput(std.fmt.bufPrint(&buf, "CompileError at line {d}: {s}", .{ compiler.last_location.line, @errorName(err) }) catch "CompileError");
        return -6;
    };
    defer chunk.deinit();
    chunk.verify() catch |err| {
        var buf: [160]u8 = undefined;
        writeOutput(std.fmt.bufPrint(&buf, "VerifyError: {s}", .{@errorName(err)}) catch "VerifyError");
        return -7;
    };
    var vm = Vm.init(allocator) catch {
        writeOutput("Error: VM init failed");
        return -8;
    };
    defer vm.deinit();
    var captured: std.ArrayListUnmanaged(u8) = .empty;
    defer captured.deinit(allocator);
    vm.output_buffer = &captured;
    const result = vm.runValue(&chunk) catch |err| {
        var buf: [160]u8 = undefined;
        writeOutput(std.fmt.bufPrint(&buf, "RuntimeError: {s}", .{@errorName(err)}) catch "RuntimeError");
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
