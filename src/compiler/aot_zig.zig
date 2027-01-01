//! Native AOT backend (`kirana build <file.krn>`): lowers full KiranaLang AST to Zig/LLVM.
const std = @import("std");
const ast = @import("kirana_ast");
const config = @import("kirana_config");
const ast_helpers = @import("kirana_ast_helpers");
const aot_helpers = @import("aot_helpers.zig");
const aot_expr = @import("aot_expr.zig");
const aot_lower = @import("aot_lower.zig");
const aot_class = @import("aot_class.zig");
const isRootExportFunction = aot_helpers.isRootExportFunction;
const unprefix = aot_helpers.unprefix;
const isBuiltinStdlibWrapper = aot_helpers.isBuiltinStdlibWrapper;

pub const AotError = std.mem.Allocator.Error || error{UnsupportedAotConstruct};
pub const BuildKind = enum { executable, wasm, shared };
pub const AotDiag = struct { line: usize = 0, reason: []const u8 = "" };
pub const UsedRuntimes = aot_helpers.UsedRuntimes;
pub const EmitResult = struct { source: []u8, used: UsedRuntimes };
pub const runtime_source = @embedFile("aot_rt.zig");
pub const ops_runtime_source = @embedFile("aot_ops_rt.zig");
pub const buf_runtime_source = @embedFile("aot_buf_rt.zig");
pub const json_runtime_source = @embedFile("aot_json_rt.zig");
pub const proc_runtime_source = @embedFile("aot_proc_rt.zig");
pub const net_http_runtime_source = @embedFile("aot_net_http_rt.zig");
pub const task_runtime_source = @embedFile("aot_task_rt.zig");
pub const ffi_runtime_source = @embedFile("aot_ffi_rt.zig");
pub const file_runtime_source = @embedFile("aot_file_rt.zig");

pub const NestedFnInfo = struct {
    stmt_idx: usize,
    captures: [64][]const u8 = undefined,
    capture_count: usize = 0,
};

pub fn emitZig(allocator: std.mem.Allocator, module: *const ast.Module) AotError![]u8 {
    return emitZigDetailed(allocator, module, .executable, null);
}
pub fn emitZigForKind(allocator: std.mem.Allocator, module: *const ast.Module, kind: BuildKind) AotError![]u8 {
    return emitZigDetailed(allocator, module, kind, null);
}
pub fn emitZigDetailed(allocator: std.mem.Allocator, module: *const ast.Module, kind: BuildKind, diag: ?*AotDiag) AotError![]u8 {
    const res = try emitZigWithRuntimes(allocator, module, kind, diag);
    return res.source;
}

