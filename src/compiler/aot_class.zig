//! AOT Class, Shared Export & Module Decorator Init Codegen (`aot_class.zig`).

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
    if (std.mem.eql(u8, ftype, "*rt.RtList")) return "undefined";
    if (std.mem.eql(u8, ftype, "*rt.RtDict")) return "undefined";
    if (std.mem.eql(u8, ftype, "*rt.RtClosure")) return "undefined";
    if (std.mem.startsWith(u8, ftype, "*")) return "tanna";
    return ".{}";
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

pub fn emitClass(comptime AotError: type, self: anytype, c: anytype) AotError!void {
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
                try param_types.put(p.name, self.paramZigType(p));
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
                            const ftype = inferFieldType(self, e.kind.assignment.value, &param_types);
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
    const saved_cname = self.current_class_name;
    self.current_class_name = c.name;
    defer self.current_class_name = saved_cname;
    i = c.body_first;
    while (i < c.body_first + c.body_count) {
        const st = self.module.statements.items[i];
        if (st.kind == .function) {
            const m = st.kind.function;
            const mname = m.method_name orelse m.name;
            if (std.mem.eql(u8, mname, "__init__")) {
                try self.write("    pub fn init(");
                for (self.module.parameters.items[m.params_first .. m.params_first + m.params_count], 0..) |p, pi| {
                    if (pi > 0) try self.write(", ");
                    try self.writeIdent(p.name);
                    try self.write(": ");
                    try self.write(self.paramZigType(p));
                }
                try self.write(") rt.KiranaError!");
                try self.writeIdent(c.name);
                try self.write(" {\n        var tanna: ");
                try self.writeIdent(c.name);
                try self.write(" = .{};\n");
                var locals = std.StringHashMap(void).init(self.allocator);
                defer locals.deinit();
                for (self.module.parameters.items[m.params_first .. m.params_first + m.params_count]) |p| try locals.put(p.name, {});
                const saved_ret_t = self.current_ret_type;
                self.current_ret_type = "void";
                defer self.current_ret_type = saved_ret_t;
                try self.emitSuite(m.body_first, m.body_count, 2, &locals, c.base);
                try self.write("        return tanna;\n    }\n");
            } else {
                const cname_san = self.class_name_map.get(c.name) orelse c.name;
                const ptr_t = try std.fmt.allocPrint(self.allocator, "*{s}", .{cname_san});
                try self.owned_strs.append(self.allocator, ptr_t);
                const saved_cptr = self.current_class_ptr_type;
                self.current_class_ptr_type = ptr_t;
                defer self.current_class_ptr_type = saved_cptr;
                const ret_t = self.inferReturnType(m);
                try self.write("    pub fn ");
                try self.writeIdent(mname);
                try self.write("(tanna: *");
                try self.writeIdent(c.name);
                for (self.module.parameters.items[m.params_first .. m.params_first + m.params_count]) |p| {
                    try self.write(", ");
                    if (p.annotation == null and p.kind == .positional) {
                        try self.write("_arg_");
                        try self.writeIdent(p.name);
                        try self.write(": anytype");
                    } else {
                        try self.writeIdent(p.name);
                        try self.write(": ");
                        try self.write(self.paramZigType(p));
                    }
                }
                try self.write(") rt.KiranaError!");
                try self.write(ret_t);
                try self.write(" {\n");
                if (!try aot_helpers.bodyUsesName(self.allocator, self.module, m.body_first, m.body_count, "tanna", true)) {
                    try self.write("        _ = tanna;\n");
                }
                var locals = std.StringHashMap(void).init(self.allocator);
                defer locals.deinit();
                for (self.module.parameters.items[m.params_first .. m.params_first + m.params_count]) |p| {
                    try locals.put(p.name, {});
                    if (p.annotation == null and p.kind == .positional) {
                        try self.write("        var ");
                        try self.writeIdent(p.name);
                        try self.write(" = rt.RtVal.from(_arg_");
                        try self.writeIdent(p.name);
                        try self.write("); _ = &");
                        try self.writeIdent(p.name);
                        try self.write(";\n");
                    } else if (!try aot_helpers.bodyUsesName(self.allocator, self.module, m.body_first, m.body_count, p.name, false)) {
                        try self.write("        _ = ");
                        try self.writeIdent(p.name);
                        try self.write(";\n");
                    }
                }
                const saved_ret_t = self.current_ret_type;
                self.current_ret_type = ret_t;
                defer self.current_ret_type = saved_ret_t;
                try self.emitSuite(m.body_first, m.body_count, 2, &locals, c.base);
                if (!std.mem.eql(u8, ret_t, "void") and !aot_helpers.suiteEndsWithTerminator(self.module, m.body_first, m.body_count)) {
                    try self.write("        return ");
                    try self.write(defaultValueForType(ret_t));
                    try self.write(";\n");
                }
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
                if (std.mem.eql(u8, mn, "__init__")) has_init = true;
            }
        }
        if (!has_init) {
            const base_params = findInitParams(self, base);
            try self.write("    pub fn init(");
            if (base_params) |params| {
                for (params, 0..) |p, pi| {
                    if (pi > 0) try self.write(", ");
                    try self.writeIdent(p.name);
                    try self.write(": ");
                    try self.write(self.paramZigType(p));
                }
                try self.write(") rt.KiranaError!");
                try self.writeIdent(c.name);
                try self.write(" { return .{ ._super = try ");
                try self.writeIdent(base);
                try self.write(".init(");
                for (params, 0..) |p, pi| {
                    if (pi > 0) try self.write(", ");
                    try self.writeIdent(p.name);
                }
                try self.write(") }; }\n");
            } else {
                try self.write(") rt.KiranaError!");
                try self.writeIdent(c.name);
                try self.write(" { return .{}; }\n");
            }
        }
    }
    try self.write("};\n");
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
    if (ret_is_str) {
        try self.write(") catch return null;\n    return proc_rt.toCString(_res);\n}\n");
    } else {
        try self.write(") catch ");
        try self.write(defaultValueForType(ret_type));
        try self.write(";\n}\n");
    }
}

fn findInitParams(self: anytype, class_name: []const u8) ?[]const ast.Parameter {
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
                    if (std.mem.eql(u8, mn, "__init__")) {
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

fn inferFieldType(self: anytype, expr_id: ast.ExprId, param_types: *const std.StringHashMap([]const u8)) []const u8 {
    const expr = self.module.expressions.items[expr_id];
    return switch (expr.kind) {
        .float => "f64",
        .boolean => "bool",
        .string, .formatted_string => "[]const u8",
        .array, .tuple, .set => "*rt.RtList",
        .map => "*rt.RtDict",
        .unary => |u| if (u.op == .not) "bool" else "i64",
        .binary => |b| switch (b.op) {
            .equal, .not_equal, .less, .less_equal, .greater, .greater_equal, .logic_and, .logic_or, .in_op, .is => "bool",
            else => "i64",
        },
        .name => |n| param_types.get(n) orelse "i64",
        else => "i64",
    };
}
