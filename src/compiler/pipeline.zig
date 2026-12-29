const std = @import("std");
const ast = @import("kirana_ast");
const bytecode = @import("kirana_bytecode");
const config = @import("kirana_config");
const Lexer = @import("kirana_lexer").Lexer;
const Parser = @import("kirana_parser").Parser;
const Analyzer = @import("kirana_semantic").Analyzer;
const Compiler = @import("kirana_compiler").Compiler;
const Optimizer = @import("kirana_optimizer").Optimizer;

/// One executable pipeline shared by the CLI and integration tests.
pub const Pipeline = struct {
    pub const Timings = struct { analysis: i96 = 0, lowering: i96 = 0, optimization: i96 = 0, verification: i96 = 0 };
    pub const Warning = @import("kirana_semantic").Warning;
    allocator: std.mem.Allocator,
    profile_io: ?std.Io = null,
    capture_warnings: bool = false,
    timings: Timings = .{},
    last_location: bytecode.SourceLocation = .{ .start_offset = 0, .end_offset = 0, .line = 1, .column = 1 },
    last_message_buf: [256]u8 = undefined,
    last_message_len: usize = 0,
    last_note_buf: [256]u8 = undefined,
    last_note_len: usize = 0,
    warnings: std.ArrayListUnmanaged(Warning) = .empty,
    owned_strings: std.ArrayListUnmanaged([]u8) = .empty,

    pub fn deinit(self: *Pipeline) void {
        self.warnings.deinit(self.allocator);
        for (self.owned_strings.items) |s| self.allocator.free(s);
        self.owned_strings.deinit(self.allocator);
    }

    pub fn lastMessage(self: *const Pipeline) ?[]const u8 {
        return if (self.last_message_len > 0) self.last_message_buf[0..self.last_message_len] else null;
    }

    pub fn lastNote(self: *const Pipeline) ?[]const u8 {
        return if (self.last_note_len > 0) self.last_note_buf[0..self.last_note_len] else null;
    }

    fn setLastMessage(self: *Pipeline, text: []const u8) void {
        const n = @min(text.len, self.last_message_buf.len);
        @memcpy(self.last_message_buf[0..n], text[0..n]);
        self.last_message_len = n;
    }

    fn setLastNote(self: *Pipeline, text: []const u8) void {
        const n = @min(text.len, self.last_note_buf.len);
        @memcpy(self.last_note_buf[0..n], text[0..n]);
        self.last_note_len = n;
    }

    fn copyString(self: *Pipeline, text: []const u8) ?[]const u8 {
        const dup = self.allocator.dupe(u8, text) catch return null;
        self.owned_strings.append(self.allocator, dup) catch {
            self.allocator.free(dup);
            return null;
        };
        return dup;
    }

    pub fn compile(self: *Pipeline, module: *const ast.Module) !bytecode.Chunk {
        self.last_message_len = 0;
        self.last_note_len = 0;
        var started = self.now();
        var analyzer = Analyzer.init(self.allocator);
        defer analyzer.deinit();
        analyzer.analyzeModule(module) catch |err| {
            if (analyzer.last_span) |span| self.last_location = .{ .source_id = span.source_id, .start_offset = span.start_offset, .end_offset = span.end_offset, .line = span.line, .column = span.column };
            if (analyzer.last_message) |msg| self.setLastMessage(msg);
            if (analyzer.last_note) |note| self.setLastNote(note);
            return err;
        };
        if (self.capture_warnings) {
            for (analyzer.warnings.items) |w| {
                const msg = self.copyString(w.message) orelse continue;
                const note = if (w.note) |n| self.copyString(n) else null;
                self.warnings.append(self.allocator, .{ .code = w.code, .message = msg, .note = note, .span = w.span }) catch {};
            }
        }
        self.timings.analysis += self.now() - started;
        started = self.now();
        var compiler = Compiler.initWithLanguage(self.allocator, module.language);
        var chunk = compiler.lowerModule(module) catch |err| {
            self.last_location = compiler.last_location;
            if (compiler.last_error_detail) |detail| {
                const formatted = switch (err) {
                    error.UnknownMethod => std.fmt.bufPrint(&self.last_message_buf, "AttributeError: object has no method '{s}'", .{detail}),
                    error.ArgumentCountMismatch => std.fmt.bufPrint(&self.last_message_buf, "TypeError: wrong number of arguments for '{s}()'", .{detail}),
                    error.PrivateAccess => std.fmt.bufPrint(&self.last_message_buf, "AttributeError: cannot access private method '{s}()' from outside its class", .{detail}),
                    else => std.fmt.bufPrint(&self.last_message_buf, "{s}: '{s}'", .{ @errorName(err), detail }),
                } catch "";
                self.last_message_len = formatted.len;
            }
            return err;
        };
        errdefer chunk.deinit();
        self.timings.lowering += self.now() - started;
        started = self.now();
        try chunk.verify();
        self.timings.verification += self.now() - started;
        started = self.now();
        _ = try Optimizer.optimize(&chunk);
        self.timings.optimization += self.now() - started;
        started = self.now();
        try chunk.verify();
        self.timings.verification += self.now() - started;
        return chunk;
    }

    fn now(self: *const Pipeline) i96 {
        return if (self.profile_io) |io| std.Io.Clock.now(.awake, io).nanoseconds else 0;
    }

    pub fn compileSource(self: *Pipeline, source: []const u8, language: config.SourceLanguage) !bytecode.Chunk {
        var lexer = try Lexer.initWithLanguage(self.allocator, source, language);
        defer lexer.deinit();
        const tokens = try lexer.tokenize();
        var parser = Parser.initWithLanguage(self.allocator, tokens, language);
        var module = try parser.parseRecovering();
        defer module.deinit();
        if (module.diagnostics.items.len != 0) return error.InvalidExpression;
        return self.compile(&module);
    }
};

test "shared pipeline rejects unresolved names" {
    var pipeline = Pipeline{ .allocator = std.testing.allocator };
    try std.testing.expectError(error.InvalidName, pipeline.compileSource("print(missing)\n", .en));
}

test "optimization preserves integer literal errors" {
    var pipeline = Pipeline{ .allocator = std.testing.allocator };
    var chunk = try pipeline.compileSource("print(140737488355328 - 1)\n", .en);
    defer chunk.deinit();
    try std.testing.expectEqual(@as(i64, 140737488355328), chunk.code.items[0].operand);
}

test "annotations reject known mismatches and guard dynamic calls" {
    var pipeline = Pipeline{ .allocator = std.testing.allocator };
    try std.testing.expectError(error.TypeMismatch, pipeline.compileSource("def f(x: int):\n    return x\nf(\"oops\")\n", .en));
    var chunk = try pipeline.compileSource("def f(x: int):\n    return x\ng = f\ng(\"oops\")\n", .en);
    defer chunk.deinit();
    var vm = try @import("kirana_vm").Vm.init(std.testing.allocator);
    defer vm.deinit();
    try std.testing.expectError(error.TypeGuardFailed, vm.run(&chunk));
}

fn allocationExercise(allocator: std.mem.Allocator) !void {
    var pipeline = Pipeline{ .allocator = allocator };
    var chunk = try pipeline.compileSource("def f(x: int):\n    return x + 1\nf(41)\n", .en);
    defer chunk.deinit();
}

test "shared compilation cleans up every allocation failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, allocationExercise, .{});
}
