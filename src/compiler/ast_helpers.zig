const std = @import("std");
const ast = @import("kirana_ast");
const config = @import("kirana_config");

pub const LoopContext = struct { continue_target: usize, breaks_first: usize, continues_first: usize = 0, finalizers_first: usize = 0 };
pub const FinallyContext = struct { first: usize = 0, count: usize = 0, context_mgr_slot: ?usize = null, is_try: bool = false };
pub const LambdaInfo = struct {
    expression: ast.ExprId,
    params_first: usize,
    params_count: usize,
    body: ast.ExprId,
    captures: [64][]const u8 = undefined,
    capture_count: usize = 0,
};

pub const FunctionCaptureInfo = struct {
    statement: usize,
    captures: [64][]const u8 = undefined,
    capture_count: usize = 0,
};

pub const State = struct {
    return_type: ?[]const u8 = null,
    current_class_index: ?usize = null,
    generated_names: std.ArrayListUnmanaged([]u8) = .empty,
    lambdas: []const LambdaInfo = &.{},
    function_count: usize = 0,
    active_captures: []const []const u8 = &.{},
    function_statements: []const usize = &.{},
    function_captures: []const FunctionCaptureInfo = &.{},
    continue_targets: ?*std.ArrayListUnmanaged(usize) = null,
    finalizers: ?*std.ArrayListUnmanaged(FinallyContext) = null,
    finalizer_limit: ?usize = null,
};

fn isTopLevelStatement(module: *const ast.Module, stmt_idx: usize) bool {
    for (module.statements.items) |stmt| switch (stmt.kind) {
        .function => |f| if (stmt_idx >= f.body_first and stmt_idx < f.body_first + f.body_count) return false,
        .class_decl => |c| if (stmt_idx >= c.body_first and stmt_idx < c.body_first + c.body_count) return false,
        else => {},
    };
    return true;
}

fn isStaticGlobalSymbol(module: *const ast.Module, function_captures: []const FunctionCaptureInfo, name: []const u8) bool {
    if (config.isBuiltinName(name)) return true;
    for (module.enum_variants.items) |ev| if (std.mem.eql(u8, ev.enum_name, name)) return true;
    for (module.statements.items, 0..) |candidate, idx| switch (candidate.kind) {
        .function => |f| if (f.decorators_count == 0 and std.mem.eql(u8, f.name, name) and isTopLevelStatement(module, idx)) {
            for (function_captures) |fc| if (fc.statement == idx and fc.capture_count > 0) return false;
            return true;
        },
        .class_decl => |c| if (std.mem.eql(u8, c.name, name)) return true,
        else => {},
    };
    return false;
}

pub fn collectLambdaInfos(allocator: std.mem.Allocator, module: *const ast.Module, function_captures: []const FunctionCaptureInfo, lambdas: *std.ArrayListUnmanaged(LambdaInfo)) !void {
    for (module.expressions.items, 0..) |expression, expression_id| switch (expression.kind) {
        .lambda => |lambda| {
            var info = LambdaInfo{ .expression = @intCast(expression_id), .params_first = lambda.params_first, .params_count = lambda.params_count, .body = lambda.body };
            try collectLambdaCaptures(module, lambda.body, module.parameters.items[lambda.params_first .. lambda.params_first + lambda.params_count], &info);
            var write_idx: usize = 0;
            for (info.captures[0..info.capture_count]) |cap| {
                if (!isStaticGlobalSymbol(module, function_captures, cap)) {
                    info.captures[write_idx] = cap;
                    write_idx += 1;
                }
            }
            info.capture_count = write_idx;
            try lambdas.append(allocator, info);
        },
        else => {},
    };
}

pub fn collectFunctionStatements(allocator: std.mem.Allocator, module: *const ast.Module, statements: *std.ArrayListUnmanaged(usize)) !void {
    for (module.statements.items, 0..) |statement, index| switch (statement.kind) {
        .function => |function| {
            try statements.append(allocator, index);
            _ = function;
        },
        else => {},
    };
}

