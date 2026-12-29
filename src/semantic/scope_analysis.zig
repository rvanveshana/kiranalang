const std = @import("std");
const config = @import("kirana_config");
const ast = @import("kirana_ast");
const types = @import("kirana_types");
const symbols = @import("kirana_semantic_symbols");
const Error = @import("analyzer.zig").SemanticError;
const dynamic = types.Type{ .kind = .dynamic, .name = "dynamic" };

pub fn analyze(analyzer: anytype, module: *const ast.Module) Error!void {
    var context = Context(@TypeOf(analyzer)){ .analyzer = analyzer, .module = module };
    defer context.functions.deinit(analyzer.allocator);
    const root = try analyzer.symbols.pushScope(null);
    for (module.enum_variants.items) |ev| try context.bindVariable(root, ev.enum_name, dynamic);
    try context.suite(root, 0, module.statements.items.len, null);
}

fn Context(comptime Analyzer: type) type {
    return struct {
        analyzer: Analyzer,
        module: *const ast.Module,
        functions: std.ArrayListUnmanaged(struct { symbol: symbols.SymbolId, statement: usize }) = .empty,
        const Self = @This();

        fn declare(self: *Self, scope: symbols.ScopeId, name: []const u8, ty: types.Type) Error!symbols.SymbolId {
            return self.analyzer.symbols.declare(scope, name, ty, .internal);
        }

        fn resolveClassType(self: *Self, scope: symbols.ScopeId, base: []const u8) bool {
            if (self.analyzer.symbols.resolve(scope, base) != null) return true;
            var cur: ?symbols.ScopeId = scope;
            while (cur) |sid| {
                const sc = self.analyzer.symbols.scopes.items[@backingInt(sid)];
                for (sc.symbols.items) |sym| {
                    if (std.mem.startsWith(u8, sym.name, "@m")) {
                        if (std.mem.indexOfScalar(u8, sym.name, ':')) |colon| {
                            if (std.mem.eql(u8, sym.name[colon + 1 ..], base)) return true;
                        }
                    }
                }
                cur = sc.parent;
            }
            return false;
        }

        fn annotation(self: *Self, scope: symbols.ScopeId, name: ?[]const u8) Error!types.Type {
            const raw = name orelse return dynamic;
            const ty = types.fromName(raw);
            if (types.isValid(ty)) return ty;
            // Allow declared class types (including optional/union forms like User? or User | none).
            var parts = std.mem.splitScalar(u8, raw, '|');
            var any_part = false;
            while (parts.next()) |part| {
                any_part = true;
                const p = std.mem.trim(u8, part, " \t");
                if (p.len == 0) return error.UnknownType;
                if (types.isValid(types.fromName(p))) continue;
                const base = types.baseTypeName(p);
                if (self.resolveClassType(scope, base)) continue;
                return error.UnknownType;
            }
            return if (any_part) dynamic else error.UnknownType;
        }

        fn bindVariable(self: *Self, scope: symbols.ScopeId, name: []const u8, ty: types.Type) Error!void {
            for (self.analyzer.symbols.scopes.items[@backingInt(scope)].symbols.items) |symbol| if (std.mem.eql(u8, symbol.name, name)) return;
            _ = try self.declare(scope, name, ty);
        }

        fn analyzeDecorators(self: *Self, scope: symbols.ScopeId, first: usize, count: usize) Error!void {
            if (count == 0 or first + count > self.module.decorators.items.len) return;
            for (self.module.decorators.items[first .. first + count]) |decorator| {
                if (decorator.expr) |expr_id| _ = try self.expression(scope, expr_id);
            }
        }

        fn suite(self: *Self, scope: symbols.ScopeId, first: usize, count: usize, return_type: ?types.Type) Error!void {
            if (first > self.module.statements.items.len or count > self.module.statements.items.len - first) return error.InvalidScope;
            const end = first + count;
            // Register declarations in their lexical scope, skipping nested suites.
            var index = first;
            while (index < end) {
                const statement = self.module.statements.items[index];
                self.analyzer.last_span = statement.span;
                switch (statement.kind) {
                    .function => |function| {
                        const symbol = try self.declare(scope, function.name, .{ .kind = .function, .name = "function" });
                        try self.functions.append(self.analyzer.allocator, .{ .symbol = symbol, .statement = index });
                    },
                    .class_decl => |class| {
                        _ = try self.declare(scope, class.name, dynamic);
                    },
                    else => {},
                }
                index = next(self.module, statement, index);
            }
            index = first;
            while (index < end) {
                const statement = self.module.statements.items[index];
                self.analyzer.last_span = statement.span;
                switch (statement.kind) {
                    .expression => |id| {
                        _ = try self.expression(scope, id);
                    },
                    .function => |function| {
                        try self.analyzeDecorators(scope, function.decorators_first, function.decorators_count);
                        const child = try self.analyzer.symbols.pushScope(scope);
                        if (function.method_name != null or isMethod(self.module, index)) {
                            for (config.receiver_names) |receiver_name| try self.bindVariable(child, receiver_name, dynamic);
                        }
                        for (self.module.parameters.items[function.params_first .. function.params_first + function.params_count]) |parameter| {
                            self.analyzer.last_span = parameter.span;
                            const param_ty = try self.annotation(scope, parameter.annotation);
                            if (parameter.default_expr) |def_id| {
                                const def_ty = try self.expression(scope, def_id);
                                if (!types.assignable(def_ty, param_ty)) return error.TypeMismatch;
                            }
                            _ = try self.declare(child, parameter.name, param_ty);
                        }
                        const expected = try self.annotation(scope, function.return_type);
                        try self.suite(child, function.body_first, function.body_count, expected);
                    },
                    .class_decl => |class| {
                        try self.analyzeDecorators(scope, class.decorators_first, class.decorators_count);
                        if (class.base) |base| if (self.analyzer.symbols.resolve(scope, base) == null and !std.mem.eql(u8, base, "Exception") and !std.mem.eql(u8, base, "BaseException")) return error.UnknownBaseClass;
                        const child = try self.analyzer.symbols.pushScope(scope);
                        try self.suite(child, class.body_first, class.body_count, null);
                    },
                    .return_stmt => |value| {
                        const actual = if (value) |id| try self.expression(scope, id) else types.fromName("none");
                        if (return_type) |expected| if (!types.assignable(actual, expected)) return error.TypeMismatch;
                    },
                    .yield_stmt, .raise_stmt => |value| {
                        if (value) |id| _ = try self.expression(scope, id);
                    },
                    .control => |control| {
                        if (control.condition) |id| _ = try self.expression(scope, id);
                        if (control.iterable) |id| _ = try self.expression(scope, id);
                        if (control.target) |target| try self.bindVariable(scope, target, dynamic);
                        try self.suite(scope, control.body_first, control.body_count, return_type);
                        try self.suite(scope, control.else_first, control.else_count, return_type);
                    },
                    .try_stmt => |value| {
                        try self.suite(scope, value.body_first, value.body_count, return_type);
                        if (value.except_clauses_count > 0) {
                            for (self.module.except_clauses.items[value.except_clauses_first .. value.except_clauses_first + value.except_clauses_count]) |cl| {
                                if (cl.binding) |b| try self.bindVariable(scope, b, dynamic);
                                if (cl.match_expr) |id| _ = try self.expression(scope, id);
                                try self.suite(scope, cl.first, cl.count, return_type);
                            }
                        } else {
                            if (value.except_binding) |binding| try self.bindVariable(scope, binding, dynamic);
                            if (value.except_match) |id| _ = try self.expression(scope, id);
                            try self.suite(scope, value.except_first, value.except_count, return_type);
                        }
                        try self.suite(scope, value.finally_first, value.finally_count, return_type);
                    },
                    .context => |value| {
                        _ = try self.expression(scope, value.value);
                        if (value.binding) |binding| try self.bindVariable(scope, binding, dynamic);
                        try self.suite(scope, value.body_first, value.body_count, return_type);
                    },
                    .import => |imp| {
                        // Bind imported symbols as dynamic so single-file semantic checks (e.g. LSP)
                        // can type-check files containing imports before module linking.
                        if (imp.names_count > 0 and imp.names_first + imp.names_count <= self.module.import_names.items.len) {
                            for (self.module.import_names.items[imp.names_first .. imp.names_first + imp.names_count], 0..) |raw_name, offset| {
                                const local_name = if (imp.names_first + offset < self.module.import_aliases.items.len)
                                    (self.module.import_aliases.items[imp.names_first + offset] orelse raw_name)
                                else
                                    raw_name;
                                if (!std.mem.eql(u8, local_name, "*")) try self.bindVariable(scope, local_name, dynamic);
                            }
                        } else if (imp.module.len > 0) {
                            const base = imp.alias orelse (if (std.mem.lastIndexOfScalar(u8, imp.module, '.')) |dot| imp.module[dot + 1 ..] else imp.module);
                            if (base.len > 0) try self.bindVariable(scope, base, dynamic);
                        }
                    },
                    .transfer => {},
                }
                index = next(self.module, statement, index);
            }
        }

        fn expression(self: *Self, scope: symbols.ScopeId, id: ast.ExprId) Error!types.Type {
            if (id >= self.module.expressions.items.len) return error.InvalidName;
            const expr = self.module.expressions.items[id];
            self.analyzer.last_span = expr.span;
            return switch (expr.kind) {
                .integer => types.fromName("int"),
                .float => types.fromName("float"),
                .string => types.fromName("str"),
                .boolean => types.fromName("bool"),
                .none => types.fromName("none"),
                .name => |name| blk: {
                    if (self.analyzer.symbols.resolve(scope, name)) |symbol| {
                        _ = try self.analyzer.symbols.reference(scope, name);
                        break :blk symbol.type;
                    }
                    if (builtin(name)) break :blk dynamic;
                    return error.InvalidName;
                },
                .assignment => |value| blk: {
                    const actual = try self.expression(scope, value.value);
                    const expected = try self.annotation(scope, value.annotation);
                    if (value.array_type) {
                        try self.analyzer.validateTypedArray(self.module, value.value, value.annotation orelse "dynamic");
                    } else {
                        if (!types.assignable(actual, expected)) return error.TypeMismatch;
                        if (value.annotation) |ann| {
                            try self.validateGenericAnnotation(scope, value.value, ann);
                        }
                    }
                    if (value.target) |target| {
                        _ = try self.expression(scope, target);
                    } else {
                        if (value.annotation == null) {
                            if (self.analyzer.symbols.resolve(scope, value.name)) |existing| {
                                if (existing.type.kind != .dynamic and existing.type.kind != .function and !types.assignable(actual, existing.type)) {
                                    return error.TypeMismatch;
                                }
                            }
                        }
                        const ty = if (value.array_type) dynamic else if (value.annotation != null) expected else dynamic;
                        try self.bindVariable(scope, value.name, ty);
                    }
                    break :blk actual;
                },
                .unary => |value| blk: {
                    const ty = try self.expression(scope, value.operand);
                    break :blk if (value.op == .not) types.fromName("bool") else ty;
                },
                .binary => |value| blk: {
                    const lhs = try self.expression(scope, value.left);
                    const rhs = try self.expression(scope, value.right);
                    break :blk switch (value.op) {
                        .add, .subtract, .multiply, .divide, .floor_div, .modulo, .power, .coalesce => types.join(lhs, rhs),
                        .bit_and, .bit_or, .bit_xor, .shl, .shr => types.fromName("int"),
                        else => types.fromName("bool"),
                    };
                },
                .ternary => |value| blk: {
                    _ = try self.expression(scope, value.cond);
                    const t_ty = try self.expression(scope, value.then_expr);
                    const e_ty = try self.expression(scope, value.else_expr);
                    break :blk types.join(t_ty, e_ty);
                },
                .call => |call| blk: {
                    _ = try self.expression(scope, call.callee);
                    var declaration: ?usize = null;
                    const callee = self.module.expressions.items[call.callee];
                    if (callee.kind == .name) if (self.analyzer.symbols.resolve(scope, callee.kind.name)) |symbol| {
                        for (self.functions.items) |function| if (function.symbol == symbol.id) {
                            declaration = function.statement;
                            break;
                        };
                    };
                    const positional_count = call.arg_count -| call.keyword_count;
                    for (self.module.call_args.items[call.first_arg .. call.first_arg + call.arg_count], 0..) |argument, arg_index| {
                        const actual = try self.expression(scope, argument);
                        if (declaration) |statement_id| {
                            const function = self.module.statements.items[statement_id].kind.function;
                            if (arg_index < positional_count) {
                                if (arg_index < function.params_count) {
                                    const parameter = self.module.parameters.items[function.params_first + arg_index];
                                    if (parameter.kind == .positional and !types.assignable(actual, try self.annotation(scope, parameter.annotation))) return error.TypeMismatch;
                                }
                            } else {
                                const kw_idx = arg_index - positional_count;
                                if (call.keyword_first + kw_idx < self.module.call_keywords.items.len) {
                                    const kw_name = self.module.call_keywords.items[call.keyword_first + kw_idx];
                                    for (self.module.parameters.items[function.params_first .. function.params_first + function.params_count]) |parameter| {
                                        const bare = if (std.mem.startsWith(u8, parameter.name, "@m")) (if (std.mem.indexOfScalar(u8, parameter.name, ':')) |c| parameter.name[c + 1 ..] else parameter.name) else parameter.name;
                                        if (parameter.kind == .positional and std.mem.eql(u8, bare, kw_name)) {
                                            if (!types.assignable(actual, try self.annotation(scope, parameter.annotation))) return error.TypeMismatch;
                                            break;
                                        }
                                    }
                                }
                            }
                        }
                    }
                    break :blk if (declaration) |statement_id| try self.annotation(scope, self.module.statements.items[statement_id].kind.function.return_type) else dynamic;
                },
                .member => |value| blk: {
                    _ = try self.expression(scope, value.object);
                    break :blk dynamic;
                },
                .index => |value| blk: {
                    _ = try self.expression(scope, value.object);
                    _ = try self.expression(scope, value.index);
                    break :blk dynamic;
                },
                .slice => |value| blk: {
                    _ = try self.expression(scope, value.object);
                    if (value.start) |start| _ = try self.expression(scope, start);
                    if (value.end) |end| _ = try self.expression(scope, end);
                    break :blk dynamic;
                },
                inline .array, .tuple, .set => |value| blk: {
                    for (self.module.collection_items.items[value.first .. value.first + value.count]) |element| _ = try self.expression(scope, element);
                    break :blk dynamic;
                },
                .map => |value| blk: {
                    for (self.module.collection_items.items[value.first .. value.first + value.count * 2]) |element| _ = try self.expression(scope, element);
                    break :blk dynamic;
                },
                .formatted_string => |value| blk: {
                    for (self.module.format_args.items[value.first_arg .. value.first_arg + value.arg_count]) |argument| _ = try self.expression(scope, argument);
                    break :blk types.fromName("str");
                },
                .spawn, .wait => |value| blk: {
                    _ = try self.expression(scope, value);
                    break :blk dynamic;
                },
                .lambda => |value| blk: {
                    const child = try self.analyzer.symbols.pushScope(scope);
                    for (self.module.parameters.items[value.params_first .. value.params_first + value.params_count]) |parameter| _ = try self.declare(child, parameter.name, try self.annotation(scope, parameter.annotation));
                    _ = try self.expression(child, value.body);
                    break :blk types.fromName("function");
                },
            };
        }

        fn validateGenericAnnotation(self: *Self, scope: symbols.ScopeId, value_id: ast.ExprId, ann: []const u8) Error!void {
            const trimmed = std.mem.trim(u8, ann, " \t");
            const open = std.mem.indexOfScalar(u8, trimmed, '[') orelse return;
            const close = std.mem.lastIndexOfScalar(u8, trimmed, ']') orelse return;
            if (close <= open + 1) return;
            const base = std.mem.trim(u8, trimmed[0..open], " \t");
            const inner = std.mem.trim(u8, trimmed[open + 1 .. close], " \t");
            if (value_id >= self.module.expressions.items.len) return;
            const rhs = self.module.expressions.items[value_id];

            const base_tag = config.resolveTypeTag(base);
            if (base_tag == .list or std.mem.eql(u8, base, "array")) {
                const elem_expected = try self.annotation(scope, inner);
                switch (rhs.kind) {
                    .array => |arr| {
                        for (self.module.collection_items.items[arr.first .. arr.first + arr.count]) |el_id| {
                            const el_ty = try self.expression(scope, el_id);
                            if (!types.assignable(el_ty, elem_expected)) {
                                self.analyzer.last_span = self.module.expressions.items[el_id].span;
                                return error.TypeMismatch;
                            }
                        }
                    },
                    .integer, .float, .string, .boolean, .none, .tuple, .set, .map => {
                        self.analyzer.last_span = rhs.span;
                        return error.TypeMismatch;
                    },
                    else => {},
                }
            } else if (base_tag == .set) {
                const elem_expected = try self.annotation(scope, inner);
                switch (rhs.kind) {
                    .set => |s| {
                        for (self.module.collection_items.items[s.first .. s.first + s.count]) |el_id| {
                            const el_ty = try self.expression(scope, el_id);
                            if (!types.assignable(el_ty, elem_expected)) {
                                self.analyzer.last_span = self.module.expressions.items[el_id].span;
                                return error.TypeMismatch;
                            }
                        }
                    },
                    .integer, .float, .string, .boolean, .none, .array, .tuple, .map => {
                        self.analyzer.last_span = rhs.span;
                        return error.TypeMismatch;
                    },
                    else => {},
                }
            } else if (base_tag == .tuple) {
                if (std.mem.indexOfScalar(u8, inner, ',') != null) {
                    // Heterogeneous tuple annotation e.g. `tuple[int, str]`
                    switch (rhs.kind) {
                        .tuple => |t| {
                            var parts = std.mem.splitScalar(u8, inner, ',');
                            var idx: usize = 0;
                            while (parts.next()) |part| : (idx += 1) {
                                const expected_el = try self.annotation(scope, std.mem.trim(u8, part, " \t"));
                                if (idx < t.count) {
                                    const el_id = self.module.collection_items.items[t.first + idx];
                                    const el_ty = try self.expression(scope, el_id);
                                    if (!types.assignable(el_ty, expected_el)) {
                                        self.analyzer.last_span = self.module.expressions.items[el_id].span;
                                        return error.TypeMismatch;
                                    }
                                }
                            }
                        },
                        .integer, .float, .string, .boolean, .none, .array, .set, .map => {
                            self.analyzer.last_span = rhs.span;
                            return error.TypeMismatch;
                        },
                        else => {},
                    }
                } else {
                    const elem_expected = try self.annotation(scope, inner);
                    switch (rhs.kind) {
                        .tuple => |t| {
                            for (self.module.collection_items.items[t.first .. t.first + t.count]) |el_id| {
                                const el_ty = try self.expression(scope, el_id);
                                if (!types.assignable(el_ty, elem_expected)) {
                                    self.analyzer.last_span = self.module.expressions.items[el_id].span;
                                    return error.TypeMismatch;
                                }
                            }
                        },
                        .integer, .float, .string, .boolean, .none, .array, .set, .map => {
                            self.analyzer.last_span = rhs.span;
                            return error.TypeMismatch;
                        },
                        else => {},
                    }
                }
            } else if (std.mem.eql(u8, base, "dict")) {
                if (std.mem.indexOfScalar(u8, inner, ',')) |comma| {
                    const key_expected = try self.annotation(scope, std.mem.trim(u8, inner[0..comma], " \t"));
                    const val_expected = try self.annotation(scope, std.mem.trim(u8, inner[comma + 1 ..], " \t"));
                    switch (rhs.kind) {
                        .map => |m| {
                            var i: usize = 0;
                            while (i < m.count) : (i += 1) {
                                const k_id = self.module.collection_items.items[m.first + i * 2];
                                const v_id = self.module.collection_items.items[m.first + i * 2 + 1];
                                const k_ty = try self.expression(scope, k_id);
                                if (!types.assignable(k_ty, key_expected)) {
                                    self.analyzer.last_span = self.module.expressions.items[k_id].span;
                                    return error.TypeMismatch;
                                }
                                const v_ty = try self.expression(scope, v_id);
                                if (!types.assignable(v_ty, val_expected)) {
                                    self.analyzer.last_span = self.module.expressions.items[v_id].span;
                                    return error.TypeMismatch;
                                }
                            }
                        },
                        .integer, .float, .string, .boolean, .none, .array, .tuple, .set => {
                            self.analyzer.last_span = rhs.span;
                            return error.TypeMismatch;
                        },
                        else => {},
                    }
                }
            }
        }
    };
}

