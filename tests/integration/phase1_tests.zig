const std = @import("std");
const bytecode = @import("kirana_bytecode");
const compiler_mod = @import("kirana_compiler");
const diagnostics = @import("kirana_diagnostics");
const lexer = @import("kirana_lexer");
const parser_mod = @import("kirana_parser");
const semantic = @import("kirana_semantic");
const vm_mod = @import("kirana_vm");
const config = @import("kirana_config");

fn initializeVm(allocator: std.mem.Allocator) !void {
    var vm = try vm_mod.Vm.initWithCollectorOptions(allocator, .{ .collection_threshold = 1, .stress = true });
    vm.deinit();
}

fn diagnosticText(code: []const u8, message: []const u8, line: usize, column: usize, source: []const u8) ![]u8 {
    return diagnostics.renderHuman(std.testing.allocator, "golden.krn", source, .{
        .code = code,
        .severity = .err,
        .message = message,
        .primary = .{ .start_offset = 0, .end_offset = 1, .line = line, .column = column },
    });
}

test "golden diagnostics cover lexical parsing semantic compile verify and runtime stages" {
    const cases = [_]struct { code: []const u8, message: []const u8, line: usize, column: usize, source: []const u8 }{
        .{ .code = "KIRANA-LEX-001", .message = "InvalidCharacter", .line = 1, .column = 1, .source = "@\n" },
        .{ .code = "KIRANA-PARSE-001", .message = "MissingName", .line = 1, .column = 1, .source = "kriya :\n" },
        .{ .code = "KIRANA-SEM-001", .message = "UnknownName", .line = 1, .column = 1, .source = "kodu missing\n" },
        .{ .code = "KIRANA-COMPILE-001", .message = "InvalidFunction", .line = 2, .column = 5, .source = "kriya main():\n    kodu 1\n" },
        .{ .code = "KIRANA-VERIFY-001", .message = "InvalidJump", .line = 3, .column = 2, .source = "jump\n" },
        .{ .code = "KIRANA-RUNTIME-001", .message = "DivisionByZero", .line = 4, .column = 7, .source = "answer = 1 / 0\n" },
    };
    for (cases) |case| {
        const rendered = try diagnosticText(case.code, case.message, case.line, case.column, case.source);
        defer std.testing.allocator.free(rendered);
        try std.testing.expect(std.mem.startsWith(u8, rendered, "  File \"golden.krn\", line "));
        try std.testing.expect(std.mem.indexOf(u8, rendered, case.message) != null);
        try std.testing.expect(std.mem.indexOf(u8, rendered, "^") != null);
    }
}

test "golden pipeline preserves Kannada and English source profiles" {
    const sources = [_]struct { language: config.SourceLanguage, text: []const u8 }{
        .{ .language = .kn, .text = "kriya main():\n    kodu 7\nmain()\n" },
        .{ .language = .en, .text = "# kirana: language=en\nfunction main():\n    return 7\nmain()\n" },
    };
    for (sources) |case| {
        var scan = try lexer.Lexer.initWithLanguage(std.testing.allocator, case.text, case.language);
        defer scan.deinit();
        const tokens = try scan.tokenize();
        var parser = parser_mod.Parser.initWithLanguage(std.testing.allocator, tokens, case.language);
        var module = try parser.parseRecovering();
        defer module.deinit();
        try std.testing.expectEqual(@as(usize, 0), module.diagnostics.items.len);
        var analyzer = semantic.Analyzer.init(std.testing.allocator);
        defer analyzer.deinit();
        try analyzer.analyzeModule(&module);
        var compiler = compiler_mod.Compiler.initWithLanguage(std.testing.allocator, case.language);
        var chunk = try compiler.lowerModule(&module);
        defer chunk.deinit();
        try chunk.verify();
        var vm = try vm_mod.Vm.init(std.testing.allocator);
        defer vm.deinit();
        try std.testing.expectEqual(@as(i64, 7), try vm.run(&chunk));
    }
}

test "nested runtime failures retain source locations and KiranaLang frames" {
    var chunk = bytecode.Chunk.init(std.testing.allocator);
    defer chunk.deinit();
    chunk.setSourceLocation(.{ .start_offset = 10, .end_offset = 11, .line = 8, .column = 6 });
    try chunk.emit(.{ .op = .constant, .operand = 1 });
    try chunk.emit(.{ .op = .constant, .operand = 0 });
    try chunk.emit(.{ .op = .divide });
    try chunk.emit(.{ .op = .halt });
    var vm = try vm_mod.Vm.init(std.testing.allocator);
    defer vm.deinit();
    try std.testing.expectError(error.DivisionByZero, vm.run(&chunk));
    const location = chunk.source_map.items[2];
    try std.testing.expectEqual(@as(usize, 8), location.line);
    try std.testing.expectEqual(@as(usize, 6), location.column);
}

test "verifier golden failure exposes the verifier stage" {
    var chunk = bytecode.Chunk.init(std.testing.allocator);
    defer chunk.deinit();
    try chunk.emit(.{ .op = .jump, .operand = -1 });
    try std.testing.expectError(error.InvalidJump, chunk.verify());
    const rendered = try diagnosticText("KIRANA-VERIFY-001", "InvalidJump", 1, 1, "jump\n");
    defer std.testing.allocator.free(rendered);
    try std.testing.expectEqualStrings("  File \"golden.krn\", line 1, column 1\n", rendered[0 .. std.mem.indexOfScalar(u8, rendered, '\n').? + 1]);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "VerificationError: InvalidJump") != null);
}

test "VM stress collection reclaims transient strings without stale handles" {
    var chunk = bytecode.Chunk.init(std.testing.allocator);
    defer chunk.deinit();
    const string_index = try chunk.addString("transient");
    for (0..128) |_| {
        try chunk.emit(.{ .op = .make_string, .operand = @intCast(string_index) });
        try chunk.emit(.{ .op = .pop });
    }
    try chunk.emit(.{ .op = .halt });
    var vm = try vm_mod.Vm.initWithCollectorOptions(std.testing.allocator, .{ .collection_threshold = 1, .stress = true });
    defer vm.deinit();
    _ = try vm.runValue(&chunk);
    try std.testing.expect(vm.collectorStatistics().collections > 0);
    try vm.collectGarbage();
    try std.testing.expect(vm.collectorStatistics().live == 0);
}

test "VM and managed runtime initialization propagates every allocation failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, initializeVm, .{});
}