/// Dynamic set of names visible from a lexical scope, used to tell a
/// genuinely new local variable apart from an intended capture of an
/// enclosing variable when both are merely "assigned, then read" locally.
const NameSet = struct {
    items: std.ArrayListUnmanaged([]const u8) = .empty,

    fn deinit(self: *NameSet, allocator: std.mem.Allocator) void {
        self.items.deinit(allocator);
    }

    fn contains(self: *const NameSet, name: []const u8) bool {
        for (self.items.items) |existing| if (std.mem.eql(u8, existing, name)) return true;
        return false;
    }

    fn add(self: *NameSet, allocator: std.mem.Allocator, name: []const u8) void {
        if (self.contains(name)) return;
        self.items.append(allocator, name) catch {};
    }

    fn addAll(self: *NameSet, allocator: std.mem.Allocator, other: *const NameSet) void {
        for (other.items.items) |name| self.add(allocator, name);
    }

    fn addParameters(self: *NameSet, allocator: std.mem.Allocator, parameters: []const ast.Parameter) void {
        for (parameters) |parameter| self.add(allocator, parameter.name);
    }
};

fn collectDeclaredNames(allocator: std.mem.Allocator, module: *const ast.Module, first: usize, count: usize, out: *NameSet) void {
    var skip_ranges: std.ArrayListUnmanaged([2]usize) = .empty;
    defer skip_ranges.deinit(allocator);
    {
        var index = first;
        while (index < first + count and index < module.statements.items.len) : (index += 1) {
            switch (module.statements.items[index].kind) {
                .function => |nested| skip_ranges.append(allocator, .{ nested.body_first, nested.body_first + nested.body_count }) catch {},
                .class_decl => |nested| skip_ranges.append(allocator, .{ nested.body_first, nested.body_first + nested.body_count }) catch {},
                else => {},
            }
        }
    }

    var index = first;
    while (index < first + count and index < module.statements.items.len) : (index += 1) {
        var skip_to: ?usize = null;
        for (skip_ranges.items) |range| if (index >= range[0] and index < range[1]) {
            skip_to = range[1];
            break;
        };
        if (skip_to) |target| {
            if (target == 0) continue;
            index = target - 1;
            continue;
        }
        switch (module.statements.items[index].kind) {
            .expression => |expression_id| {
                if (@as(usize, expression_id) < module.expressions.items.len) {
                    switch (module.expressions.items[expression_id].kind) {
                        .assignment => |assignment| if (assignment.target == null) out.add(allocator, assignment.name),
                        else => {},
                    }
                }
            },
            .control => |control| {
                if (control.target) |target| out.add(allocator, target);
                collectDeclaredNames(allocator, module, control.body_first, control.body_count, out);
                if (control.else_count != 0) collectDeclaredNames(allocator, module, control.else_first, control.else_count, out);
            },
            .try_stmt => |try_stmt| {
                if (try_stmt.except_binding) |binding| out.add(allocator, binding);
                collectDeclaredNames(allocator, module, try_stmt.body_first, try_stmt.body_count, out);
                if (try_stmt.except_clauses_count > 0) {
                    for (module.except_clauses.items[try_stmt.except_clauses_first .. try_stmt.except_clauses_first + try_stmt.except_clauses_count]) |cl| {
                        if (cl.binding) |b| out.add(allocator, b);
                        if (cl.count != 0) collectDeclaredNames(allocator, module, cl.first, cl.count, out);
                    }
                } else if (try_stmt.except_count != 0) {
                    collectDeclaredNames(allocator, module, try_stmt.except_first, try_stmt.except_count, out);
                }
                if (try_stmt.finally_count != 0) collectDeclaredNames(allocator, module, try_stmt.finally_first, try_stmt.finally_count, out);
            },
            .context => |context| {
                if (context.binding) |binding| out.add(allocator, binding);
                collectDeclaredNames(allocator, module, context.body_first, context.body_count, out);
            },
            else => {},
        }
    }
}

