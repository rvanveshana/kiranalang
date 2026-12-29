const std = @import("std");
const ast = @import("kirana_ast");

pub fn isRootExportFunction(raw_name: []const u8) bool {
    return !std.mem.startsWith(u8, raw_name, "@m") or std.mem.startsWith(u8, raw_name, "@m0:");
}

pub fn unprefix(name: []const u8) []const u8 {
    if (std.mem.startsWith(u8, name, "@m")) {
        if (std.mem.indexOfScalar(u8, name, ':')) |colon| return name[colon + 1 ..];
    }
    return name;
}

pub fn isBuiltinStdlibWrapper(raw_name: []const u8) bool {
    if (!std.mem.startsWith(u8, raw_name, "@m")) return false;
    const n = unprefix(raw_name);
    const wrappers = [_][]const u8{
        "monotonic_ms",   "wall_ms",        "now_ms",        "sleep_ms",           "alloc",
        "bytes_alloc",    "from_string",    "to_string",     "length",             "dtype",
        "fill",           "slice",          "concat",        "sum",                "dot",
        "set_i64_str",    "get_i64_str",    "encode",        "decode",             "run_cmd",
        "exec",           "start",          "write",         "write_line",         "read_line",
        "read_available", "read_until",     "read_err_line", "read_err_available", "close_stdin",
        "is_alive",       "kill",           "join",          "cpu_count",          "is_cancelled",
        "cancel",         "done",           "wait_for",      "release",            "channel",
        "send",           "receive",        "try_receive",   "close",              "shared_int",
        "shared_get",     "shared_set",     "shared_add",    "shared_cas",         "shared_dict",
        "shared_put",     "shared_get_key", "shared_has",    "shared_del",         "shared_len",
        "open",           "has_symbol",     "call_i64_1",    "call_i64_2",         "call_f64_2",
        "call_cstr_i64",  "call_buf_i64",   "call_buf_f64",  "call_buf2_i64",      "fn_meta",
        "read_text",      "write_text",     "read_bytes",    "write_bytes",        "exists",
        "remove",         "sqrt",           "sin",           "cos",                "tan",
        "atan2",          "log",            "exp",           "floor",              "ceil",
        "round",          "platform",       "arch",
    };
    for (wrappers) |w| if (std.mem.eql(u8, n, w)) return true;
    return false;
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
            if (!reachable.contains(f.name) or isBuiltinStdlibWrapper(f.name)) continue;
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
            const s = k.*;
            if (std.mem.eql(u8, s, "tanna") or std.mem.endsWith(u8, s, ":tanna") or
                std.mem.eql(u8, s, "self") or std.mem.endsWith(u8, s, ":self") or
                std.mem.eql(u8, s, "ತನ್ನ") or std.mem.endsWith(u8, s, ":ತನ್ನ") or
                std.mem.eql(u8, s, "super") or std.mem.endsWith(u8, s, ":super")) return true;
        }
        return false;
    }
    return refs.contains(name);
}

fn markStmtRefs(module: *const ast.Module, stmt: ast.Stmt, out: *std.StringHashMap(void)) !void {
    switch (stmt.kind) {
        .expression => |eid| try markExprRefs(module, eid, out),
        .return_stmt, .raise_stmt, .yield_stmt => |opt| if (opt) |eid| try markExprRefs(module, eid, out),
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
