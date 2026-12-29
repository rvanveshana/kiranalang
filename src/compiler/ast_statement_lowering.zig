const std = @import("std");
const bytecode = @import("kirana_bytecode");
const ast = @import("kirana_ast");
const ast_helpers = @import("kirana_ast_helpers");
const helpers = @import("helpers.zig");
const AstLoopContext = ast_helpers.LoopContext;

pub fn lower(comptime CompileError: type, self: anytype, chunk: *bytecode.Chunk, module: *const ast.Module, first: usize, count: usize, names: *std.ArrayListUnmanaged([]const u8), discard_expression: bool, loops: *std.ArrayListUnmanaged(AstLoopContext), break_targets: *std.ArrayListUnmanaged(usize)) CompileError!void {
    if (first > module.statements.items.len or count > module.statements.items.len - first) return error.InvalidExpression;
    var statement_index = first;
    while (statement_index < first + count) : (statement_index += 1) {
        const statement = module.statements.items[statement_index];
        chunk.setSourceLocation(.{ .source_id = statement.span.source_id, .start_offset = statement.span.start_offset, .end_offset = statement.span.end_offset, .line = statement.span.line, .column = 1 });
        switch (statement.kind) {
            .expression => |expression| {
                try self.compileAstExpression(chunk, module, expression, names);
                if (discard_expression) {
                    if (@as(usize, expression) < module.expressions.items.len and module.expressions.items[expression].kind == .assignment and chunk.code.items.len > 0 and chunk.code.items[chunk.code.items.len - 1].op == .store_local) {
                        chunk.code.items[chunk.code.items.len - 1].op = .store_local_pop;
                    } else {
                        try chunk.emit(.{ .op = .pop });
                    }
                }
            },
            .return_stmt => |expression| {
                if (expression) |value| try self.compileAstExpression(chunk, module, value, names) else try chunk.emit(.{ .op = .none_value });
                try @import("type_guards.zig").emit(chunk, self.ast_state.return_type);
                try self.compileAstFinalizers(chunk, module, names, loops, break_targets, 0);
                try chunk.emit(.{ .op = .return_value });
            },
            .yield_stmt => |expression| {
                if (expression) |value| try self.compileAstExpression(chunk, module, value, names) else try chunk.emit(.{ .op = .none_value });
                try chunk.emit(.{ .op = .suspend_point, .operand = @intCast(statement.span.line) });
                try chunk.emit(.{ .op = .pop });
            },
            .raise_stmt => |expression| {
                if (expression) |value| try self.compileAstExpression(chunk, module, value, names) else try chunk.emit(.{ .op = .constant, .operand = 0 });
                try chunk.emit(.{ .op = .raise_value });
            },
            .function => |function| {
                var function_index: ?usize = null;
                for (self.ast_state.function_statements, 0..) |declaration_index, candidate| if (declaration_index == statement_index) {
                    function_index = candidate;
                    break;
                };
                const index = function_index orelse return error.InvalidFunction;
                const capture_info = self.ast_state.function_captures[index];
                for (capture_info.captures[0..capture_info.capture_count]) |capture| {
                    if (helpers.findLocal(names.items, capture)) |slot| {
                        try chunk.emit(.{ .op = .load_local_ref, .operand = @intCast(slot) });
                    } else if (helpers.findCapture(self.ast_state.active_captures, capture)) |capture_slot| {
                        try chunk.emit(.{ .op = .load_capture_ref, .operand = @intCast(capture_slot) });
                    } else return error.InvalidName;
                }
                try chunk.emit(.{ .op = if (capture_info.capture_count == 0) .make_function else .make_closure, .operand = @intCast(index) });
                const slot = try helpers.localSlot(names, self.allocator, function.name);
                try chunk.emit(.{ .op = .store_local, .operand = @intCast(slot) });
                try chunk.emit(.{ .op = .pop });
                try @import("ast_statements.zig").applyFunctionDecorators(CompileError, self, chunk, module, names, function.decorators_first, function.decorators_count, slot);
                statement_index = function.body_first + function.body_count;
                statement_index -= 1;
            },
            .try_stmt => |try_stmt| {
                const begin_try = chunk.code.items.len;
                try chunk.emit(.{ .op = .try_begin, .operand = 0 });
                const finalizer_first = if (self.ast_state.finalizers) |finalizer_list| finalizer_list.items.len else 0;
                if (self.ast_state.finalizers) |finalizer_list| try finalizer_list.append(self.allocator, .{ .first = try_stmt.finally_first, .count = try_stmt.finally_count, .is_try = true });
                try self.compileAstStatements(chunk, module, try_stmt.body_first, try_stmt.body_count, names, true, loops, break_targets);
                if (self.ast_state.finalizers) |finalizer_list| finalizer_list.shrinkRetainingCapacity(finalizer_first);
                try chunk.emit(.{ .op = .try_end });
                if (try_stmt.finally_count != 0) try self.compileAstStatements(chunk, module, try_stmt.finally_first, try_stmt.finally_count, names, true, loops, break_targets);
                const skip_handler = chunk.code.items.len;
                try chunk.emit(.{ .op = .jump, .operand = 0 });
                chunk.code.items[begin_try].operand = @intCast(chunk.code.items.len);

                var single_fallback = [_]ast.ExceptClause{.{
                    .first = try_stmt.except_first,
                    .count = try_stmt.except_count,
                    .binding = try_stmt.except_binding,
                    .match_expr = try_stmt.except_match,
                    .exc_type = try_stmt.except_type,
                }};
                const clauses: []const ast.ExceptClause = if (try_stmt.except_clauses_count > 0)
                    module.except_clauses.items[try_stmt.except_clauses_first .. try_stmt.except_clauses_first + try_stmt.except_clauses_count]
                else if (try_stmt.except_count != 0)
                    &single_fallback
                else
                    &.{};

                var matched_exits: std.ArrayListUnmanaged(usize) = .empty;
                defer matched_exits.deinit(self.allocator);

                if (clauses.len == 0) {
                    if (try_stmt.finally_count != 0) try self.compileAstStatements(chunk, module, try_stmt.finally_first, try_stmt.finally_count, names, true, loops, break_targets);
                    try chunk.emit(.{ .op = .raise_value });
                } else {
                    var any_conditional = false;
                    for (clauses) |clause| {
                        var no_match: ?usize = null;
                        if (clause.exc_type) |exception_type| {
                            any_conditional = true;
                            try chunk.emit(.{ .op = .dup });
                            const quoted = try std.fmt.allocPrint(self.allocator, "\"{s}\"", .{exception_type});
                            defer self.allocator.free(quoted);
                            const type_name = try chunk.addString(quoted);
                            try chunk.emit(.{ .op = .make_string, .operand = @intCast(type_name) });
                            try chunk.emit(.{ .op = .exception_match });
                            no_match = chunk.code.items.len;
                            try chunk.emit(.{ .op = .jump_if_false, .operand = 0 });
                        } else if (clause.match_expr) |match| {
                            any_conditional = true;
                            try chunk.emit(.{ .op = .dup });
                            try self.compileAstExpression(chunk, module, match, names);
                            try chunk.emit(.{ .op = .equal });
                            no_match = chunk.code.items.len;
                            try chunk.emit(.{ .op = .jump_if_false, .operand = 0 });
                        } else {
                            any_conditional = false;
                        }
                        if (clause.binding) |binding| {
                            const slot = try helpers.localSlot(names, self.allocator, binding);
                            try chunk.emit(.{ .op = .store_local, .operand = @intCast(slot) });
                        }
                        try chunk.emit(.{ .op = .pop });
                        try self.compileAstStatements(chunk, module, clause.first, clause.count, names, true, loops, break_targets);
                        if (try_stmt.finally_count != 0) try self.compileAstStatements(chunk, module, try_stmt.finally_first, try_stmt.finally_count, names, true, loops, break_targets);
                        try matched_exits.append(self.allocator, chunk.code.items.len);
                        try chunk.emit(.{ .op = .jump, .operand = 0 });
                        if (no_match) |jump_idx| {
                            chunk.code.items[jump_idx].operand = @intCast(chunk.code.items.len);
                        } else {
                            break;
                        }
                    }
                    if (any_conditional) {
                        if (try_stmt.finally_count != 0) try self.compileAstStatements(chunk, module, try_stmt.finally_first, try_stmt.finally_count, names, true, loops, break_targets);
                        try chunk.emit(.{ .op = .raise_value });
                    }
                }
                const end_ip: i64 = @intCast(chunk.code.items.len);
                for (matched_exits.items) |j| chunk.code.items[j].operand = end_ip;
                chunk.code.items[skip_handler].operand = end_ip;

                statement_index = @max(statement_index + 1, try_stmt.body_first + try_stmt.body_count);
                for (clauses) |clause| if (clause.count != 0) {
                    statement_index = @max(statement_index, clause.first + clause.count);
                };
                if (try_stmt.finally_count != 0) statement_index = @max(statement_index, try_stmt.finally_first + try_stmt.finally_count);
                statement_index -= 1;
            },
            .transfer => |transfer_keyword| {
                if (std.mem.eql(u8, transfer_keyword, "pass")) {
                    // Intentional no-op statement.
                } else if (std.mem.eql(u8, transfer_keyword, "break")) {
                    if (loops.items.len == 0) return error.BreakOutsideLoop;
                    const context = loops.items[loops.items.len - 1];
                    try self.compileAstFinalizers(chunk, module, names, loops, break_targets, context.finalizers_first);
                    const jump = chunk.code.items.len;
                    try chunk.emit(.{ .op = .jump, .operand = 0 });
                    try break_targets.append(self.allocator, jump);
                } else if (std.mem.eql(u8, transfer_keyword, "continue")) {
                    if (loops.items.len == 0) return error.ContinueOutsideLoop;
                    const context = loops.items[loops.items.len - 1];
                    try self.compileAstFinalizers(chunk, module, names, loops, break_targets, context.finalizers_first);
                    const jump = chunk.code.items.len;
                    const pending = context.continue_target == std.math.maxInt(usize);
                    try chunk.emit(.{ .op = .jump, .operand = if (pending) 0 else @intCast(context.continue_target) });
                    if (pending) if (self.ast_state.continue_targets) |targets| try targets.append(self.allocator, jump);
                } else return error.UnsupportedOperator;
            },
            .context => |ctx| {
                const mgr_name = try std.fmt.allocPrint(self.allocator, "__with_mgr_{d}", .{statement_index});
                errdefer self.allocator.free(mgr_name);
                try self.ast_state.generated_names.append(self.allocator, mgr_name);
                const mgr_slot = try helpers.localSlot(names, self.allocator, mgr_name);

                try self.compileAstExpression(chunk, module, ctx.value, names);
                try chunk.emit(.{ .op = .store_local, .operand = @intCast(mgr_slot) });
                try chunk.emit(.{ .op = .pop });

                // If object defines `enter()` or `__enter__()`, invoke it; otherwise bind the object directly.
                try emitContextEnter(chunk, mgr_slot);
                if (ctx.binding) |binding| {
                    const bind_slot = try helpers.localSlot(names, self.allocator, binding);
                    try chunk.emit(.{ .op = .store_local, .operand = @intCast(bind_slot) });
                }
                try chunk.emit(.{ .op = .pop });

                // Guard body with try/except so exit()/close() ALWAYS runs on normal exit, return, break, continue, or exception.
                const begin_try = chunk.code.items.len;
                try chunk.emit(.{ .op = .try_begin, .operand = 0 });
                const finalizer_first = if (self.ast_state.finalizers) |fl| fl.items.len else 0;
                if (self.ast_state.finalizers) |fl| try fl.append(self.allocator, .{ .context_mgr_slot = mgr_slot });
                try self.compileAstStatements(chunk, module, ctx.body_first, ctx.body_count, names, true, loops, break_targets);
                if (self.ast_state.finalizers) |fl| fl.shrinkRetainingCapacity(finalizer_first);
                try chunk.emit(.{ .op = .try_end });
                try emitContextExit(chunk, mgr_slot);
                const skip_err = chunk.code.items.len;
                try chunk.emit(.{ .op = .jump, .operand = 0 });
                chunk.code.items[begin_try].operand = @intCast(chunk.code.items.len);
                try emitContextExit(chunk, mgr_slot);
                try chunk.emit(.{ .op = .raise_value });
                chunk.code.items[skip_err].operand = @intCast(chunk.code.items.len);

                statement_index = @max(statement_index + 1, ctx.body_first + ctx.body_count) - 1;
            },
            .control => |control| try @import("ast_control_flow.zig").lower(CompileError, self, chunk, module, control, names, loops, break_targets, &statement_index),
            else => return error.UnsupportedOperator,
        }
    }
}

