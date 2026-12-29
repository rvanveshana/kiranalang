const std = @import("std");
const ast = @import("kirana_ast");
const config = @import("kirana_config");
const parser_simple_statements = @import("parser_simple_statements.zig");

pub const ParseError = std.mem.Allocator.Error || error{ UnexpectedToken, MissingSuite, ExpectedColon, ExpectedIndent, InvalidImportOrder, MissingName, InvalidExpression, InvalidNumber, UnterminatedCall };

pub fn parseStatement(
    parser: anytype,
    module: *ast.Module,
    out: *std.ArrayListUnmanaged(ast.Stmt),
    parseExpressionFn: fn (@TypeOf(parser), *ast.Module, u8) ParseError!ast.ExprId,
) ParseError!void {
    const start = parser.index;
    var visibility: ast.Visibility = .public;
    if (parser.word("public") or parser.word("private") or parser.word("protected") or parser.word("internal")) {
        visibility = if (parser.word("private")) .private else if (parser.word("protected")) .protected else if (parser.word("internal")) .internal else .public;
        parser.index += 1;
    }

    if (parser.word("from")) {
        try parseFromImport(parser, module, out, start);
    } else if (parser.word("import")) {
        try parseDirectImport(parser, module, out, start);
    } else if (parser.word("class")) {
        try parseClass(parser, module, out, start, visibility, parseExpressionFn);
    } else if (parser.at(.identifier) and std.mem.eql(u8, parser.tokens[parser.index].lexeme, "enum") and parser.index + 1 < parser.tokens.len and parser.tokens[parser.index + 1].kind == .identifier) {
        try @import("parser_sugar.zig").parseEnum(parser, module, out, start, visibility, parseExpressionFn);
    } else if (parser.at(.identifier) and std.mem.eql(u8, parser.tokens[parser.index].lexeme, "match") and parser.index + 1 < parser.tokens.len and parser.tokens[parser.index + 1].kind != .operator) {
        try @import("parser_sugar.zig").parseMatch(parser, module, out, start, parseExpressionFn, parseSuite);
    } else if (parser.at(.identifier) and std.mem.eql(u8, parser.tokens[parser.index].lexeme, "assert") and parser.index + 1 < parser.tokens.len and parser.tokens[parser.index + 1].kind != .operator) {
        try @import("parser_sugar.zig").parseAssert(parser, module, out, start, parseExpressionFn);
    } else if (parser.word("function")) {
        try parseFunction(parser, module, out, start, visibility, parseExpressionFn);
    } else if (parser.word("with")) {
        const statement_index = out.items.len;
        try out.append(parser.allocator, .{ .span = .{ .first = start, .last = start, .line = parser.tokens[start].line }, .kind = .{ .transfer = "pass" } });
        parser.index += 1;
        const value = try parseExpressionFn(parser, module, 0);
        var binding: ?[]const u8 = null;
        if (parser.word("as")) {
            parser.index += 1;
            if (!parser.at(.identifier)) return error.MissingName;
            binding = parser.tokens[parser.index].lexeme;
            parser.index += 1;
        }
        const body = try parseSuite(parser, module, parseExpressionFn);
        out.items[statement_index] = .{ .span = .{ .first = start, .last = parser.index, .line = parser.tokens[start].line }, .kind = .{ .context = .{ .value = value, .binding = binding, .body_first = body.first, .body_count = body.count } } };
    } else if (parser.word("return")) {
        try parser_simple_statements.parseReturn(parser, module, out, start, parseExpressionFn);
    } else if (parser.word("yield")) {
        try parser_simple_statements.parseYield(parser, module, out, start, parseExpressionFn);
    } else if (parser.word("break") or parser.word("continue") or parser.word("pass") or parser.word("raise")) {
        try parser_simple_statements.parseTransfer(parser, module, out, start, parseExpressionFn);
    } else if (isControl(parser)) {
        try parseControl(parser, module, out, start, parseExpressionFn);
    } else if (parser.at(.identifier) and parser.index + 1 < parser.tokens.len and parser.tokens[parser.index + 1].kind == .colon) {
        try parser_simple_statements.parseTypedAssignment(parser, module, out, start, parseExpressionFn);
    } else if (@import("parser_sugar.zig").looksLikeTupleUnpack(parser)) {
        try @import("parser_sugar.zig").parseTupleUnpack(parser, module, out, start, parseExpressionFn);
    } else {
        const value = try parseExpressionFn(parser, module, 0);
        while (parser.at(.comment)) parser.index += 1;
        if (parser.at(.newline)) parser.index += 1;
        try out.append(parser.allocator, .{ .span = .{ .first = start, .last = parser.index, .line = parser.tokens[start].line }, .kind = .{ .expression = value } });
    }
}

