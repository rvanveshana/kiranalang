const std = @import("std");
const lexer_mod = @import("kirana_lexer");
const ast = @import("kirana_ast");
const config = @import("kirana_config");
const precedence = @import("precedence.zig");
const helpers = @import("helpers.zig");

pub const ParseError = std.mem.Allocator.Error || error{ UnexpectedToken, MissingSuite, ExpectedColon, ExpectedIndent, InvalidImportOrder, MissingName, InvalidExpression, InvalidNumber, UnterminatedCall };

pub fn parseExpression(
    parser: anytype,
    module: *ast.Module,
    min_bp: u8,
    parseFormattedExpressionFn: fn (@TypeOf(parser), *ast.Module, []const u8, usize, usize) ParseError!ast.ExprId,
) ParseError!ast.ExprId {
    const start = parser.index;
    var left = try parsePrefix(parser, module, parseFormattedExpressionFn);
    while (true) {
        if (parser.at(.operator) and isAssignOp(parser.tokens[parser.index].lexeme)) {
            if (min_bp > 1) break;
            const op_lex = parser.tokens[parser.index].lexeme;
            const target = module.expressions.items[left].kind;
            const is_member_target = switch (target) {
                .member, .index => true,
                else => false,
            };
            const name = switch (target) {
                .name => |value| value,
                .member => |value| value.name,
                .index => "",
                else => return error.InvalidExpression,
            };
            parser.index += 1;
            const rhs = try parseExpression(parser, module, 1, parseFormattedExpressionFn);
            const value = if (compoundBinaryOp(op_lex)) |bin_op|
                try appendExpr(module, .{ .span = .{ .first = start, .last = parser.index, .line = parser.tokens[start].line }, .kind = .{ .binary = .{ .op = bin_op, .left = left, .right = rhs } } })
            else
                rhs;
            left = try appendExpr(module, .{ .span = .{ .first = start, .last = parser.index, .line = parser.tokens[start].line }, .kind = .{ .assignment = .{ .name = name, .value = value, .target = if (is_member_target) left else null } } });
            continue;
        }
        if (parser.word("if") and min_bp <= 5) {
            parser.index += 1;
            const cond = try parseExpression(parser, module, 6, parseFormattedExpressionFn);
            if (!parser.word("else")) return error.UnexpectedToken;
            parser.index += 1;
            const else_expr = try parseExpression(parser, module, 5, parseFormattedExpressionFn);
            left = try appendExpr(module, .{ .span = .{ .first = start, .last = parser.index, .line = parser.tokens[start].line }, .kind = .{ .ternary = .{ .cond = cond, .then_expr = left, .else_expr = else_expr } } });
            continue;
        }
        if (parser.at(.dot)) {
            parser.index += 1;
            if (!parser.at(.identifier)) return error.MissingName;
            const member_name = parser.tokens[parser.index].lexeme;
            parser.index += 1;
            left = try appendExpr(module, .{ .span = .{ .first = start, .last = parser.index, .line = parser.tokens[start].line }, .kind = .{ .member = .{ .object = left, .name = member_name } } });
            continue;
        }
        if (parser.at(.l_paren)) {
            if (90 < min_bp) break;
            parser.index += 1;
            var arguments: std.ArrayListUnmanaged(ast.ExprId) = .empty;
            var keyword_names: std.ArrayListUnmanaged([]const u8) = .empty;
            defer arguments.deinit(parser.allocator);
            defer keyword_names.deinit(parser.allocator);
            while (parser.at(.comment)) parser.index += 1;
            while (!parser.at(.r_paren)) {
                const argument = try parseExpression(parser, module, 0, parseFormattedExpressionFn);
                const argument_kind = module.expressions.items[argument].kind;
                if (argument_kind == .assignment and argument_kind.assignment.target == null) {
                    try keyword_names.append(parser.allocator, argument_kind.assignment.name);
                    try arguments.append(parser.allocator, argument_kind.assignment.value);
                } else try arguments.append(parser.allocator, argument);
                while (parser.at(.comment)) parser.index += 1;
                if (parser.at(.comma)) {
                    parser.index += 1;
                    while (parser.at(.comment)) parser.index += 1;
                } else if (!parser.at(.r_paren)) return error.UnterminatedCall;
            }
            parser.index += 1;
            const first_arg = module.call_args.items.len;
            try module.call_args.appendSlice(parser.allocator, arguments.items);
            const keyword_first = module.call_keywords.items.len;
            try module.call_keywords.appendSlice(parser.allocator, keyword_names.items);
            left = try appendExpr(module, .{ .span = .{ .first = start, .last = parser.index, .line = parser.tokens[start].line }, .kind = .{ .call = .{ .callee = left, .first_arg = first_arg, .arg_count = arguments.items.len, .keyword_first = keyword_first, .keyword_count = keyword_names.items.len } } });
            continue;
        }
        if (parser.at(.l_bracket)) {
            parser.index += 1;
            if (parser.at(.colon)) {
                parser.index += 1;
                const finish = if (parser.at(.r_bracket)) null else try parseExpression(parser, module, 0, parseFormattedExpressionFn);
                if (!parser.at(.r_bracket)) return error.UnexpectedToken;
                parser.index += 1;
                left = try appendExpr(module, .{ .span = .{ .first = start, .last = parser.index, .line = parser.tokens[start].line }, .kind = .{ .slice = .{ .object = left, .start = null, .end = finish } } });
                continue;
            }
            const index = try parseExpression(parser, module, 0, parseFormattedExpressionFn);
            if (parser.at(.colon)) {
                parser.index += 1;
                const finish = if (parser.at(.r_bracket)) null else try parseExpression(parser, module, 0, parseFormattedExpressionFn);
                if (!parser.at(.r_bracket)) return error.UnexpectedToken;
                parser.index += 1;
                left = try appendExpr(module, .{ .span = .{ .first = start, .last = parser.index, .line = parser.tokens[start].line }, .kind = .{ .slice = .{ .object = left, .start = index, .end = finish } } });
            } else {
                if (!parser.at(.r_bracket)) return error.UnexpectedToken;
                parser.index += 1;
                left = try appendExpr(module, .{ .span = .{ .first = start, .last = parser.index, .line = parser.tokens[start].line }, .kind = .{ .index = .{ .object = left, .index = index } } });
            }
            continue;
        }
        if (parser.word("not") and parser.index + 1 < parser.tokens.len) {
            const next_tok = parser.tokens[parser.index + 1];
            const next_kw = if (next_tok.kind == .keyword) config.keywordCanonicalFor(parser.language, next_tok.lexeme) orelse next_tok.lexeme else next_tok.lexeme;
            if (std.mem.eql(u8, next_kw, "in")) {
                if (30 < min_bp) break;
                parser.index += 2;
                const right = try parseExpression(parser, module, 31, parseFormattedExpressionFn);
                const inner = try appendExpr(module, .{ .span = .{ .first = start, .last = parser.index, .line = parser.tokens[start].line }, .kind = .{ .binary = .{ .op = .in_op, .left = left, .right = right } } });
                left = try appendExpr(module, .{ .span = .{ .first = start, .last = parser.index, .line = parser.tokens[start].line }, .kind = .{ .unary = .{ .op = .not, .operand = inner } } });
                continue;
            }
        }
        if (parser.word("is") and parser.index + 1 < parser.tokens.len) {
            const next_tok = parser.tokens[parser.index + 1];
            const next_kw = if (next_tok.kind == .keyword) config.keywordCanonicalFor(parser.language, next_tok.lexeme) orelse next_tok.lexeme else next_tok.lexeme;
            if (std.mem.eql(u8, next_kw, "not")) {
                if (30 < min_bp) break;
                parser.index += 2;
                const right = try parseExpression(parser, module, 31, parseFormattedExpressionFn);
                const inner = try appendExpr(module, .{ .span = .{ .first = start, .last = parser.index, .line = parser.tokens[start].line }, .kind = .{ .binary = .{ .op = .is, .left = left, .right = right } } });
                left = try appendExpr(module, .{ .span = .{ .first = start, .last = parser.index, .line = parser.tokens[start].line }, .kind = .{ .unary = .{ .op = .not, .operand = inner } } });
                continue;
            }
        }
        const info = precedence.binaryInfo(parser) orelse break;
        if (info.left_bp < min_bp) break;
        parser.index += 1;
        const right = try parseExpression(parser, module, info.right_bp, parseFormattedExpressionFn);
        left = try appendExpr(module, .{ .span = .{ .first = start, .last = parser.index, .line = parser.tokens[start].line }, .kind = .{ .binary = .{ .op = info.op, .left = left, .right = right } } });
    }
    return left;
}

