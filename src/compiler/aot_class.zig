//! AOT Class, Shared Export & Module Decorator Init Codegen (`aot_class.zig`).
//! Classes lower to heap-allocated `*rt.RtObject` instances with dynamic field storage,
//! uniform `_dispatch` vtables, multi-level inheritance (`super`), default arguments,
//! and full closure/lambda `self` capture parity with the Kirana VM.

const std = @import("std");
const ast = @import("kirana_ast");
const aot_helpers = @import("aot_helpers.zig");
const aot_expr = @import("aot_expr.zig");
const unprefix = aot_helpers.unprefix;

pub fn defaultValueForType(ftype: []const u8) []const u8 {
    if (std.mem.eql(u8, ftype, "i64")) return "0";
    if (std.mem.eql(u8, ftype, "f64")) return "0.0";
    if (std.mem.eql(u8, ftype, "bool")) return "false";
    if (std.mem.eql(u8, ftype, "[]const u8")) return "\"\"";
    if (std.mem.eql(u8, ftype, "rt.RtVal")) return "rt.RtVal.none";
    if (std.mem.eql(u8, ftype, "*rt.RtList")) return "rt.RtList.create(&.{})";
    if (std.mem.eql(u8, ftype, "*rt.RtDict")) return "rt.RtDict.create(&.{}, &.{})";
    if (std.mem.eql(u8, ftype, "*rt.RtClosure")) return "undefined";
    if (std.mem.eql(u8, ftype, "*rt.RtObject")) return "undefined";
    if (std.mem.startsWith(u8, ftype, "*")) return "tanna";
    return ".{}";
}

pub fn emitStackObjectInit(comptime AotError: type, self: anytype, var_name: []const u8, cn: []const u8, call: anytype, super_base: ?[]const u8) AotError!void {
    const cargs = self.module.call_args.items[call.first_arg .. call.first_arg + call.arg_count];
    try self.stack_obj_classes.put(self.allocator, var_name, cn);
    try self.write("var _stk_");
    try self.writeIdent(var_name);
    try self.write(" = rt.RtObject{ .class_name = \"");
    try self.write(unprefix(cn));
    try self.write("\", .dispatch = &");
    try self.writeIdent(cn);
    try self.write("._dispatch }; try ");
    try self.writeIdent(cn);
    try self.write("._init_on(&_stk_");
    try self.writeIdent(var_name);
    try self.write(", &.{");
    for (cargs, 0..) |ca, ci| {
        if (ci > 0) try self.write(", ");
        try self.write("rt.RtVal.from(");
        try aot_expr.emitExpr(AotError, self, ca, super_base);
        try self.write(")");
    }
    try self.write("}); const ");
    try self.writeIdent(var_name);
    try self.write(": *rt.RtObject = &_stk_");
    try self.writeIdent(var_name);
    try self.write("; _ = &");
    try self.writeIdent(var_name);
    try self.write(";\n");
}

pub fn emitModuleInit(comptime AotError: type, self: anytype) AotError!void {
    try self.write("fn _kirana_init() rt.KiranaError!void {\n");
    var idx: usize = 0;
    while (idx < self.module.statements.items.len) {
        const stmt = self.module.statements.items[idx];
        switch (stmt.kind) {
            .function => |f| {
                if (self.decorated_fns.contains(f.name) and f.decorators_first + f.decorators_count <= self.module.decorators.items.len) {
                    try self.write("    ");
                    try self.writeIdent(f.name);
                    try self.write(" = _wrap__raw_");
                    try self.writeIdent(f.name);
                    try self.write("();\n");
                    var di: usize = f.decorators_count;
                    while (di > 0) {
                        di -= 1;
                        const deco = self.module.decorators.items[f.decorators_first + di];
                        if (deco.expr) |expr_id| {
                            try self.write("    ");
                            try self.writeIdent(f.name);
                            try self.write(" = (try rt.kiranaCallValue(");
                            try aot_expr.emitExpr(AotError, self, expr_id, null);
                            try self.write(", &.{rt.RtVal.from(");
                            try self.writeIdent(f.name);
                            try self.write(")})).closure_v;\n");
                        }
                    }
                }
                idx = @max(idx + 1, f.body_first + f.body_count);
            },
            .class_decl => |c| {
                if (c.decorators_count > 0 and c.decorators_first + c.decorators_count <= self.module.decorators.items.len) {
                    try self.write("    {\n        const _cmeta = rt.RtDict.create(&.{}, &.{});\n        _cmeta.update(\"name\", \"");
                    try self.write(unprefix(c.name));
                    try self.write("\");\n        const _cmethods = rt.RtList.create(&.{});\n");
                    var si: usize = c.body_first;
                    while (si < c.body_first + c.body_count) : (si += 1) {
                        if (self.module.statements.items[si].kind == .function) {
                            const m = self.module.statements.items[si].kind.function;
                            try self.write("        _cmethods.append(\"");
                            try self.write(unprefix(m.method_name orelse m.name));
                            try self.write("\");\n");
                        }
                    }
                    try self.write("        _cmeta.update(\"methods\", _cmethods);\n");
                    var di: usize = c.decorators_count;
                    while (di > 0) {
                        di -= 1;
                        const deco = self.module.decorators.items[c.decorators_first + di];
                        if (deco.expr) |expr_id| {
                            try self.write("        _ = try rt.kiranaCallValue(");
                            try aot_expr.emitExpr(AotError, self, expr_id, null);
                            try self.write(", &.{rt.RtVal.from(_cmeta)});\n");
                        }
                    }
                    try self.write("    }\n");
                }
                idx = @max(idx + 1, c.body_first + c.body_count);
            },
            else => idx += 1,
        }
    }
    try self.write("}\n");
}

