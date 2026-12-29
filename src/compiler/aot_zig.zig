//! Native AOT backend (`kirana build <file.krn>`): lowers typed KiranaLang AST
//! directly to idiomatic Zig and compiles via Zig's LLVM `-OReleaseFast` pipeline,
//! matching or beating Go AOT on CPU-bound loops, recursion, and OOP!

const std = @import("std");
const ast = @import("kirana_ast");
const config = @import("kirana_config");
const aot_helpers = @import("aot_helpers.zig");
const aot_expr = @import("aot_expr.zig");
const isRootExportFunction = aot_helpers.isRootExportFunction;
const unprefix = aot_helpers.unprefix;
const isBuiltinStdlibWrapper = aot_helpers.isBuiltinStdlibWrapper;

pub const AotError = std.mem.Allocator.Error || error{UnsupportedAotConstruct};
pub const BuildKind = enum { executable, wasm, shared };
pub const AotDiag = struct { line: usize = 0, reason: []const u8 = "" };
pub const runtime_source = @embedFile("aot_rt.zig");
pub const json_runtime_source = @embedFile("aot_json_rt.zig");
pub const proc_runtime_source = @embedFile("aot_proc_rt.zig");

pub fn emitZig(allocator: std.mem.Allocator, module: *const ast.Module) AotError![]u8 {
    return emitZigDetailed(allocator, module, .executable, null);
}

pub fn emitZigForKind(allocator: std.mem.Allocator, module: *const ast.Module, kind: BuildKind) AotError![]u8 {
    return emitZigDetailed(allocator, module, kind, null);
}

pub fn emitZigDetailed(allocator: std.mem.Allocator, module: *const ast.Module, kind: BuildKind, diag: ?*AotDiag) AotError![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(allocator);

    try out.appendSlice(allocator,
        \\const std = @import("std");
        \\const rt = @import("kirana_aot_rt.zig");
        \\const proc_rt = @import("kirana_aot_proc_rt.zig");
        \\const kiranaWriteStr = rt.kiranaWriteStr;
        \\const kiranaWriteVal = rt.kiranaWriteVal;
        \\const kiranaPrint = rt.kiranaPrint;
        \\const kiranaDiv = rt.kiranaDiv;
        \\const kiranaAdd = rt.kiranaAdd;
        \\const kiranaGet = rt.kiranaGet;
        \\const kiranaMonotonicMs = rt.kiranaMonotonicMs;
        \\const kiranaWallMs = rt.kiranaWallMs;
        \\const kiranaSleepMs = rt.kiranaSleepMs;
        \\
    );

    var reachable = try aot_helpers.collectReachableFunctions(allocator, module);
    defer reachable.deinit();
    var emitter = Emitter{ .allocator = allocator, .module = module, .out = &out, .diag = diag };
    defer emitter.deinit();
    var idx: usize = 0;
    while (idx < module.statements.items.len) {
        const stmt = module.statements.items[idx];
        switch (stmt.kind) {
            .function => |f| {
                if (f.decorators_count != 0 and isRootExportFunction(f.name)) return emitter.fail(stmt.span.line, "decorators ('@...') are not supported in AOT mode");
                if (!isBuiltinStdlibWrapper(f.name) and (isRootExportFunction(f.name) or reachable.contains(f.name))) {
                    const saved = out.items.len;
                    emitter.emitFunction(f) catch |err| if (err == error.UnsupportedAotConstruct and !isRootExportFunction(f.name)) {
                        out.shrinkRetainingCapacity(saved);
                        if (diag) |d| d.* = .{};
                    } else return err;
                }
                idx = @max(idx + 1, f.body_first + f.body_count);
            },
            .class_decl => |c| {
                if (c.decorators_count != 0) return emitter.fail(stmt.span.line, "class decorators ('@...') are not supported in AOT mode");
                try emitter.emitClass(c);
                idx = @max(idx + 1, c.body_first + c.body_count);
            },
            else => idx += 1,
        }
    }

    if (kind == .shared) {
        try out.appendSlice(allocator, "export fn kirana_free_str(ptr: ?[*:0]u8) callconv(.c) void { proc_rt.freeCString(ptr); }\n");
        idx = 0;
        while (idx < module.statements.items.len) {
            const stmt = module.statements.items[idx];
            switch (stmt.kind) {
                .function => |f| {
                    if (!isBuiltinStdlibWrapper(f.name) and isRootExportFunction(f.name)) {
                        try emitter.emitSharedExport(f);
                    }
                    idx = @max(idx + 1, f.body_first + f.body_count);
                },
                .class_decl => |c| idx = @max(idx + 1, c.body_first + c.body_count),
                else => idx += 1,
            }
        }
        return out.toOwnedSlice(allocator);
    }
    if (kind == .wasm) {
        try out.appendSlice(allocator, "export fn kirana_main() void {\n");
    } else {
        try out.appendSlice(allocator,
            \\pub fn main(init: std.process.Init) void {
            \\    rt.kirana_io = init.io;
            \\
        );
    }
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
                idx = nextStmt(stmt, idx);
            },
        }
    }
    try out.appendSlice(allocator, "}\n");
    return out.toOwnedSlice(allocator);
}