pub fn emitZigWithRuntimes(allocator: std.mem.Allocator, module: *const ast.Module, kind: BuildKind, diag: ?*AotDiag) AotError!EmitResult {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(allocator);

    var reachable = try aot_helpers.collectReachableFunctions(allocator, module);
    defer reachable.deinit();
    var emitter = Emitter{ .allocator = allocator, .module = module, .out = &out, .diag = diag };
    defer emitter.deinit();
    emitter.module_globals = try aot_helpers.collectModuleGlobals(allocator, module);
    var git = emitter.module_globals.keyIterator();
    while (git.next()) |gk| {
        try emitter.write("var ");
        try emitter.writeIdent(gk.*);
        try emitter.write(": rt.RtVal = .none;\n");
    }

    // Collect functions, captures, lambdas, and escaped capture variables.
    var all_fn_stmts: std.ArrayListUnmanaged(usize) = .empty;
    defer all_fn_stmts.deinit(allocator);
    try ast_helpers.collectFunctionStatements(allocator, module, &all_fn_stmts);
    var all_fn_caps: std.ArrayListUnmanaged(ast_helpers.FunctionCaptureInfo) = .empty;
    defer all_fn_caps.deinit(allocator);
    ast_helpers.collectFunctionCaptures(allocator, module, all_fn_stmts.items, &all_fn_caps) catch return error.UnsupportedAotConstruct;
    ast_helpers.collectLambdaInfos(allocator, module, all_fn_caps.items, &emitter.lambdas) catch return error.UnsupportedAotConstruct;

    for (emitter.lambdas.items) |lam| {
        for (lam.captures[0..lam.capture_count]) |cap| try emitter.escaped_vars.put(allocator, cap, {});
    }

    // Identify top-level functions, decorated functions, and nested functions inside functions.
    var top_idx: usize = 0;
    var top_fn_set = std.AutoHashMap(usize, void).init(allocator);
    defer top_fn_set.deinit();
    var class_ranges: std.ArrayListUnmanaged([2]usize) = .empty;
    defer class_ranges.deinit(allocator);
    while (top_idx < module.statements.items.len) {
        const st = module.statements.items[top_idx];
        switch (st.kind) {
            .function => |f| {
                try top_fn_set.put(top_idx, {});
                if (!isBuiltinStdlibWrapper(f.name) and (isRootExportFunction(f.name) or reachable.contains(f.name))) {
                    try emitter.top_level_fns.put(allocator, f.name, top_idx);
                    if (f.decorators_count > 0) try emitter.decorated_fns.put(allocator, f.name, top_idx) else if (aot_helpers.isPureNonThrowingFn(module, f)) try emitter.pure_fns.put(allocator, f.name, {});
                }
                top_idx = @max(top_idx + 1, f.body_first + f.body_count);
            },
            .class_decl => |c| {
                try class_ranges.append(allocator, .{ c.body_first, c.body_first + c.body_count });
                const san = try allocator.dupe(u8, c.name);
                for (san) |*ch| if (ch.* == '@' or ch.* == ':') {
                    ch.* = '_';
                };
                try emitter.owned_strs.append(allocator, san);
                try emitter.class_name_map.put(allocator, c.name, san);
                try emitter.class_name_map.put(allocator, unprefix(c.name), san);
                top_idx = @max(top_idx + 1, c.body_first + c.body_count);
            },
            else => top_idx += 1,
        }
    }

    for (all_fn_stmts.items, 0..) |stmt_i, fi| {
        if (top_fn_set.contains(stmt_i)) continue;
        var in_class = false;
        for (class_ranges.items) |r| if (stmt_i >= r[0] and stmt_i < r[1]) {
            in_class = true;
            break;
        };
        if (in_class) continue;
        var nf = NestedFnInfo{ .stmt_idx = stmt_i, .capture_count = all_fn_caps.items[fi].capture_count };
        @memcpy(nf.captures[0..nf.capture_count], all_fn_caps.items[fi].captures[0..nf.capture_count]);
        for (nf.captures[0..nf.capture_count]) |cap| try emitter.escaped_vars.put(allocator, cap, {});
        try emitter.nested_fn_map.put(allocator, stmt_i, emitter.nested_fns.items.len);
        try emitter.nested_fns.append(allocator, nf);
    }

    // Emit top-level functions and classes.
    var idx: usize = 0;
    while (idx < module.statements.items.len) {
        const stmt = module.statements.items[idx];
        switch (stmt.kind) {
            .function => |f| {
                if (!isBuiltinStdlibWrapper(f.name) and (isRootExportFunction(f.name) or reachable.contains(f.name))) {
                    const saved = out.items.len;
                    const is_deco = f.decorators_count > 0;
                    const prefix: []const u8 = if (is_deco) "_raw_" else "";
                    const emit_res = blk: {
                        emitter.emitFunction(f, prefix) catch |err| break :blk err;
                        aot_class.emitFunctionTrampoline(AotError, &emitter, f, prefix) catch |err| break :blk err;
                        if (is_deco) {
                            emitter.write("var ") catch |err| break :blk err;
                            emitter.writeIdent(f.name) catch |err| break :blk err;
                            emitter.write(": *rt.RtClosure = undefined;\n") catch |err| break :blk err;
                        }
                        break :blk {};
                    };
                    emit_res catch |err| if (err == error.UnsupportedAotConstruct and !isRootExportFunction(f.name)) {
                        out.shrinkRetainingCapacity(saved);
                        _ = emitter.top_level_fns.remove(f.name);
                        if (diag) |d| d.* = .{};
                    } else return err;
                }
                idx = @max(idx + 1, f.body_first + f.body_count);
            },
            .class_decl => |c| {
                try aot_class.emitClass(AotError, &emitter, c);
                idx = @max(idx + 1, c.body_first + c.body_count);
            },
            else => idx += 1,
        }
    }

    // Emit hoisted lambdas and nested closures.
    try aot_lower.emitAllLambdas(AotError, &emitter);
    try aot_lower.emitAllNestedFunctions(AotError, &emitter);

    // Emit module decorator initializer `_kirana_init()`.
    try aot_class.emitModuleInit(AotError, &emitter);

    if (kind == .shared) {
        try out.appendSlice(allocator, "export fn kirana_free_str(ptr: ?[*:0]u8) callconv(.c) void { proc_rt.freeCString(ptr); }\nexport fn kirana_proc_last_status(h: i64) callconv(.c) i64 { return proc_rt.procLastStatus(h); }\n");
        idx = 0;
        while (idx < module.statements.items.len) {
            const stmt = module.statements.items[idx];
            switch (stmt.kind) {
                .function => |f| {
                    if (!isBuiltinStdlibWrapper(f.name) and isRootExportFunction(f.name)) try aot_class.emitSharedExport(AotError, &emitter, f);
                    idx = @max(idx + 1, f.body_first + f.body_count);
                },
                .class_decl => |c| idx = @max(idx + 1, c.body_first + c.body_count),
                else => idx += 1,
            }
        }
        const used = UsedRuntimes.detectFromEmitted(out.items, true);
        var final_src: std.ArrayListUnmanaged(u8) = .empty;
        errdefer final_src.deinit(allocator);
        try used.appendHeader(allocator, &final_src);
        try final_src.appendSlice(allocator, out.items);
        out.deinit(allocator);
        return .{ .source = try final_src.toOwnedSlice(allocator), .used = used };
    }

    try out.appendSlice(allocator, "fn _kirana_entry() rt.KiranaError!void {\n    try _kirana_init();\n");
    var locals = std.StringHashMap(void).init(allocator);
    defer locals.deinit();
    idx = 0;
    while (idx < module.statements.items.len) {
        const stmt = module.statements.items[idx];
        switch (stmt.kind) {
            .function => |f| idx = @max(idx + 1, f.body_first + f.body_count),
            .class_decl => |c| idx = @max(idx + 1, c.body_first + c.body_count),
            else => {
                try emitter.emitStmt(idx, 1, &locals, null);
                idx = nextStmt(module, stmt, idx);
            },
        }
    }
    try out.appendSlice(allocator, "}\n");

    const used = UsedRuntimes.detectFromEmitted(out.items, false);
    var final_src: std.ArrayListUnmanaged(u8) = .empty;
    errdefer final_src.deinit(allocator);
    try used.appendHeader(allocator, &final_src);
    try final_src.appendSlice(allocator, out.items);
    out.deinit(allocator);

    if (kind == .wasm) {
        try final_src.appendSlice(allocator, "export fn kirana_main() void {\n    _kirana_entry() catch {};\n}\n");
    } else {
        try used.appendMain(allocator, &final_src);
    }
    return .{ .source = try final_src.toOwnedSlice(allocator), .used = used };
}