pub fn collectFunctionCaptures(allocator: std.mem.Allocator, module: *const ast.Module, statements: []const usize, captures: *std.ArrayListUnmanaged(FunctionCaptureInfo)) !void {
    var top_level_scope = NameSet{};
    defer top_level_scope.deinit(allocator);
    collectDeclaredNames(allocator, module, 0, module.statements.items.len, &top_level_scope);
    for (module.statements.items) |statement| if (statement.kind == .function) top_level_scope.add(allocator, statement.kind.function.name);

    const StackEntry = struct { end: usize, visible: NameSet };
    var scope_stack: std.ArrayListUnmanaged(StackEntry) = .empty;
    defer {
        for (scope_stack.items) |*e| e.visible.deinit(allocator);
        scope_stack.deinit(allocator);
    }

    for (statements) |statement_index| {
        const function = module.statements.items[statement_index].kind.function;
        while (scope_stack.items.len > 0 and statement_index >= scope_stack.items[scope_stack.items.len - 1].end) {
            var popped = scope_stack.pop().?;
            popped.visible.deinit(allocator);
        }
        const parent_visible: *const NameSet = if (scope_stack.items.len > 0) &scope_stack.items[scope_stack.items.len - 1].visible else &top_level_scope;

        var info = FunctionCaptureInfo{ .statement = statement_index };
        const parameters = module.parameters.items[function.params_first .. function.params_first + function.params_count];
        var index = function.body_first;
        while (index < function.body_first + function.body_count) : (index += 1) {
            switch (module.statements.items[index].kind) {
                .expression => |expression| try collectFunctionExpressionCaptures(module, expression, parameters, &info),
                .return_stmt => |expression| if (expression) |value| try collectFunctionExpressionCaptures(module, value, parameters, &info),
                .raise_stmt => |expression| if (expression) |value| try collectFunctionExpressionCaptures(module, value, parameters, &info),
                .control => |control| if (control.condition) |condition| try collectFunctionExpressionCaptures(module, condition, parameters, &info),
                .try_stmt => |try_stmt| if (try_stmt.except_match) |match| try collectFunctionExpressionCaptures(module, match, parameters, &info),
                .context => |ctx| try collectFunctionExpressionCaptures(module, ctx.value, parameters, &info),
                .function => |nested| index = nested.body_first + nested.body_count,
                .class_decl => |nested| index = nested.body_first + nested.body_count,
                else => {},
            }
        }
        var own_scoped_bindings = NameSet{};
        defer own_scoped_bindings.deinit(allocator);
        {
            var bi = function.body_first;
            while (bi < function.body_first + function.body_count) : (bi += 1) {
                switch (module.statements.items[bi].kind) {
                    .context => |ctx| if (ctx.binding) |b| own_scoped_bindings.add(allocator, b),
                    .try_stmt => |ts| {
                        if (ts.except_binding) |b| own_scoped_bindings.add(allocator, b);
                        if (ts.except_clauses_count > 0) {
                            for (module.except_clauses.items[ts.except_clauses_first .. ts.except_clauses_first + ts.except_clauses_count]) |cl| {
                                if (cl.binding) |b| own_scoped_bindings.add(allocator, b);
                            }
                        }
                    },
                    .control => |ctrl| if (ctrl.target) |t| own_scoped_bindings.add(allocator, t),
                    .function => |nested| bi = nested.body_first + nested.body_count,
                    .class_decl => |nested| bi = nested.body_first + nested.body_count,
                    else => {},
                }
            }
        }
        var write_index: usize = 0;
        for (info.captures[0..info.capture_count]) |capture| {
            var exclude = own_scoped_bindings.contains(capture) or config.isBuiltinOrReceiver(capture);
            for (module.enum_variants.items) |ev| if (std.mem.eql(u8, ev.enum_name, capture)) {
                exclude = true;
                break;
            };
            for (module.statements.items, 0..) |candidate, cidx| if (candidate.kind == .function and candidate.kind.function.decorators_count == 0 and std.mem.eql(u8, candidate.kind.function.name, capture)) {
                var has_caps = false;
                for (captures.items) |prev| if (prev.statement == cidx and prev.capture_count > 0) {
                    has_caps = true;
                    break;
                };
                if (!has_caps) {
                    exclude = true;
                    break;
                }
            };
            // A name only needs to be captured when it is actually visible in
            // an enclosing scope; otherwise it is a fresh local of this function.
            if (!exclude and !parent_visible.contains(capture)) exclude = true;
            if (!exclude) {
                info.captures[write_index] = capture;
                write_index += 1;
            }
        }
        info.capture_count = write_index;
        try captures.append(allocator, info);

        var own_visible = NameSet{};
        errdefer own_visible.deinit(allocator);
        own_visible.addAll(allocator, parent_visible);
        own_visible.addParameters(allocator, parameters);
        collectDeclaredNames(allocator, module, function.body_first, function.body_count, &own_visible);
        try scope_stack.append(allocator, .{ .end = function.body_first + function.body_count, .visible = own_visible });
    }

    // Propagate nested closure captures upward to enclosing functions so multi-level
    // closures and decorator factories capture outer variables cleanly.
    var child_idx: usize = captures.items.len;
    while (child_idx > 0) {
        child_idx -= 1;
        const child_stmt = captures.items[child_idx].statement;
        var parent_idx: usize = child_idx;
        while (parent_idx > 0) {
            parent_idx -= 1;
            const parent_stmt = captures.items[parent_idx].statement;
            const parent_fn = module.statements.items[parent_stmt].kind.function;
            if (child_stmt >= parent_fn.body_first and child_stmt < parent_fn.body_first + parent_fn.body_count) {
                var parent_locals = NameSet{};
                defer parent_locals.deinit(allocator);
                parent_locals.addParameters(allocator, module.parameters.items[parent_fn.params_first .. parent_fn.params_first + parent_fn.params_count]);
                collectDeclaredNames(allocator, module, parent_fn.body_first, parent_fn.body_count, &parent_locals);
                for (captures.items[child_idx].captures[0..captures.items[child_idx].capture_count]) |cap| {
                    if (parent_locals.contains(cap)) continue;
                    var exists = false;
                    for (captures.items[parent_idx].captures[0..captures.items[parent_idx].capture_count]) |existing| {
                        if (std.mem.eql(u8, existing, cap)) {
                            exists = true;
                            break;
                        }
                    }
                    if (!exists and captures.items[parent_idx].capture_count < captures.items[parent_idx].captures.len) {
                        captures.items[parent_idx].captures[captures.items[parent_idx].capture_count] = cap;
                        captures.items[parent_idx].capture_count += 1;
                    }
                }
                break;
            }
        }
    }
}

