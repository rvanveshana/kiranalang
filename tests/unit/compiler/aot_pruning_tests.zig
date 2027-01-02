const std = @import("std");
const config = @import("kirana_config");
const Lexer = @import("kirana_lexer").Lexer;
const Parser = @import("kirana_parser").Parser;
const aot_zig = @import("kirana_compiler").aot_zig;
const aot_stdlib_emit = @import("kirana_compiler").aot_stdlib_emit;

fn emitFromSource(allocator: std.mem.Allocator, src: []const u8, kind: aot_zig.BuildKind) !aot_zig.EmitResult {
    var scan = try Lexer.init(allocator, src);
    defer scan.deinit();
    scan.language = .en;
    const tokens = try scan.tokenize();
    var p = Parser.initWithLanguage(allocator, tokens, .en);
    var module = try p.parse();
    defer module.deinit();
    return aot_zig.emitZigWithRuntimes(allocator, &module, kind, null);
}

test "minimal print program prunes all optional AOT runtimes" {
    const alloc = std.testing.allocator;
    const res = try emitFromSource(alloc, "print(\"hello\")\n", .executable);
    defer alloc.free(res.source);

    try std.testing.expect(!res.used.uses_proc);
    try std.testing.expect(!res.used.uses_net_http);
    try std.testing.expect(!res.used.uses_task);
    try std.testing.expect(!res.used.uses_ffi);
    try std.testing.expect(!res.used.uses_file);
    try std.testing.expect(!res.used.uses_args);

    try std.testing.expect(std.mem.indexOf(u8, res.source, "kirana_aot_proc_rt.zig") == null);
    try std.testing.expect(std.mem.indexOf(u8, res.source, "kirana_aot_net_http_rt.zig") == null);
    try std.testing.expect(std.mem.indexOf(u8, res.source, "kirana_aot_task_rt.zig") == null);
    try std.testing.expect(std.mem.indexOf(u8, res.source, "kirana_aot_ffi_rt.zig") == null);
    try std.testing.expect(std.mem.indexOf(u8, res.source, "kirana_aot_file_rt.zig") == null);
    try std.testing.expect(std.mem.indexOf(u8, res.source, "initArgs(") == null);
    try std.testing.expect(std.mem.indexOf(u8, res.source, "deinitTasks(") == null);
    try std.testing.expect(std.mem.indexOf(u8, res.source, "deinitAll(") == null);
    try std.testing.expect(std.mem.indexOf(u8, res.source, "deinitNetHttp(") == null);
    try std.testing.expect(std.mem.indexOf(u8, res.source, "deinitFfi(") == null);
    try std.testing.expect(std.mem.indexOf(u8, res.source, "deinitFiles(") == null);
}

test "selective runtime imports include only used runtimes" {
    const alloc = std.testing.allocator;

    const file_res = try emitFromSource(alloc, "h = __kirana_file_open(\"a.txt\", \"r\")\n__kirana_file_close(h)\n", .executable);
    defer alloc.free(file_res.source);
    try std.testing.expect(file_res.used.uses_file);
    try std.testing.expect(!file_res.used.uses_proc);
    try std.testing.expect(!file_res.used.uses_net_http);
    try std.testing.expect(!file_res.used.uses_task);
    try std.testing.expect(!file_res.used.uses_ffi);
    try std.testing.expect(!file_res.used.uses_args);
    try std.testing.expect(std.mem.indexOf(u8, file_res.source, "file_rt.deinitFiles()") != null);

    const args_res = try emitFromSource(alloc, "a = __kirana_sys_argv()\nprint(a)\n", .executable);
    defer alloc.free(args_res.source);
    try std.testing.expect(args_res.used.uses_net_http);
    try std.testing.expect(args_res.used.uses_args);
    try std.testing.expect(!args_res.used.uses_proc);
    try std.testing.expect(!args_res.used.uses_ffi);
    try std.testing.expect(std.mem.indexOf(u8, args_res.source, "net_http_rt.initArgs(") != null);

    const ffi_res = try emitFromSource(alloc, "p = __kirana_ffi_ptr_null()\nprint(p)\n", .executable);
    defer alloc.free(ffi_res.source);
    try std.testing.expect(ffi_res.used.uses_ffi);
    try std.testing.expect(!ffi_res.used.uses_net_http);
    try std.testing.expect(!ffi_res.used.uses_args);
    try std.testing.expect(std.mem.indexOf(u8, ffi_res.source, "ffi_rt.deinitFfi()") != null);

    const shared_res = try emitFromSource(alloc, "def add(a: int, b: int) -> int:\n    return a + b\n", .shared);
    defer alloc.free(shared_res.source);
    try std.testing.expect(shared_res.used.uses_proc);
    try std.testing.expect(!shared_res.used.uses_net_http);
    try std.testing.expect(!shared_res.used.uses_task);
    try std.testing.expect(!shared_res.used.uses_ffi);
    try std.testing.expect(!shared_res.used.uses_file);
}

test "every config.HostBuiltin maps to a non-empty AOT intrinsic call" {
    const alloc = std.testing.allocator;
    for (config.host_builtins, 0..) |spec, idx| {
        const id: config.HostBuiltin = @fromBackingInt(@as(u8, @intCast(idx)));
        const emit = aot_stdlib_emit.hostIntrinsicSpec(id);
        try std.testing.expect(emit.z.len > 0);
        try std.testing.expect(std.mem.endsWith(u8, emit.z, "("));

        var src: std.ArrayListUnmanaged(u8) = .empty;
        defer src.deinit(alloc);
        try src.appendSlice(alloc, "x = ");
        try src.appendSlice(alloc, spec.name);
        try src.append(alloc, '(');
        for (0..spec.arguments) |ai| {
            if (ai > 0) try src.appendSlice(alloc, ", ");
            try src.append(alloc, '0');
        }
        try src.appendSlice(alloc, ")\n");

        const res = try emitFromSource(alloc, src.items, .executable);
        defer alloc.free(res.source);
        try std.testing.expect(std.mem.indexOf(u8, res.source, emit.z) != null);
    }
}

test "channels do not pull in FFI runtime in AOT builds" {
    const alloc = std.testing.allocator;
    const res = try emitFromSource(alloc, "ch = __kirana_channel(4)\n__kirana_send(ch, 1)\n__kirana_close_channel(ch)\n", .executable);
    defer alloc.free(res.source);
    try std.testing.expect(res.used.uses_task);
    try std.testing.expect(!res.used.uses_ffi);
}