fn emitMethodParamUnpack(comptime AotError: type, self: anytype, params: []const ast.Parameter, locals: *std.StringHashMap(void), super_base: ?[]const u8) AotError!void {
    if (params.len == 0) {
        try self.write("        _ = _args;\n");
        return;
    }
    for (params, 0..) |p, pi| {
        var idx_buf: [32]u8 = undefined;
        const idx_s = std.fmt.bufPrint(&idx_buf, "{d}", .{pi}) catch unreachable;
        const escaped = self.escaped_vars.contains(p.name);
        try self.write("        var ");
        try self.writeIdent(p.name);
        if (escaped) {
            try self.write(" = rt.RtCell.create(");
        } else {
            try self.write(": rt.RtVal = ");
        }
        if (p.kind == .variadic) {
            try self.write("rt.RtVal.from(if (_args.len > ");
            try self.write(idx_s);
            try self.write(") rt.RtList.create(_args[");
            try self.write(idx_s);
            try self.write("..]) else rt.RtList.create(&.{}))");
        } else if (p.kind == .keyword_variadic) {
            try self.write("rt.RtVal.from(rt.RtDict.create(&.{}, &.{}))");
        } else {
            try self.write("if (_args.len > ");
            try self.write(idx_s);
            try self.write(") _args[");
            try self.write(idx_s);
            try self.write("] else ");
            if (p.default_expr) |de| {
                try self.write("rt.RtVal.from(");
                try aot_expr.emitExpr(AotError, self, de, super_base);
                try self.write(")");
            } else if (p.default_value) |dv| {
                var dvbuf: [32]u8 = undefined;
                try self.write("rt.RtVal.from(");
                try self.write(std.fmt.bufPrint(&dvbuf, "{d}", .{dv}) catch unreachable);
                try self.write(")");
            } else {
                try self.write("rt.RtVal.none");
            }
        }
        if (escaped) {
            try self.write("); _ = &");
            try self.cell_vars.put(self.allocator, p.name, {});
        } else {
            try self.write("; _ = &");
        }
        try self.writeIdent(p.name);
        try self.write(";\n");
        try locals.put(p.name, {});
    }
}

