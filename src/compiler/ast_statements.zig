const std = @import("std");
const bytecode = @import("kirana_bytecode");
const ast = @import("kirana_ast");
const helpers = @import("helpers.zig");
const ast_helpers = @import("kirana_ast_helpers");

pub fn finalizers(comptime Error: type, self: anytype, chunk: *bytecode.Chunk, module: *const ast.Module, names: *std.ArrayListUnmanaged([]const u8), loops: *std.ArrayListUnmanaged(ast_helpers.LoopContext), break_targets: *std.ArrayListUnmanaged(usize), min_index: usize) Error!void {
    const finalizer_list = self.ast_state.finalizers orelse return;
    const original_limit = self.ast_state.finalizer_limit;
    const limit = @min(original_limit orelse finalizer_list.items.len, finalizer_list.items.len);
    var index = limit;
    while (index > min_index) {
        index -= 1;
        const finalizer = finalizer_list.items[index];
        self.ast_state.finalizer_limit = index;
        if (finalizer.context_mgr_slot) |mgr_slot| {
            try chunk.emit(.{ .op = .try_end });
            try @import("ast_statement_lowering.zig").emitContextExit(chunk, mgr_slot);
        } else {
            if (finalizer.is_try) try chunk.emit(.{ .op = .try_end });
            if (finalizer.count != 0) try self.compileAstStatements(chunk, module, finalizer.first, finalizer.count, names, true, loops, break_targets);
        }
    }
    self.ast_state.finalizer_limit = original_limit;
}

pub fn applyFunctionDecorators(comptime Error: type, self: anytype, chunk: *bytecode.Chunk, module: *const ast.Module, names: *std.ArrayListUnmanaged([]const u8), first: usize, count: usize, slot: usize) Error!void {
    if (count == 0) return;
    if (first + count > module.decorators.items.len) return error.InvalidExpression;
    var i: usize = count;
    while (i > 0) {
        i -= 1;
        const deco = module.decorators.items[first + i];
        if (deco.expr) |expr_id| {
            try self.compileAstExpression(chunk, module, expr_id, names);
            try chunk.emit(.{ .op = .load_local, .operand = @intCast(slot) });
            try chunk.emit(.{ .op = .call_value, .operand = 1 });
            try chunk.emit(.{ .op = .store_local, .operand = @intCast(slot) });
            try chunk.emit(.{ .op = .pop });
        }
    }
}

fn emitQuotedString(self: anytype, chunk: *bytecode.Chunk, raw: []const u8) !void {
    const quoted = try std.fmt.allocPrint(self.allocator, "\"{s}\"", .{raw});
    defer self.allocator.free(quoted);
    const idx = try chunk.addString(quoted);
    try chunk.emit(.{ .op = .make_string, .operand = @intCast(idx) });
}

fn stripPrefix(name: []const u8) []const u8 {
    if (std.mem.startsWith(u8, name, "@m")) {
        if (std.mem.indexOfScalar(u8, name, ':')) |colon| return name[colon + 1 ..];
    }
    return name;
}