pub fn parseTypeAnnotation(parser: anytype, module: *ast.Module) ParseError![]const u8 {
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    defer buf.deinit(parser.allocator);
    try parseTypeTerm(parser, &buf);
    while (parser.at(.operator) and std.mem.eql(u8, parser.tokens[parser.index].lexeme, "|")) {
        parser.index += 1;
        try buf.appendSlice(parser.allocator, " | ");
        try parseTypeTerm(parser, &buf);
    }
    const owned = try buf.toOwnedSlice(parser.allocator);
    module.type_names.append(parser.allocator, owned) catch |err| {
        parser.allocator.free(owned);
        return err;
    };
    return module.type_names.items[module.type_names.items.len - 1];
}

fn parseTypeTerm(parser: anytype, buf: *std.ArrayListUnmanaged(u8)) ParseError!void {
    if (!parser.at(.identifier) and !(parser.at(.keyword) and parser.word("none"))) return error.MissingName;
    try buf.appendSlice(parser.allocator, parser.tokens[parser.index].lexeme);
    parser.index += 1;
    if (parser.at(.l_bracket)) {
        // Leave empty `[]` for legacy typed array syntax (`x: int[] = [...]`)
        if (parser.index + 1 < parser.tokens.len and parser.tokens[parser.index + 1].kind == .r_bracket) return;
        parser.index += 1;
        try buf.append(parser.allocator, '[');
        var arg_idx: usize = 0;
        while (!parser.at(.r_bracket)) : (arg_idx += 1) {
            if (arg_idx > 0) try buf.appendSlice(parser.allocator, ", ");
            try parseTypeTerm(parser, buf);
            while (parser.at(.operator) and std.mem.eql(u8, parser.tokens[parser.index].lexeme, "|")) {
                parser.index += 1;
                try buf.appendSlice(parser.allocator, " | ");
                try parseTypeTerm(parser, buf);
            }
            if (parser.at(.comma)) {
                parser.index += 1;
            } else if (!parser.at(.r_bracket)) {
                return error.UnexpectedToken;
            }
        }
        if (arg_idx == 0) return error.UnexpectedToken;
        parser.index += 1;
        try buf.append(parser.allocator, ']');
    }
    if (parser.at(.operator) and std.mem.eql(u8, parser.tokens[parser.index].lexeme, "?")) {
        parser.index += 1;
        try buf.append(parser.allocator, '?');
    }
}