pub fn emitClass(comptime AotError: type, self: anytype, c: anytype) AotError!void {
    if (c.base) |base| try self.class_bases.put(self.allocator, c.name, base);
    try self.write("const ");
    try self.writeIdent(c.name);
    try self.write(" = struct {\n");

    const saved_cname = self.current_class_name;
    self.current_class_name = c.name;
    defer self.current_class_name = saved_cname;

    var has_init = false;
    var method_names: std.ArrayListUnmanaged([]const u8) = .empty;
    defer method_names.deinit(self.allocator);

    var i: usize = c.body_first;
    while (i < c.body_first + c.body_count) {
        const st = self.module.statements.items[i];
        if (st.kind == .function) {
            const m = st.kind.function;
            const mname = m.method_name orelse m.name;
            const params = self.module.parameters.items[m.params_first .. m.params_first + m.params_count];

            const saved_cells = self.cell_vars;
            self.cell_vars = .empty;
            defer {
                self.cell_vars.deinit(self.allocator);
                self.cell_vars = saved_cells;
            }
            var locals = std.StringHashMap(void).init(self.allocator);
            defer locals.deinit();

            if (std.mem.eql(u8, mname, "__init__")) {
                has_init = true;
                try self.write("    pub inline fn _init_on(tanna: *rt.RtObject, _args: []const rt.RtVal) rt.KiranaError!void {\n");
                if (!try aot_helpers.bodyUsesName(self.allocator, self.module, m.body_first, m.body_count, "tanna", true) and !try aot_helpers.bodyUsesName(self.allocator, self.module, m.body_first, m.body_count, "super", false)) {
                    try self.write("        _ = tanna;\n");
                }
                try emitMethodParamUnpack(AotError, self, params, &locals, c.base);
                try self.hoistSuiteLocals(m.body_first, m.body_count, 2, &locals);
                const saved_ret_val = self.return_as_rtval;
                const saved_ret_t = self.current_ret_type;
                self.return_as_rtval = false;
                self.current_ret_type = "void";
                defer {
                    self.return_as_rtval = saved_ret_val;
                    self.current_ret_type = saved_ret_t;
                }
                try self.emitSuite(m.body_first, m.body_count, 2, &locals, c.base);
                try self.write("    }\n");
            } else {
                try method_names.append(self.allocator, mname);
                try self.write("    pub fn ");
                try self.writeMethodIdent(mname);
                try self.write("(tanna: *rt.RtObject, _args: []const rt.RtVal) rt.KiranaError!rt.RtVal {\n");
                if (!try aot_helpers.bodyUsesName(self.allocator, self.module, m.body_first, m.body_count, "tanna", true) and !try aot_helpers.bodyUsesName(self.allocator, self.module, m.body_first, m.body_count, "super", false)) {
                    try self.write("        _ = tanna;\n");
                }
                try emitMethodParamUnpack(AotError, self, params, &locals, c.base);
                try self.hoistSuiteLocals(m.body_first, m.body_count, 2, &locals);
                const saved_ret_val = self.return_as_rtval;
                const saved_ret_t = self.current_ret_type;
                self.return_as_rtval = true;
                self.current_ret_type = "rt.RtVal";
                defer {
                    self.return_as_rtval = saved_ret_val;
                    self.current_ret_type = saved_ret_t;
                }
                try self.emitSuite(m.body_first, m.body_count, 2, &locals, c.base);
                if (!aot_helpers.suiteEndsWithTerminator(self.module, m.body_first, m.body_count)) {
                    try self.write("        return .none;\n");
                }
                try self.write("    }\n");
            }
            i = @max(i + 1, m.body_first + m.body_count);
        } else i += 1;
    }

    if (!has_init) {
        try self.write("    pub inline fn _init_on(tanna: *rt.RtObject, _args: []const rt.RtVal) rt.KiranaError!void {\n");
        if (c.base) |base| {
            try self.write("        try ");
            try self.writeIdent(base);
            try self.write("._init_on(tanna, _args);\n");
        } else {
            try self.write("        _ = tanna; _ = _args;\n");
        }
        try self.write("    }\n");
    }

    try self.write("    pub fn init(_args: []const rt.RtVal) rt.KiranaError!*rt.RtObject {\n");
    try self.write("        const tanna = rt.RtObject.create(\"");
    try self.write(unprefix(c.name));
    try self.write("\", &_dispatch);\n");
    try self.write("        try _init_on(tanna, _args);\n");
    try self.write("        return tanna;\n");
    try self.write("    }\n");

    try self.write("    pub inline fn _dispatch_static(tanna: *rt.RtObject, comptime _mname: []const u8, _args: []const rt.RtVal) rt.KiranaError!rt.RtVal {\n");
    for (method_names.items) |mn| {
        try self.write("        if (comptime std.mem.eql(u8, _mname, \"");
        try self.write(unprefix(mn));
        try self.write("\")) return ");
        try self.writeMethodIdent(mn);
        try self.write("(tanna, _args);\n");
    }
    if (c.base) |base| {
        try self.write("        return ");
        try self.writeIdent(base);
        try self.write("._dispatch_static(tanna, _mname, _args);\n");
    } else {
        try self.write("        const _fv = tanna.getField(_mname);\n");
        try self.write("        if (_fv == .closure_v) return _fv.closure_v.invoke(_args);\n");
        try self.write("        return rt.throwBuiltin(\"AttributeError\", _mname);\n");
    }
    try self.write("    }\n");

    try self.write("    pub fn _dispatch(tanna: *rt.RtObject, _mname: []const u8, _args: []const rt.RtVal) rt.KiranaError!rt.RtVal {\n");
    for (method_names.items) |mn| {
        try self.write("        if (std.mem.eql(u8, _mname, \"");
        try self.write(unprefix(mn));
        try self.write("\")) return ");
        try self.writeMethodIdent(mn);
        try self.write("(tanna, _args);\n");
    }
    if (c.base) |base| {
        try self.write("        return ");
        try self.writeIdent(base);
        try self.write("._dispatch(tanna, _mname, _args);\n");
    } else {
        try self.write("        const _fv = tanna.getField(_mname);\n");
        try self.write("        if (_fv == .closure_v) return _fv.closure_v.invoke(_args);\n");
        try self.write("        return rt.throwBuiltin(\"AttributeError\", _mname);\n");
    }
    try self.write("    }\n};\n");
}