fn parsePrefix(
    parser: anytype,
    module: *ast.Module,
    parseFormattedExpressionFn: fn (@TypeOf(parser), *ast.Module, []const u8, usize, usize) ParseError!ast.ExprId,
) ParseError!ast.ExprId {
    const token = parser.tokens[parser.index];
    const start = parser.index;
    if (parser.word("spawn") or parser.word("wait")) {
        const is_spawn = parser.word("spawn");
        parser.index += 1;
        const operand = try parseExpression(parser, module, 80, parseFormattedExpressionFn);
        return appendExpr(module, .{ .span = .{ .first = start, .last = parser.index, .line = token.line }, .kind = if (is_spawn) .{ .spawn = operand } else .{ .wait = operand } });
    }
    if (parser.word("function")) return parseLambda(parser, module, start, parseFormattedExpressionFn);
    if (isPythonLambdaStart(parser)) return parsePythonLambda(parser, module, start, parseFormattedExpressionFn);
    if (parser.at(.operator) and (std.mem.eql(u8, token.lexeme, "-") or std.mem.eql(u8, token.lexeme, "+") or std.mem.eql(u8, token.lexeme, "~"))) {
        parser.index += 1;
        const operand = try parseExpression(parser, module, 80, parseFormattedExpressionFn);
        if (std.mem.eql(u8, token.lexeme, "+")) return operand;
        const uop: ast.UnaryOp = if (std.mem.eql(u8, token.lexeme, "~")) .bit_not else .negate;
        return appendExpr(module, .{ .span = .{ .first = start, .last = parser.index, .line = token.line }, .kind = .{ .unary = .{ .op = uop, .operand = operand } } });
    }
    if (parser.word("not")) {
        parser.index += 1;
        const operand = try parseExpression(parser, module, 25, parseFormattedExpressionFn);
        return appendExpr(module, .{ .span = .{ .first = start, .last = parser.index, .line = token.line }, .kind = .{ .unary = .{ .op = .not, .operand = operand } } });
    }
    if (token.kind == .string and token.lexeme.len > 1 and (token.lexeme[0] == 'f' or token.lexeme[0] == 'F')) {
        return parseFormattedString(parser, module, start, parseFormattedExpressionFn);
    }
    if (parser.at(.l_paren) or parser.at(.l_bracket) or parser.at(.l_brace)) {
        return @import("parser_collections.zig").parse(parser, module, parseExpression, parseFormattedExpressionFn);
    }

    parser.index += 1;
    const kind: ast.Expr.Kind = switch (token.kind) {
        .number => parseNumberLiteral(token.lexeme) catch return error.InvalidNumber,
        .string => .{ .string = token.lexeme },
        .identifier => .{ .name = token.lexeme },
        .keyword => blk: {
            const canonical = config.keywordCanonicalFor(parser.language, token.lexeme) orelse token.lexeme;
            if (std.mem.eql(u8, canonical, "true")) break :blk .{ .boolean = true };
            if (std.mem.eql(u8, canonical, "false")) break :blk .{ .boolean = false };
            if (std.mem.eql(u8, canonical, "none")) break :blk .none;
            return error.InvalidExpression;
        },
        else => return error.InvalidExpression,
    };
    return appendExpr(module, .{ .span = .{ .first = start, .last = parser.index, .line = token.line }, .kind = kind });
}