fn parseClass(
    parser: anytype,
    module: *ast.Module,
    out: *std.ArrayListUnmanaged(ast.Stmt),
    start: usize,
    visibility: ast.Visibility,
    parseExpressionFn: fn (@TypeOf(parser), *ast.Module, u8) ParseError!ast.ExprId,
) ParseError!void {
    parser.index += 1;
    if (!parser.at(.identifier)) return error.MissingName;
    const name = parser.tokens[parser.index].lexeme;
    parser.index += 1;
    var base: ?[]const u8 = null;
    if (parser.at(.l_paren)) {
        parser.index += 1;
        if (!parser.at(.r_paren)) {
            if (!parser.at(.identifier)) return error.MissingName;
            base = parser.tokens[parser.index].lexeme;
            parser.index += 1;
        }
        if (!parser.at(.r_paren)) return error.UnexpectedToken;
        parser.index += 1;
    }
    const decorators_first = parser.pending_decorators_first;
    const decorators_count = module.decorators.items.len - decorators_first;
    parser.pending_decorators_first = module.decorators.items.len;
    const statement_index = out.items.len;
    try out.append(parser.allocator, .{ .span = .{ .first = start, .last = start, .line = parser.tokens[start].line }, .kind = .{ .transfer = "pass" } });
    const body = try parseSuite(parser, module, parseExpressionFn);
    out.items[statement_index] = .{ .span = .{ .first = start, .last = parser.index, .line = parser.tokens[start].line }, .kind = .{ .class_decl = .{ .name = name, .base = base, .body_first = body.first, .body_count = body.count, .decorators_first = decorators_first, .decorators_count = decorators_count, .visibility = visibility } } };
}

fn parseModulePath(parser: anytype, module: *ast.Module) ParseError![]const u8 {
    if (!parser.at(.identifier)) return error.InvalidImportOrder;
    var module_path = std.ArrayListUnmanaged(u8).empty;
    defer module_path.deinit(parser.allocator);
    try module_path.appendSlice(parser.allocator, parser.tokens[parser.index].lexeme);
    parser.index += 1;
    while (parser.at(.dot)) {
        parser.index += 1;
        if (!parser.at(.identifier)) return error.InvalidImportOrder;
        try module_path.append(parser.allocator, '.');
        try module_path.appendSlice(parser.allocator, parser.tokens[parser.index].lexeme);
        parser.index += 1;
    }
    const owned_module = try module_path.toOwnedSlice(parser.allocator);
    module.import_modules.append(parser.allocator, owned_module) catch |err| {
        parser.allocator.free(owned_module);
        return err;
    };
    return module.import_modules.items[module.import_modules.items.len - 1];
}

fn parseDirectImport(parser: anytype, module: *ast.Module, out: *std.ArrayListUnmanaged(ast.Stmt), start: usize) ParseError!void {
    parser.index += 1; // skip 'import'
    const stored_module = try parseModulePath(parser, module);
    var alias: ?[]const u8 = null;
    if (parser.word("as")) {
        parser.index += 1;
        if (!parser.at(.identifier)) return error.MissingName;
        alias = parser.tokens[parser.index].lexeme;
        parser.index += 1;
    }
    while (parser.at(.comment)) parser.index += 1;
    if (parser.at(.newline)) parser.index += 1;
    try out.append(parser.allocator, .{ .span = .{ .first = start, .last = parser.index, .line = parser.tokens[start].line }, .kind = .{ .import = .{ .module = stored_module, .names_first = module.import_names.items.len, .names_count = 0, .alias = alias } } });
}