pub fn emitSharedExport(comptime AotError: type, self: anytype, f: anytype) AotError!void {
    const ret_type = self.inferReturnType(f);
    const ret_is_str = std.mem.eql(u8, ret_type, "[]const u8");
    const params = self.module.parameters.items[f.params_first .. f.params_first + f.params_count];
    try self.write("export fn ");
    try self.writeIdent(unprefix(f.name));
    try self.write("(");
    for (params, 0..) |p, pi| {
        if (pi > 0) try self.write(", ");
        try self.writeIdent(p.name);
        const zt = @TypeOf(self.*).zigType(p.annotation);
        try self.write(if (std.mem.eql(u8, zt, "[]const u8")) ": ?[*:0]const u8" else ": ");
        if (!std.mem.eql(u8, zt, "[]const u8")) try self.write(zt);
    }
    try self.write(if (ret_is_str) ") callconv(.c) ?[*:0]u8 {\n    const _res = " else ") callconv(.c) ");
    if (!ret_is_str) {
        try self.write(ret_type);
        try self.write(" {\n    return ");
    }
    try self.writeIdent(f.name);
    try self.write("(");
    for (params, 0..) |p, pi| {
        if (pi > 0) try self.write(", ");
        const is_s = std.mem.eql(u8, @TypeOf(self.*).zigType(p.annotation), "[]const u8");
        if (is_s) try self.write("proc_rt.fromCString(");
        try self.writeIdent(p.name);
        if (is_s) try self.write(")");
    }
    const is_pure = self.pure_fns.contains(f.name);
    if (ret_is_str) {
        try self.write(if (is_pure) ");\n    return proc_rt.toCString(_res);\n}\n" else ") catch return null;\n    return proc_rt.toCString(_res);\n}\n");
    } else if (is_pure) {
        try self.write(");\n}\n");
    } else {
        try self.write(") catch ");
        try self.write(defaultValueForType(ret_type));
        try self.write(";\n}\n");
    }
}

