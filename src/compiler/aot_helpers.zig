const std = @import("std");
const ast = @import("kirana_ast");
const config = @import("kirana_config");

/// Tracks which optional AOT runtime modules are referenced by an emitted
/// Kirana program so unused runtimes (HTTP/TLS, sockets, processes, threads,
/// FFI, file handles, argv/env) are completely pruned from native builds.
pub const UsedRuntimes = struct {
    uses_proc: bool = false,
    uses_net_http: bool = false,
    uses_task: bool = false,
    uses_ffi: bool = false,
    uses_file: bool = false,
    uses_args: bool = false,

    pub fn detectFromEmitted(src: []const u8, is_shared: bool) UsedRuntimes {
        const has_net = std.mem.indexOf(u8, src, "net_http_rt.") != null;
        const has_args = std.mem.indexOf(u8, src, "net_http_rt.sysArgv(") != null or
            std.mem.indexOf(u8, src, "net_http_rt.envGet(") != null;
        return .{
            .uses_proc = is_shared or std.mem.indexOf(u8, src, "proc_rt.") != null,
            .uses_net_http = has_net,
            .uses_task = std.mem.indexOf(u8, src, "task_rt.") != null,
            .uses_ffi = std.mem.indexOf(u8, src, "ffi_rt.") != null,
            .uses_file = std.mem.indexOf(u8, src, "file_rt.") != null,
            .uses_args = has_args,
        };
    }

    pub fn appendHeader(self: UsedRuntimes, allocator: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8)) !void {
        try out.appendSlice(allocator,
            \\const std = @import("std");
            \\const rt = @import("kirana_aot_rt.zig");
            \\
        );
        if (self.uses_proc) try out.appendSlice(allocator, "const proc_rt = @import(\"kirana_aot_proc_rt.zig\");\n");
        if (self.uses_net_http or self.uses_args) try out.appendSlice(allocator, "const net_http_rt = @import(\"kirana_aot_net_http_rt.zig\");\n");
        if (self.uses_task) try out.appendSlice(allocator, "const task_rt = @import(\"kirana_aot_task_rt.zig\");\n");
        if (self.uses_ffi) try out.appendSlice(allocator, "const ffi_rt = @import(\"kirana_aot_ffi_rt.zig\");\n");
        if (self.uses_file) try out.appendSlice(allocator, "const file_rt = @import(\"kirana_aot_file_rt.zig\");\n");
        try out.appendSlice(allocator,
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
    }

    pub fn appendMain(self: UsedRuntimes, allocator: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8)) !void {
        try out.appendSlice(allocator,
            \\pub fn main(init: std.process.Init) void {
            \\    rt.kirana_io = init.io;
            \\    var _gc_stack_anchor: usize = 0;
            \\    std.mem.doNotOptimizeAway(&_gc_stack_anchor);
            \\    rt.gcInitMain(@intFromPtr(&_gc_stack_anchor), init.minimal.environ);
            \\    if (comptime @import("builtin").os.tag == .windows) {
            \\        if (!rt.hasLiveStdout()) rt.kirana_log_file = init.minimal.environ.getAlloc(rt.allocator(), "KIRANA_LOG_FILE") catch null;
            \\    }
            \\
        );
        if (self.uses_args) {
            try out.appendSlice(allocator, "    net_http_rt.initArgs(init.minimal.args, init.minimal.environ);\n");
        }
        try out.appendSlice(allocator, "    defer {\n");
        if (self.uses_task) try out.appendSlice(allocator, "        task_rt.deinitTasks();\n");
        if (self.uses_proc) try out.appendSlice(allocator, "        proc_rt.deinitAll();\n");
        if (self.uses_net_http) try out.appendSlice(allocator, "        net_http_rt.deinitNetHttp();\n");
        if (self.uses_ffi) try out.appendSlice(allocator, "        ffi_rt.deinitFfi();\n");
        if (self.uses_file) try out.appendSlice(allocator, "        file_rt.deinitFiles();\n");
        try out.appendSlice(allocator,
            \\        rt.deinitRuntime();
            \\    }
            \\    _kirana_entry() catch rt.reportUnhandledException();
            \\}
            \\
        );
    }
};

pub fn isRootExportFunction(raw_name: []const u8) bool {
    return !std.mem.startsWith(u8, raw_name, "@m") or std.mem.startsWith(u8, raw_name, "@m0:");
}

