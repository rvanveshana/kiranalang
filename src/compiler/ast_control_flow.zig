const std = @import("std");
const bytecode = @import("kirana_bytecode");
const config = @import("kirana_config");
const ast = @import("kirana_ast");
const ast_helpers = @import("kirana_ast_helpers");
const helpers = @import("helpers.zig");
const AstLoopContext = ast_helpers.LoopContext;

pub fn lower(comptime CompileError: type, self: anytype, chunk: *bytecode.Chunk, module: *const ast.Module, control: anytype, names: *std.ArrayListUnmanaged([]const u8), loops: *std.ArrayListUnmanaged(AstLoopContext), break_targets: *std.ArrayListUnmanaged(usize), statement_index: *usize) CompileError!void {
    if (std.mem.eql(u8, control.keyword, "for")) {
        const iterable = control.iterable orelse return error.InvalidExpression;
        const target = control.target orelse return error.InvalidExpression;
        if (@as(usize, iterable) < module.expressions.items.len) {
            const iter_expr = module.expressions.items[iterable];
            if (iter_expr.kind == .call) {
                const range_call = iter_expr.kind.call;
                if (@as(usize, range_call.callee) < module.expressions.items.len and module.expressions.items[range_call.callee].kind == .name) {
                    const range_name = module.expressions.items[range_call.callee].kind.name;
                    if (config.isCoreBuiltinAny(range_name, .range) and range_call.arg_count >= 1 and range_call.arg_count <= 3 and range_call.keyword_count == 0 and helpers.findLocal(names.items, range_name) == null and self.findAstFunction(module, range_name) == null) {
                        if (range_call.first_arg > module.call_args.items.len or range_call.arg_count > module.call_args.items.len - range_call.first_arg) return error.InvalidExpression;
                        const range_args = module.call_args.items[range_call.first_arg .. range_call.first_arg + range_call.arg_count];
                        const start_expr: ?ast.ExprId = if (range_call.arg_count == 1) null else range_args[0];
                        const limit_expr: ast.ExprId = if (range_call.arg_count == 1) range_args[0] else range_args[1];
                        const step_expr: ?ast.ExprId = if (range_call.arg_count == 3) range_args[2] else null;
                        try lowerRangeLoop(CompileError, self, chunk, module, control, target, start_expr, limit_expr, step_expr, names, loops, break_targets);
                        statement_index.* = @max(statement_index.* + 1, control.body_first + control.body_count);
                        statement_index.* -= 1;
                        return;
                    }
                }
            } else if (iter_expr.kind == .integer) {
                try lowerRangeLoop(CompileError, self, chunk, module, control, target, null, iterable, null, names, loops, break_targets);
                statement_index.* = @max(statement_index.* + 1, control.body_first + control.body_count);
                statement_index.* -= 1;
                return;
            }
        }
        const collection_name = try generatedName(self, "__ast_for_collection_{d}", .{names.items.len});
        const index_name = try generatedName(self, "__ast_for_index_{d}", .{names.items.len});
        const collection_slot = try helpers.localSlot(names, self.allocator, collection_name);
        const index_slot = try helpers.localSlot(names, self.allocator, index_name);
        const before_iter_len = chunk.code.items.len;
        try self.compileAstExpression(chunk, module, iterable, names);
        var mode: bytecode.IterLoopMode = .auto;
        if (chunk.code.items.len > before_iter_len) {
            const last_op = chunk.code.items[chunk.code.items.len - 1].op;
            if (last_op == .dict_keys or last_op == .dict_values) {
                mode = if (last_op == .dict_keys) .dict_keys else .dict_values;
                _ = chunk.code.pop();
                _ = chunk.source_map.pop();
                _ = chunk.root_map.pop();
            }
        }
        try chunk.emit(.{ .op = .store_local_pop, .operand = @intCast(collection_slot) });
        try chunk.emit(.{ .op = .constant, .operand = 0 });
        try chunk.emit(.{ .op = .store_local_pop, .operand = @intCast(index_slot) });
        const target_slot = try helpers.localSlot(names, self.allocator, target);
        const loop_id = try chunk.addIterLoop(.{
            .collection_slot = @intCast(collection_slot),
            .index_slot = @intCast(index_slot),
            .target_slot = @intCast(target_slot),
            .mode = mode,
        });
        try chunk.emit(.{ .op = .for_iter_next, .operand = @intCast(loop_id) });
        const body_ip = chunk.code.items.len;
        const break_first = break_targets.items.len;
        const continue_first = if (self.ast_state.continue_targets) |targets| targets.items.len else 0;
        const fin_first = if (self.ast_state.finalizers) |fl| fl.items.len else 0;
        try loops.append(self.allocator, .{ .continue_target = std.math.maxInt(usize), .breaks_first = break_first, .continues_first = continue_first, .finalizers_first = fin_first });
        try self.compileAstStatements(chunk, module, control.body_first, control.body_count, names, true, loops, break_targets);
        _ = loops.pop();
        const back_ip = chunk.code.items.len;
        if (self.ast_state.continue_targets) |targets| {
            for (targets.items[continue_first..]) |target_jump| chunk.code.items[target_jump].operand = @intCast(back_ip);
            targets.shrinkRetainingCapacity(continue_first);
        }
        try chunk.emit(.{ .op = .for_iter_back, .operand = @intCast(loop_id) });
        const exit_ip = chunk.code.items.len;
        chunk.iter_loops.items[loop_id].body_ip = @intCast(body_ip);
        chunk.iter_loops.items[loop_id].exit_ip = @intCast(exit_ip);
        for (break_targets.items[break_first..]) |target_jump| chunk.code.items[target_jump].operand = @intCast(exit_ip);
        break_targets.shrinkRetainingCapacity(break_first);
    } else if (std.mem.eql(u8, control.keyword, "if") or std.mem.eql(u8, control.keyword, "elif")) {
        const condition = control.condition orelse return error.InvalidExpression;
        try self.compileAstExpression(chunk, module, condition, names);
        const false_jump = chunk.code.items.len;
        try chunk.emit(.{ .op = .jump_if_false, .operand = 0 });
        try self.compileAstStatements(chunk, module, control.body_first, control.body_count, names, true, loops, break_targets);
        if (control.else_count != 0) {
            const end_jump = chunk.code.items.len;
            try chunk.emit(.{ .op = .jump, .operand = 0 });
            chunk.code.items[false_jump].operand = @intCast(chunk.code.items.len);
            try self.compileAstStatements(chunk, module, control.else_first, control.else_count, names, true, loops, break_targets);
            chunk.code.items[end_jump].operand = @intCast(chunk.code.items.len);
        } else chunk.code.items[false_jump].operand = @intCast(chunk.code.items.len);
    } else if (std.mem.eql(u8, control.keyword, "while")) {
        const condition = control.condition orelse return error.InvalidExpression;
        const entry_jump = chunk.code.items.len;
        try chunk.emit(.{ .op = .jump, .operand = 0 });
        const body_ip = chunk.code.items.len;
        const break_first = break_targets.items.len;
        const continue_first = if (self.ast_state.continue_targets) |targets| targets.items.len else 0;
        const fin_first = if (self.ast_state.finalizers) |fl| fl.items.len else 0;
        try loops.append(self.allocator, .{ .continue_target = std.math.maxInt(usize), .breaks_first = break_first, .continues_first = continue_first, .finalizers_first = fin_first });
        try self.compileAstStatements(chunk, module, control.body_first, control.body_count, names, true, loops, break_targets);
        _ = loops.pop();
        const cond_ip = chunk.code.items.len;
        chunk.code.items[entry_jump].operand = @intCast(cond_ip);
        if (self.ast_state.continue_targets) |targets| {
            for (targets.items[continue_first..]) |target_jump| chunk.code.items[target_jump].operand = @intCast(cond_ip);
            targets.shrinkRetainingCapacity(continue_first);
        }
        try self.compileAstExpression(chunk, module, condition, names);
        try chunk.emit(.{ .op = .jump_if_true, .operand = @intCast(body_ip) });
        const exit_ip = chunk.code.items.len;
        for (break_targets.items[break_first..]) |target| chunk.code.items[target].operand = @intCast(exit_ip);
        break_targets.shrinkRetainingCapacity(break_first);
    } else return error.UnsupportedOperator;
    statement_index.* = @max(statement_index.* + 1, control.body_first + control.body_count);
    if (control.else_count != 0) statement_index.* = @max(statement_index.*, control.else_first + control.else_count);
    statement_index.* -= 1;
}