pub fn emitFunctionTrampoline(comptime AotError: type, self: anytype, f: anytype, raw_prefix: []const u8) AotError!void {
    const params = self.module.parameters.items[f.params_first .. f.params_first + f.params_count];
    const ret_type = self.inferReturnType(f);

    try self.write("const _meta_");
    try self.write(raw_prefix);
    try self.writeIdent(f.name);
    try self.write(" = rt.FnMeta{ .name = \"");
    try self.write(unprefix(f.name));
    try self.write("\", .arity = ");
    var nbuf: [32]u8 = undefined;
    var fixed_count: usize = params.len;
    var has_varargs = false;
    var has_kwargs = false;
    for (params, 0..) |p, pi| {
        if (p.kind == .variadic) {
            has_varargs = true;
            if (pi < fixed_count) fixed_count = pi;
        } else if (p.kind == .keyword_variadic) {
            has_kwargs = true;
            if (pi < fixed_count) fixed_count = pi;
        }
    }
    try self.write(std.fmt.bufPrint(&nbuf, "{d}, .fixed_count = {d}", .{ params.len, fixed_count }) catch unreachable);
    try self.write(", .params = &.{");
    for (params, 0..) |p, pi| {
        if (pi > 0) try self.write(", ");
        try self.write("\"");
        try self.write(unprefix(p.name));
        try self.write("\"");
    }
    try self.write("}, .param_types = &.{");
    for (params, 0..) |p, pi| {
        if (pi > 0) try self.write(", ");
        try self.write("\"");
        try self.write(p.annotation orelse "dynamic");
        try self.write("\"");
    }
    try self.write("}, .return_type = \"");
    try self.write(f.return_type orelse "dynamic");
    try self.write(if (has_varargs) "\", .has_varargs = true" else "\", .has_varargs = false");
    try self.write(if (has_kwargs) ", .has_kwargs = true };\n" else ", .has_kwargs = false };\n");

    try self.write("fn _tramp_");
    try self.write(raw_prefix);
    try self.writeIdent(f.name);
    try self.write("(_: ?*anyopaque, _args: []const rt.RtVal) rt.KiranaError!rt.RtVal {\n");
    if (params.len == 0) try self.write("    _ = _args;\n");
    const is_void = std.mem.eql(u8, ret_type, "void");
    const is_pure = self.pure_fns.contains(f.name);
    try self.write(if (is_void) (if (is_pure) "    " else "    try ") else (if (is_pure) "    return rt.RtVal.from(" else "    return rt.RtVal.from(try "));
    try self.write(raw_prefix);
    try self.writeIdent(f.name);
    try self.write("(");
    try emitTrampolineArgs(AotError, self, params);
    try self.write(if (is_void) ");\n    return .none;\n}\n" else "));\n}\n");
    try self.write("fn _wrap_");
    try self.write(raw_prefix);
    try self.writeIdent(f.name);
    try self.write("() *rt.RtClosure { return rt.RtClosure.create(null, null, &_tramp_");
    try self.write(raw_prefix);
    try self.writeIdent(f.name);
    try self.write(", &_meta_");
    try self.write(raw_prefix);
    try self.writeIdent(f.name);
    try self.write("); }\n");
}

fn emitTrampolineArgs(comptime AotError: type, self: anytype, params: []const ast.Parameter) AotError!void {
    for (params, 0..) |p, pi| {
        if (pi > 0) try self.write(", ");
        var idx_buf: [32]u8 = undefined;
        const idx_s = std.fmt.bufPrint(&idx_buf, "{d}", .{pi}) catch unreachable;
        if (p.kind == .variadic) {
            try self.write("(if (_args.len > ");
            try self.write(idx_s);
            try self.write(") rt.RtList.create(_args[");
            try self.write(idx_s);
            try self.write("..]) else rt.RtList.create(&.{}))");
            continue;
        }
        if (p.kind == .keyword_variadic) {
            try self.write("rt.RtDict.create(&.{}, &.{})");
            continue;
        }
        const zt = self.paramZigType(p);
        try self.write("(if (_args.len > ");
        try self.write(idx_s);
        if (std.mem.eql(u8, zt, "rt.RtVal")) {
            try self.write(") _args[");
            try self.write(idx_s);
            try self.write("] else ");
            if (p.default_expr) |de| {
                try self.write("rt.RtVal.from(");
                try aot_expr.emitExpr(AotError, self, de, null);
                try self.write(")");
            } else try self.write("rt.RtVal.none");
            try self.write(")");
        } else if (std.mem.eql(u8, zt, "f64")) {
            try self.write(") _args[");
            try self.write(idx_s);
            try self.write("].asFloat() else ");
            if (p.default_expr) |de| try aot_expr.emitExpr(AotError, self, de, null) else try self.write("0.0");
            try self.write(")");
        } else if (std.mem.eql(u8, zt, "bool")) {
            try self.write(") _args[");
            try self.write(idx_s);
            try self.write("].truthy() else ");
            if (p.default_expr) |de| try aot_expr.emitExpr(AotError, self, de, null) else try self.write("false");
            try self.write(")");
        } else if (std.mem.eql(u8, zt, "[]const u8")) {
            try self.write(") rt.kiranaToStr(_args[");
            try self.write(idx_s);
            try self.write("]) else ");
            if (p.default_expr) |de| try aot_expr.emitExpr(AotError, self, de, null) else try self.write("\"\"");
            try self.write(")");
        } else {
            try self.write(") _args[");
            try self.write(idx_s);
            try self.write("].asInt() else ");
            if (p.default_expr) |de| {
                try aot_expr.emitExpr(AotError, self, de, null);
            } else if (p.default_value) |dv| {
                var dvbuf: [32]u8 = undefined;
                try self.write(std.fmt.bufPrint(&dvbuf, "{d}", .{dv}) catch unreachable);
            } else try self.write("0");
            try self.write(")");
        }
    }
}