pub fn unprefix(name: []const u8) []const u8 {
    if (std.mem.startsWith(u8, name, "@m")) {
        if (std.mem.indexOfScalar(u8, name, ':')) |colon| return name[colon + 1 ..];
    }
    return name;
}

pub fn isZigKeyword(s: []const u8) bool {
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

pub fn zigType(name: ?[]const u8) []const u8 {
    const n = name orelse return "i64";
    return switch (config.resolveTypeTag(n) orelse .integer) {
        .float => "f64",
        .boolean => "bool",
        .string => "[]const u8",
        else => "i64",
    };
}

pub fn paramZigType(class_name_map: anytype, p: ast.Parameter) []const u8 {
    if (p.kind == .variadic) return "*rt.RtList";
    if (p.kind == .keyword_variadic) return "*rt.RtDict";
    if (p.annotation) |ann| {
        if (class_name_map.contains(ann)) return "rt.RtVal";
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

pub fn inferReturnType(module: *const ast.Module, class_name_map: anytype, f: anytype) []const u8 {
    if (f.return_type) |rt_name| {
        if (class_name_map.contains(rt_name)) return "rt.RtVal";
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
    while (i < f.body_first + f.body_count and i < module.statements.items.len) {
        const st = module.statements.items[i];
        if (st.kind == .function) {
            i = nextStmtIdx(module, st, i);
            continue;
        }
        if (st.kind == .return_stmt) {
            has_return = true;
            if (st.kind.return_stmt) |val_id| {
                const rk = module.expressions.items[val_id].kind;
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

/// Returns true if a non-root (`@mN:` where N != 0) function is referenced by
/// any expression in the root module (or another emitted function), so dead
/// stdlib helpers are never lowered into AOT Zig output.
pub fn collectReachableFunctions(allocator: std.mem.Allocator, module: *const ast.Module) !std.StringHashMap(void) {
    var reachable = std.StringHashMap(void).init(allocator);
    errdefer reachable.deinit();

    // Seed with all root functions and all identifiers referenced outside non-root function bodies.
    var non_root_ranges: std.ArrayListUnmanaged([2]usize) = .empty;
    defer non_root_ranges.deinit(allocator);
    for (module.statements.items) |stmt| {
        if (stmt.kind == .function) {
            const f = stmt.kind.function;
            if (isRootExportFunction(f.name)) {
                try reachable.put(f.name, {});
            } else {
                try non_root_ranges.append(allocator, .{ f.body_first, f.body_first + f.body_count });
            }
        }
    }

    // Scan top-level root statements and root function bodies for referenced names.
    for (module.statements.items, 0..) |stmt, idx| {
        var in_non_root = false;
        for (non_root_ranges.items) |r| {
            if (idx >= r[0] and idx < r[1]) {
                in_non_root = true;
                break;
            }
        }
        if (in_non_root) continue;
        try markStmtRefs(module, stmt, &reachable);
    }

    // Transitively mark functions called from reachable non-root functions and class methods.
    for (module.statements.items) |stmt| {
        if (stmt.kind != .class_decl) continue;
        const c = stmt.kind.class_decl;
        var i: usize = c.body_first;
        while (i < c.body_first + c.body_count and i < module.statements.items.len) : (i += 1) {
            try markStmtRefs(module, module.statements.items[i], &reachable);
        }
    }
    var changed = true;
    while (changed) {
        changed = false;
        for (module.statements.items) |stmt| {
            if (stmt.kind != .function) continue;
            const f = stmt.kind.function;
            if (!reachable.contains(f.name)) continue;
            const before = reachable.count();
            var i: usize = f.body_first;
            while (i < f.body_first + f.body_count and i < module.statements.items.len) : (i += 1) {
                try markStmtRefs(module, module.statements.items[i], &reachable);
            }
            if (reachable.count() != before) changed = true;
        }
    }
    return reachable;
}

pub fn bodyUsesName(allocator: std.mem.Allocator, module: *const ast.Module, first: usize, count: usize, name: []const u8, is_receiver: bool) !bool {
    var refs = std.StringHashMap(void).init(allocator);
    defer refs.deinit();
    var i: usize = first;
    while (i < first + count and i < module.statements.items.len) : (i += 1) {
        try markStmtRefs(module, module.statements.items[i], &refs);
    }
    if (is_receiver) {
        var it = refs.keyIterator();
        while (it.next()) |k| {
            const bare = unprefix(k.*);
            if (config.isReceiverName(bare) or config.isSuperName(bare)) return true;
        }
        return false;
    }
    return refs.contains(name);
}

fn markStmtRefs(module: *const ast.Module, stmt: ast.Stmt, out: *std.StringHashMap(void)) !void {
    switch (stmt.kind) {
        .expression => |eid| try markExprRefs(module, eid, out),
        .return_stmt, .raise_stmt => |opt| if (opt) |eid| try markExprRefs(module, eid, out),
        .control => |c| {
            if (c.condition) |eid| try markExprRefs(module, eid, out);
            if (c.iterable) |eid| try markExprRefs(module, eid, out);
        },
        .try_stmt => |t| {
            if (t.except_match) |eid| try markExprRefs(module, eid, out);
        },
        .context => |c| try markExprRefs(module, c.value, out),
        else => {},
    }
}

fn markExprRefs(module: *const ast.Module, id: ast.ExprId, out: *std.StringHashMap(void)) !void {
    if (id >= module.expressions.items.len) return;
    const expr = module.expressions.items[id];
    switch (expr.kind) {
        .name => |n| try out.put(n, {}),
        .assignment => |a| {
            if (a.target) |t| try markExprRefs(module, t, out);
            try markExprRefs(module, a.value, out);
        },
        .unary => |u| try markExprRefs(module, u.operand, out),
        .binary => |b| {
            try markExprRefs(module, b.left, out);
            try markExprRefs(module, b.right, out);
        },
        .call => |c| {
            try markExprRefs(module, c.callee, out);
            for (module.call_args.items[c.first_arg .. c.first_arg + c.arg_count]) |arg| {
                try markExprRefs(module, arg, out);
            }
        },
        .member => |m| try markExprRefs(module, m.object, out),
        .index => |ix| {
            try markExprRefs(module, ix.object, out);
            try markExprRefs(module, ix.index, out);
        },
        .array => |arr| {
            for (module.collection_items.items[arr.first .. arr.first + arr.count]) |item| {
                try markExprRefs(module, item, out);
            }
        },
        .tuple => |arr| {
            for (module.collection_items.items[arr.first .. arr.first + arr.count]) |item| {
                try markExprRefs(module, item, out);
            }
        },
        .set => |arr| {
            for (module.collection_items.items[arr.first .. arr.first + arr.count]) |item| {
                try markExprRefs(module, item, out);
            }
        },
        .map => |mp| {
            for (module.collection_items.items[mp.first .. mp.first + mp.count * 2]) |item| {
                try markExprRefs(module, item, out);
            }
        },
        .slice => |sl| {
            try markExprRefs(module, sl.object, out);
            if (sl.start) |s| try markExprRefs(module, s, out);
            if (sl.end) |e| try markExprRefs(module, e, out);
        },
        .formatted_string => |fs| {
            if (fs.first_arg + fs.arg_count <= module.format_args.items.len) {
                for (module.format_args.items[fs.first_arg .. fs.first_arg + fs.arg_count]) |arg| {
                    try markExprRefs(module, arg, out);
                }
            }
        },
        .spawn, .wait => |inner| try markExprRefs(module, inner, out),
        .lambda => |l| try markExprRefs(module, l.body, out),
        .ternary => |t| {
            try markExprRefs(module, t.cond, out);
            try markExprRefs(module, t.then_expr, out);
            try markExprRefs(module, t.else_expr, out);
        },
        else => {},
    }
}

pub fn nextStmtIdx(module: *const ast.Module, stmt: ast.Stmt, idx: usize) usize {
    return switch (stmt.kind) {
        .control => |ctrl| @max(idx + 1, @max(ctrl.body_first + ctrl.body_count, ctrl.else_first + ctrl.else_count)),
        .function => |f| @max(idx + 1, f.body_first + f.body_count),
        .class_decl => |c| @max(idx + 1, c.body_first + c.body_count),
        .context => |ctx| @max(idx + 1, ctx.body_first + ctx.body_count),
        .try_stmt => |t| blk: {
            var end = @max(idx + 1, @max(t.body_first + t.body_count, @max(t.except_first + t.except_count, t.finally_first + t.finally_count)));
            if (t.except_clauses_count > 0 and t.except_clauses_first + t.except_clauses_count <= module.except_clauses.items.len) {
                for (module.except_clauses.items[t.except_clauses_first .. t.except_clauses_first + t.except_clauses_count]) |cl| {
                    end = @max(end, cl.first + cl.count);
                }
            }
            break :blk end;
        },
        else => idx + 1,
    };
}

pub fn suiteEndsWithTerminator(module: *const ast.Module, first: usize, count: usize) bool {
    var i = first;
    var last: ?ast.Stmt = null;
    while (i < first + count and i < module.statements.items.len) {
        const st = module.statements.items[i];
        last = st;
        i = nextStmtIdx(module, st, i);
    }
    const st = last orelse return false;
    return st.kind == .return_stmt or st.kind == .raise_stmt;
}

pub fn suiteEndsWithLoopTransfer(module: *const ast.Module, first: usize, count: usize) bool {
    var i = first;
    var last: ?ast.Stmt = null;
    while (i < first + count and i < module.statements.items.len) {
        const st = module.statements.items[i];
        last = st;
        i = nextStmtIdx(module, st, i);
    }
    const st = last orelse return false;
    if (st.kind != .transfer) return false;
    const kw = st.kind.transfer;
    return std.mem.eql(u8, kw, "break") or std.mem.eql(u8, kw, "continue");
}

pub fn suiteHasLoopTransfer(module: *const ast.Module, first: usize, count: usize) bool {
    var i = first;
    while (i < first + count and i < module.statements.items.len) {
        const st = module.statements.items[i];
        switch (st.kind) {
            .transfer => |kw| {
                if (std.mem.eql(u8, kw, "break") or std.mem.eql(u8, kw, "continue")) return true;
            },
            .control => |ctrl| {
                if (std.mem.eql(u8, ctrl.keyword, "if") or std.mem.eql(u8, ctrl.keyword, "elif") or std.mem.eql(u8, ctrl.keyword, "else")) {
                    if (suiteHasLoopTransfer(module, ctrl.body_first, ctrl.body_count)) return true;
                    if (ctrl.else_count > 0 and suiteHasLoopTransfer(module, ctrl.else_first, ctrl.else_count)) return true;
                }
            },
            .context => |ctx| {
                if (suiteHasLoopTransfer(module, ctx.body_first, ctx.body_count)) return true;
            },
            .try_stmt => |t| {
                if (suiteHasLoopTransfer(module, t.body_first, t.body_count)) return true;
                if (t.except_count > 0 and suiteHasLoopTransfer(module, t.except_first, t.except_count)) return true;
                if (t.except_clauses_count > 0 and t.except_clauses_first + t.except_clauses_count <= module.except_clauses.items.len) {
                    for (module.except_clauses.items[t.except_clauses_first .. t.except_clauses_first + t.except_clauses_count]) |cl| {
                        if (suiteHasLoopTransfer(module, cl.first, cl.count)) return true;
                    }
                }
                if (t.finally_count > 0 and suiteHasLoopTransfer(module, t.finally_first, t.finally_count)) return true;
            },
            else => {},
        }
        i = nextStmtIdx(module, st, i);
    }
    return false;
}

/// Collects top-level assigned variables referenced inside top-level function bodies
/// so AOT emits them at Zig file scope (matching VM module globals).
pub fn collectModuleGlobals(allocator: std.mem.Allocator, module: *const ast.Module) !std.StringHashMapUnmanaged(void) {
    var top_assigned: std.StringHashMapUnmanaged(void) = .empty;
    defer top_assigned.deinit(allocator);
    var fn_refs = std.StringHashMap(void).init(allocator);
    defer fn_refs.deinit();
    var idx: usize = 0;
    while (idx < module.statements.items.len) {
        const st = module.statements.items[idx];
        switch (st.kind) {
            .function => |f| {
                var i = f.body_first;
                while (i < f.body_first + f.body_count and i < module.statements.items.len) : (i += 1) {
                    try markStmtRefs(module, module.statements.items[i], &fn_refs);
                }
                idx = nextStmtIdx(module, st, idx);
            },
            .class_decl => idx = nextStmtIdx(module, st, idx),
            .expression => |eid| {
                const e = module.expressions.items[eid];
                if (e.kind == .assignment and e.kind.assignment.target == null) {
                    try top_assigned.put(allocator, e.kind.assignment.name, {});
                }
                idx += 1;
            },
            else => idx = nextStmtIdx(module, st, idx),
        }
    }
    var globals: std.StringHashMapUnmanaged(void) = .empty;
    var it = top_assigned.keyIterator();
    while (it.next()) |k| {
        if (fn_refs.contains(k.*)) try globals.put(allocator, k.*, {});
    }
    return globals;
}

fn exprIsPure(module: *const ast.Module, eid: ast.ExprId, self_fn: []const u8) bool {
    const e = module.expressions.items[eid];
    return switch (e.kind) {
        .integer, .float, .boolean, .none, .string, .name => true,
        .unary => |u| exprIsPure(module, u.operand, self_fn),
        .binary => |b| switch (b.op) {
            .divide, .modulo, .floor_div => false,
            else => exprIsPure(module, b.left, self_fn) and exprIsPure(module, b.right, self_fn),
        },
        .ternary => |t| exprIsPure(module, t.cond, self_fn) and exprIsPure(module, t.then_expr, self_fn) and exprIsPure(module, t.else_expr, self_fn),
        .assignment => |a| a.target == null and exprIsPure(module, a.value, self_fn),
        .call => |c| blk: {
            if (c.keyword_count != 0) break :blk false;
            const cal = module.expressions.items[c.callee];
            if (cal.kind != .name or !std.mem.eql(u8, cal.kind.name, self_fn)) break :blk false;
            for (module.call_args.items[c.first_arg .. c.first_arg + c.arg_count]) |arg| {
                if (!exprIsPure(module, arg, self_fn)) break :blk false;
            }
            break :blk true;
        },
        else => false,
    };
}

fn suiteIsPure(module: *const ast.Module, first: usize, count: usize, self_fn: []const u8) bool {
    var i = first;
    while (i < first + count and i < module.statements.items.len) {
        const st = module.statements.items[i];
        const ok = switch (st.kind) {
            .transfer => true,
            .return_stmt => |opt| if (opt) |eid| exprIsPure(module, eid, self_fn) else true,
            .expression => |eid| exprIsPure(module, eid, self_fn),
            .control => |ctrl| blk: {
                if (!std.mem.eql(u8, ctrl.keyword, "if") and !std.mem.eql(u8, ctrl.keyword, "elif") and !std.mem.eql(u8, ctrl.keyword, "else") and !std.mem.eql(u8, ctrl.keyword, "while")) break :blk false;
                if (ctrl.condition) |cid| if (!exprIsPure(module, cid, self_fn)) break :blk false;
                if (!suiteIsPure(module, ctrl.body_first, ctrl.body_count, self_fn)) break :blk false;
                if (ctrl.else_count > 0 and !suiteIsPure(module, ctrl.else_first, ctrl.else_count, self_fn)) break :blk false;
                break :blk true;
            },
            else => false,
        };
        if (!ok) return false;
        i = nextStmtIdx(module, st, i);
    }
    return true;
}

pub fn isPureNonThrowingFn(module: *const ast.Module, f: anytype) bool {
    if (f.decorators_count > 0) return false;
    const params = module.parameters.items[f.params_first .. f.params_first + f.params_count];
    for (params) |p| if (p.kind != .positional) return false;
    return suiteIsPure(module, f.body_first, f.body_count, f.name);
}

fn exprLeaksName(module: *const ast.Module, eid: ast.ExprId, name: []const u8, check_receiver: bool) bool {
    const e = module.expressions.items[eid];
    return switch (e.kind) {
        .name => |n| if (check_receiver) config.isReceiverName(unprefix(n)) else std.mem.eql(u8, n, name),
        .member => |m| blk: {
            const obj = module.expressions.items[m.object];
            if (obj.kind == .name) {
                const is_match = if (check_receiver) config.isReceiverName(unprefix(obj.kind.name)) else std.mem.eql(u8, obj.kind.name, name);
                if (is_match) break :blk false;
            }
            break :blk exprLeaksName(module, m.object, name, check_receiver);
        },
        .assignment => |a| blk: {
            if (a.target == null and !check_receiver and std.mem.eql(u8, a.name, name)) break :blk true;
            if (a.target) |t| if (exprLeaksName(module, t, name, check_receiver)) break :blk true;
            break :blk exprLeaksName(module, a.value, name, check_receiver);
        },
        .unary => |u| exprLeaksName(module, u.operand, name, check_receiver),
        .binary => |b| exprLeaksName(module, b.left, name, check_receiver) or exprLeaksName(module, b.right, name, check_receiver),
        .call => |c| blk: {
            if (exprLeaksName(module, c.callee, name, check_receiver)) break :blk true;
            for (module.call_args.items[c.first_arg .. c.first_arg + c.arg_count]) |arg| {
                if (exprLeaksName(module, arg, name, check_receiver)) break :blk true;
            }
            break :blk false;
        },
        .index => |ix| exprLeaksName(module, ix.object, name, check_receiver) or exprLeaksName(module, ix.index, name, check_receiver),
        inline .array, .tuple, .set, .map => |l| blk: {
            for (module.collection_items.items[l.first .. l.first + l.count]) |it| if (exprLeaksName(module, it, name, check_receiver)) break :blk true;
            break :blk false;
        },
        .ternary => |t| exprLeaksName(module, t.cond, name, check_receiver) or exprLeaksName(module, t.then_expr, name, check_receiver) or exprLeaksName(module, t.else_expr, name, check_receiver),
        .formatted_string => |fs| blk: {
            for (module.format_args.items[fs.first_arg .. fs.first_arg + fs.arg_count]) |arg| if (exprLeaksName(module, arg, name, check_receiver)) break :blk true;
            break :blk false;
        },
        .lambda => true,
        .spawn, .wait => |inner| exprLeaksName(module, inner, name, check_receiver),
        .slice => |sl| exprLeaksName(module, sl.object, name, check_receiver) or (if (sl.start) |s| exprLeaksName(module, s, name, check_receiver) else false) or (if (sl.end) |en| exprLeaksName(module, en, name, check_receiver) else false),
        else => false,
    };
}

fn suiteLeaksName(module: *const ast.Module, first: usize, count: usize, name: []const u8, check_receiver: bool) bool {
    var i = first;
    while (i < first + count and i < module.statements.items.len) {
        const st = module.statements.items[i];
        const leaks = switch (st.kind) {
            .expression => |eid| exprLeaksName(module, eid, name, check_receiver),
            .return_stmt, .raise_stmt => |opt| if (opt) |eid| exprLeaksName(module, eid, name, check_receiver) else false,
            .control => |ctrl| (if (ctrl.condition) |cid| exprLeaksName(module, cid, name, check_receiver) else false) or
                (if (ctrl.iterable) |it| exprLeaksName(module, it, name, check_receiver) else false) or
                suiteLeaksName(module, ctrl.body_first, ctrl.body_count, name, check_receiver) or
                (ctrl.else_count > 0 and suiteLeaksName(module, ctrl.else_first, ctrl.else_count, name, check_receiver)),
            .try_stmt, .context, .function, .class_decl => true,
            else => false,
        };
        if (leaks) return true;
        i = nextStmtIdx(module, st, i);
    }
    return false;
}

pub fn classEscapesSelf(module: *const ast.Module, class_name: []const u8) bool {
    var cur: ?[]const u8 = class_name;
    var depth: usize = 0;
    while (cur) |cname| : (depth += 1) {
        if (depth > 16) return true;
        var found = false;
        for (module.statements.items) |st| {
            if (st.kind == .class_decl and std.mem.eql(u8, st.kind.class_decl.name, cname)) {
                const c = st.kind.class_decl;
                found = true;
                var mi = c.body_first;
                while (mi < c.body_first + c.body_count and mi < module.statements.items.len) {
                    const mst = module.statements.items[mi];
                    if (mst.kind == .function) {
                        const mf = mst.kind.function;
                        if (suiteLeaksName(module, mf.body_first, mf.body_count, "", true)) return true;
                    }
                    mi = nextStmtIdx(module, mst, mi);
                }
                cur = c.base;
                break;
            }
        }
        if (!found) return true;
    }
    return false;
}

pub fn isNonEscapingClassLocal(module: *const ast.Module, after_stmt: usize, suite_end: usize, var_name: []const u8, class_name: []const u8) bool {
    if (classEscapesSelf(module, class_name)) return false;
    if (after_stmt >= suite_end) return true;
    return !suiteLeaksName(module, after_stmt, suite_end - after_stmt, var_name, false);
}