fn parseFormattedString(
    parser: anytype,
    module: *ast.Module,
    start: usize,
    parseFormattedExpressionFn: fn (@TypeOf(parser), *ast.Module, []const u8, usize, usize) ParseError!ast.ExprId,
) ParseError!ast.ExprId {
    const token = parser.tokens[parser.index];
    const raw = token.lexeme;
    const triple = raw.len >= 8 and raw[1] == raw[2] and raw[2] == raw[3];
    const content_start: usize = if (triple) 4 else 2;
    const trim: usize = if (triple) 3 else 1;
    if (raw.len < content_start + trim or raw[raw.len - trim] != raw[content_start - 1]) return error.InvalidExpression;
    const content_end = raw.len - trim;
    const first_arg = module.format_args.items.len;
    var argument_count: usize = 0;
    var cursor = content_start;
    while (cursor < content_end) {
        if (raw[cursor] == '{') {
            if (cursor + 1 < content_end and raw[cursor + 1] == '{') {
                cursor += 2;
                continue;
            }
            const expression_start = cursor + 1;
            const close = helpers.formattedPlaceholderEnd(raw, expression_start, content_end) orelse return error.InvalidExpression;
            if (close == expression_start) return error.InvalidExpression;
            const expression = raw[expression_start..close];
            const expression_end = helpers.formatExpressionEnd(expression);
            if (expression_end == 0) return error.InvalidExpression;
            const expression_id = try parseFormattedExpressionFn(parser, module, expression[0..expression_end], start, token.line);
            try module.format_args.append(parser.allocator, expression_id);
            argument_count += 1;
            cursor = close + 1;
        } else if (raw[cursor] == '}') {
            if (cursor + 1 < content_end and raw[cursor + 1] == '}') {
                cursor += 2;
                continue;
            }
            return error.InvalidExpression;
        } else cursor += 1;
    }
    parser.index += 1;
    return appendExpr(module, .{ .span = .{ .first = start, .last = parser.index, .line = token.line }, .kind = .{ .formatted_string = .{ .template = raw, .first_arg = first_arg, .arg_count = argument_count } } });
}