fn next(module: *const ast.Module, statement: ast.Stmt, index: usize) usize {
    return switch (statement.kind) {
        .function => |v| @max(index + 1, v.body_first + v.body_count),
        .class_decl => |v| @max(index + 1, v.body_first + v.body_count),
        .control => |v| @max(index + 1, @max(v.body_first + v.body_count, if (v.else_count == 0) 0 else v.else_first + v.else_count)),
        .try_stmt => |v| blk: {
            var end = @max(index + 1, v.body_first + v.body_count);
            if (v.except_clauses_count > 0) {
                for (module.except_clauses.items[v.except_clauses_first .. v.except_clauses_first + v.except_clauses_count]) |cl| {
                    if (cl.count != 0) end = @max(end, cl.first + cl.count);
                }
            } else if (v.except_count != 0) end = @max(end, v.except_first + v.except_count);
            if (v.finally_count != 0) end = @max(end, v.finally_first + v.finally_count);
            break :blk end;
        },
        .context => |v| @max(index + 1, v.body_first + v.body_count),
        else => index + 1,
    };
}

fn isMethod(module: *const ast.Module, index: usize) bool {
    for (module.statements.items) |statement| if (statement.kind == .class_decl) {
        const class = statement.kind.class_decl;
        if (index >= class.body_first and index < class.body_first + class.body_count) return true;
    };
    return false;
}

fn builtin(name: []const u8) bool {
    return config.isBuiltinName(name);
}
