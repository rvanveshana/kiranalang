//! Native AOT backend (`kirana build <file.krn>`): lowers typed KiranaLang AST
//! directly to idiomatic Zig and compiles via Zig's LLVM `-OReleaseFast` pipeline,
//! matching or beating Go AOT on CPU-bound loops, recursion, and OOP!

const std = @import("std");
const ast = @import("kirana_ast");
const config = @import("kirana_config");

pub const AotError = std.mem.Allocator.Error || error{UnsupportedAotConstruct};
pub const BuildKind = enum { executable, wasm, shared };
pub const runtime_source = @embedFile("aot_rt.zig");
pub const proc_runtime_source = @embedFile("aot_proc_rt.zig");

pub fn emitZig(allocator: std.mem.Allocator, module: *const ast.Module) AotError![]u8 {
    return emitZigForKind(allocator, module, .executable);
}

pub fn emitZigForKind(allocator: std.mem.Allocator, module: *const ast.Module, kind: BuildKind) AotError![]u8 {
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

    // Emit top-level functions first
    var emitter = Emitter{ .allocator = allocator, .module = module, .out = &out };
    var idx: usize = 0;
    while (idx < module.statements.items.len) {
        const stmt = module.statements.items[idx];
        switch (stmt.kind) {
            .function => |f| {
                if (!isBuiltinStdlibWrapper(f.name)) try emitter.emitFunction(f);
                idx = @max(idx + 1, f.body_first + f.body_count);
            },
            .class_decl => |c| {
                try emitter.emitClass(c);
                idx = @max(idx + 1, c.body_first + c.body_count);
            },
            else => idx += 1,
        }
    }

    // Emit entry point or C-ABI shared library exports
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

    fn write(self: *Emitter, s: []const u8) AotError!void {
        try self.out.appendSlice(self.allocator, s);
    }

    fn writeIdent(self: *Emitter, s: []const u8) AotError!void {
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
        if (std.mem.eql(u8, n, "float") or std.mem.eql(u8, n, "dashamsha") or std.mem.eql(u8, n, "ದಶಾಂಶ")) return "f64";
        if (std.mem.eql(u8, n, "bool") or std.mem.eql(u8, n, "tarka") or std.mem.eql(u8, n, "ತರ್ಕ")) return "bool";
        if (std.mem.eql(u8, n, "str") or std.mem.eql(u8, n, "string") or std.mem.eql(u8, n, "padya") or std.mem.eql(u8, n, "ಪಠ್ಯ")) return "[]const u8";
        return "i64";
    }

    fn emitClass(self: *Emitter, c: anytype) AotError!void {
        try self.write("const ");
        try self.writeIdent(c.name);
        try self.write(" = struct {\n");
        if (c.base) |base| {
            try self.write("    _super: ");
            try self.writeIdent(base);
            try self.write(" = .{},\n");
        }
        // Discover fields assigned to tanna.<field> inside methods and infer their Zig types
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
        var fields = std.StringHashMap(void).init(self.allocator);
        defer fields.deinit();
        var i: usize = c.body_first;
        while (i < c.body_first + c.body_count) : (i += 1) {
            if (self.module.statements.items[i].kind == .expression) {
                const e = self.module.expressions.items[self.module.statements.items[i].kind.expression];
                if (e.kind == .assignment and e.kind.assignment.target != null) {
                    const target = self.module.expressions.items[e.kind.assignment.target.?];
                    if (target.kind == .member) {
                        const obj = self.module.expressions.items[target.kind.member.object];
                        if (obj.kind == .name and isReceiverIdent(obj.kind.name)) {
                            if (!fields.contains(target.kind.member.name)) {
                                try fields.put(target.kind.member.name, {});
                                const ftype = self.inferFieldType(e.kind.assignment.value, &param_types);
                                const fdef = defaultValueForType(ftype);
                                try self.write("    ");
                                try self.writeIdent(target.kind.member.name);
                                try self.write(": ");
                                try self.write(ftype);
                                try self.write(" = ");
                                try self.write(fdef);
                                try self.write(",\n");
                            }
                        }
                    }
                }
            }
        }
        // Emit methods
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
                    try self.write(zigType(m.return_type));
                    try self.write(" {\n");
                    var locals = std.StringHashMap(void).init(self.allocator);
                    defer locals.deinit();
                    for (self.module.parameters.items[m.params_first .. m.params_first + m.params_count]) |p| try locals.put(p.name, {});
                    try self.emitSuite(m.body_first, m.body_count, 2, &locals, c.base);
                    try self.write("    }\n");
                }
                i = @max(i + 1, m.body_first + m.body_count);
            } else i += 1;
        }
        // Inherited constructor wrapper if subclass has base and no own init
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
                try self.write("    pub fn init(v: i64) ");
                try self.writeIdent(c.name);
                try self.write(" { return .{ ._super = ");
                try self.writeIdent(base);
                try self.write(".init(v) }; }\n");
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
        const ret_is_str = std.mem.eql(u8, zigType(f.return_type), "[]const u8");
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
            try self.write(zigType(f.return_type));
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
        try self.write(zigType(f.return_type));
        try self.write(" {\n");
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
                    try self.emitExpr(v, super_base);
                    try self.write(";\n");
                } else try self.write("return;\n");
            },
            .transfer => |kw| {
                try self.indent(depth);
                if (std.mem.eql(u8, kw, "break")) try self.write("break;\n") else if (std.mem.eql(u8, kw, "continue")) try self.write("continue;\n") else try self.write("{}\n");
            },
            .control => |ctrl| {
                try self.indent(depth);
                if (std.mem.eql(u8, ctrl.keyword, "if") or std.mem.eql(u8, ctrl.keyword, "elif")) {
                    try self.write("if (");
                    try self.emitExpr(ctrl.condition.?, super_base);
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
                    try self.emitExpr(ctrl.condition.?, super_base);
                    try self.write(") {\n");
                    try self.emitSuite(ctrl.body_first, ctrl.body_count, depth + 1, locals, super_base);
                    try self.indent(depth);
                    try self.write("}\n");
                } else if (std.mem.eql(u8, ctrl.keyword, "for")) {
                    const target = ctrl.target orelse return error.UnsupportedAotConstruct;
                    const iter_id = ctrl.iterable orelse return error.UnsupportedAotConstruct;
                    const iter_expr = self.module.expressions.items[iter_id];
                    if (iter_expr.kind != .call) return error.UnsupportedAotConstruct;
                    const call = iter_expr.kind.call;
                    const callee = self.module.expressions.items[call.callee];
                    if (callee.kind != .name) return error.UnsupportedAotConstruct;
                    if (!std.mem.eql(u8, callee.kind.name, "range") and !std.mem.eql(u8, callee.kind.name, "shreni") and !std.mem.eql(u8, callee.kind.name, "ಶ್ರೇಣಿ")) return error.UnsupportedAotConstruct;
                    if (call.arg_count == 0 or call.arg_count > 3) return error.UnsupportedAotConstruct;
                    const args = self.module.call_args.items[call.first_arg .. call.first_arg + call.arg_count];
                    try self.write("{\n");
                    try self.indent(depth + 1);
                    try self.write("var ");
                    try self.writeIdent(target);
                    try self.write(": i64 = ");
                    if (call.arg_count == 1) try self.write("0") else try self.emitExpr(args[0], super_base);
                    try self.write(";\n");
                    try self.indent(depth + 1);
                    try self.write("const _kirana_end: i64 = ");
                    try self.emitExpr(if (call.arg_count == 1) args[0] else args[1], super_base);
                    try self.write(";\n");
                    try self.indent(depth + 1);
                    try self.write("const _kirana_step: i64 = ");
                    if (call.arg_count == 3) try self.emitExpr(args[2], super_base) else try self.write("1");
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
                    try self.indent(depth);
                    try self.write("}\n");
                } else return error.UnsupportedAotConstruct;
            },
            .import => {},
            .expression => |expr_id| {
                const expr = self.module.expressions.items[expr_id];
                try self.indent(depth);
                if (expr.kind == .assignment and expr.kind.assignment.target == null) {
                    const a = expr.kind.assignment;
                    if (!locals.contains(a.name)) {
                        try locals.put(a.name, {});
                        try self.write("var ");
                        try self.writeIdent(a.name);
                        if (a.annotation) |ann| {
                            try self.write(": ");
                            try self.write(zigType(ann));
                        } else if (self.isIntExpr(a.value)) {
                            try self.write(": i64");
                        } else if (self.isFloatExpr(a.value)) {
                            try self.write(": f64");
                        }
                        try self.write(" = ");
                        try self.emitExpr(a.value, super_base);
                        try self.write("; _ = &");
                        try self.writeIdent(a.name);
                        try self.write(";\n");
                    } else {
                        try self.writeIdent(a.name);
                        try self.write(" = ");
                        try self.emitExpr(a.value, super_base);
                        try self.write("; _ = &");
                        try self.writeIdent(a.name);
                        try self.write(";\n");
                    }
                } else if (expr.kind == .assignment and expr.kind.assignment.target != null) {
                    try self.emitExpr(expr.kind.assignment.target.?, super_base);
                    try self.write(" = ");
                    try self.emitExpr(expr.kind.assignment.value, super_base);
                    try self.write(";\n");
                } else {
                    try self.emitExpr(expr_id, super_base);
                    try self.write(";\n");
                }
            },
            else => return error.UnsupportedAotConstruct,
        }
    }

    fn isIntExpr(self: *const Emitter, id: ast.ExprId) bool {
        return switch (self.module.expressions.items[id].kind) {
            .integer => true,
            else => false,
        };
    }

    fn isFloatExpr(self: *const Emitter, id: ast.ExprId) bool {
        return switch (self.module.expressions.items[id].kind) {
            .float => true,
            else => false,
        };
    }

    fn isReceiverIdent(n: []const u8) bool {
        return std.mem.eql(u8, n, "tanna") or std.mem.endsWith(u8, n, ":tanna") or
            std.mem.eql(u8, n, "self") or std.mem.endsWith(u8, n, ":self") or
            std.mem.eql(u8, n, "ತನ್ನ") or std.mem.endsWith(u8, n, ":ತನ್ನ");
    }

    fn isClassName(self: *const Emitter, name: []const u8) bool {
        for (self.module.statements.items) |st| if (st.kind == .class_decl and std.mem.eql(u8, st.kind.class_decl.name, name)) return true;
        return false;
    }

    fn emitExpr(self: *Emitter, id: ast.ExprId, super_base: ?[]const u8) AotError!void {
        const expr = self.module.expressions.items[id];
        switch (expr.kind) {
            .integer => |v| {
                var buf: [32]u8 = undefined;
                try self.write(std.fmt.bufPrint(&buf, "{d}", .{v}) catch unreachable);
            },
            .float => |v| {
                var buf: [64]u8 = undefined;
                try self.write(std.fmt.bufPrint(&buf, "{d}", .{v}) catch unreachable);
            },
            .boolean => |v| try self.write(if (v) "true" else "false"),
            .none => try self.write("rt.RtVal.none"),
            .array => |arr| {
                try self.write("rt.RtList.create(&.{");
                for (self.module.collection_items.items[arr.first .. arr.first + arr.count], 0..) |item, idx_i| {
                    if (idx_i > 0) try self.write(", ");
                    try self.write("rt.RtVal.from(");
                    try self.emitExpr(item, super_base);
                    try self.write(")");
                }
                try self.write("})");
            },
            .map => |mp| {
                try self.write("rt.RtDict.create(&.{");
                var pair_i: usize = 0;
                while (pair_i < mp.count) : (pair_i += 2) {
                    if (pair_i > 0) try self.write(", ");
                    try self.write("rt.RtVal.from(");
                    try self.emitExpr(self.module.collection_items.items[mp.first + pair_i], super_base);
                    try self.write(")");
                }
                try self.write("}, &.{");
                pair_i = 0;
                while (pair_i < mp.count) : (pair_i += 2) {
                    if (pair_i > 0) try self.write(", ");
                    try self.write("rt.RtVal.from(");
                    try self.emitExpr(self.module.collection_items.items[mp.first + pair_i + 1], super_base);
                    try self.write(")");
                }
                try self.write("})");
            },
            .index => |ix| {
                try self.write("kiranaGet(");
                try self.emitExpr(ix.object, super_base);
                try self.write(", ");
                try self.emitExpr(ix.index, super_base);
                try self.write(")");
            },
            .string => |raw| {
                try self.write("\"");
                const inner = if (raw.len >= 2) raw[1 .. raw.len - 1] else raw;
                try self.write(inner);
                try self.write("\"");
            },
            .name => |n| {
                if (isReceiverIdent(n)) try self.write("tanna") else try self.writeIdent(n);
            },
            .member => |m| {
                const obj = self.module.expressions.items[m.object];
                if (obj.kind == .name and (std.mem.eql(u8, obj.kind.name, "super") or std.mem.endsWith(u8, obj.kind.name, ":super")) and super_base != null) {
                    try self.write("tanna._super.");
                    try self.writeIdent(m.name);
                } else {
                    try self.emitExpr(m.object, super_base);
                    try self.write(".");
                    try self.writeIdent(m.name);
                }
            },
            .unary => |u| {
                try self.write(if (u.op == .negate) "(-" else "(!");
                try self.emitExpr(u.operand, super_base);
                try self.write(")");
            },
            .binary => |b| {
                if (b.op == .add) {
                    try self.write("kiranaAdd(");
                    try self.emitExpr(b.left, super_base);
                    try self.write(", ");
                    try self.emitExpr(b.right, super_base);
                    try self.write(")");
                } else if (b.op == .divide) {
                    try self.write("kiranaDiv(");
                    try self.emitExpr(b.left, super_base);
                    try self.write(", ");
                    try self.emitExpr(b.right, super_base);
                    try self.write(")");
                } else if (b.op == .modulo) {
                    try self.write("@rem(");
                    try self.emitExpr(b.left, super_base);
                    try self.write(", ");
                    try self.emitExpr(b.right, super_base);
                    try self.write(")");
                } else {
                    try self.write("(");
                    try self.emitExpr(b.left, super_base);
                    try self.write(switch (b.op) {
                        .add => " + ",
                        .subtract => " - ",
                        .multiply => " * ",
                        .equal => " == ",
                        .not_equal => " != ",
                        .less => " < ",
                        .less_equal => " <= ",
                        .greater => " > ",
                        .greater_equal => " >= ",
                        .logic_and => " and ",
                        .logic_or => " or ",
                        else => return error.UnsupportedAotConstruct,
                    });
                    try self.emitExpr(b.right, super_base);
                    try self.write(")");
                }
            },
            .call => |call| {
                const callee = self.module.expressions.items[call.callee];
                if (callee.kind == .member and std.mem.eql(u8, callee.kind.member.name, "get") and call.arg_count == 1) {
                    try self.write("kiranaGet(");
                    try self.emitExpr(callee.kind.member.object, super_base);
                    try self.write(", ");
                    try self.emitExpr(self.module.call_args.items[call.first_arg], super_base);
                    try self.write(")");
                    return;
                }
                if (callee.kind == .name) {
                    const n = callee.kind.name;
                    if (try self.emitStdlibCall(n, call, super_base)) return;
                    if (std.mem.eql(u8, n, "__kirana_monotonic")) {
                        try self.write("kiranaMonotonicMs()");
                        return;
                    }
                    if (std.mem.eql(u8, n, "__kirana_wall_time")) {
                        try self.write("kiranaWallMs()");
                        return;
                    }
                    if (std.mem.eql(u8, n, "sleep") or std.mem.eql(u8, n, "malagu") or std.mem.eql(u8, n, "ಮಲಗು")) {
                        try self.write("kiranaSleepMs(");
                        if (call.arg_count == 1) try self.emitExpr(self.module.call_args.items[call.first_arg], super_base) else try self.write("0");
                        try self.write(")");
                        return;
                    }
                    if (std.mem.eql(u8, n, "print") or std.mem.eql(u8, n, "mudrisu") or std.mem.eql(u8, n, "ಮುದ್ರಿಸು")) {
                        if (call.arg_count == 1) {
                            const arg0 = self.module.expressions.items[self.module.call_args.items[call.first_arg]];
                            if (arg0.kind == .formatted_string) {
                                try self.emitPrintFormatted(arg0.kind.formatted_string, super_base);
                                return;
                            }
                        }
                        try self.write("kiranaPrint(");
                        for (self.module.call_args.items[call.first_arg .. call.first_arg + call.arg_count], 0..) |arg, ai| {
                            if (ai > 0) try self.write(", ");
                            try self.emitExpr(arg, super_base);
                        }
                        try self.write(")");
                        return;
                    }
                    if (self.isClassName(n)) {
                        try self.writeIdent(n);
                        try self.write(".init(");
                        for (self.module.call_args.items[call.first_arg .. call.first_arg + call.arg_count], 0..) |arg, ai| {
                            if (ai > 0) try self.write(", ");
                            try self.emitExpr(arg, super_base);
                        }
                        try self.write(")");
                        return;
                    }
                }
                try self.emitExpr(call.callee, super_base);
                try self.write("(");
                for (self.module.call_args.items[call.first_arg .. call.first_arg + call.arg_count], 0..) |arg, ai| {
                    if (ai > 0) try self.write(", ");
                    try self.emitExpr(arg, super_base);
                }
                try self.write(")");
            },
            else => return error.UnsupportedAotConstruct,
        }
    }

    fn emitPrintFormatted(self: *Emitter, fmt: anytype, super_base: ?[]const u8) AotError!void {
        const tmpl = fmt.template;
        if (tmpl.len < 3) return error.UnsupportedAotConstruct;
        const inner = tmpl[2 .. tmpl.len - 1];
        try self.write("_ = blk_fmt: {\n");
        var i: usize = 0;
        var arg_idx: usize = 0;
        var lit_start: usize = 0;
        while (i < inner.len) {
            if (inner[i] == '{') {
                if (i > lit_start) {
                    try self.write("kiranaWriteStr(\"");
                    try self.write(inner[lit_start..i]);
                    try self.write("\"); ");
                }
                const close = std.mem.indexOfScalarPos(u8, inner, i + 1, '}') orelse return error.UnsupportedAotConstruct;
                if (arg_idx >= fmt.arg_count) return error.UnsupportedAotConstruct;
                try self.write("kiranaWriteVal(");
                try self.emitExpr(self.module.format_args.items[fmt.first_arg + arg_idx], super_base);
                try self.write("); ");
                arg_idx += 1;
                i = close + 1;
                lit_start = i;
            } else i += 1;
        }
        if (lit_start < inner.len) {
            try self.write("kiranaWriteStr(\"");
            try self.write(inner[lit_start..]);
            try self.write("\"); ");
        }
        try self.write("kiranaWriteStr(\"\\n\"); break :blk_fmt; }");
    }

    fn emitStdlibCall(self: *Emitter, raw_name: []const u8, call: anytype, super_base: ?[]const u8) AotError!bool {
        if (!std.mem.startsWith(u8, raw_name, "@m")) return false;
        const name = unprefix(raw_name);
        const args = self.module.call_args.items[call.first_arg .. call.first_arg + call.arg_count];
        const Unary = struct { k: []const u8, z: []const u8 };
        if (args.len == 0) {
            if (std.mem.eql(u8, name, "monotonic_ms")) {
                try self.write("kiranaMonotonicMs()");
                return true;
            }
            if (std.mem.eql(u8, name, "wall_ms")) {
                try self.write("kiranaWallMs()");
                return true;
            }
        } else if (args.len == 1) {
            const map1 = [_]Unary{
                .{ .k = "sleep_ms", .z = "kiranaSleepMs(" },
                .{ .k = "bytes_alloc", .z = "rt.RtBuf.alloc(\"u8\", " },
                .{ .k = "from_string", .z = "rt.RtBuf.fromString(" },
                .{ .k = "to_string", .z = "rt.RtBuf.toString(" },
                .{ .k = "sum", .z = "rt.RtBuf.sum(" },
                .{ .k = "encode", .z = "rt.jsonEncode(" },
                .{ .k = "decode", .z = "rt.jsonDecode(" },
                .{ .k = "start", .z = "proc_rt.procStart(" },
                .{ .k = "close_stdin", .z = "proc_rt.procCloseStdin(" },
                .{ .k = "is_alive", .z = "proc_rt.procIsAlive(" },
                .{ .k = "kill", .z = "proc_rt.procKill(" },
                .{ .k = "join", .z = "proc_rt.procJoin(" },
            };
            for (map1) |m| if (std.mem.eql(u8, name, m.k)) {
                try self.write(m.z);
                try self.emitExpr(args[0], super_base);
                try self.write(")");
                return true;
            };
        } else if (args.len == 2) {
            if (std.mem.eql(u8, name, "write") or std.mem.eql(u8, name, "write_line")) {
                try self.write("proc_rt.procWrite(");
                try self.emitExpr(args[0], super_base);
                try self.write(", ");
                try self.emitExpr(args[1], super_base);
                try self.write(if (std.mem.eql(u8, name, "write_line")) ", true)" else ", false)");
                return true;
            }
            const map2 = [_]Unary{
                .{ .k = "alloc", .z = "rt.RtBuf.alloc(" },
                .{ .k = "fill", .z = "rt.RtBuf.fill(" },
                .{ .k = "dot", .z = "rt.RtBuf.dot(" },
                .{ .k = "read_line", .z = "proc_rt.procReadLine(" },
                .{ .k = "read_available", .z = "proc_rt.procReadAvailable(" },
                .{ .k = "read_err_line", .z = "proc_rt.procReadErrLine(" },
                .{ .k = "read_err_available", .z = "proc_rt.procReadErrAvailable(" },
            };
            for (map2) |m| if (std.mem.eql(u8, name, m.k)) {
                try self.write(m.z);
                try self.emitExpr(args[0], super_base);
                try self.write(", ");
                try self.emitExpr(args[1], super_base);
                try self.write(")");
                return true;
            };
        } else if (args.len == 3 and std.mem.eql(u8, name, "read_until")) {
            try self.write("proc_rt.procReadUntil(");
            try self.emitExpr(args[0], super_base);
            try self.write(", ");
            try self.emitExpr(args[1], super_base);
            try self.write(", ");
            try self.emitExpr(args[2], super_base);
            try self.write(")");
            return true;
        }
        return false;
    }
};