fn isPythonLambdaStart(parser: anytype) bool {
    const t = parser.tokens[parser.index];
    if (t.kind != .identifier or !std.mem.eql(u8, t.lexeme, "lambda")) return false;
    var i = parser.index + 1;
    if (i < parser.tokens.len and parser.tokens[i].kind == .colon) return true;
    while (i < parser.tokens.len) {
        if (parser.tokens[i].kind != .identifier) return false;
        i += 1;
        if (i < parser.tokens.len and parser.tokens[i].kind == .comma) {
            i += 1;
            continue;
        }
        return i < parser.tokens.len and parser.tokens[i].kind == .colon;
    }
    return false;
}

fn parsePythonLambda(
    parser: anytype,
    module: *ast.Module,
    start: usize,
    parseFormattedExpressionFn: fn (@TypeOf(parser), *ast.Module, []const u8, usize, usize) ParseError!ast.ExprId,
) ParseError!ast.ExprId {
    parser.index += 1; // consume 'lambda'
    const first = module.parameters.items.len;
    while (!parser.at(.colon)) {
        if (!parser.at(.identifier)) return error.MissingName;
        const p = parser.tokens[parser.index];
        parser.index += 1;
        try module.parameters.append(parser.allocator, .{ .name = p.lexeme, .annotation = null, .span = .{ .first = parser.index - 1, .last = parser.index, .line = p.line } });
        if (parser.at(.comma)) parser.index += 1 else if (!parser.at(.colon)) return error.ExpectedColon;
    }
    parser.index += 1; // consume ':'
    const count = module.parameters.items.len - first;
    const body = try parseExpression(parser, module, 0, parseFormattedExpressionFn);
    return appendExpr(module, .{ .span = .{ .first = start, .last = parser.index, .line = parser.tokens[start].line }, .kind = .{ .lambda = .{ .params_first = first, .params_count = count, .body = body } } });
}