const Emitter = struct {
    allocator: std.mem.Allocator,
    module: *const ast.Module,
    out: *std.ArrayListUnmanaged(u8),
    diag: ?*AotDiag = null,
    var_classes: std.StringHashMapUnmanaged([]const u8) = .empty,
    class_bases: std.StringHashMapUnmanaged([]const u8) = .empty,
    class_name_map: std.StringHashMapUnmanaged([]const u8) = .empty,
    owned_strs: std.ArrayListUnmanaged([]u8) = .empty,
    lambdas: std.ArrayListUnmanaged(ast_helpers.LambdaInfo) = .empty,
    nested_fns: std.ArrayListUnmanaged(NestedFnInfo) = .empty,
    nested_fn_map: std.AutoHashMapUnmanaged(usize, usize) = .empty,
    escaped_vars: std.StringHashMapUnmanaged(void) = .empty,
    cell_vars: std.StringHashMapUnmanaged(void) = .empty,
    ref_vars: std.StringHashMapUnmanaged(void) = .empty,
    top_level_fns: std.StringHashMapUnmanaged(usize) = .empty,
    pure_fns: std.StringHashMapUnmanaged(void) = .empty,
    decorated_fns: std.StringHashMapUnmanaged(usize) = .empty,
    module_globals: std.StringHashMapUnmanaged(void) = .empty,
    closure_locals: std.StringHashMapUnmanaged(void) = .empty,
    stack_obj_classes: std.StringHashMapUnmanaged([]const u8) = .empty,
    current_suite_end: usize = 0,
    return_as_rtval: bool = false,
    current_ret_type: []const u8 = "void",
    current_class_name: ?[]const u8 = null,
    in_try_body: bool = false,
    in_try_flow: bool = false,
    try_loop_depth: usize = 0,
    active_ctx_name: []const u8 = "",
    loop_counter: usize = 0,

    fn deinit(self: *Emitter) void {
        self.var_classes.deinit(self.allocator);
        self.class_bases.deinit(self.allocator);
        self.class_name_map.deinit(self.allocator);
        for (self.owned_strs.items) |s| self.allocator.free(s);
        self.owned_strs.deinit(self.allocator);
        self.lambdas.deinit(self.allocator);
        self.nested_fns.deinit(self.allocator);
        self.nested_fn_map.deinit(self.allocator);
        self.escaped_vars.deinit(self.allocator);
        self.cell_vars.deinit(self.allocator);
        self.ref_vars.deinit(self.allocator);
        self.top_level_fns.deinit(self.allocator);
        self.pure_fns.deinit(self.allocator);
        self.decorated_fns.deinit(self.allocator);
        self.module_globals.deinit(self.allocator);
        self.closure_locals.deinit(self.allocator);
        self.stack_obj_classes.deinit(self.allocator);
    }

    pub fn fail(self: *Emitter, line: usize, reason: []const u8) AotError {
        if (self.diag) |d| {
            d.line = line;
            d.reason = reason;
        }
        return error.UnsupportedAotConstruct;
    }
    pub fn write(self: *Emitter, s: []const u8) AotError!void {
        try self.out.appendSlice(self.allocator, s);
    }
    fn isZigKeyword(s: []const u8) bool {
        const kws = [_][]const u8{
            "error",    "test",        "const",     "var",       "fn",          "pub",
            "struct",   "enum",        "union",     "align",     "export",      "extern",
            "comptime", "inline",      "packed",    "volatile",  "defer",       "errdefer",
            "catch",    "orelse",      "switch",    "undefined", "unreachable", "anytype",
            "opaque",   "threadlocal", "nosuspend", "suspend",   "resume",      "callconv",
        };
        for (kws) |kw| if (std.mem.eql(u8, s, kw)) return true;
        return false;
    }

    pub fn writeMethodIdent(self: *Emitter, s: []const u8) AotError!void {
        if (isZigKeyword(s)) {
            try self.write("@\"");
            try self.write(s);
            try self.write("\"");
            return;
        }
        try self.writeIdent(s);
    }

    pub fn writeIdent(self: *Emitter, s: []const u8) AotError!void {
        for (s) |ch| try self.out.append(self.allocator, if (ch == '@' or ch == ':') '_' else ch);
    }
    pub fn indent(self: *Emitter, depth: usize) AotError!void {
        for (0..depth) |_| try self.write("    ");
    }

    pub fn zigType(name: ?[]const u8) []const u8 {
        const n = name orelse return "i64";
        return switch (config.resolveTypeTag(n) orelse .integer) {
            .float => "f64",
            .boolean => "bool",
            .string => "[]const u8",
            else => "i64",
        };
    }

    pub fn paramZigType(self: *const Emitter, p: ast.Parameter) []const u8 {
        if (p.kind == .variadic) return "*rt.RtList";
        if (p.kind == .keyword_variadic) return "*rt.RtDict";
        if (p.annotation) |ann| {
            if (self.class_name_map.contains(ann)) return "rt.RtVal";
            if (config.resolveTypeTag(ann)) |tag| return switch (tag) {
                .integer => "i64",
                .float => "f64",
                .boolean => "bool",
                .string => "[]const u8",
                else => "rt.RtVal",
            };
            return "rt.RtVal";
        }
        return "rt.RtVal";
    }

    pub fn inferReturnType(self: *const Emitter, f: anytype) []const u8 {
        if (f.return_type) |rt_name| {
            if (self.class_name_map.contains(rt_name)) return "rt.RtVal";
            if (std.mem.eql(u8, rt_name, "dict")) return "*rt.RtDict";
            if (config.resolveTypeTag(rt_name)) |tag| return switch (tag) {
                .integer => "i64",
                .float => "f64",
                .boolean => "bool",
                .string => "[]const u8",
                .function => "*rt.RtClosure",
                .list, .tuple, .set => "*rt.RtList",
                .none => "void",
                else => "rt.RtVal",
            };
            return "rt.RtVal";
        }
        var has_return = false;
        var all_int = true;
        var i: usize = f.body_first;
        while (i < f.body_first + f.body_count and i < self.module.statements.items.len) {
            const st = self.module.statements.items[i];
            if (st.kind == .function) {
                i = aot_helpers.nextStmtIdx(self.module, st, i);
                continue;
            }
            if (st.kind == .return_stmt) {
                has_return = true;
                if (st.kind.return_stmt) |val_id| {
                    const rk = self.module.expressions.items[val_id].kind;
                    switch (rk) {
                        .integer => {},
                        .binary => |b| switch (b.op) {
                            .add, .subtract, .multiply, .floor_div, .modulo, .bit_and, .bit_or, .bit_xor, .shl, .shr => {},
                            else => all_int = false,
                        },
                        else => all_int = false,
                    }
                } else {
                    all_int = false;
                }
            }
            i += 1;
        }
        if (!has_return) return "rt.RtVal";
        return if (all_int) "i64" else "rt.RtVal";
    }

    fn scanHoistVars(self: *Emitter, first: usize, count: usize, in_nested: bool, out: *std.StringHashMap(void)) AotError!void {
        var i = first;
        while (i < first + count and i < self.module.statements.items.len) {
            const st = self.module.statements.items[i];
            switch (st.kind) {
                .function, .class_decl => {},
                .expression => |eid| {
                    const e = self.module.expressions.items[eid];
                    if (e.kind == .assignment and e.kind.assignment.target == null) {
                        const nm = e.kind.assignment.name;
                        if (in_nested or self.escaped_vars.contains(nm)) try out.put(nm, {});
                    }
                },
                .control => |ctrl| {
                    try self.scanHoistVars(ctrl.body_first, ctrl.body_count, true, out);
                    if (ctrl.else_count > 0) try self.scanHoistVars(ctrl.else_first, ctrl.else_count, true, out);
                },
                .try_stmt => |ts| {
                    try self.scanHoistVars(ts.body_first, ts.body_count, true, out);
                    if (ts.except_count > 0) try self.scanHoistVars(ts.except_first, ts.except_count, true, out);
                    if (ts.except_clauses_count > 0) {
                        for (self.module.except_clauses.items[ts.except_clauses_first .. ts.except_clauses_first + ts.except_clauses_count]) |cl| {
                            try self.scanHoistVars(cl.first, cl.count, true, out);
                        }
                    }
                    if (ts.finally_count > 0) try self.scanHoistVars(ts.finally_first, ts.finally_count, true, out);
                },
                .context => |ctx| {
                    try self.scanHoistVars(ctx.body_first, ctx.body_count, true, out);
                },
                else => {},
            }
            i = nextStmt(self.module, st, i);
        }
    }

    pub fn hoistSuiteLocals(self: *Emitter, first: usize, count: usize, depth: usize, locals: *std.StringHashMap(void)) AotError!void {
        var found = std.StringHashMap(void).init(self.allocator);
        defer found.deinit();
        try self.scanHoistVars(first, count, false, &found);
        var it = found.keyIterator();
        while (it.next()) |kp| {
            const nm = kp.*;
            if (locals.contains(nm) or self.module_globals.contains(nm)) continue;
            try locals.put(nm, {});
            try self.indent(depth);
            if (self.escaped_vars.contains(nm)) {
                try self.cell_vars.put(self.allocator, nm, {});
                try self.write("var ");
                try self.writeIdent(nm);
                try self.write(" = rt.RtCell.create(rt.RtVal.none); _ = &");
                try self.writeIdent(nm);
                try self.write(";\n");
            } else {
                try self.write("var ");
                try self.writeIdent(nm);
                try self.write(": rt.RtVal = .none; _ = &");
                try self.writeIdent(nm);
                try self.write(";\n");
            }
        }
    }

    pub fn isClosureName(self: *const Emitter, name: []const u8) bool {
        if (self.closure_locals.contains(name) or self.decorated_fns.contains(name)) return true;
        for (self.nested_fns.items) |nf| {
            if (std.mem.eql(u8, self.module.statements.items[nf.stmt_idx].kind.function.name, name)) return true;
        }
        return false;
    }

    pub fn findLambdaIndex(self: *const Emitter, expr_id: ast.ExprId) ?usize {
        for (self.lambdas.items, 0..) |lam, li| if (lam.expression == expr_id) return li;
        return null;
    }

    fn emitFunction(self: *Emitter, f: anytype, prefix: []const u8) AotError!void {
        const ret_t = self.inferReturnType(f);
        try self.write("fn ");
        try self.write(prefix);
        try self.writeIdent(f.name);
        try self.write("(");
        var locals = std.StringHashMap(void).init(self.allocator);
        defer locals.deinit();
        const saved_cells = self.cell_vars;
        self.cell_vars = .empty;
        defer {
            self.cell_vars.deinit(self.allocator);
            self.cell_vars = saved_cells;
        }
        const params = self.module.parameters.items[f.params_first .. f.params_first + f.params_count];
        for (params, 0..) |p, pi| {
            if (pi > 0) try self.write(", ");
            const escaped = self.escaped_vars.contains(p.name);
            if (escaped) try self.write("_arg_");
            try self.writeIdent(p.name);
            try self.write(": ");
            try self.write(self.paramZigType(p));
            try locals.put(p.name, {});
        }
        try self.write(if (self.pure_fns.contains(f.name)) ") " else ") rt.KiranaError!");
        try self.write(ret_t);
        try self.write(" {\n");
        for (params) |p| {
            if (self.escaped_vars.contains(p.name)) {
                try self.write("    var ");
                try self.writeIdent(p.name);
                try self.write(" = rt.RtCell.create(_arg_");
                try self.writeIdent(p.name);
                try self.write("); _ = &");
                try self.writeIdent(p.name);
                try self.write(";\n");
                try self.cell_vars.put(self.allocator, p.name, {});
            } else if (!try aot_helpers.bodyUsesName(self.allocator, self.module, f.body_first, f.body_count, p.name, false)) {
                try self.write("    _ = ");
                try self.writeIdent(p.name);
                try self.write(";\n");
            }
        }
        const saved_ret_t = self.current_ret_type;
        self.current_ret_type = ret_t;
        defer self.current_ret_type = saved_ret_t;
        try self.hoistSuiteLocals(f.body_first, f.body_count, 1, &locals);
        try self.emitSuite(f.body_first, f.body_count, 1, &locals, null);
        if (!std.mem.eql(u8, ret_t, "void") and !aot_helpers.suiteEndsWithTerminator(self.module, f.body_first, f.body_count)) {
            try self.write("    return ");
            try self.write(aot_class.defaultValueForType(ret_t));
            try self.write(";\n");
        }
        try self.write("}\n");
    }

    pub fn emitSuite(self: *Emitter, first: usize, count: usize, depth: usize, locals: *std.StringHashMap(void), super_base: ?[]const u8) AotError!void {
        const saved_end = self.current_suite_end;
        const saved_stk = self.stack_obj_classes;
        self.current_suite_end = first + count;
        self.stack_obj_classes = .empty;
        defer {
            self.stack_obj_classes.deinit(self.allocator);
            self.stack_obj_classes = saved_stk;
            self.current_suite_end = saved_end;
        }
        var i = first;
        while (i < first + count) {
            const st = self.module.statements.items[i];
            try self.emitStmt(i, depth, locals, super_base);
            i = nextStmt(self.module, st, i);
        }
    }

    pub fn emitStmt(self: *Emitter, idx: usize, depth: usize, locals: *std.StringHashMap(void), super_base: ?[]const u8) AotError!void {
        const stmt = self.module.statements.items[idx];
        switch (stmt.kind) {
            .return_stmt => |val| {
                try self.indent(depth);
                if (val) |v| {
                    if (self.return_as_rtval) {
                        try self.write("return rt.RtVal.from(");
                        try aot_expr.emitExpr(AotError, self, v, super_base);
                        try self.write(");\n");
                    } else {
                        try self.write("return rt.coerce(");
                        try self.write(self.current_ret_type);
                        try self.write(", ");
                        try aot_expr.emitExpr(AotError, self, v, super_base);
                        try self.write(");\n");
                    }
                } else if (self.in_try_body and std.mem.eql(u8, self.current_ret_type, "void")) {
                    try self.write("return true;\n");
                } else try self.write(if (self.return_as_rtval) "return .none;\n" else "return;\n");
            },
            .raise_stmt => |val| {
                try self.indent(depth);
                try self.write("return rt.throwValue(");
                if (val) |v| try aot_expr.emitExpr(AotError, self, v, super_base) else try self.write("\"Exception\"");
                try self.write(");\n");
            },
            .transfer => |kw| {
                try self.indent(depth);
                if (self.in_try_body and self.in_try_flow and self.try_loop_depth == 0 and (std.mem.eql(u8, kw, "break") or std.mem.eql(u8, kw, "continue"))) {
                    const code: []const u8 = if (std.mem.eql(u8, kw, "break")) "1" else "2";
                    const ret_v: []const u8 = if (std.mem.eql(u8, self.current_ret_type, "void")) "false" else "null";
                    try self.write("{ ");
                    try self.write(self.active_ctx_name);
                    try self.write("._k_flow.* = ");
                    try self.write(code);
                    try self.write("; return ");
                    try self.write(ret_v);
                    try self.write("; }\n");
                } else if (std.mem.eql(u8, kw, "break")) try self.write("break;\n") else if (std.mem.eql(u8, kw, "continue")) try self.write("continue;\n") else try self.write("{}\n");
            },
            .function => |f| {
                const ni = self.nested_fn_map.get(idx) orelse return self.fail(stmt.span.line, "nested function index missing");
                const nf = self.nested_fns.items[ni];
                var id_buf: [32]u8 = undefined;
                const id_s = std.fmt.bufPrint(&id_buf, "{d}", .{ni}) catch unreachable;
                try self.indent(depth);
                try self.write("var ");
                try self.writeIdent(f.name);
                try self.write(": *rt.RtClosure = _make_nested_");
                try self.write(id_s);
                try self.write("(");
                for (nf.captures[0..nf.capture_count], 0..) |cap, ci| {
                    if (ci > 0) try self.write(", ");
                    if (self.cell_vars.contains(cap)) {
                        try self.writeIdent(cap);
                    } else if (self.isReceiverIdent(cap)) {
                        try self.write("rt.RtCell.create(tanna)");
                    } else {
                        try self.write("rt.RtCell.create(");
                        try self.writeIdent(cap);
                        try self.write(")");
                    }
                }
                try self.write("); _ = &");
                try self.writeIdent(f.name);
                try self.write(";\n");
                try locals.put(f.name, {});
                try self.closure_locals.put(self.allocator, f.name, {});
                if (f.decorators_count > 0 and f.decorators_first + f.decorators_count <= self.module.decorators.items.len) {
                    var di: usize = f.decorators_count;
                    while (di > 0) {
                        di -= 1;
                        const deco = self.module.decorators.items[f.decorators_first + di];
                        if (deco.expr) |expr_id| {
                            try self.indent(depth);
                            try self.writeIdent(f.name);
                            try self.write(" = (try rt.kiranaCallValue(");
                            try aot_expr.emitExpr(AotError, self, expr_id, super_base);
                            try self.write(", &.{rt.RtVal.from(");
                            try self.writeIdent(f.name);
                            try self.write(")})).closure_v;\n");
                        }
                    }
                }
            },
            .try_stmt => |try_stmt| try aot_lower.emitTryStmt(AotError, self, try_stmt, depth, locals, super_base),
            .context => |ctx| try aot_lower.emitWithStmt(AotError, self, ctx, depth, locals, super_base),
            .control => |ctrl| {
                try self.indent(depth);
                if (std.mem.eql(u8, ctrl.keyword, "if") or std.mem.eql(u8, ctrl.keyword, "elif")) {
                    try self.write("if (rt.RtVal.from(");
                    try aot_expr.emitExpr(AotError, self, ctrl.condition.?, super_base);
                    try self.write(").truthy()) {\n");
                    try self.emitSuite(ctrl.body_first, ctrl.body_count, depth + 1, locals, super_base);
                    try self.indent(depth);
                    if (ctrl.else_count > 0) {
                        try self.write("} else {\n");
                        try self.emitSuite(ctrl.else_first, ctrl.else_count, depth + 1, locals, super_base);
                        try self.indent(depth);
                    }
                    try self.write("}\n");
                } else if (std.mem.eql(u8, ctrl.keyword, "while")) {
                    try self.write("while (rt.RtVal.from(");
                    try aot_expr.emitExpr(AotError, self, ctrl.condition.?, super_base);
                    try self.write(").truthy()) {\n");
                    self.try_loop_depth += 1;
                    try self.emitSuite(ctrl.body_first, ctrl.body_count, depth + 1, locals, super_base);
                    self.try_loop_depth -= 1;
                    try self.indent(depth);
                    try self.write("}\n");
                } else if (std.mem.eql(u8, ctrl.keyword, "for")) {
                    try aot_lower.emitForStmt(AotError, self, stmt.span.line, ctrl, depth, locals, super_base);
                } else return self.fail(stmt.span.line, "unsupported control-flow construct in AOT mode");
            },
            .import => {},
            .expression => |expr_id| {
                const expr = self.module.expressions.items[expr_id];
                try self.indent(depth);
                if (expr.kind == .assignment and expr.kind.assignment.target == null) {
                    const a = expr.kind.assignment;
                    const rhs = self.module.expressions.items[a.value];
                    if (rhs.kind == .call and self.module.expressions.items[rhs.kind.call.callee].kind == .name) {
                        const cn = self.module.expressions.items[rhs.kind.call.callee].kind.name;
                        if (self.isClassName(cn)) try self.var_classes.put(self.allocator, a.name, cn);
                    }
                    if (rhs.kind == .lambda) try self.closure_locals.put(self.allocator, a.name, {});
                    const is_escaped = self.escaped_vars.contains(a.name);
                    if (!locals.contains(a.name) and self.module_globals.contains(a.name)) {
                        try self.writeIdent(a.name);
                        try self.write(" = rt.RtVal.from(");
                        try aot_expr.emitExpr(AotError, self, a.value, super_base);
                        try self.write(");\n");
                    } else if (!locals.contains(a.name)) {
                        try locals.put(a.name, {});
                        if (is_escaped) {
                            try self.cell_vars.put(self.allocator, a.name, {});
                            try self.write("var ");
                            try self.writeIdent(a.name);
                            try self.write(" = rt.RtCell.create(");
                            try aot_expr.emitExpr(AotError, self, a.value, super_base);
                            try self.write("); _ = &");
                            try self.writeIdent(a.name);
                            try self.write(";\n");
                        } else if (rhs.kind == .call and rhs.kind.call.keyword_count == 0 and self.module.expressions.items[rhs.kind.call.callee].kind == .name and self.isClassName(self.module.expressions.items[rhs.kind.call.callee].kind.name) and aot_helpers.isNonEscapingClassLocal(self.module, idx + 1, self.current_suite_end, a.name, self.module.expressions.items[rhs.kind.call.callee].kind.name)) {
                            try aot_class.emitStackObjectInit(AotError, self, a.name, self.module.expressions.items[rhs.kind.call.callee].kind.name, rhs.kind.call, super_base);
                        } else {
                            try self.write("var ");
                            try self.writeIdent(a.name);
                            if (a.annotation) |ann| {
                                if (config.resolveTypeTag(ann)) |tag| {
                                    if (tag == .integer or tag == .float or tag == .boolean or tag == .string) {
                                        try self.write(": ");
                                        try self.write(zigType(ann));
                                    }
                                }
                            } else if (rhs.kind == .integer) {
                                try self.write(": i64");
                            } else if (rhs.kind == .float) {
                                try self.write(": f64");
                            } else if (rhs.kind == .string) {
                                try self.write(": []const u8");
                            }
                            try self.write(" = ");
                            try aot_expr.emitExpr(AotError, self, a.value, super_base);
                            try self.write("; _ = &");
                            try self.writeIdent(a.name);
                            try self.write(";\n");
                        }
                    } else if (self.cell_vars.contains(a.name)) {
                        if (self.active_ctx_name.len > 0) {
                            try self.write(self.active_ctx_name);
                            try self.write(".");
                        }
                        try self.writeIdent(a.name);
                        try self.write(".value = rt.RtVal.from(");
                        try aot_expr.emitExpr(AotError, self, a.value, super_base);
                        try self.write(");\n");
                    } else if (self.ref_vars.contains(a.name)) {
                        try self.write(self.active_ctx_name);
                        try self.write(".");
                        try self.writeIdent(a.name);
                        try self.write(".* = rt.coerce(@TypeOf(");
                        try self.write(self.active_ctx_name);
                        try self.write(".");
                        try self.writeIdent(a.name);
                        try self.write(".*), ");
                        try aot_expr.emitExpr(AotError, self, a.value, super_base);
                        try self.write(");\n");
                    } else {
                        try self.writeIdent(a.name);
                        try self.write(" = rt.coerce(@TypeOf(");
                        try self.writeIdent(a.name);
                        try self.write("), ");
                        try aot_expr.emitExpr(AotError, self, a.value, super_base);
                        try self.write("); _ = &");
                        try self.writeIdent(a.name);
                        try self.write(";\n");
                    }
                } else if (expr.kind == .assignment and expr.kind.assignment.target != null) {
                    const target_expr = self.module.expressions.items[expr.kind.assignment.target.?];
                    if (target_expr.kind == .index) {
                        const ix = target_expr.kind.index;
                        try self.write("try ");
                        try aot_expr.emitExpr(AotError, self, ix.object, super_base);
                        try self.write(".set(");
                        try aot_expr.emitExpr(AotError, self, ix.index, super_base);
                        try self.write(", ");
                        try aot_expr.emitExpr(AotError, self, expr.kind.assignment.value, super_base);
                        try self.write(");\n");
                    } else if (target_expr.kind == .member) {
                        const mem = target_expr.kind.member;
                        try self.write("rt.kiranaSetAttr(");
                        try aot_expr.emitExpr(AotError, self, mem.object, super_base);
                        try self.write(", \"");
                        try self.write(unprefix(mem.name));
                        try self.write("\", ");
                        try aot_expr.emitExpr(AotError, self, expr.kind.assignment.value, super_base);
                        try self.write(");\n");
                    } else {
                        try aot_expr.emitExpr(AotError, self, expr.kind.assignment.target.?, super_base);
                        try self.write(" = ");
                        try aot_expr.emitExpr(AotError, self, expr.kind.assignment.value, super_base);
                        try self.write(";\n");
                    }
                } else {
                    try self.write("_ = ");
                    try aot_expr.emitExpr(AotError, self, expr_id, super_base);
                    try self.write(";\n");
                }
            },
            else => return self.fail(stmt.span.line, "unsupported statement in AOT mode"),
        }
    }

    pub fn isReceiverIdent(_: *const Emitter, n: []const u8) bool {
        return config.isReceiverName(unprefix(n));
    }

    pub fn isClassName(self: *const Emitter, name: []const u8) bool {
        for (self.module.statements.items) |st| if (st.kind == .class_decl and std.mem.eql(u8, st.kind.class_decl.name, name)) return true;
        return false;
    }
};

fn nextStmt(module: *const ast.Module, stmt: ast.Stmt, idx: usize) usize {
    return switch (stmt.kind) {
        .function => |v| @max(idx + 1, v.body_first + v.body_count),
        .class_decl => |v| @max(idx + 1, v.body_first + v.body_count),
        .control => |v| @max(idx + 1, @max(v.body_first + v.body_count, if (v.else_count == 0) 0 else v.else_first + v.else_count)),
        .try_stmt => |v| blk: {
            var end = @max(idx + 1, v.body_first + v.body_count);
            if (v.except_clauses_count > 0) {
                for (module.except_clauses.items[v.except_clauses_first .. v.except_clauses_first + v.except_clauses_count]) |cl| {
                    if (cl.count != 0) end = @max(end, cl.first + cl.count);
                }
            } else if (v.except_count != 0) end = @max(end, v.except_first + v.except_count);
            if (v.finally_count != 0) end = @max(end, v.finally_first + v.finally_count);
            break :blk end;
        },
        .context => |v| @max(idx + 1, v.body_first + v.body_count),
        else => idx + 1,
    };
}