fn parseFromImport(parser: anytype, module: *ast.Module, out: *std.ArrayListUnmanaged(ast.Stmt), start: usize) ParseError!void {
    parser.index += 1; // skip 'from'
    const stored_module = try parseModulePath(parser, module);
    if (!parser.word("import")) return error.InvalidImportOrder;
    parser.index += 1;
    const first = module.import_names.items.len;
    const parenthesized = parser.at(.l_paren);
    if (parenthesized) parser.index += 1;
    while (if (parenthesized) (!parser.at(.r_paren) and !parser.at(.eof)) else (!parser.at(.newline) and !parser.at(.eof) and !parser.at(.comment))) {
        if (parenthesized) {
            while (parser.at(.newline) or parser.at(.comment) or parser.at(.indent) or parser.at(.dedent)) parser.index += 1;
            if (parser.at(.r_paren) or parser.at(.eof)) break;
        }
        if (!parser.at(.identifier)) return error.InvalidImportOrder;
        const sym_name = parser.tokens[parser.index].lexeme;
        parser.index += 1;
        var sym_alias: ?[]const u8 = null;
        if (parser.word("as")) {
            parser.index += 1;
            if (!parser.at(.identifier)) return error.MissingName;
            sym_alias = parser.tokens[parser.index].lexeme;
            parser.index += 1;
        }
        try module.import_names.append(parser.allocator, sym_name);
        try module.import_aliases.append(parser.allocator, sym_alias);
        if (parenthesized) {
            while (parser.at(.newline) or parser.at(.comment) or parser.at(.indent) or parser.at(.dedent)) parser.index += 1;
            if (parser.at(.comma)) {
                parser.index += 1;
            } else if (!parser.at(.r_paren)) {
                return error.InvalidImportOrder;
            }
        } else if (parser.at(.comma)) {
            parser.index += 1;
            if (parser.at(.newline) or parser.at(.eof) or parser.at(.comment)) break;
        } else if (!parser.at(.newline) and !parser.at(.eof) and !parser.at(.comment)) {
            return error.InvalidImportOrder;
        }
    }
    if (parenthesized) {
        if (!parser.at(.r_paren)) return error.InvalidImportOrder;
        parser.index += 1;
    }
    while (parser.at(.comment)) parser.index += 1;
    if (module.import_names.items.len == first) return error.InvalidImportOrder;
    if (parser.at(.newline)) parser.index += 1;
    try out.append(parser.allocator, .{ .span = .{ .first = start, .last = parser.index, .line = parser.tokens[start].line }, .kind = .{ .import = .{ .module = stored_module, .names_first = first, .names_count = module.import_names.items.len - first } } });
}

fn parseFunction(
    parser: anytype,
    module: *ast.Module,
    out: *std.ArrayListUnmanaged(ast.Stmt),
    start: usize,
    visibility: ast.Visibility,
    parseExpressionFn: fn (@TypeOf(parser), *ast.Module, u8) ParseError!ast.ExprId,
) ParseError!void {
    parser.index += 1;
    if (!parser.at(.identifier)) return error.MissingName;
    const name = parser.tokens[parser.index].lexeme;
    parser.index += 1;
    const params_first = module.parameters.items.len;
    if (parser.at(.l_paren)) {
        parser.index += 1;
        while (!parser.at(.r_paren)) {
            var parameter_kind: ast.ParameterKind = .positional;
            if (parser.at(.operator) and std.mem.eql(u8, parser.tokens[parser.index].lexeme, "**")) {
                parameter_kind = .keyword_variadic;
                parser.index += 1;
            } else if (parser.at(.operator) and std.mem.eql(u8, parser.tokens[parser.index].lexeme, "*")) {
                parameter_kind = .variadic;
                parser.index += 1;
                if (parser.at(.operator) and std.mem.eql(u8, parser.tokens[parser.index].lexeme, "*")) {
                    parameter_kind = .keyword_variadic;
                    parser.index += 1;
                }
            }
            if (!parser.at(.identifier)) return error.MissingName;
            const pstart = parser.index;
            const pname = parser.tokens[parser.index].lexeme;
            parser.index += 1;
            var annotation: ?[]const u8 = null;
            if (parser.at(.colon)) {
                parser.index += 1;
                annotation = try parseTypeAnnotation(parser, module);
            }
            var default_value: ?i64 = null;
            var default_expr: ?ast.ExprId = null;
            if (parser.at(.operator) and std.mem.eql(u8, parser.tokens[parser.index].lexeme, "=")) {
                parser.index += 1;
                const def_id = try parseExpressionFn(parser, module, 0);
                default_expr = def_id;
                const def_kind = module.expressions.items[def_id].kind;
                if (def_kind == .integer) {
                    default_value = def_kind.integer;
                } else if (def_kind == .unary and def_kind.unary.op == .negate and module.expressions.items[def_kind.unary.operand].kind == .integer) {
                    default_value = -module.expressions.items[def_kind.unary.operand].kind.integer;
                }
            }
            try module.parameters.append(parser.allocator, .{ .name = pname, .annotation = annotation, .span = .{ .first = pstart, .last = parser.index, .line = parser.tokens[pstart].line }, .default_value = default_value, .default_expr = default_expr, .kind = parameter_kind });
            if (parser.at(.comma)) parser.index += 1 else if (!parser.at(.r_paren)) return error.UnexpectedToken;
        }
        parser.index += 1;
    }
    const params_count = module.parameters.items.len - params_first;
    var return_type: ?[]const u8 = null;
    if (parser.at(.arrow)) {
        parser.index += 1;
        return_type = try parseTypeAnnotation(parser, module);
    }
    const decorators_first = parser.pending_decorators_first;
    const decorators_count = module.decorators.items.len - decorators_first;
    parser.pending_decorators_first = module.decorators.items.len;
    const statement_index = out.items.len;
    try out.append(parser.allocator, .{ .span = .{ .first = start, .last = start, .line = parser.tokens[start].line }, .kind = .{ .transfer = "pass" } });
    const body = try parseSuite(parser, module, parseExpressionFn);
    out.items[statement_index] = .{ .span = .{ .first = start, .last = parser.index, .line = parser.tokens[start].line }, .kind = .{ .function = .{ .name = name, .params_first = params_first, .params_count = params_count, .return_type = return_type, .body_first = body.first, .body_count = body.count, .decorators_first = decorators_first, .decorators_count = decorators_count, .visibility = visibility } } };
}

