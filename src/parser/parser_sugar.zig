//! Clean syntax desugaring helpers for `assert`, `enum`, `match`/`case`,
//! and tuple/sequence unpacking (`a, b = expr` and `for k, v in iter:`).

const std = @import("std");
const ast = @import("kirana_ast");
const ParseError = @import("parser_statements.zig").ParseError;

fn appendExpr(module: *ast.Module, expr: ast.Expr) ParseError!ast.ExprId {
    const id: ast.ExprId = @intCast(module.expressions.items.len);
    try module.expressions.append(module.allocator, expr);
    return id;
}

fn ownedTmpName(module: *ast.Module, comptime fmt: []const u8, args: anytype) ParseError![]const u8 {
    const owned = try std.fmt.allocPrint(module.allocator, fmt, args);
    module.type_names.append(module.allocator, owned) catch |err| {
        module.allocator.free(owned);
        return err;
    };
    return owned;
}

pub fn parseAssert(
    parser: anytype,
    module: *ast.Module,
    out: *std.ArrayListUnmanaged(ast.Stmt),
    start: usize,
    parseExpressionFn: fn (@TypeOf(parser), *ast.Module, u8) ParseError!ast.ExprId,
) ParseError!void {
    const line = parser.tokens[start].line;
    const span = ast.Span{ .first = start, .last = start, .line = line };
    parser.index += 1; // skip 'assert'
    const cond = try parseExpressionFn(parser, module, 0);
    var msg_expr: ?ast.ExprId = null;
    if (parser.at(.comma)) {
        parser.index += 1;
        msg_expr = try parseExpressionFn(parser, module, 0);
    }
    while (parser.at(.comment)) parser.index += 1;
    if (parser.at(.newline)) parser.index += 1;

    const not_cond = try appendExpr(module, .{ .span = span, .kind = .{ .unary = .{ .op = .not, .operand = cond } } });
    const raise_val = if (msg_expr) |m| m else blk: {
        const callee = try appendExpr(module, .{ .span = span, .kind = .{ .name = "__kirana_exception" } });
        const arg = try appendExpr(module, .{ .span = span, .kind = .{ .string = "\"AssertionError\"" } });
        const first_arg = module.call_args.items.len;
        try module.call_args.append(parser.allocator, arg);
        break :blk try appendExpr(module, .{ .span = span, .kind = .{ .call = .{ .callee = callee, .first_arg = first_arg, .arg_count = 1 } } });
    };
    const stmt_idx = out.items.len;
    try out.append(parser.allocator, .{ .span = span, .kind = .{ .transfer = "pass" } });
    const body_first = module.statements.items.len;
    try module.statements.append(parser.allocator, .{ .span = span, .kind = .{ .raise_stmt = raise_val } });
    out.items[stmt_idx] = .{ .span = .{ .first = start, .last = parser.index, .line = line }, .kind = .{ .control = .{
        .keyword = "if",
        .condition = not_cond,
        .body_first = body_first,
        .body_count = 1,
    } } };
}

pub fn parseEnum(
    parser: anytype,
    module: *ast.Module,
    out: *std.ArrayListUnmanaged(ast.Stmt),
    start: usize,
    visibility: ast.Visibility,
    parseExpressionFn: fn (@TypeOf(parser), *ast.Module, u8) ParseError!ast.ExprId,
) ParseError!void {
    const line = parser.tokens[start].line;
    parser.index += 1; // skip 'enum'
    if (!parser.at(.identifier)) return error.MissingName;
    const enum_name = parser.tokens[parser.index].lexeme;
    parser.index += 1;
    if (!parser.at(.colon)) return error.ExpectedColon;
    parser.index += 1;
    while (parser.at(.comment)) parser.index += 1;
    if (!parser.at(.newline)) return error.UnexpectedToken;
    parser.index += 1;
    while (parser.at(.newline) or parser.at(.comment)) parser.index += 1;
    if (!parser.at(.indent)) return error.ExpectedIndent;
    parser.index += 1;

    const Variant = struct { name: []const u8, val_expr: ast.ExprId };
    var variants: std.ArrayListUnmanaged(Variant) = .empty;
    defer variants.deinit(parser.allocator);
    var next_auto: i64 = 0;

    while (!parser.at(.dedent) and !parser.at(.eof)) {
        while (parser.at(.newline) or parser.at(.comment)) parser.index += 1;
        if (parser.at(.dedent) or parser.at(.eof)) break;
        if (!parser.at(.identifier)) return error.MissingName;
        const vname = parser.tokens[parser.index].lexeme;
        const vline = parser.tokens[parser.index].line;
        parser.index += 1;
        var val_expr: ast.ExprId = undefined;
        if (parser.at(.operator) and std.mem.eql(u8, parser.tokens[parser.index].lexeme, "=")) {
            parser.index += 1;
            val_expr = try parseExpressionFn(parser, module, 0);
            if (module.expressions.items[val_expr].kind == .integer) {
                next_auto = module.expressions.items[val_expr].kind.integer + 1;
            }
        } else {
            val_expr = try appendExpr(module, .{ .span = .{ .first = start, .last = parser.index, .line = vline }, .kind = .{ .integer = next_auto } });
            next_auto += 1;
        }
        try variants.append(parser.allocator, .{ .name = vname, .val_expr = val_expr });
        while (parser.at(.comment)) parser.index += 1;
        if (parser.at(.newline)) parser.index += 1;
    }
    if (parser.at(.dedent)) parser.index += 1;

    _ = visibility;
    for (variants.items) |v| {
        try module.enum_variants.append(parser.allocator, .{
            .enum_name = enum_name,
            .variant_name = v.name,
            .value = v.val_expr,
        });
    }
    try out.append(parser.allocator, .{ .span = .{ .first = start, .last = parser.index, .line = line }, .kind = .{ .transfer = "pass" } });
}