const Emitter = struct {
    allocator: std.mem.Allocator,
    module: *const ast.Module,
    out: *std.ArrayListUnmanaged(u8),
    diag: ?*AotDiag = null,
    var_classes: std.StringHashMapUnmanaged([]const u8) = .empty,
    class_bases: std.StringHashMapUnmanaged([]const u8) = .empty,
    class_fields: std.StringHashMapUnmanaged(std.StringHashMapUnmanaged(void)) = .empty,
    loop_counter: usize = 0,

    fn deinit(self: *Emitter) void {
        self.var_classes.deinit(self.allocator);
        self.class_bases.deinit(self.allocator);
        var it = self.class_fields.valueIterator();
        while (it.next()) |set| set.deinit(self.allocator);
        self.class_fields.deinit(self.allocator);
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

    pub fn writeIdent(self: *Emitter, s: []const u8) AotError!void {
        for (s) |ch| {
            if (ch == '@' or ch == ':') {
                try self.out.append(self.allocator, '_');
            } else {
                try self.out.append(self.allocator, ch);
            }
        }
    }

    fn indent(self: *Emitter, depth: usize) AotError!void {
        for (0..depth) |_| try self.write("    ");
    }

    fn zigType(name: ?[]const u8) []const u8 {
        const n = name orelse return "i64";
        return switch (config.resolveTypeTag(n) orelse .integer) {
            .float => "f64",
            .boolean => "bool",
            .string => "[]const u8",
            else => "i64",
        };
    }

    fn inferReturnType(self: *const Emitter, f: anytype) []const u8 {
        if (f.return_type) |rt_name| return zigType(rt_name);
        var i: usize = f.body_first;
        while (i < f.body_first + f.body_count and i < self.module.statements.items.len) : (i += 1) {
            if (self.module.statements.items[i].kind == .return_stmt) {
                if (self.module.statements.items[i].kind.return_stmt) |val_id| {
                    return switch (self.module.expressions.items[val_id].kind) {
                        .string => "[]const u8",
                        .float => "f64",
                        .boolean => "bool",
                        .array, .tuple, .set => "*rt.RtList",
                        .map => "*rt.RtDict",
                        else => "i64",
                    };
                }
            }
        }
        return "i64";
    }

    fn findInitParams(self: *const Emitter, class_name: []const u8) ?[]const ast.Parameter {
        var cur: ?[]const u8 = class_name;
        var depth: usize = 0;
        while (cur != null and depth < 16) : (depth += 1) {
            const cname = cur.?;
            for (self.module.statements.items) |st| {
                if (st.kind != .class_decl) continue;
                const c = st.kind.class_decl;
                if (!std.mem.eql(u8, c.name, cname)) continue;
                var j = c.body_first;
                while (j < c.body_first + c.body_count) : (j += 1) {
                    if (self.module.statements.items[j].kind == .function) {
                        const m = self.module.statements.items[j].kind.function;
                        const mn = m.method_name orelse m.name;
                        if (std.mem.eql(u8, mn, "init") or std.mem.eql(u8, mn, "huttu")) {
                            return self.module.parameters.items[m.params_first .. m.params_first + m.params_count];
                        }
                    }
                }
                cur = c.base;
                break;
            } else break;
        }
        return null;
    }

    pub fn inheritedFieldSuperHops(self: *const Emitter, var_name: []const u8, field_name: []const u8) usize {
        var cur = self.var_classes.get(var_name) orelse return 0;
        var hops: usize = 0;
        while (hops < 16) : (hops += 1) {
            if (self.class_fields.get(cur)) |fields| {
                if (fields.contains(field_name)) return hops;
            }
            cur = self.class_bases.get(cur) orelse return 0;
        }
        return 0;
    }

    fn emitClass(self: *Emitter, c: anytype) AotError!void {
        if (c.base) |base| try self.class_bases.put(self.allocator, c.name, base);
        try self.write("const ");
        try self.writeIdent(c.name);
        try self.write(" = struct {\n");
        if (c.base) |base| {
            try self.write("    _super: ");
            try self.writeIdent(base);
            try self.write(" = .{},\n");
        }
        var param_types = std.StringHashMap([]const u8).init(self.allocator);
        defer param_types.deinit();
        var pi_idx: usize = c.body_first;
        while (pi_idx < c.body_first + c.body_count) : (pi_idx += 1) {
            if (self.module.statements.items[pi_idx].kind == .function) {
                const m = self.module.statements.items[pi_idx].kind.function;
                for (self.module.parameters.items[m.params_first .. m.params_first + m.params_count]) |p| {
                    try param_types.put(p.name, zigType(p.annotation));
                }
            }
        }
        var fields: std.StringHashMapUnmanaged(void) = .empty;
        var fields_stored = false;
        errdefer if (!fields_stored) fields.deinit(self.allocator);
        var i: usize = c.body_first;
        while (i < c.body_first + c.body_count) : (i += 1) {
            if (self.module.statements.items[i].kind == .expression) {
                const e = self.module.expressions.items[self.module.statements.items[i].kind.expression];
                if (e.kind == .assignment and e.kind.assignment.target != null) {
                    const target = self.module.expressions.items[e.kind.assignment.target.?];
                    if (target.kind == .member) {
                        const obj = self.module.expressions.items[target.kind.member.object];
                        if (obj.kind == .name and self.isReceiverIdent(obj.kind.name)) {
                            if (!fields.contains(target.kind.member.name)) {
                                try fields.put(self.allocator, target.kind.member.name, {});
                                const ftype = self.inferFieldType(e.kind.assignment.value, &param_types);
                                try self.write("    ");
                                try self.writeIdent(target.kind.member.name);
                                try self.write(": ");
                                try self.write(ftype);
                                try self.write(" = ");
                                try self.write(defaultValueForType(ftype));
                                try self.write(",\n");
                            }
                        }
                    }
                }
            }
        }
        try self.class_fields.put(self.allocator, c.name, fields);
        fields_stored = true;
        i = c.body_first;
        while (i < c.body_first + c.body_count) {
            const st = self.module.statements.items[i];
            if (st.kind == .function) {
                const m = st.kind.function;
                const mname = m.method_name orelse m.name;
                if (std.mem.eql(u8, mname, "init") or std.mem.eql(u8, mname, "huttu")) {
                    try self.write("    pub fn init(");
                    for (self.module.parameters.items[m.params_first .. m.params_first + m.params_count], 0..) |p, pi| {
                        if (pi > 0) try self.write(", ");
                        try self.writeIdent(p.name);
                        try self.write(": ");
                        try self.write(zigType(p.annotation));
                    }
                    try self.write(") ");
                    try self.writeIdent(c.name);
                    try self.write(" {\n        var tanna: ");
                    try self.writeIdent(c.name);
                    try self.write(" = .{};\n");
                    var locals = std.StringHashMap(void).init(self.allocator);
                    defer locals.deinit();
                    for (self.module.parameters.items[m.params_first .. m.params_first + m.params_count]) |p| try locals.put(p.name, {});
                    try self.emitSuite(m.body_first, m.body_count, 2, &locals, c.base);
                    try self.write("        return tanna;\n    }\n");
                } else {
                    try self.write("    pub fn ");
                    try self.writeIdent(mname);
                    try self.write("(tanna: *const ");
                    try self.writeIdent(c.name);
                    for (self.module.parameters.items[m.params_first .. m.params_first + m.params_count]) |p| {
                        try self.write(", ");
                        try self.writeIdent(p.name);
                        try self.write(": ");
                        try self.write(zigType(p.annotation));
                    }
                    try self.write(") ");
                    try self.write(self.inferReturnType(m));
                    try self.write(" {\n");
                    if (!try aot_helpers.bodyUsesName(self.allocator, self.module, m.body_first, m.body_count, "tanna", true)) {
                        try self.write("        _ = tanna;\n");
                    }
                    var locals = std.StringHashMap(void).init(self.allocator);
                    defer locals.deinit();
                    for (self.module.parameters.items[m.params_first .. m.params_first + m.params_count]) |p| {
                        try locals.put(p.name, {});
                        if (!try aot_helpers.bodyUsesName(self.allocator, self.module, m.body_first, m.body_count, p.name, false)) {
                            try self.write("        _ = ");
                            try self.writeIdent(p.name);
                            try self.write(";\n");
                        }
                    }
                    try self.emitSuite(m.body_first, m.body_count, 2, &locals, c.base);
                    try self.write("    }\n");
                }
                i = @max(i + 1, m.body_first + m.body_count);
            } else i += 1;
        }
        if (c.base) |base| {
            var has_init = false;
            var j = c.body_first;
            while (j < c.body_first + c.body_count) : (j += 1) {
                if (self.module.statements.items[j].kind == .function) {
                    const mn = self.module.statements.items[j].kind.function.method_name orelse self.module.statements.items[j].kind.function.name;
                    if (std.mem.eql(u8, mn, "init") or std.mem.eql(u8, mn, "huttu")) has_init = true;
                }
            }
            if (!has_init) {
                const base_params = self.findInitParams(base);
                try self.write("    pub fn init(");
                if (base_params) |params| {
                    for (params, 0..) |p, pi| {
                        if (pi > 0) try self.write(", ");
                        try self.writeIdent(p.name);
                        try self.write(": ");
                        try self.write(zigType(p.annotation));
                    }
                    try self.write(") ");
                    try self.writeIdent(c.name);
                    try self.write(" { return .{ ._super = ");
                    try self.writeIdent(base);
                    try self.write(".init(");
                    for (params, 0..) |p, pi| {
                        if (pi > 0) try self.write(", ");
                        try self.writeIdent(p.name);
                    }
                    try self.write(") }; }\n");
                } else {
                    try self.write(") ");
                    try self.writeIdent(c.name);
                    try self.write(" { return .{}; }\n");
                }
            }
        }
        try self.write("};\n");
    }

    fn inferFieldType(self: *const Emitter, expr_id: ast.ExprId, param_types: *const std.StringHashMap([]const u8)) []const u8 {
        const expr = self.module.expressions.items[expr_id];
        return switch (expr.kind) {
            .float => "f64",
            .boolean => "bool",
            .string => "[]const u8",
            .name => |n| param_types.get(n) orelse "i64",
            else => "i64",
        };
    }

    fn defaultValueForType(ftype: []const u8) []const u8 {
        if (std.mem.eql(u8, ftype, "f64")) return "0.0";
        if (std.mem.eql(u8, ftype, "bool")) return "false";
        if (std.mem.eql(u8, ftype, "[]const u8")) return "\"\"";
        return "0";
    }

    fn emitSharedExport(self: *Emitter, f: anytype) AotError!void {
        const ret_type = self.inferReturnType(f);
        const ret_is_str = std.mem.eql(u8, ret_type, "[]const u8");
        const params = self.module.parameters.items[f.params_first .. f.params_first + f.params_count];
        try self.write("export fn ");
        try self.writeIdent(unprefix(f.name));
        try self.write("(");
        for (params, 0..) |p, pi| {
            if (pi > 0) try self.write(", ");
            try self.writeIdent(p.name);
            try self.write(if (std.mem.eql(u8, zigType(p.annotation), "[]const u8")) ": ?[*:0]const u8" else ": ");
            if (!std.mem.eql(u8, zigType(p.annotation), "[]const u8")) try self.write(zigType(p.annotation));
        }
        try self.write(if (ret_is_str) ") callconv(.c) ?[*:0]u8 {\n    return proc_rt.toCString(" else ") callconv(.c) ");
        if (!ret_is_str) {
            try self.write(ret_type);
            try self.write(" {\n    return ");
        }
        try self.writeIdent(f.name);
        try self.write("(");
        for (params, 0..) |p, pi| {
            if (pi > 0) try self.write(", ");
            const is_s = std.mem.eql(u8, zigType(p.annotation), "[]const u8");
            if (is_s) try self.write("proc_rt.fromCString(");
            try self.writeIdent(p.name);
            if (is_s) try self.write(")");
        }
        try self.write(if (ret_is_str) "));\n}\n" else ");\n}\n");
    }

    fn emitFunction(self: *Emitter, f: anytype) AotError!void {
        try self.write("fn ");
        try self.writeIdent(f.name);
        try self.write("(");
        var locals = std.StringHashMap(void).init(self.allocator);
        defer locals.deinit();
        for (self.module.parameters.items[f.params_first .. f.params_first + f.params_count], 0..) |p, pi| {
            if (pi > 0) try self.write(", ");
            try self.writeIdent(p.name);
            try self.write(": ");
            try self.write(zigType(p.annotation));
            try locals.put(p.name, {});
        }
        try self.write(") ");
        try self.write(self.inferReturnType(f));
        try self.write(" {\n");
        for (self.module.parameters.items[f.params_first .. f.params_first + f.params_count]) |p| {
            if (!try aot_helpers.bodyUsesName(self.allocator, self.module, f.body_first, f.body_count, p.name, false)) {
                try self.write("    _ = ");
                try self.writeIdent(p.name);
                try self.write(";\n");
            }
        }
        try self.emitSuite(f.body_first, f.body_count, 1, &locals, null);
        try self.write("}\n");
    }

    fn emitSuite(self: *Emitter, first: usize, count: usize, depth: usize, locals: *std.StringHashMap(void), super_base: ?[]const u8) AotError!void {
        var i = first;
        while (i < first + count) {
            const st = self.module.statements.items[i];
            try self.emitStmt(i, depth, locals, super_base);
            i = nextStmt(st, i);
        }
    }

    fn emitStmt(self: *Emitter, idx: usize, depth: usize, locals: *std.StringHashMap(void), super_base: ?[]const u8) AotError!void {
        const stmt = self.module.statements.items[idx];
        switch (stmt.kind) {
            .return_stmt => |val| {
                try self.indent(depth);
                if (val) |v| {
                    try self.write("return ");
                    try aot_expr.emitExpr(AotError, self, v, super_base);
                    try self.write(";\n");
                } else try self.write("return;\n");
            },
            .raise_stmt => |val| {
                try self.indent(depth);
                try self.write("rt.kiranaRaise(");
                if (val) |v| try aot_expr.emitExpr(AotError, self, v, super_base) else try self.write("\"Exception\"");
                try self.write(");\n");
            },
            .transfer => |kw| {
                try self.indent(depth);
                if (std.mem.eql(u8, kw, "break")) try self.write("break;\n") else if (std.mem.eql(u8, kw, "continue")) try self.write("continue;\n") else try self.write("{}\n");
            },
            .control => |ctrl| {
                try self.indent(depth);
                if (std.mem.eql(u8, ctrl.keyword, "if") or std.mem.eql(u8, ctrl.keyword, "elif")) {
                    try self.write("if (");
                    try aot_expr.emitExpr(AotError, self, ctrl.condition.?, super_base);
                    try self.write(") {\n");
                    try self.emitSuite(ctrl.body_first, ctrl.body_count, depth + 1, locals, super_base);
                    try self.indent(depth);
                    if (ctrl.else_count > 0) {
                        try self.write("} else {\n");
                        try self.emitSuite(ctrl.else_first, ctrl.else_count, depth + 1, locals, super_base);
                        try self.indent(depth);
                    }
                    try self.write("}\n");
                } else if (std.mem.eql(u8, ctrl.keyword, "while")) {
                    try self.write("while (");
                    try aot_expr.emitExpr(AotError, self, ctrl.condition.?, super_base);
                    try self.write(") {\n");
                    try self.emitSuite(ctrl.body_first, ctrl.body_count, depth + 1, locals, super_base);
                    try self.indent(depth);
                    try self.write("}\n");
                } else if (std.mem.eql(u8, ctrl.keyword, "for")) {
                    const target = ctrl.target orelse return self.fail(stmt.span.line, "for loop missing target variable");
                    const iter_id = ctrl.iterable orelse return self.fail(stmt.span.line, "for loop missing iterable");
                    const iter_expr = self.module.expressions.items[iter_id];
                    const is_direct_range = iter_expr.kind == .call and
                        self.module.expressions.items[iter_expr.kind.call.callee].kind == .name and
                        config.isCoreBuiltinAny(self.module.expressions.items[iter_expr.kind.call.callee].kind.name, .range) and
                        iter_expr.kind.call.arg_count >= 1 and iter_expr.kind.call.arg_count <= 3;
                    try self.write("{\n");
                    if (is_direct_range) {
                        const call = iter_expr.kind.call;
                        const args = self.module.call_args.items[call.first_arg .. call.first_arg + call.arg_count];
                        try self.indent(depth + 1);
                        try self.write("var ");
                        try self.writeIdent(target);
                        try self.write(": i64 = ");
                        if (call.arg_count == 1) try self.write("0") else try aot_expr.emitExpr(AotError, self, args[0], super_base);
                        try self.write(";\n");
                        try self.indent(depth + 1);
                        try self.write("const _kirana_end: i64 = ");
                        try aot_expr.emitExpr(AotError, self, if (call.arg_count == 1) args[0] else args[1], super_base);
                        try self.write(";\n");
                        try self.indent(depth + 1);
                        try self.write("const _kirana_step: i64 = ");
                        if (call.arg_count == 3) try aot_expr.emitExpr(AotError, self, args[2], super_base) else try self.write("1");
                        try self.write(";\n");
                        try self.indent(depth + 1);
                        try self.write("while (if (_kirana_step > 0) ");
                        try self.writeIdent(target);
                        try self.write(" < _kirana_end else ");
                        try self.writeIdent(target);
                        try self.write(" > _kirana_end) : (");
                        try self.writeIdent(target);
                        try self.write(" += _kirana_step) {\n");
                        try locals.put(target, {});
                        try self.emitSuite(ctrl.body_first, ctrl.body_count, depth + 2, locals, super_base);
                        try self.indent(depth + 1);
                        try self.write("}\n");
                    } else {
                        const lid = self.loop_counter;
                        self.loop_counter += 1;
                        var lbuf: [32]u8 = undefined;
                        const item_name = std.fmt.bufPrint(&lbuf, "_k_item_{d}", .{lid}) catch unreachable;
                        try self.indent(depth + 1);
                        try self.write("for (rt.kiranaIter(");
                        try aot_expr.emitExpr(AotError, self, iter_id, super_base);
                        try self.write(")) |");
                        try self.write(item_name);
                        try self.write("| {\n");
                        try self.indent(depth + 2);
                        try self.write("var ");
                        try self.writeIdent(target);
                        try self.write(" = ");
                        try self.write(item_name);
                        try self.write("; _ = &");
                        try self.writeIdent(target);
                        try self.write(";\n");
                        try locals.put(target, {});
                        try self.emitSuite(ctrl.body_first, ctrl.body_count, depth + 2, locals, super_base);
                        try self.indent(depth + 1);
                        try self.write("}\n");
                    }
                    try self.indent(depth);
                    try self.write("}\n");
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
                    if (!locals.contains(a.name)) {
                        try locals.put(a.name, {});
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
                        }
                        try self.write(" = ");
                        try aot_expr.emitExpr(AotError, self, a.value, super_base);
                        try self.write("; _ = &");
                        try self.writeIdent(a.name);
                        try self.write(";\n");
                    } else {
                        try self.writeIdent(a.name);
                        try self.write(" = ");
                        try aot_expr.emitExpr(AotError, self, a.value, super_base);
                        try self.write("; _ = &");
                        try self.writeIdent(a.name);
                        try self.write(";\n");
                    }
                } else if (expr.kind == .assignment and expr.kind.assignment.target != null) {
                    try aot_expr.emitExpr(AotError, self, expr.kind.assignment.target.?, super_base);
                    try self.write(" = ");
                    try aot_expr.emitExpr(AotError, self, expr.kind.assignment.value, super_base);
                    try self.write(";\n");
                } else {
                    try aot_expr.emitExpr(AotError, self, expr_id, super_base);
                    try self.write(";\n");
                }
            },
            .try_stmt => return self.fail(stmt.span.line, "'try/except/finally' is not supported in AOT mode"),
            .context => return self.fail(stmt.span.line, "'with' context managers are not supported in AOT mode"),
            .yield_stmt => return self.fail(stmt.span.line, "generators ('yield') are not supported in AOT mode"),
            else => return self.fail(stmt.span.line, "unsupported statement in AOT mode"),
        }
    }

    pub fn isReceiverIdent(_: *const Emitter, n: []const u8) bool {
        return std.mem.eql(u8, n, "tanna") or std.mem.endsWith(u8, n, ":tanna") or
            std.mem.eql(u8, n, "self") or std.mem.endsWith(u8, n, ":self") or
            std.mem.eql(u8, n, "ತನ್ನ") or std.mem.endsWith(u8, n, ":ತನ್ನ");
    }

    pub fn isClassName(self: *const Emitter, name: []const u8) bool {
        for (self.module.statements.items) |st| if (st.kind == .class_decl and std.mem.eql(u8, st.kind.class_decl.name, name)) return true;
        return false;
    }
};

fn nextStmt(stmt: ast.Stmt, idx: usize) usize {
    return switch (stmt.kind) {
        .function => |v| @max(idx + 1, v.body_first + v.body_count),
        .class_decl => |v| @max(idx + 1, v.body_first + v.body_count),
        .control => |v| @max(idx + 1, @max(v.body_first + v.body_count, if (v.else_count == 0) 0 else v.else_first + v.else_count)),
        else => idx + 1,
    };
}