fn collectFunctionExpressionCaptures(module: *const ast.Module, expression: ast.ExprId, parameters: []const ast.Parameter, info: *FunctionCaptureInfo) error{ InvalidExpression, InvalidFunction }!void {
    var lambda_info = LambdaInfo{ .expression = expression, .params_first = 0, .params_count = 0, .body = expression, .capture_count = info.capture_count };
    @memcpy(lambda_info.captures[0..info.capture_count], info.captures[0..info.capture_count]);
    try collectLambdaCaptures(module, expression, parameters, &lambda_info);
    info.capture_count = lambda_info.capture_count;
    @memcpy(info.captures[0..info.capture_count], lambda_info.captures[0..info.capture_count]);
}

pub fn collectLambdaCaptures(module: *const ast.Module, expression_id: ast.ExprId, parameters: []const ast.Parameter, info: *LambdaInfo) error{ InvalidExpression, InvalidFunction }!void {
    if (@as(usize, expression_id) >= module.expressions.items.len) return error.InvalidExpression;
    switch (module.expressions.items[expression_id].kind) {
        .name => |name| {
            for (parameters) |parameter| if (std.mem.eql(u8, parameter.name, name)) return;
            for (info.captures[0..info.capture_count]) |capture| if (std.mem.eql(u8, capture, name)) return;
            if (info.capture_count == info.captures.len) return error.InvalidFunction;
            info.captures[info.capture_count] = name;
            info.capture_count += 1;
        },
        .member => |value| try collectLambdaCaptures(module, value.object, parameters, info),
        .unary => |value| try collectLambdaCaptures(module, value.operand, parameters, info),
        .binary => |value| {
            try collectLambdaCaptures(module, value.left, parameters, info);
            try collectLambdaCaptures(module, value.right, parameters, info);
        },
        .call => |value| {
            try collectLambdaCaptures(module, value.callee, parameters, info);
            if (value.first_arg > module.call_args.items.len or value.arg_count > module.call_args.items.len - value.first_arg) return error.InvalidExpression;
            for (module.call_args.items[value.first_arg .. value.first_arg + value.arg_count]) |argument_id| try collectLambdaCaptures(module, argument_id, parameters, info);
        },
        .assignment => |value| {
            try collectLambdaCaptures(module, value.value, parameters, info);
            if (value.target) |target| {
                try collectLambdaCaptures(module, target, parameters, info);
            } else {
                for (parameters) |parameter| if (std.mem.eql(u8, parameter.name, value.name)) return;
                for (info.captures[0..info.capture_count]) |capture| if (std.mem.eql(u8, capture, value.name)) return;
                if (info.capture_count == info.captures.len) return error.InvalidFunction;
                info.captures[info.capture_count] = value.name;
                info.capture_count += 1;
            }
        },
        .array => |value| for (module.collection_items.items[value.first .. value.first + value.count]) |element_id| try collectLambdaCaptures(module, @intCast(element_id), parameters, info),
        .tuple => |value| for (module.collection_items.items[value.first .. value.first + value.count]) |element_id| try collectLambdaCaptures(module, @intCast(element_id), parameters, info),
        .set => |value| for (module.collection_items.items[value.first .. value.first + value.count]) |element_id| try collectLambdaCaptures(module, @intCast(element_id), parameters, info),
        .map => |value| for (module.collection_items.items[value.first .. value.first + value.count * 2]) |element_id| try collectLambdaCaptures(module, @intCast(element_id), parameters, info),
        .index => |value| {
            try collectLambdaCaptures(module, value.object, parameters, info);
            try collectLambdaCaptures(module, value.index, parameters, info);
        },
        .slice => |value| {
            if (value.start) |start| try collectLambdaCaptures(module, start, parameters, info);
            if (value.end) |end| try collectLambdaCaptures(module, end, parameters, info);
            try collectLambdaCaptures(module, value.object, parameters, info);
        },
        .ternary => |value| {
            try collectLambdaCaptures(module, value.cond, parameters, info);
            try collectLambdaCaptures(module, value.then_expr, parameters, info);
            try collectLambdaCaptures(module, value.else_expr, parameters, info);
        },
        .formatted_string => |value| for (module.format_args.items[value.first_arg .. value.first_arg + value.arg_count]) |arg_id| try collectLambdaCaptures(module, arg_id, parameters, info),
        .spawn, .wait => |value| try collectLambdaCaptures(module, value, parameters, info),
        .lambda => |value| {
            const inner_params = module.parameters.items[value.params_first .. value.params_first + value.params_count];
            const before = info.capture_count;
            try collectLambdaCaptures(module, value.body, parameters, info);
            var w = before;
            for (info.captures[before..info.capture_count]) |cap| {
                var is_inner = false;
                for (inner_params) |p| if (std.mem.eql(u8, p.name, cap)) {
                    is_inner = true;
                    break;
                };
                if (!is_inner) {
                    info.captures[w] = cap;
                    w += 1;
                }
            }
            info.capture_count = w;
        },
        else => {},
    }
}