fn parseControl(
    parser: anytype,
    module: *ast.Module,
    out: *std.ArrayListUnmanaged(ast.Stmt),
    start: usize,
    parseExpressionFn: fn (@TypeOf(parser), *ast.Module, u8) ParseError!ast.ExprId,
) ParseError!void {
    const keyword = config.keywordCanonicalFor(parser.language, parser.tokens[parser.index].lexeme) orelse parser.tokens[parser.index].lexeme;
    parser.index += 1;
    const statement_index = out.items.len;
    try out.append(parser.allocator, .{ .span = .{ .first = start, .last = start, .line = parser.tokens[start].line }, .kind = .{ .transfer = "" } });
    if (std.mem.eql(u8, keyword, "try")) {
        const body = try parseSuite(parser, module, parseExpressionFn);
        const clauses_first = module.except_clauses.items.len;
        while (parser.word("except")) {
            parser.index += 1;
            var clause_binding: ?[]const u8 = null;
            var clause_match: ?ast.ExprId = null;
            var clause_type: ?[]const u8 = null;
            if (parser.at(.number)) {
                clause_match = try parseExpressionFn(parser, module, 0);
            } else if (parser.word("as")) {
                parser.index += 1;
                if (!parser.at(.identifier)) return error.MissingName;
                clause_binding = parser.tokens[parser.index].lexeme;
                parser.index += 1;
            } else if (parser.at(.identifier)) {
                const name = parser.tokens[parser.index].lexeme;
                parser.index += 1;
                if (parser.word("as")) {
                    parser.index += 1;
                    if (!parser.at(.identifier)) return error.MissingName;
                    clause_type = name;
                    clause_binding = parser.tokens[parser.index].lexeme;
                    parser.index += 1;
                } else if (name.len != 0 and name[0] >= 'A' and name[0] <= 'Z') clause_type = name else clause_binding = name;
            }
            while (!parser.at(.colon) and !parser.at(.newline) and !parser.at(.eof)) parser.index += 1;
            const except_body = try parseSuite(parser, module, parseExpressionFn);
            try module.except_clauses.append(parser.allocator, .{
                .first = except_body.first,
                .count = except_body.count,
                .binding = clause_binding,
                .match_expr = clause_match,
                .exc_type = clause_type,
            });
        }
        const clauses_count = module.except_clauses.items.len - clauses_first;
        const first_clause = if (clauses_count > 0) module.except_clauses.items[clauses_first] else ast.ExceptClause{ .first = 0, .count = 0 };
        var finally_first: usize = 0;
        var finally_count: usize = 0;
        if (parser.word("finally")) {
            parser.index += 1;
            const finally_body = try parseSuite(parser, module, parseExpressionFn);
            finally_first = finally_body.first;
            finally_count = finally_body.count;
        }
        out.items[statement_index] = .{ .span = .{ .first = start, .last = parser.index, .line = parser.tokens[start].line }, .kind = .{ .try_stmt = .{
            .body_first = body.first,
            .body_count = body.count,
            .except_first = first_clause.first,
            .except_count = first_clause.count,
            .except_binding = first_clause.binding,
            .except_match = first_clause.match_expr,
            .except_type = first_clause.exc_type,
            .except_clauses_first = clauses_first,
            .except_clauses_count = clauses_count,
            .finally_first = finally_first,
            .finally_count = finally_count,
        } } };
        return;
    }
    if (std.mem.eql(u8, keyword, "for")) {
        if (!parser.at(.identifier)) return error.MissingName;
        var targets: std.ArrayListUnmanaged([]const u8) = .empty;
        defer targets.deinit(parser.allocator);
        try targets.append(parser.allocator, parser.tokens[parser.index].lexeme);
        parser.index += 1;
        while (parser.at(.comma)) {
            parser.index += 1;
            if (!parser.at(.identifier)) return error.MissingName;
            try targets.append(parser.allocator, parser.tokens[parser.index].lexeme);
            parser.index += 1;
        }
        if (!parser.word("in")) return error.UnexpectedToken;
        parser.index += 1;
        const iterable = try parseExpressionFn(parser, module, 0);
        if (targets.items.len == 1) {
            const body = try parseSuite(parser, module, parseExpressionFn);
            out.items[statement_index] = .{ .span = .{ .first = start, .last = parser.index, .line = parser.tokens[start].line }, .kind = .{ .control = .{ .keyword = keyword, .condition = null, .body_first = body.first, .body_count = body.count, .target = targets.items[0], .iterable = iterable } } };
        } else {
            const tmp_name = try std.fmt.allocPrint(module.allocator, "__for_unpack_{d}", .{start});
            try module.type_names.append(module.allocator, tmp_name);
            const prefix_first = try @import("parser_sugar.zig").emitUnpackPrefix(parser, module, tmp_name, targets.items, start, parser.tokens[start].line);
            const body = try parseSuite(parser, module, parseExpressionFn);
            out.items[statement_index] = .{ .span = .{ .first = start, .last = parser.index, .line = parser.tokens[start].line }, .kind = .{ .control = .{ .keyword = keyword, .condition = null, .body_first = prefix_first, .body_count = (body.first + body.count) - prefix_first, .target = tmp_name, .iterable = iterable } } };
        }
        return;
    }
    var condition: ?ast.ExprId = null;
    if (!parser.at(.colon)) condition = try parseExpressionFn(parser, module, 0);
    const body = try parseSuite(parser, module, parseExpressionFn);
    var else_first: usize = 0;
    var else_count: usize = 0;
    if ((std.mem.eql(u8, keyword, "if") or std.mem.eql(u8, keyword, "elif")) and parser.word("elif")) {
        else_first = out.items.len;
        try parseControl(parser, module, out, parser.index, parseExpressionFn);
        else_count = out.items.len - else_first;
    } else if ((std.mem.eql(u8, keyword, "if") or std.mem.eql(u8, keyword, "elif")) and parser.word("else")) {
        parser.index += 1;
        const else_body = try parseSuite(parser, module, parseExpressionFn);
        else_first = else_body.first;
        else_count = else_body.count;
    }
    out.items[statement_index] = .{ .span = .{ .first = start, .last = parser.index, .line = parser.tokens[start].line }, .kind = .{ .control = .{ .keyword = keyword, .condition = condition, .body_first = body.first, .body_count = body.count, .else_first = else_first, .else_count = else_count } } };
}

