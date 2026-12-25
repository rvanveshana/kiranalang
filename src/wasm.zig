//! WebAssembly browser playground entry point for KiranaLang (`zig build wasm`).
//! Compiles KiranaLang source (Kannada Unicode, Kanglish, or English) to bytecode
//! and verifies it in-browser with zero server dependencies.

const std = @import("std");
const config = @import("ravi_config");
const Lexer = @import("ravi_lexer").Lexer;
const Parser = @import("ravi_parser").Parser;
const Compiler = @import("ravi_compiler").Compiler;

var wasm_arena_buffer: [2 * 1024 * 1024]u8 = undefined;

export fn kirana_wasm_buffer() [*]u8 {
    return &wasm_arena_buffer;
}

/// Tokenizes, parses, compiles, and verifies KiranaLang source in-browser.
/// Returns the number of emitted bytecode instructions (>= 0) on success,
/// or a negative error code on failure.
export fn kirana_check(ptr: [*]const u8, len: usize, english: u32) i32 {
    var fba = std.heap.FixedBufferAllocator.init(wasm_arena_buffer[0..]);
    const allocator = fba.allocator();
    const source = ptr[0..len];
    const lang: config.SourceLanguage = if (english != 0) .en else (config.languageFromHeader(source) catch return -1) orelse .kn;
    var lexer = Lexer.initWithLanguage(allocator, source, lang) catch return -2;
    defer lexer.deinit();
    const tokens = lexer.tokenize() catch return -3;
    var parser = Parser.initWithLanguage(allocator, tokens, lang);
    var module = parser.parseRecovering() catch return -4;
    defer module.deinit();
    if (module.diagnostics.items.len != 0) return -5;
    var compiler = Compiler.initWithLanguage(allocator, lang);
    var chunk = compiler.lowerModule(&module) catch return -6;
    defer chunk.deinit();
    chunk.verify() catch return -7;
    return @intCast(chunk.code.items.len);
}
