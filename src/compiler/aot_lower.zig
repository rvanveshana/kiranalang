//! AOT lowering helpers for structured exceptions (`try`/`except`/`finally`),
//! context managers (`with`), lambdas/closures, decorators, and function trampolines.

const std = @import("std");
const ast = @import("kirana_ast");
const ast_helpers = @import("kirana_ast_helpers");
const aot_expr = @import("aot_expr.zig");
const aot_helpers = @import("aot_helpers.zig");
const unprefix = aot_helpers.unprefix;

pub fn emitFunctionTrampoline(comptime AotError: type, self: anytype, f: anytype, raw_prefix: []const u8) AotError!void {
    const params = self.module.parameters.items[f.params_first .. f.params_first + f.params_count];
    const ret_type = self.inferReturnType(f);

    // Emit static FnMeta for kirana.inspect.fn_meta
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

pub fn emitAllLambdas(comptime AotError: type, self: anytype) AotError!void {
    for (self.lambdas.items, 0..) |lam, li| {
        var id_buf: [32]u8 = undefined;
        const id_s = std.fmt.bufPrint(&id_buf, "{d}", .{li}) catch unreachable;
        const params = self.module.parameters.items[lam.params_first .. lam.params_first + lam.params_count];

        try self.write("const _LambdaEnv_");
        try self.write(id_s);
        try self.write(" = struct {\n");
        for (lam.captures[0..lam.capture_count]) |cap| {
            try self.write("    ");
            try self.writeIdent(cap);
            try self.write(": *rt.RtCell,\n");
        }
        try self.write("    fn free(raw: *anyopaque) void {\n        const env: *@This() = @ptrCast(@alignCast(raw));\n        rt.allocator().destroy(env);\n    }\n");
        try self.write("    fn call(raw: ?*anyopaque, _args: []const rt.RtVal) rt.KiranaError!rt.RtVal {\n");
        if (lam.capture_count > 0) {
            try self.write("        const _env: *@This() = @ptrCast(@alignCast(raw.?));\n");
            for (lam.captures[0..lam.capture_count]) |cap| {
                try self.write("        var ");
                try self.writeIdent(cap);
                try self.write(" = _env.");
                try self.writeIdent(cap);
                try self.write("; _ = &");
                try self.writeIdent(cap);
                try self.write(";\n");
            }
        } else {
            try self.write("        _ = raw;\n");
        }
        if (params.len == 0) try self.write("        _ = _args;\n");
        for (params, 0..) |p, pi| {
            var pbuf: [32]u8 = undefined;
            const ps = std.fmt.bufPrint(&pbuf, "{d}", .{pi}) catch unreachable;
            try self.write("        var ");
            try self.writeIdent(p.name);
            try self.write(" = if (_args.len > ");
            try self.write(ps);
            try self.write(") _args[");
            try self.write(ps);
            try self.write("] else rt.RtVal.none; _ = &");
            try self.writeIdent(p.name);
            try self.write(";\n");
        }
        const saved_cells = self.cell_vars;
        self.cell_vars = .empty;
        defer {
            self.cell_vars.deinit(self.allocator);
            self.cell_vars = saved_cells;
        }
        for (lam.captures[0..lam.capture_count]) |cap| try self.cell_vars.put(self.allocator, cap, {});
        try self.write("        return rt.RtVal.from(");
        try aot_expr.emitExpr(AotError, self, lam.body, null);
        try self.write(");\n    }\n};\n");

        try self.write("fn _make_lambda_");
        try self.write(id_s);
        try self.write("(");
        for (lam.captures[0..lam.capture_count], 0..) |cap, ci| {
            if (ci > 0) try self.write(", ");
            try self.writeIdent(cap);
            try self.write(": *rt.RtCell");
        }
        try self.write(") *rt.RtClosure {\n");
        if (lam.capture_count > 0) {
            try self.write("    const env = rt.allocator().create(_LambdaEnv_");
            try self.write(id_s);
            try self.write(") catch @panic(\"OOM\");\n    env.* = .{ ");
            for (lam.captures[0..lam.capture_count], 0..) |cap, ci| {
                if (ci > 0) try self.write(", ");
                try self.write(".");
                try self.writeIdent(cap);
                try self.write(" = ");
                try self.writeIdent(cap);
            }
            try self.write(" };\n    return rt.RtClosure.create(env, &_LambdaEnv_");
            try self.write(id_s);
            try self.write(".free, &_LambdaEnv_");
            try self.write(id_s);
            try self.write(".call, null);\n}\n");
        } else {
            try self.write("    return rt.RtClosure.create(null, null, &_LambdaEnv_");
            try self.write(id_s);
            try self.write(".call, null);\n}\n");
        }
    }
}

pub fn emitAllNestedFunctions(comptime AotError: type, self: anytype) AotError!void {
    for (self.nested_fns.items, 0..) |nf, ni| {
        const st = self.module.statements.items[nf.stmt_idx];
        const f = st.kind.function;
        const params = self.module.parameters.items[f.params_first .. f.params_first + f.params_count];
        var id_buf: [32]u8 = undefined;
        const id_s = std.fmt.bufPrint(&id_buf, "{d}", .{ni}) catch unreachable;

        try self.write("const _NestedEnv_");
        try self.write(id_s);
        try self.write(" = struct {\n");
        for (nf.captures[0..nf.capture_count]) |cap| {
            try self.write("    ");
            try self.writeIdent(cap);
            try self.write(": *rt.RtCell,\n");
        }
        try self.write("    fn free(raw: *anyopaque) void {\n        const env: *@This() = @ptrCast(@alignCast(raw));\n        rt.allocator().destroy(env);\n    }\n");
        try self.write("    fn call(raw: ?*anyopaque, _args: []const rt.RtVal) rt.KiranaError!rt.RtVal {\n");
        if (nf.capture_count > 0) {
            try self.write("        const _env: *@This() = @ptrCast(@alignCast(raw.?));\n");
            for (nf.captures[0..nf.capture_count]) |cap| {
                try self.write("        var ");
                try self.writeIdent(cap);
                try self.write(" = _env.");
                try self.writeIdent(cap);
                try self.write("; _ = &");
                try self.writeIdent(cap);
                try self.write(";\n");
            }
        } else {
            try self.write("        _ = raw;\n");
        }
        if (params.len == 0) try self.write("        _ = _args;\n");

        var locals = std.StringHashMap(void).init(self.allocator);
        defer locals.deinit();
        const saved_cells = self.cell_vars;
        self.cell_vars = .empty;
        defer {
            self.cell_vars.deinit(self.allocator);
            self.cell_vars = saved_cells;
        }
        for (nf.captures[0..nf.capture_count]) |cap| {
            try self.cell_vars.put(self.allocator, cap, {});
            try locals.put(cap, {});
        }
        for (params, 0..) |p, pi| {
            var pbuf: [32]u8 = undefined;
            const ps = std.fmt.bufPrint(&pbuf, "{d}", .{pi}) catch unreachable;
            try self.write("        var ");
            try self.writeIdent(p.name);
            try self.write(": rt.RtVal = if (_args.len > ");
            try self.write(ps);
            try self.write(") _args[");
            try self.write(ps);
            try self.write("] else rt.RtVal.none; _ = &");
            try self.writeIdent(p.name);
            try self.write(";\n");
            try locals.put(p.name, {});
        }
        const saved_ret_val = self.return_as_rtval;
        const saved_ret_t = self.current_ret_type;
        self.return_as_rtval = true;
        self.current_ret_type = "rt.RtVal";
        defer {
            self.return_as_rtval = saved_ret_val;
            self.current_ret_type = saved_ret_t;
        }
        try self.hoistSuiteLocals(f.body_first, f.body_count, 2, &locals);
        try self.emitSuite(f.body_first, f.body_count, 2, &locals, null);
        if (!aot_helpers.suiteEndsWithTerminator(self.module, f.body_first, f.body_count)) {
            try self.write("        return .none;\n");
        }
        try self.write("    }\n};\n");

        try self.write("fn _make_nested_");
        try self.write(id_s);
        try self.write("(");
        for (nf.captures[0..nf.capture_count], 0..) |cap, ci| {
            if (ci > 0) try self.write(", ");
            try self.writeIdent(cap);
            try self.write(": *rt.RtCell");
        }
        try self.write(") *rt.RtClosure {\n");
        if (nf.capture_count > 0) {
            try self.write("    const env = rt.allocator().create(_NestedEnv_");
            try self.write(id_s);
            try self.write(") catch @panic(\"OOM\");\n    env.* = .{ ");
            for (nf.captures[0..nf.capture_count], 0..) |cap, ci| {
                if (ci > 0) try self.write(", ");
                try self.write(".");
                try self.writeIdent(cap);
                try self.write(" = ");
                try self.writeIdent(cap);
            }
            try self.write(" };\n    return rt.RtClosure.create(env, &_NestedEnv_");
            try self.write(id_s);
            try self.write(".free, &_NestedEnv_");
            try self.write(id_s);
            try self.write(".call, null);\n}\n");
        } else {
            try self.write("    return rt.RtClosure.create(null, null, &_NestedEnv_");
            try self.write(id_s);
            try self.write(".call, null);\n}\n");
        }
    }
}

fn emitTryCaptureArgs(comptime AotError: type, self: anytype, captured_names: []const []const u8, outer_refs: anytype, old_ctx: []const u8) AotError!void {
    var sep = false;
    if (self.current_class_name != null) {
        try self.write(".tanna = ");
        if (old_ctx.len > 0) {
            try self.write(old_ctx);
            try self.write(".tanna");
        } else try self.write("tanna");
        sep = true;
    }
    for (captured_names) |cn| {
        if (sep) try self.write(", ");
        sep = true;
        try self.write(".");
        try self.writeIdent(cn);
        try self.write(" = ");
        if (outer_refs.contains(cn) or (self.cell_vars.contains(cn) and old_ctx.len > 0)) {
            try self.write(old_ctx);
            try self.write(".");
            try self.writeIdent(cn);
        } else if (self.cell_vars.contains(cn)) {
            try self.writeIdent(cn);
        } else {
            try self.write("&");
            try self.writeIdent(cn);
        }
    }
}

pub fn emitTryStmt(comptime AotError: type, self: anytype, try_stmt: anytype, depth: usize, locals: *std.StringHashMap(void), super_base: ?[]const u8) AotError!void {
    const tid = self.loop_counter;
    self.loop_counter += 1;
    var tbuf: [32]u8 = undefined;
    const ts = std.fmt.bufPrint(&tbuf, "{d}", .{tid}) catch unreachable;

    // Collect local variables already in scope to pass by pointer into the try body helper.
    var captured_names: std.ArrayListUnmanaged([]const u8) = .empty;
    defer captured_names.deinit(self.allocator);
    var lit = locals.keyIterator();
    while (lit.next()) |k| try captured_names.append(self.allocator, k.*);

    const old_ctx = self.active_ctx_name;
    var ctx_name_buf: [48]u8 = undefined;
    const fin_ctx_name = std.fmt.bufPrint(&ctx_name_buf, "_fctx_{d}", .{tid}) catch unreachable;
    var try_ctx_buf: [48]u8 = undefined;
    const try_ctx_name = std.fmt.bufPrint(&try_ctx_buf, "_tctx_{d}", .{tid}) catch unreachable;

    try self.indent(depth);
    try self.write("{\n");
    if (try_stmt.finally_count > 0) {
        try self.indent(depth + 1);
        try self.write("const _Fin_");
        try self.write(ts);
        try self.write(" = struct { fn run(_fin_in_");
        try self.write(ts);
        try self.write(": anytype) rt.KiranaError!void {\n");
        try self.indent(depth + 2);
        try self.write("var ");
        try self.write(fin_ctx_name);
        try self.write(" = _fin_in_");
        try self.write(ts);
        try self.write("; _ = &");
        try self.write(fin_ctx_name);
        try self.write(";\n");
        const saved_refs = self.ref_vars;
        const saved_in_try = self.in_try_body;
        const saved_ctx = self.active_ctx_name;
        self.ref_vars = .empty;
        self.in_try_body = false;
        self.active_ctx_name = fin_ctx_name;
        defer {
            self.ref_vars.deinit(self.allocator);
            self.ref_vars = saved_refs;
            self.in_try_body = saved_in_try;
            self.active_ctx_name = saved_ctx;
        }
        for (captured_names.items) |cn| {
            if (!self.cell_vars.contains(cn)) try self.ref_vars.put(self.allocator, cn, {});
        }
        var fin_locals = try locals.clone();
        defer fin_locals.deinit();
        try self.emitSuite(try_stmt.finally_first, try_stmt.finally_count, depth + 2, &fin_locals, super_base);
        try self.indent(depth + 1);
        try self.write("} };\n");
        try self.indent(depth + 1);
        try self.write("var _fin_ran_");
        try self.write(ts);
        try self.write(" = false;\n");
        try self.indent(depth + 1);
        try self.write("defer if (!_fin_ran_");
        try self.write(ts);
        try self.write(") { _fin_ran_");
        try self.write(ts);
        try self.write(" = true; _Fin_");
        try self.write(ts);
        try self.write(".run(.{");
        try emitTryCaptureArgs(AotError, self, captured_names.items, saved_refs, old_ctx);
        try self.write("}) catch {}; };\n");
    }

    const ret_is_void = std.mem.eql(u8, self.current_ret_type, "void");
    // Emit try body helper struct
    try self.indent(depth + 1);
    try self.write("const _Try_");
    try self.write(ts);
    try self.write(" = struct { fn run(_try_in_");
    try self.write(ts);
    try self.write(": anytype) rt.KiranaError!");
    if (ret_is_void) try self.write("bool") else {
        try self.write("?");
        try self.write(self.current_ret_type);
    }
    try self.write(" {\n");
    try self.indent(depth + 2);
    try self.write("var ");
    try self.write(try_ctx_name);
    try self.write(" = _try_in_");
    try self.write(ts);
    try self.write("; _ = &");
    try self.write(try_ctx_name);
    try self.write(";\n");
    {
        const saved_refs = self.ref_vars;
        const saved_in_try = self.in_try_body;
        const saved_ctx = self.active_ctx_name;
        self.ref_vars = .empty;
        self.in_try_body = true;
        self.active_ctx_name = try_ctx_name;
        defer {
            self.ref_vars.deinit(self.allocator);
            self.ref_vars = saved_refs;
            self.in_try_body = saved_in_try;
            self.active_ctx_name = saved_ctx;
        }
        for (captured_names.items) |cn| {
            if (!self.cell_vars.contains(cn)) try self.ref_vars.put(self.allocator, cn, {});
        }
        var body_locals = try locals.clone();
        defer body_locals.deinit();
        try self.emitSuite(try_stmt.body_first, try_stmt.body_count, depth + 2, &body_locals, super_base);
    }
    if (!aot_helpers.suiteEndsWithTerminator(self.module, try_stmt.body_first, try_stmt.body_count)) {
        try self.indent(depth + 2);
        try self.write(if (ret_is_void) "return false;\n" else "return null;\n");
    }
    try self.indent(depth + 1);
    try self.write("} };\n");

    try self.indent(depth + 1);
    try self.write("if (_Try_");
    try self.write(ts);
    try self.write(".run(.{");
    try emitTryCaptureArgs(AotError, self, captured_names.items, self.ref_vars, old_ctx);
    try self.write("})) |_try_res_");
    try self.write(ts);
    try self.write("| {\n");
    try self.indent(depth + 2);
    if (ret_is_void) {
        try self.write("if (_try_res_");
        try self.write(ts);
        try self.write(") return");
        if (self.in_try_body) try self.write(" true");
        try self.write(";\n");
    } else {
        try self.write("if (_try_res_");
        try self.write(ts);
        try self.write(") |_rv_");
        try self.write(ts);
        try self.write("| return _rv_");
        try self.write(ts);
        try self.write(";\n");
    }
    try self.indent(depth + 1);
    try self.write("} else |_k_err_");
    try self.write(ts);
    try self.write("| switch (_k_err_");
    try self.write(ts);
    try self.write(") {\n");
    try self.indent(depth + 2);
    try self.write("error.KiranaException => {\n");

    var single_fallback = [_]ast.ExceptClause{.{
        .first = try_stmt.except_first,
        .count = try_stmt.except_count,
        .binding = try_stmt.except_binding,
        .match_expr = try_stmt.except_match,
        .exc_type = try_stmt.except_type,
    }};
    const clauses: []const ast.ExceptClause = if (try_stmt.except_clauses_count > 0)
        self.module.except_clauses.items[try_stmt.except_clauses_first .. try_stmt.except_clauses_first + try_stmt.except_clauses_count]
    else if (try_stmt.except_count != 0)
        &single_fallback
    else
        &.{};

    if (clauses.len == 0) {
        try self.indent(depth + 3);
        try self.write("return error.KiranaException;\n");
    } else {
        var had_catchall = false;
        for (clauses, 0..) |clause, ci| {
            try self.indent(depth + 3);
            if (ci > 0) try self.write("else ");
            if (clause.exc_type) |et| {
                try self.write("if (rt.exceptionMatches(\"");
                try self.write(unprefix(et));
                try self.write("\")) {\n");
            } else if (clause.match_expr) |mexpr| {
                try self.write("if (rt.exceptionMatchesVal(");
                try aot_expr.emitExpr(AotError, self, mexpr, super_base);
                try self.write(")) {\n");
            } else {
                had_catchall = true;
                if (ci > 0) try self.write("{\n") else try self.write("if (true) {\n");
            }
            var h_locals = try locals.clone();
            defer h_locals.deinit();
            if (clause.binding) |b| {
                try self.indent(depth + 4);
                try self.write("var ");
                try self.writeIdent(b);
                try self.write(" = rt.active_exception.payload; _ = &");
                try self.writeIdent(b);
                try self.write(";\n");
                try h_locals.put(b, {});
            }
            try self.emitSuite(clause.first, clause.count, depth + 4, &h_locals, super_base);
            try self.indent(depth + 3);
            try self.write("}\n");
            if (had_catchall) break;
        }
        if (!had_catchall) {
            try self.indent(depth + 3);
            try self.write("else return error.KiranaException;\n");
        }
    }
    try self.indent(depth + 2);
    try self.write("},\n");
    try self.indent(depth + 1);
    try self.write("}\n");
    if (try_stmt.finally_count > 0) {
        try self.indent(depth + 1);
        try self.write("if (!_fin_ran_");
        try self.write(ts);
        try self.write(") { _fin_ran_");
        try self.write(ts);
        try self.write(" = true; try _Fin_");
        try self.write(ts);
        try self.write(".run(.{");
        try emitTryCaptureArgs(AotError, self, captured_names.items, self.ref_vars, old_ctx);
        try self.write("}); }\n");
    }
    try self.indent(depth);
    try self.write("}\n");
}

pub fn emitWithStmt(comptime AotError: type, self: anytype, ctx: anytype, depth: usize, locals: *std.StringHashMap(void), super_base: ?[]const u8) AotError!void {
    const wid = self.loop_counter;
    self.loop_counter += 1;
    var wbuf: [32]u8 = undefined;
    const ws = std.fmt.bufPrint(&wbuf, "{d}", .{wid}) catch unreachable;
    const val_expr = self.module.expressions.items[ctx.value];
    const is_lval = val_expr.kind == .name and locals.contains(val_expr.kind.name) and !self.cell_vars.contains(val_expr.kind.name);
    try self.indent(depth);
    try self.write("{\n");
    if (!is_lval) {
        try self.indent(depth + 1);
        try self.write("var _with_mgr_");
        try self.write(ws);
        try self.write(" = ");
        try aot_expr.emitExpr(AotError, self, ctx.value, super_base);
        try self.write(";\n");
    }
    try self.indent(depth + 1);
    try self.write("defer rt.kiranaContextExit(");
    if (is_lval) {
        try self.write("&");
        try aot_expr.emitExpr(AotError, self, ctx.value, super_base);
    } else {
        try self.write("&_with_mgr_");
        try self.write(ws);
    }
    try self.write(");\n");
    var body_locals = try locals.clone();
    defer body_locals.deinit();
    if (ctx.binding) |b| {
        try self.indent(depth + 1);
        try self.write("var ");
        try self.writeIdent(b);
        try self.write(" = try rt.kiranaContextEnter(");
        if (is_lval) {
            try self.write("&");
            try aot_expr.emitExpr(AotError, self, ctx.value, super_base);
        } else {
            try self.write("&_with_mgr_");
            try self.write(ws);
        }
        try self.write("); _ = &");
        try self.writeIdent(b);
        try self.write(";\n");
        try body_locals.put(b, {});
    } else {
        try self.indent(depth + 1);
        try self.write("_ = try rt.kiranaContextEnter(");
        if (is_lval) {
            try self.write("&");
            try aot_expr.emitExpr(AotError, self, ctx.value, super_base);
        } else {
            try self.write("&_with_mgr_");
            try self.write(ws);
        }
        try self.write(");\n");
    }
    try self.emitSuite(ctx.body_first, ctx.body_count, depth + 1, &body_locals, super_base);
    try self.indent(depth);
    try self.write("}\n");
}

pub fn emitForStmt(comptime AotError: type, self: anytype, line: usize, ctrl: anytype, depth: usize, locals: *std.StringHashMap(void), super_base: ?[]const u8) AotError!void {
    const config = @import("kirana_config");
    const target = ctrl.target orelse return self.fail(line, "for loop missing target variable");
    const iter_id = ctrl.iterable orelse return self.fail(line, "for loop missing iterable");
    const iter_expr = self.module.expressions.items[iter_id];
    const is_direct_range = iter_expr.kind == .call and
        self.module.expressions.items[iter_expr.kind.call.callee].kind == .name and
        config.isCoreBuiltinAny(self.module.expressions.items[iter_expr.kind.call.callee].kind.name, .range) and
        iter_expr.kind.call.arg_count >= 1 and iter_expr.kind.call.arg_count <= 3;

    const lid = self.loop_counter;
    self.loop_counter += 1;
    var lbuf: [32]u8 = undefined;
    const ls = std.fmt.bufPrint(&lbuf, "{d}", .{lid}) catch unreachable;
    const is_discard = std.mem.eql(u8, unprefix(target), "_");
    const already_in_scope = !is_discard and (locals.contains(target) or self.module_globals.contains(target));

    var body_locals = try locals.clone();
    defer body_locals.deinit();

    try self.write("{\n");
    if (is_direct_range) {
        const call = iter_expr.kind.call;
        const args = self.module.call_args.items[call.first_arg .. call.first_arg + call.arg_count];
        var idx_buf: [48]u8 = undefined;
        const idx_name: ?[]const u8 = if (is_discard) (std.fmt.bufPrint(&idx_buf, "_k_idx_{d}", .{lid}) catch unreachable) else null;

        try self.indent(depth + 1);
        if (idx_name) |inm| {
            try self.write("var ");
            try self.write(inm);
            try self.write(": i64 = ");
        } else if (already_in_scope) {
            try self.write("var _k_idx_");
            try self.write(ls);
            try self.write(": i64 = ");
        } else {
            try self.write("var ");
            try self.writeIdent(target);
            try self.write(": i64 = ");
            try body_locals.put(target, {});
        }
        if (call.arg_count == 1) try self.write("0") else try aot_expr.emitExpr(AotError, self, args[0], super_base);
        try self.write(";\n");

        try self.indent(depth + 1);
        try self.write("const _k_end_");
        try self.write(ls);
        try self.write(": i64 = ");
        try aot_expr.emitExpr(AotError, self, if (call.arg_count == 1) args[0] else args[1], super_base);
        try self.write(";\n");

        if (call.arg_count <= 2) {
            try self.indent(depth + 1);
            try self.write("while (");
            if (idx_name) |inm| try self.write(inm) else if (already_in_scope) { try self.write("_k_idx_"); try self.write(ls); } else try self.writeIdent(target);
            try self.write(" < _k_end_");
            try self.write(ls);
            try self.write(") : (");
            if (idx_name) |inm| try self.write(inm) else if (already_in_scope) { try self.write("_k_idx_"); try self.write(ls); } else try self.writeIdent(target);
            try self.write(" += 1) {\n");
        } else {
            try self.indent(depth + 1);
            try self.write("const _k_step_");
            try self.write(ls);
            try self.write(": i64 = ");
            try aot_expr.emitExpr(AotError, self, args[2], super_base);
            try self.write(";\n");
            try self.indent(depth + 1);
            try self.write("if (_k_step_");
            try self.write(ls);
            try self.write(" == 0) return rt.throwBuiltin(\"ZeroDivisionError\", \"range step is 0\");\n");
            try self.indent(depth + 1);
            try self.write("while (if (_k_step_");
            try self.write(ls);
            try self.write(" > 0) ");
            if (idx_name) |inm| try self.write(inm) else if (already_in_scope) { try self.write("_k_idx_"); try self.write(ls); } else try self.writeIdent(target);
            try self.write(" < _k_end_");
            try self.write(ls);
            try self.write(" else ");
            if (idx_name) |inm| try self.write(inm) else if (already_in_scope) { try self.write("_k_idx_"); try self.write(ls); } else try self.writeIdent(target);
            try self.write(" > _k_end_");
            try self.write(ls);
            try self.write(") : (");
            if (idx_name) |inm| try self.write(inm) else if (already_in_scope) { try self.write("_k_idx_"); try self.write(ls); } else try self.writeIdent(target);
            try self.write(" += _k_step_");
            try self.write(ls);
            try self.write(") {\n");
        }
        if (already_in_scope) {
            try self.indent(depth + 2);
            if (self.module_globals.contains(target) and !locals.contains(target)) {
                try self.writeIdent(target);
                try self.write(" = rt.RtVal.from(_k_idx_");
                try self.write(ls);
                try self.write(");\n");
            } else {
                try self.writeIdent(target);
                try self.write(" = rt.coerce(@TypeOf(");
                try self.writeIdent(target);
                try self.write("), _k_idx_");
                try self.write(ls);
                try self.write(");\n");
            }
        }
        try self.emitSuite(ctrl.body_first, ctrl.body_count, depth + 2, &body_locals, super_base);
        try self.indent(depth + 1);
        try self.write("}\n");
    } else {
        try self.indent(depth + 1);
        try self.write("for (rt.kiranaIter(");
        try aot_expr.emitExpr(AotError, self, iter_id, super_base);
        try self.write(")) |_k_item_");
        try self.write(ls);
        try self.write("| {\n");
        try self.indent(depth + 2);
        if (is_discard) {
            try self.write("_ = _k_item_");
            try self.write(ls);
            try self.write(";\n");
        } else if (already_in_scope) {
            try self.writeIdent(target);
            try self.write(" = rt.coerce(@TypeOf(");
            try self.writeIdent(target);
            try self.write("), _k_item_");
            try self.write(ls);
            try self.write(");\n");
        } else {
            try self.write("var ");
            try self.writeIdent(target);
            try self.write(" = _k_item_");
            try self.write(ls);
            try self.write("; _ = &");
            try self.writeIdent(target);
            try self.write(";\n");
            try body_locals.put(target, {});
        }
        try self.emitSuite(ctrl.body_first, ctrl.body_count, depth + 2, &body_locals, super_base);
        try self.indent(depth + 1);
        try self.write("}\n");
    }
    try self.indent(depth);
    try self.write("}\n");
}
