const std = @import("std");
const lexer_mod = @import("kirana_lexer");
const ast = @import("kirana_ast");
const config = @import("kirana_config");
const helpers = @import("helpers.zig");
const parser_statements = @import("parser_statements.zig");
const parser_expressions = @import("parser_expressions.zig");

pub const ParseError = std.mem.Allocator.Error || error{ UnexpectedToken, MissingSuite, ExpectedColon, ExpectedIndent, InvalidImportOrder, MissingName, InvalidExpression, InvalidNumber, UnterminatedCall };

pub const Parser = struct {
    tokens: []const lexer_mod.Token,
    index: usize = 0,
    allocator: std.mem.Allocator,
    language: config.SourceLanguage = .kn,
    pending_decorators_first: usize = 0,
    recovering: bool = false,
    error_index: ?usize = null,
    error_message: ?[]const u8 = null,
    error_note: ?[]const u8 = null,

    pub fn init(allocator: std.mem.Allocator, tokens: []const lexer_mod.Token) Parser {
        return .{ .allocator = allocator, .tokens = tokens };
    }
    pub fn initWithLanguage(allocator: std.mem.Allocator, tokens: []const lexer_mod.Token, language: config.SourceLanguage) Parser {
        return .{ .allocator = allocator, .tokens = tokens, .language = language };
    }

    pub fn clearError(self: *Parser) void {
        self.error_index = null;
        self.error_message = null;
        self.error_note = null;
    }

    pub fn setError(self: *Parser, token_index: usize, message: []const u8, note: ?[]const u8) void {
        if (self.error_index != null) return;
        self.error_index = if (self.tokens.len == 0) 0 else @min(token_index, self.tokens.len - 1);
        self.error_message = message;
        self.error_note = note;
    }

    pub fn setErrorFmt(self: *Parser, module: *ast.Module, token_index: usize, comptime fmt: []const u8, args: anytype, note: ?[]const u8) void {
        if (self.error_index != null) return;
        const owned = std.fmt.allocPrint(self.allocator, fmt, args) catch {
            self.setError(token_index, "syntax error", note);
            return;
        };
        module.diag_messages.append(self.allocator, owned) catch {
            self.allocator.free(owned);
            self.setError(token_index, "syntax error", note);
            return;
        };
        self.setError(token_index, owned, note);
    }

    pub fn expectIdentifier(self: *Parser, module: *ast.Module, role: []const u8) ParseError![]const u8 {
        if (self.at(.identifier)) {
            const lex = self.tokens[self.index].lexeme;
            self.index += 1;
            return lex;
        }
        const idx = if (self.tokens.len == 0) 0 else @min(self.index, self.tokens.len - 1);
        const tok = self.tokens[idx];
        if (tok.kind == .keyword) {
            self.setErrorFmt(module, idx, "'{s}' is a reserved keyword and cannot be used as a {s}", .{ tok.lexeme, role }, "choose a different name that is not a reserved keyword");
        } else if (tok.kind == .newline or tok.kind == .eof) {
            self.setErrorFmt(module, idx, "expected a {s}, but reached end of line", .{role}, "provide a valid identifier name here");
        } else {
            self.setErrorFmt(module, idx, "expected a {s}, but found '{s}'", .{ role, tok.lexeme }, "replace this token with a valid identifier name");
        }
        return error.MissingName;
    }

    pub fn appendCapturedDiagnostic(self: *Parser, module: *ast.Module, err: ParseError) !void {
        const idx = self.error_index orelse if (self.tokens.len == 0) 0 else @min(self.index, self.tokens.len - 1);
        const tok = self.tokens[idx];
        const msg = self.error_message orelse switch (err) {
            error.ExpectedColon => "expected ':' at the end of block header",
            error.ExpectedIndent => "expected an indented block after ':'",
            error.MissingSuite => "expected ':' and an indented block",
            error.MissingName => blk: {
                if (tok.kind == .keyword) {
                    const owned = std.fmt.allocPrint(self.allocator, "'{s}' is a reserved keyword and cannot be used as an identifier", .{tok.lexeme}) catch break :blk "reserved keyword cannot be used as an identifier";
                    module.diag_messages.append(self.allocator, owned) catch {
                        self.allocator.free(owned);
                        break :blk "reserved keyword cannot be used as an identifier";
                    };
                    break :blk owned;
                }
                break :blk "expected an identifier (variable, function, or parameter name)";
            },
            error.UnterminatedCall => "missing closing ')' in function call",
            error.InvalidNumber => "invalid numeric literal",
            error.InvalidImportOrder => "invalid import statement syntax",
            error.InvalidExpression => blk: {
                if (tok.kind == .keyword) {
                    const owned = std.fmt.allocPrint(self.allocator, "unexpected keyword '{s}' in expression", .{tok.lexeme}) catch break :blk "expected a valid expression";
                    module.diag_messages.append(self.allocator, owned) catch {
                        self.allocator.free(owned);
                        break :blk "expected a valid expression";
                    };
                    break :blk owned;
                }
                break :blk "expected a valid expression";
            },
            else => blk: {
                if (tok.lexeme.len > 0 and tok.kind != .newline and tok.kind != .eof) {
                    const owned = std.fmt.allocPrint(self.allocator, "unexpected token '{s}'", .{tok.lexeme}) catch break :blk @errorName(err);
                    module.diag_messages.append(self.allocator, owned) catch {
                        self.allocator.free(owned);
                        break :blk @errorName(err);
                    };
                    break :blk owned;
                }
                break :blk "unexpected end of line or token";
            },
        };
        const note = self.error_note orelse switch (err) {
            error.ExpectedColon => "add ':' at the end of if/elif/else/while/for/def/class/try/with headers",
            error.ExpectedIndent, error.MissingSuite => "indent the block body by 4 spaces (or add 'pass')",
            error.MissingName => if (tok.kind == .keyword) "choose a different name that is not a reserved keyword" else "provide a valid identifier name here",
            error.UnterminatedCall => "add the matching ')' to close the call arguments",
            error.InvalidImportOrder => "use `from module import name` or `import module`",
            else => "check for a stray token, missing operator, or mismatched language profile",
        };
        try module.diagnostics.append(self.allocator, .{
            .message = msg,
            .note = note,
            .span = .{
                .first = idx,
                .last = @min(idx + 1, self.tokens.len),
                .line = tok.line,
                .column = tok.column,
                .start_offset = tok.start_offset,
                .end_offset = tok.end_offset,
            },
        });
        self.clearError();
    }

    pub fn parseDecorator(self: *Parser, module: *ast.Module) ParseError!void {
        const start = self.index;
        self.index += 1; // skip '@'
        const expr_id = try self.parseExpression(module, 0);
        const deco_name = decoratorDisplayName(module, expr_id);
        try module.decorators.append(self.allocator, .{
            .name = deco_name,
            .expr = expr_id,
            .span = .{ .first = start, .last = self.index, .line = self.tokens[start].line },
        });
        while (self.at(.comment)) self.index += 1;
        if (self.at(.newline)) self.index += 1;
    }

    fn decoratorDisplayName(module: *const ast.Module, expr_id: ast.ExprId) []const u8 {
        if (@as(usize, expr_id) >= module.expressions.items.len) return "";
        return switch (module.expressions.items[expr_id].kind) {
            .name => |n| n,
            .member => |m| m.name,
            .call => |c| decoratorDisplayName(module, c.callee),
            else => "",
        };
    }

    pub fn parse(self: *Parser) ParseError!ast.Module {
        var module = ast.Module{ .allocator = self.allocator, .language = self.language };
        errdefer module.deinit();
        self.pending_decorators_first = 0;
        while (!self.at(.eof)) {
            while (self.at(.newline) or self.at(.comment)) self.index += 1;
            if (self.at(.eof)) break;
            if (module.statements.items.len == 0 and self.at(.string)) module.docstring = self.tokens[self.index].lexeme;
            if (self.at(.operator) and std.mem.eql(u8, self.tokens[self.index].lexeme, "@")) {
                try self.parseDecorator(&module);
                continue;
            }
            try self.parseStatement(&module, &module.statements);
        }
        for (module.expressions.items) |*item| self.locate(&item.span);
        for (module.statements.items) |*item| self.locate(&item.span);
        return module;
    }

    pub fn parseRecovering(self: *Parser) !ast.Module {
        var module = ast.Module{ .allocator = self.allocator, .language = self.language };
        errdefer module.deinit();
        self.pending_decorators_first = 0;
        self.recovering = true;
        self.clearError();
        while (!self.at(.eof)) {
            self.skipTrivia();
            if (self.at(.eof)) break;
            if (self.at(.operator) and std.mem.eql(u8, self.tokens[self.index].lexeme, "@")) {
                const before = self.index;
                self.clearError();
                self.parseDecorator(&module) catch |err| {
                    if (err == error.OutOfMemory) return error.OutOfMemory;
                    try self.appendCapturedDiagnostic(&module, err);
                    while (!self.at(.newline) and !self.at(.eof)) self.index += 1;
                    if (self.at(.newline)) self.index += 1;
                };
                if (self.index == before) self.index += 1;
                continue;
            }
            const before = self.index;
            self.clearError();
            self.parseStatement(&module, &module.statements) catch |err| {
                if (err == error.OutOfMemory) return error.OutOfMemory;
                try self.appendCapturedDiagnostic(&module, err);
                while (!self.at(.newline) and !self.at(.dedent) and !self.at(.eof)) self.index += 1;
                if (self.at(.newline)) self.index += 1;
            };
            if (self.index == before) self.index += 1;
        }
        for (module.expressions.items) |*item| self.locate(&item.span);
        for (module.statements.items) |*item| self.locate(&item.span);
        return module;
    }

    fn locate(self: *const Parser, span: *ast.Span) void {
        if (span.first < self.tokens.len) {
            span.start_offset = self.tokens[span.first].start_offset;
            span.column = self.tokens[span.first].column;
        }
        if (span.last > span.first and span.last <= self.tokens.len) span.end_offset = self.tokens[span.last - 1].end_offset;
    }

    fn parseStatement(self: *Parser, module: *ast.Module, out: *std.ArrayListUnmanaged(ast.Stmt)) ParseError!void {
        try parser_statements.parseStatement(self, module, out, parseExpression);
    }

    fn parseExpression(self: *Parser, module: *ast.Module, min_bp: u8) ParseError!ast.ExprId {
        return parser_expressions.parseExpression(self, module, min_bp, parseFormattedExpression);
    }

    fn parseFormattedExpression(self: *Parser, module: *ast.Module, source: []const u8, start: usize, line: usize) ParseError!ast.ExprId {
        var scan = lexer_mod.Lexer.initWithLanguage(self.allocator, source, self.language) catch return error.OutOfMemory;
        defer scan.deinit();
        const tokens = scan.tokenize() catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.InvalidExpression;
        var nested_parser = Parser.initWithLanguage(self.allocator, tokens, self.language);
        var nested = nested_parser.parse() catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.InvalidExpression;
        defer nested.deinit();
        if (nested.diagnostics.items.len != 0 or nested.statements.items.len != 1) return error.InvalidExpression;
        const nested_id = switch (nested.statements.items[0].kind) {
            .expression => |expression| expression,
            else => return error.InvalidExpression,
        };
        const offsets = helpers.RemapOffsets{
            .expr = module.expressions.items.len,
            .call_arg = module.call_args.items.len,
            .call_keyword = module.call_keywords.items.len,
            .collection_item = module.collection_items.items.len,
            .parameter = module.parameters.items.len,
            .format_arg = module.format_args.items.len,
        };
        for (nested.call_args.items) |arg| {
            try module.call_args.append(self.allocator, helpers.remapExpressionId(arg, offsets.expr) catch return error.InvalidExpression);
        }
        for (nested.call_keywords.items) |kw| {
            try module.call_keywords.append(self.allocator, kw);
        }
        for (nested.collection_items.items) |item| {
            try module.collection_items.append(self.allocator, helpers.remapExpressionId(item, offsets.expr) catch return error.InvalidExpression);
        }
        for (nested.parameters.items) |param| {
            var pcopy = param;
            pcopy.span = .{ .first = start, .last = start, .line = line };
            try module.parameters.append(self.allocator, pcopy);
        }
        for (nested.format_args.items) |farg| {
            try module.format_args.append(self.allocator, helpers.remapExpressionId(farg, offsets.expr) catch return error.InvalidExpression);
        }
        for (nested.expressions.items) |expression| {
            var copy = expression;
            helpers.remapExpressionIds(&copy, offsets) catch return error.InvalidExpression;
            copy.span = .{ .first = start, .last = start, .line = line };
            try module.expressions.append(self.allocator, copy);
        }
        return @intCast(offsets.expr + @as(usize, nested_id));
    }

    fn skipTrivia(self: *Parser) void {
        while (self.at(.newline) or self.at(.indent) or self.at(.dedent) or self.at(.comment)) self.index += 1;
    }
    pub fn at(self: *Parser, kind: lexer_mod.TokenKind) bool {
        return self.index < self.tokens.len and self.tokens[self.index].kind == kind;
    }
    pub fn word(self: *Parser, text: []const u8) bool {
        if (self.index >= self.tokens.len) return false;
        const token = self.tokens[self.index];
        const actual = config.keywordCanonicalFor(self.language, token.lexeme) orelse token.lexeme;
        return std.mem.eql(u8, actual, text);
    }
};