fn parseLambda(
    parser: anytype,
    module: *ast.Module,
    start: usize,
    parseFormattedExpressionFn: fn (@TypeOf(parser), *ast.Module, []const u8, usize, usize) ParseError!ast.ExprId,
) ParseError!ast.ExprId {
    parser.index += 1;
    const first = module.parameters.items.len;
    if (!parser.at(.l_paren)) return error.UnexpectedToken;
    parser.index += 1;
    while (!parser.at(.r_paren)) {
        if (!parser.at(.identifier)) return error.MissingName;
        const p = parser.tokens[parser.index];
        parser.index += 1;
        var annotation: ?[]const u8 = null;
        if (parser.at(.colon)) {
            parser.index += 1;
            if (!parser.at(.identifier)) return error.MissingName;
            annotation = parser.tokens[parser.index].lexeme;
            parser.index += 1;
        }
        try module.parameters.append(parser.allocator, .{ .name = p.lexeme, .annotation = annotation, .span = .{ .first = parser.index - 1, .last = parser.index, .line = p.line } });
        if (parser.at(.comma)) parser.index += 1 else if (!parser.at(.r_paren)) return error.UnexpectedToken;
    }
    parser.index += 1;
    if (parser.at(.arrow)) {
        parser.index += 1;
        if (!parser.at(.identifier)) return error.MissingName;
        parser.index += 1;
    }
    if (!parser.at(.fat_arrow)) return error.MissingSuite;
    parser.index += 1;
    const body = try parseExpression(parser, module, 0, parseFormattedExpressionFn);
    return appendExpr(module, .{ .span = .{ .first = start, .last = parser.index, .line = parser.tokens[start].line }, .kind = .{ .lambda = .{ .params_first = first, .params_count = module.parameters.items.len - first, .body = body } } });
}

fn isAssignOp(lex: []const u8) bool {
    return std.mem.eql(u8, lex, "=") or compoundBinaryOp(lex) != null;
}

fn compoundBinaryOp(lex: []const u8) ?ast.BinaryOp {
    if (std.mem.eql(u8, lex, "+=")) return .add;
    if (std.mem.eql(u8, lex, "-=")) return .subtract;
    if (std.mem.eql(u8, lex, "*=")) return .multiply;
    if (std.mem.eql(u8, lex, "/=")) return .divide;
    if (std.mem.eql(u8, lex, "//=")) return .floor_div;
    if (std.mem.eql(u8, lex, "%=")) return .modulo;
    if (std.mem.eql(u8, lex, "**=")) return .power;
    if (std.mem.eql(u8, lex, "|=")) return .bit_or;
    if (std.mem.eql(u8, lex, "&=")) return .bit_and;
    if (std.mem.eql(u8, lex, "^=")) return .bit_xor;
    if (std.mem.eql(u8, lex, "<<=")) return .shl;
    if (std.mem.eql(u8, lex, ">>=")) return .shr;
    return null;
}

fn parseNumberLiteral(lexeme: []const u8) !ast.Expr.Kind {
    var buf: [128]u8 = undefined;
    var len: usize = 0;
    var is_float = false;
    const has_radix = lexeme.len >= 2 and lexeme[0] == '0' and (lexeme[1] == 'x' or lexeme[1] == 'X' or lexeme[1] == 'b' or lexeme[1] == 'B' or lexeme[1] == 'o' or lexeme[1] == 'O');
    for (lexeme) |ch| {
        if (ch == '_') continue;
        if (!has_radix and (ch == '.' or ch == 'e' or ch == 'E')) is_float = true;
        if (len >= buf.len) return error.InvalidNumber;
        buf[len] = ch;
        len += 1;
    }
    const clean = buf[0..len];
    if (has_radix) {
        const radix: u8 = switch (clean[1]) {
            'x', 'X' => 16,
            'b', 'B' => 2,
            'o', 'O' => 8,
            else => return error.InvalidNumber,
        };
        return .{ .integer = try std.fmt.parseInt(i64, clean[2..], radix) };
    }
    if (is_float) return .{ .float = try std.fmt.parseFloat(f64, clean) };
    return .{ .integer = try std.fmt.parseInt(i64, clean, 10) };
}

fn appendExpr(module: *ast.Module, expression: ast.Expr) ParseError!ast.ExprId {
    const id: ast.ExprId = @intCast(module.expressions.items.len);
    try module.expressions.append(module.allocator, expression);
    return id;
}