pub fn parseMatch(
    parser: anytype,
    module: *ast.Module,
    out: *std.ArrayListUnmanaged(ast.Stmt),
    start: usize,
    parseExpressionFn: fn (@TypeOf(parser), *ast.Module, u8) ParseError!ast.ExprId,
    parseSuiteFn: anytype,
) ParseError!void {
    const line = parser.tokens[start].line;
    const span = ast.Span{ .first = start, .last = start, .line = line };
    parser.index += 1; // skip 'match'
    const subject = try parseExpressionFn(parser, module, 0);
    if (!parser.at(.colon)) return error.ExpectedColon;
    parser.index += 1;
    while (parser.at(.comment)) parser.index += 1;
    if (!parser.at(.newline)) return error.UnexpectedToken;
    parser.index += 1;
    while (parser.at(.newline) or parser.at(.comment)) parser.index += 1;
    if (!parser.at(.indent)) return error.ExpectedIndent;
    parser.index += 1;

    const tmp_name = try ownedTmpName(module, "__match_{d}", .{start});
    const bind_expr = try appendExpr(module, .{ .span = span, .kind = .{ .assignment = .{ .name = tmp_name, .value = subject } } });
    try out.append(parser.allocator, .{ .span = span, .kind = .{ .expression = bind_expr } });

    const CaseArm = struct { stmt_idx: ?usize, cond: ?ast.ExprId, body_first: usize, body_count: usize, arm_line: usize };
    var arms: std.ArrayListUnmanaged(CaseArm) = .empty;
    defer arms.deinit(parser.allocator);

    while (!parser.at(.dedent) and !parser.at(.eof)) {
        while (parser.at(.newline) or parser.at(.comment)) parser.index += 1;
        if (parser.at(.dedent) or parser.at(.eof)) break;
        if (!parser.at(.identifier) or !std.mem.eql(u8, parser.tokens[parser.index].lexeme, "case")) return error.UnexpectedToken;
        const arm_line = parser.tokens[parser.index].line;
        parser.index += 1;
        var cond: ?ast.ExprId = null;
        if (parser.at(.identifier) and std.mem.eql(u8, parser.tokens[parser.index].lexeme, "_") and parser.index + 1 < parser.tokens.len and parser.tokens[parser.index + 1].kind == .colon) {
            parser.index += 1;
        } else {
            while (true) {
                const pat = try parseExpressionFn(parser, module, 33); // stop before `|` (bp 32)
                const lhs = try appendExpr(module, .{ .span = .{ .first = start, .last = parser.index, .line = arm_line }, .kind = .{ .name = tmp_name } });
                const eq = try appendExpr(module, .{ .span = .{ .first = start, .last = parser.index, .line = arm_line }, .kind = .{ .binary = .{ .op = .equal, .left = lhs, .right = pat } } });
                cond = if (cond) |prev|
                    try appendExpr(module, .{ .span = .{ .first = start, .last = parser.index, .line = arm_line }, .kind = .{ .binary = .{ .op = .logic_or, .left = prev, .right = eq } } })
                else
                    eq;
                if (parser.at(.operator) and std.mem.eql(u8, parser.tokens[parser.index].lexeme, "|")) {
                    parser.index += 1;
                    continue;
                }
                break;
            }
        }
        var stmt_idx: ?usize = null;
        if (cond != null or arms.items.len == 0) {
            stmt_idx = out.items.len;
            try out.append(parser.allocator, .{ .span = .{ .first = start, .last = start, .line = arm_line }, .kind = .{ .transfer = "pass" } });
        }
        const body = try parseSuiteFn(parser, module, parseExpressionFn);
        try arms.append(parser.allocator, .{ .stmt_idx = stmt_idx, .cond = cond, .body_first = body.first, .body_count = body.count, .arm_line = arm_line });
    }
    if (parser.at(.dedent)) parser.index += 1;

    if (arms.items.len == 0) return;
    const match_end = out.items.len;
    // Patch the reserved control slots from back to front so every `if`/`elif` precedes its body and else chain,
    // matching `parseControl` layout identically for VM, AOT, and semantic passes.
    var next_else_first: usize = 0;
    var next_else_count: usize = 0;
    var i: usize = arms.items.len;
    while (i > 0) {
        i -= 1;
        const arm = arms.items[i];
        if (arm.cond == null) {
            if (i == 0) {
                const t_expr = try appendExpr(module, .{ .span = span, .kind = .{ .boolean = true } });
                out.items[arm.stmt_idx.?] = .{ .span = .{ .first = start, .last = parser.index, .line = arm.arm_line }, .kind = .{ .control = .{
                    .keyword = "if",
                    .condition = t_expr,
                    .body_first = arm.body_first,
                    .body_count = arm.body_count,
                } } };
            } else {
                next_else_first = arm.body_first;
                next_else_count = arm.body_count;
            }
        } else {
            const idx = arm.stmt_idx.?;
            out.items[idx] = .{ .span = .{ .first = start, .last = parser.index, .line = arm.arm_line }, .kind = .{ .control = .{
                .keyword = if (i == 0) "if" else "elif",
                .condition = arm.cond,
                .body_first = arm.body_first,
                .body_count = arm.body_count,
                .else_first = next_else_first,
                .else_count = next_else_count,
            } } };
            next_else_first = idx;
            next_else_count = match_end - idx;
        }
    }
}