pub fn topLevel(comptime Error: type, self: anytype, chunk: *bytecode.Chunk, module: *const ast.Module, names: *std.ArrayListUnmanaged([]const u8), function_statements: *const std.ArrayListUnmanaged(usize), loops: *std.ArrayListUnmanaged(ast_helpers.LoopContext), break_targets: *std.ArrayListUnmanaged(usize)) Error!void {
    var index: usize = 0;
    var function_index: usize = 0;
    while (index < module.statements.items.len) {
        const statement = module.statements.items[index];
        switch (statement.kind) {
            .import => return error.InvalidName,
            .function => |function| {
                if (function_index >= function_statements.items.len or function_statements.items[function_index] != index) return error.InvalidExpression;
                const capture_info = self.ast_state.function_captures[function_index];
                for (capture_info.captures[0..capture_info.capture_count]) |capture| {
                    if (helpers.findLocal(names.items, capture)) |slot| try chunk.emit(.{ .op = .load_local_ref, .operand = @intCast(slot) }) else if (helpers.findCapture(self.ast_state.active_captures, capture)) |capture_slot| try chunk.emit(.{ .op = .load_capture_ref, .operand = @intCast(capture_slot) }) else return error.InvalidName;
                }
                try chunk.emit(.{ .op = if (capture_info.capture_count == 0) .make_function else .make_closure, .operand = @intCast(function_index) });
                const slot = try helpers.localSlot(names, self.allocator, function.name);
                try chunk.emit(.{ .op = .store_local, .operand = @intCast(slot) });
                try chunk.emit(.{ .op = .pop });
                try applyFunctionDecorators(Error, self, chunk, module, names, function.decorators_first, function.decorators_count, slot);
                const body_end = @max(index + 1, function.body_first + function.body_count);
                while (function_index < function_statements.items.len and function_statements.items[function_index] < body_end) function_index += 1;
                index = body_end;
            },
            .class_decl => |class_decl| {
                if (class_decl.decorators_count != 0 and class_decl.decorators_first + class_decl.decorators_count <= module.decorators.items.len) {
                    var i: usize = class_decl.decorators_count;
                    while (i > 0) {
                        i -= 1;
                        const deco = module.decorators.items[class_decl.decorators_first + i];
                        if (deco.expr) |expr_id| {
                            try self.compileAstExpression(chunk, module, expr_id, names);
                            // Build class metadata dict: {"name": str, "base": str|none, "methods": [str...]}
                            try emitQuotedString(self, chunk, "name");
                            try emitQuotedString(self, chunk, stripPrefix(class_decl.name));
                            try emitQuotedString(self, chunk, "base");
                            if (class_decl.base) |b| try emitQuotedString(self, chunk, stripPrefix(b)) else try chunk.emit(.{ .op = .none_value });
                            try emitQuotedString(self, chunk, "methods");
                            var method_count: usize = 0;
                            var st_i: usize = class_decl.body_first;
                            while (st_i < class_decl.body_first + class_decl.body_count) : (st_i += 1) {
                                if (module.statements.items[st_i].kind == .function) {
                                    const m = module.statements.items[st_i].kind.function;
                                    try emitQuotedString(self, chunk, stripPrefix(m.method_name orelse m.name));
                                    method_count += 1;
                                }
                            }
                            try chunk.emit(.{ .op = .make_array, .operand = @intCast(method_count) });
                            try chunk.emit(.{ .op = .make_dict, .operand = 3 });
                            try chunk.emit(.{ .op = .call_value, .operand = 1 });
                            try chunk.emit(.{ .op = .pop });
                        }
                    }
                }
                while (function_index < function_statements.items.len and function_statements.items[function_index] < class_decl.body_first + class_decl.body_count) function_index += 1;
                index = @max(index + 1, class_decl.body_first + class_decl.body_count);
            },
            .control => |control| {
                try self.compileAstStatements(chunk, module, index, 1, names, false, loops, break_targets);
                index = @max(index + 1, control.body_first + control.body_count);
                if (control.else_count != 0) index = @max(index, control.else_first + control.else_count);
            },
            .try_stmt => |try_stmt| {
                try self.compileAstStatements(chunk, module, index, 1, names, false, loops, break_targets);
                index = @max(index + 1, try_stmt.body_first + try_stmt.body_count);
                if (try_stmt.except_clauses_count > 0) {
                    for (module.except_clauses.items[try_stmt.except_clauses_first .. try_stmt.except_clauses_first + try_stmt.except_clauses_count]) |cl| {
                        if (cl.count != 0) index = @max(index, cl.first + cl.count);
                    }
                } else if (try_stmt.except_count != 0) index = @max(index, try_stmt.except_first + try_stmt.except_count);
                if (try_stmt.finally_count != 0) index = @max(index, try_stmt.finally_first + try_stmt.finally_count);
            },
            .context => |ctx| {
                try self.compileAstStatements(chunk, module, index, 1, names, false, loops, break_targets);
                index = @max(index + 1, ctx.body_first + ctx.body_count);
            },
            else => {
                try self.compileAstStatements(chunk, module, index, 1, names, index + 1 != module.statements.items.len, loops, break_targets);
                index += 1;
            },
        }
    }
}