fn lowerRangeLoop(
    comptime CompileError: type,
    self: anytype,
    chunk: *bytecode.Chunk,
    module: *const ast.Module,
    control: anytype,
    target: []const u8,
    start_expr: ?ast.ExprId,
    limit_expr: ast.ExprId,
    step_expr: ?ast.ExprId,
    names: *std.ArrayListUnmanaged([]const u8),
    loops: *std.ArrayListUnmanaged(AstLoopContext),
    break_targets: *std.ArrayListUnmanaged(usize),
) CompileError!void {
    const current_name = try generatedName(self, "__ast_range_current_{d}", .{names.items.len});
    const limit_name = try generatedName(self, "__ast_range_limit_{d}", .{names.items.len});
    const step_name = try generatedName(self, "__ast_range_step_{d}", .{names.items.len});
    const current_slot = try helpers.localSlot(names, self.allocator, current_name);
    const limit_slot = try helpers.localSlot(names, self.allocator, limit_name);
    const step_slot = try helpers.localSlot(names, self.allocator, step_name);
    if (start_expr) |expr| try self.compileAstExpression(chunk, module, expr, names) else try chunk.emit(.{ .op = .constant, .operand = 0 });
    try chunk.emit(.{ .op = .store_local_pop, .operand = @intCast(current_slot) });
    try self.compileAstExpression(chunk, module, limit_expr, names);
    try chunk.emit(.{ .op = .store_local_pop, .operand = @intCast(limit_slot) });
    if (step_expr) |expr| try self.compileAstExpression(chunk, module, expr, names) else try chunk.emit(.{ .op = .constant, .operand = 1 });
    try chunk.emit(.{ .op = .store_local_pop, .operand = @intCast(step_slot) });
    const target_slot = try helpers.localSlot(names, self.allocator, target);
    const loop_id = try chunk.addRangeLoop(.{
        .current_slot = @intCast(current_slot),
        .limit_slot = @intCast(limit_slot),
        .step_slot = @intCast(step_slot),
        .target_slot = @intCast(target_slot),
    });
    try chunk.emit(.{ .op = .for_range_next, .operand = @intCast(loop_id) });
    const body_ip = chunk.code.items.len;
    const break_first = break_targets.items.len;
    const continue_first = if (self.ast_state.continue_targets) |targets| targets.items.len else 0;
    const fin_first = if (self.ast_state.finalizers) |fl| fl.items.len else 0;
    try loops.append(self.allocator, .{ .continue_target = std.math.maxInt(usize), .breaks_first = break_first, .continues_first = continue_first, .finalizers_first = fin_first });
    try self.compileAstStatements(chunk, module, control.body_first, control.body_count, names, true, loops, break_targets);
    _ = loops.pop();
    const back_ip = chunk.code.items.len;
    if (self.ast_state.continue_targets) |targets| {
        for (targets.items[continue_first..]) |target_jump| chunk.code.items[target_jump].operand = @intCast(back_ip);
        targets.shrinkRetainingCapacity(continue_first);
    }
    try chunk.emit(.{ .op = .for_range_back, .operand = @intCast(loop_id) });
    const exit_ip = chunk.code.items.len;
    chunk.range_loops.items[loop_id].body_ip = @intCast(body_ip);
    chunk.range_loops.items[loop_id].exit_ip = @intCast(exit_ip);
    for (break_targets.items[break_first..]) |target_jump| chunk.code.items[target_jump].operand = @intCast(exit_ip);
    break_targets.shrinkRetainingCapacity(break_first);
}

fn generatedName(self: anytype, comptime format: []const u8, args: anytype) ![]const u8 {
    const name = try std.fmt.allocPrint(self.allocator, format, args);
    errdefer self.allocator.free(name);
    try self.ast_state.generated_names.append(self.allocator, name);
    return name;
}