fn parseSuite(
    parser: anytype,
    module: *ast.Module,
    parseExpressionFn: fn (@TypeOf(parser), *ast.Module, u8) ParseError!ast.ExprId,
) ParseError!struct { first: usize, count: usize } {
    if (!parser.at(.colon)) {
        const idx = if (parser.tokens.len == 0) 0 else @min(parser.index, parser.tokens.len - 1);
        const tok = parser.tokens[idx];
        if (tok.kind == .newline or tok.kind == .eof) {
            parser.setError(idx, "expected ':' at the end of block header", "add ':' after if/elif/else/while/for/def/class/try/with headers");
            return error.ExpectedColon;
        }
        parser.setErrorFmt(module, idx, "unexpected token '{s}' before ':'; expected ':' or an operator", .{tok.lexeme}, "remove the stray token or add an operator before ':'");
        return error.UnexpectedToken;
    }
    parser.index += 1;
    while (parser.at(.comment)) parser.index += 1;
    if (!parser.at(.newline)) {
        const idx = if (parser.tokens.len == 0) 0 else @min(parser.index, parser.tokens.len - 1);
        const tok = parser.tokens[idx];
        parser.setErrorFmt(module, idx, "unexpected token '{s}' after ':'; expected a newline", .{tok.lexeme}, "place the block body on the next indented line");
        return error.UnexpectedToken;
    }
    parser.index += 1;
    while (parser.at(.newline) or parser.at(.comment)) parser.index += 1;
    if (!parser.at(.indent)) {
        const idx = if (parser.tokens.len == 0) 0 else @min(parser.index, parser.tokens.len - 1);
        parser.setError(idx, "expected an indented block after ':'", "indent the block body by 4 spaces (or add 'pass')");
        return error.ExpectedIndent;
    }
    parser.index += 1;
    const first = module.statements.items.len;
    while (!parser.at(.dedent) and !parser.at(.eof)) {
        while (parser.at(.newline) or parser.at(.comment)) parser.index += 1;
        if (parser.at(.dedent) or parser.at(.eof)) break;
        if (parser.at(.operator) and std.mem.eql(u8, parser.tokens[parser.index].lexeme, "@")) {
            if (parser.recovering) {
                const before = parser.index;
                parser.clearError();
                parser.parseDecorator(module) catch |err| {
                    if (err == error.OutOfMemory) return error.OutOfMemory;
                    try parser.appendCapturedDiagnostic(module, err);
                    while (!parser.at(.newline) and !parser.at(.dedent) and !parser.at(.eof)) parser.index += 1;
                    if (parser.at(.newline)) parser.index += 1;
                };
                if (parser.index == before) parser.index += 1;
            } else {
                try parser.parseDecorator(module);
            }
            continue;
        }
        if (parser.recovering) {
            const before = parser.index;
            parser.clearError();
            parseStatement(parser, module, &module.statements, parseExpressionFn) catch |err| {
                if (err == error.OutOfMemory) return error.OutOfMemory;
                try parser.appendCapturedDiagnostic(module, err);
                while (!parser.at(.newline) and !parser.at(.dedent) and !parser.at(.eof)) parser.index += 1;
                if (parser.at(.newline)) parser.index += 1;
                // Skip any orphaned indented suite belonging to the failed header
                if (parser.at(.indent)) {
                    var depth: usize = 0;
                    while (!parser.at(.eof)) {
                        if (parser.at(.indent)) {
                            depth += 1;
                        } else if (parser.at(.dedent)) {
                            if (depth <= 1) {
                                parser.index += 1;
                                break;
                            }
                            depth -= 1;
                        }
                        parser.index += 1;
                    }
                }
            };
            if (parser.index == before) parser.index += 1;
        } else {
            try parseStatement(parser, module, &module.statements, parseExpressionFn);
        }
    }
    if (parser.at(.dedent)) parser.index += 1;
    return .{ .first = first, .count = module.statements.items.len - first };
}

fn isControl(parser: anytype) bool {
    return parser.word("if") or parser.word("while") or parser.word("for") or parser.word("try");
}