fn findZeroArityMethod(chunk: *const bytecode.Chunk, name: []const u8) ?usize {
    for (chunk.methods.items) |m| {
        if (std.mem.eql(u8, m.name, name) and chunk.functions.items[m.function_index].arity == 0) {
            return m.function_index;
        }
    }
    return null;
}

fn emitContextEnter(chunk: *bytecode.Chunk, mgr_slot: usize) !void {
    const enter_names = [_][]const u8{ "enter", "__enter__" };
    const config = @import("kirana_config");
    var done_jumps: [2]usize = undefined;
    var done_count: usize = 0;
    for (enter_names) |mname| {
        if (findZeroArityMethod(chunk, mname)) |fn_idx| {
            try chunk.emit(.{ .op = .load_local, .operand = @intCast(mgr_slot) });
            const quoted = if (std.mem.eql(u8, mname, "enter")) "\"enter\"" else "\"__enter__\"";
            const s_idx = try chunk.addString(quoted);
            try chunk.emit(.{ .op = .make_string, .operand = @intCast(s_idx) });
            try chunk.emit(.{ .op = .host_call, .operand = @as(i64, @backingInt(config.HostBuiltin.has_method)) * 256 + 2 });
            const skip = chunk.code.items.len;
            try chunk.emit(.{ .op = .jump_if_false, .operand = 0 });
            try chunk.emit(.{ .op = .load_local, .operand = @intCast(mgr_slot) });
            try chunk.emit(.{ .op = .call_method, .operand = @intCast(fn_idx) });
            done_jumps[done_count] = chunk.code.items.len;
            done_count += 1;
            try chunk.emit(.{ .op = .jump, .operand = 0 });
            chunk.code.items[skip].operand = @intCast(chunk.code.items.len);
        }
    }
    try chunk.emit(.{ .op = .load_local, .operand = @intCast(mgr_slot) });
    for (done_jumps[0..done_count]) |j| chunk.code.items[j].operand = @intCast(chunk.code.items.len);
}