pub fn looksLikeTupleUnpack(parser: anytype) bool {
    var cursor = parser.index;
    var count: usize = 0;
    while (cursor < parser.tokens.len and parser.tokens[cursor].kind == .identifier) {
        count += 1;
        cursor += 1;
        if (cursor < parser.tokens.len and parser.tokens[cursor].kind == .comma) {
            cursor += 1;
            continue;
        }
        break;
    }
    return count >= 2 and cursor < parser.tokens.len and parser.tokens[cursor].kind == .operator and std.mem.eql(u8, parser.tokens[cursor].lexeme, "=");
}

pub fn parseTupleUnpack(
    parser: anytype,
    module: *ast.Module,
    out: *std.ArrayListUnmanaged(ast.Stmt),
    start: usize,
    parseExpressionFn: fn (@TypeOf(parser), *ast.Module, u8) ParseError!ast.ExprId,
) ParseError!void {
    const line = parser.tokens[start].line;
    const span = ast.Span{ .first = start, .last = start, .line = line };
    var targets: std.ArrayListUnmanaged([]const u8) = .empty;
    defer targets.deinit(parser.allocator);
    while (parser.at(.identifier)) {
        try targets.append(parser.allocator, parser.tokens[parser.index].lexeme);
        parser.index += 1;
        if (parser.at(.comma)) parser.index += 1 else break;
    }
    parser.index += 1; // skip '='
    const rhs = try parseExpressionFn(parser, module, 0);
    while (parser.at(.comment)) parser.index += 1;
    if (parser.at(.newline)) parser.index += 1;

    const tmp_name = try ownedTmpName(module, "__unpack_{d}", .{start});
    const tmp_assign = try appendExpr(module, .{ .span = span, .kind = .{ .assignment = .{ .name = tmp_name, .value = rhs } } });
    try out.append(parser.allocator, .{ .span = span, .kind = .{ .expression = tmp_assign } });
    for (targets.items, 0..) |tname, idx| {
        const obj = try appendExpr(module, .{ .span = span, .kind = .{ .name = tmp_name } });
        const idx_expr = try appendExpr(module, .{ .span = span, .kind = .{ .integer = @intCast(idx) } });
        const get_expr = try appendExpr(module, .{ .span = span, .kind = .{ .index = .{ .object = obj, .index = idx_expr } } });
        const assign = try appendExpr(module, .{ .span = span, .kind = .{ .assignment = .{ .name = tname, .value = get_expr } } });
        try out.append(parser.allocator, .{ .span = span, .kind = .{ .expression = assign } });
    }
}

pub fn emitUnpackPrefix(
    parser: anytype,
    module: *ast.Module,
    tmp_name: []const u8,
    targets: []const []const u8,
    start: usize,
    line: usize,
) ParseError!usize {
    const span = ast.Span{ .first = start, .last = start, .line = line };
    const first = module.statements.items.len;
    for (targets, 0..) |tname, idx| {
        const obj = try appendExpr(module, .{ .span = span, .kind = .{ .name = tmp_name } });
        const idx_expr = try appendExpr(module, .{ .span = span, .kind = .{ .integer = @intCast(idx) } });
        const get_expr = try appendExpr(module, .{ .span = span, .kind = .{ .index = .{ .object = obj, .index = idx_expr } } });
        const assign = try appendExpr(module, .{ .span = span, .kind = .{ .assignment = .{ .name = tname, .value = get_expr } } });
        try module.statements.append(parser.allocator, .{ .span = span, .kind = .{ .expression = assign } });
    }
    return first;
}