fn isRootExportFunction(raw_name: []const u8) bool {
    return !std.mem.startsWith(u8, raw_name, "@m") or std.mem.startsWith(u8, raw_name, "@m0:");
}

fn unprefix(name: []const u8) []const u8 {
    if (std.mem.startsWith(u8, name, "@m")) {
        if (std.mem.indexOfScalar(u8, name, ':')) |colon| return name[colon + 1 ..];
    }
    return name;
}

fn isBuiltinStdlibWrapper(raw_name: []const u8) bool {
    if (!std.mem.startsWith(u8, raw_name, "@m")) return false;
    const n = unprefix(raw_name);
    const wrappers = [_][]const u8{
        "monotonic_ms", "wall_ms",        "sleep_ms",    "alloc",         "bytes_alloc",
        "from_string",  "to_string",      "length",      "dtype",         "get",
        "set",          "fill",           "slice",       "concat",        "sum",
        "dot",          "set_i64_str",    "get_i64_str", "encode",        "decode",
        "run_cmd",      "exec",           "start",       "write",         "write_line",
        "read_line",    "read_available", "read_until",  "read_err_line", "read_err_available",
        "close_stdin",  "is_alive",       "kill",        "join",
    };
    for (wrappers) |w| if (std.mem.eql(u8, n, w)) return true;
    return false;
}

fn nextStmt(stmt: ast.Stmt, idx: usize) usize {
    return switch (stmt.kind) {
        .function => |v| @max(idx + 1, v.body_first + v.body_count),
        .class_decl => |v| @max(idx + 1, v.body_first + v.body_count),
        .control => |v| @max(idx + 1, @max(v.body_first + v.body_count, if (v.else_count == 0) 0 else v.else_first + v.else_count)),
        else => idx + 1,
    };
}