pub fn emitContextExit(chunk: *bytecode.Chunk, mgr_slot: usize) !void {
    const exit_names = [_][]const u8{ "exit", "__exit__", "close" };
    const config = @import("kirana_config");
    var done_jumps: [3]usize = undefined;
    var done_count: usize = 0;
    for (exit_names) |mname| {
        if (findZeroArityMethod(chunk, mname)) |fn_idx| {
            try chunk.emit(.{ .op = .load_local, .operand = @intCast(mgr_slot) });
            const quoted = if (std.mem.eql(u8, mname, "exit")) "\"exit\"" else if (std.mem.eql(u8, mname, "__exit__")) "\"__exit__\"" else "\"close\"";
            const s_idx = try chunk.addString(quoted);
            try chunk.emit(.{ .op = .make_string, .operand = @intCast(s_idx) });
            try chunk.emit(.{ .op = .host_call, .operand = @as(i64, @backingInt(config.HostBuiltin.has_method)) * 256 + 2 });
            const skip = chunk.code.items.len;
            try chunk.emit(.{ .op = .jump_if_false, .operand = 0 });
            try chunk.emit(.{ .op = .load_local, .operand = @intCast(mgr_slot) });
            try chunk.emit(.{ .op = .call_method, .operand = @intCast(fn_idx) });
            try chunk.emit(.{ .op = .pop });
            done_jumps[done_count] = chunk.code.items.len;
            done_count += 1;
            try chunk.emit(.{ .op = .jump, .operand = 0 });
            chunk.code.items[skip].operand = @intCast(chunk.code.items.len);
        }
    }
    for (done_jumps[0..done_count]) |j| chunk.code.items[j].operand = @intCast(chunk.code.items.len);
}
