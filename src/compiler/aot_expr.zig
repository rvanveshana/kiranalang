const std = @import("std");
const ast = @import("kirana_ast");
const config = @import("kirana_config");
const aot_helpers = @import("aot_helpers.zig");
const aot_stdlib = @import("aot_stdlib_emit.zig");
const unprefix = aot_helpers.unprefix;

pub fn emitExpr(comptime AotError: type, self: anytype, id: ast.ExprId, super_base: ?[]const u8) AotError!void {
    const expr = self.module.expressions.items[id];
    switch (expr.kind) {
        .integer => |v| {
            var buf: [32]u8 = undefined;
            try self.write(std.fmt.bufPrint(&buf, "{d}", .{v}) catch unreachable);
        },
        .float => |v| {
            var buf: [64]u8 = undefined;
            try self.write("@as(f64, ");
            try self.write(std.fmt.bufPrint(&buf, "{d}", .{v}) catch unreachable);
            try self.write(")");
        },
        .boolean => |v| try self.write(if (v) "true" else "false"),
        .none => try self.write("@as(rt.RtVal, .none)"),
        .array => |arr| {
            try self.write("rt.RtList.create(&.{");
            for (self.module.collection_items.items[arr.first .. arr.first + arr.count], 0..) |item, idx_i| {
                if (idx_i > 0) try self.write(", ");
                try self.write("rt.RtVal.from(");
                try emitExpr(AotError, self, item, super_base);
                try self.write(")");
            }
            try self.write("})");
        },
        .tuple => |arr| {
            try self.write("rt.RtList.createTuple(&.{");
            for (self.module.collection_items.items[arr.first .. arr.first + arr.count], 0..) |item, idx_i| {
                if (idx_i > 0) try self.write(", ");
                try self.write("rt.RtVal.from(");
                try emitExpr(AotError, self, item, super_base);
                try self.write(")");
            }
            try self.write("})");
        },
        .set => |arr| {
            try self.write("rt.RtList.createSet(&.{");
            for (self.module.collection_items.items[arr.first .. arr.first + arr.count], 0..) |item, idx_i| {
                if (idx_i > 0) try self.write(", ");
                try self.write("rt.RtVal.from(");
                try emitExpr(AotError, self, item, super_base);
                try self.write(")");
            }
            try self.write("})");
        },
        .map => |mp| {
            const total_elems = mp.count * 2;
            try self.write("rt.RtDict.create(&.{");
            var pair_i: usize = 0;
            while (pair_i < total_elems) : (pair_i += 2) {
                if (pair_i > 0) try self.write(", ");
                try self.write("rt.RtVal.from(");
                try emitExpr(AotError, self, self.module.collection_items.items[mp.first + pair_i], super_base);
                try self.write(")");
            }
            try self.write("}, &.{");
            pair_i = 0;
            while (pair_i < total_elems) : (pair_i += 2) {
                if (pair_i > 0) try self.write(", ");
                try self.write("rt.RtVal.from(");
                try emitExpr(AotError, self, self.module.collection_items.items[mp.first + pair_i + 1], super_base);
                try self.write(")");
            }
            try self.write("})");
        },
        .index => |ix| {
            try self.write("(try kiranaGet(");
            try emitExpr(AotError, self, ix.object, super_base);
            try self.write(", ");
            try emitExpr(AotError, self, ix.index, super_base);
            try self.write("))");
        },
        .slice => |sl| {
            try self.write("rt.kiranaSlice(");
            try emitExpr(AotError, self, sl.object, super_base);
            try self.write(", ");
            if (sl.start) |s| try emitExpr(AotError, self, s, super_base) else try self.write("null");
            try self.write(", ");
            if (sl.end) |e| try emitExpr(AotError, self, e, super_base) else try self.write("null");
            try self.write(")");
        },
        .string => |raw| try aot_stdlib.emitDecodedZigString(AotError, self, raw),
        .formatted_string => |fmt| try aot_stdlib.emitFormattedStringExpr(AotError, self, expr.span.line, fmt, super_base, emitExpr),
        .name => |n| {
            if (self.cell_vars.contains(n)) {
                if (self.active_ctx_name.len > 0) {
                    try self.write(self.active_ctx_name);
                    try self.write(".");
                }
                try self.writeIdent(n);
                try self.write(".value");
            } else if (self.isReceiverIdent(n)) {
                if (self.active_ctx_name.len > 0) {
                    try self.write(self.active_ctx_name);
                    try self.write(".tanna");
                } else try self.write("tanna");
            } else if (self.ref_vars.contains(n)) {
                try self.write(self.active_ctx_name);
                try self.write(".");
                try self.writeIdent(n);
                try self.write(".*");
            } else if (!(self.active_locals != null and self.active_locals.?.contains(n)) and self.top_level_fns.contains(n) and !self.decorated_fns.contains(n)) {
                try self.write("_wrap__kfn_");
                try self.writeIdent(n);
                try self.write("()");
            } else if (!(self.active_locals != null and self.active_locals.?.contains(n)) and self.module_globals.contains(n)) {
                try self.write("_kglob_");
                try self.writeIdent(n);
            } else {
                try self.writeIdent(n);
            }
        },
        .member => |m| {
            const obj = self.module.expressions.items[m.object];
            if (obj.kind == .name) {
                for (self.module.enum_variants.items) |ev| {
                    if (std.mem.eql(u8, ev.enum_name, obj.kind.name) and std.mem.eql(u8, ev.variant_name, m.name)) {
                        try emitExpr(AotError, self, ev.value, super_base);
                        return;
                    }
                }
            }
            try self.write("rt.kiranaGetAttr(");
            try emitExpr(AotError, self, m.object, super_base);
            try self.write(", \"");
            try self.write(unprefix(m.name));
            try self.write("\")");
        },
        .unary => |u| {
            try self.write(switch (u.op) {
                .negate => "rt.kiranaSub(@as(i64, 0), ",
                .not => "(!rt.RtVal.from(",
                .bit_not => "(~rt.RtVal.from(",
            });
            try emitExpr(AotError, self, u.operand, super_base);
            try self.write(switch (u.op) {
                .not => ").truthy())",
                .bit_not => ").asInt())",
                .negate => ")",
            });
        },
        .ternary => |t| {
            try self.write("(if (rt.RtVal.from(");
            try emitExpr(AotError, self, t.cond, super_base);
            try self.write(").truthy()) rt.RtVal.from(");
            try emitExpr(AotError, self, t.then_expr, super_base);
            try self.write(") else rt.RtVal.from(");
            try emitExpr(AotError, self, t.else_expr, super_base);
            try self.write("))");
        },
        .binary => |b| {
            if (b.op == .add or b.op == .subtract or b.op == .multiply) {
                try self.write(if (b.op == .add) "kiranaAdd(" else if (b.op == .subtract) "rt.kiranaSub(" else "rt.kiranaMul(");
                try emitExpr(AotError, self, b.left, super_base);
                try self.write(", ");
                try emitExpr(AotError, self, b.right, super_base);
                try self.write(")");
            } else if (b.op == .modulo and self.module.expressions.items[b.right].kind == .integer and self.module.expressions.items[b.right].kind.integer > 0) {
                try self.write("rt.kiranaModPos(");
                try emitExpr(AotError, self, b.left, super_base);
                try self.write(", ");
                try emitExpr(AotError, self, b.right, super_base);
                try self.write(")");
            } else if (b.op == .divide or b.op == .modulo or b.op == .floor_div) {
                try self.write(if (b.op == .divide) "(try kiranaDiv(" else if (b.op == .modulo) "(try rt.kiranaMod(" else "(try rt.kiranaFloorDiv(");
                try emitExpr(AotError, self, b.left, super_base);
                try self.write(", ");
                try emitExpr(AotError, self, b.right, super_base);
                try self.write("))");
            } else if (b.op == .power) {
                try self.write("rt.kiranaPow(");
                try emitExpr(AotError, self, b.left, super_base);
                try self.write(", ");
                try emitExpr(AotError, self, b.right, super_base);
                try self.write(")");
            } else if (b.op == .coalesce) {
                try self.write("rt.kiranaCoalesce(");
                try emitExpr(AotError, self, b.left, super_base);
                try self.write(", ");
                try emitExpr(AotError, self, b.right, super_base);
                try self.write(")");
            } else if (b.op == .equal or b.op == .is) {
                try self.write("rt.kiranaEq(");
                try emitExpr(AotError, self, b.left, super_base);
                try self.write(", ");
                try emitExpr(AotError, self, b.right, super_base);
                try self.write(")");
            } else if (b.op == .not_equal) {
                try self.write("(!rt.kiranaEq(");
                try emitExpr(AotError, self, b.left, super_base);
                try self.write(", ");
                try emitExpr(AotError, self, b.right, super_base);
                try self.write("))");
            } else if (b.op == .less or b.op == .less_equal or b.op == .greater or b.op == .greater_equal) {
                try self.write(switch (b.op) {
                    .less => "rt.kiranaLt(",
                    .less_equal => "rt.kiranaLe(",
                    .greater => "rt.kiranaGt(",
                    .greater_equal => "rt.kiranaGe(",
                    else => unreachable,
                });
                try emitExpr(AotError, self, b.left, super_base);
                try self.write(", ");
                try emitExpr(AotError, self, b.right, super_base);
                try self.write(")");
            } else if (b.op == .in_op) {
                try self.write("rt.kiranaContains(");
                try emitExpr(AotError, self, b.right, super_base);
                try self.write(", ");
                try emitExpr(AotError, self, b.left, super_base);
                try self.write(")");
            } else if (b.op == .logic_and or b.op == .logic_or) {
                try self.write("(rt.RtVal.from(");
                try emitExpr(AotError, self, b.left, super_base);
                try self.write(if (b.op == .logic_and) ").truthy() and rt.RtVal.from(" else ").truthy() or rt.RtVal.from(");
                try emitExpr(AotError, self, b.right, super_base);
                try self.write(").truthy())");
            } else if (b.op == .bit_and or b.op == .bit_or or b.op == .bit_xor or b.op == .shl or b.op == .shr) {
                if (b.op == .shl or b.op == .shr) {
                    try self.write(if (b.op == .shl) "rt.kiranaShl(" else "rt.kiranaShr(");
                    try emitExpr(AotError, self, b.left, super_base);
                    try self.write(", ");
                    try emitExpr(AotError, self, b.right, super_base);
                    try self.write(")");
                } else {
                    try self.write("(");
                    try emitExpr(AotError, self, b.left, super_base);
                    try self.write(switch (b.op) {
                        .bit_and => " & ",
                        .bit_or => " | ",
                        .bit_xor => " ^ ",
                        else => unreachable,
                    });
                    try emitExpr(AotError, self, b.right, super_base);
                    try self.write(")");
                }
            } else return self.fail(expr.span.line, "unsupported binary operator in AOT mode");
        },
        .call => |call| try emitCall(AotError, self, expr.span.line, call, super_base),
        .lambda => {
            const li = self.findLambdaIndex(id) orelse return self.fail(expr.span.line, "lambda info missing");
            const lam = self.lambdas.items[li];
            var lbuf: [32]u8 = undefined;
            const ls = std.fmt.bufPrint(&lbuf, "{d}", .{li}) catch unreachable;
            try self.write("_make_lambda_");
            try self.write(ls);
            try self.write("(");
            for (lam.captures[0..lam.capture_count], 0..) |cap, ci| {
                if (ci > 0) try self.write(", ");
                if (self.cell_vars.contains(cap)) {
                    try self.writeIdent(cap);
                } else if (self.isReceiverIdent(cap)) {
                    try self.write("rt.RtCell.create(");
                    if (self.active_ctx_name.len > 0) {
                        try self.write(self.active_ctx_name);
                        try self.write(".tanna");
                    } else try self.write("tanna");
                    try self.write(")");
                } else if (!(self.active_locals != null and self.active_locals.?.contains(cap)) and self.module_globals.contains(cap)) {
                    try self.write("rt.RtCell.create(_kglob_");
                    try self.writeIdent(cap);
                    try self.write(")");
                } else {
                    try self.write("rt.RtCell.create(");
                    try self.writeIdent(cap);
                    try self.write(")");
                }
            }
            try self.write(")");
        },
        .spawn => |inner_id| {
            const inner = self.module.expressions.items[inner_id];
            if (inner.kind != .call) return self.fail(expr.span.line, "async/spawn expects a function call");
            const c = inner.kind.call;
            const args = self.module.call_args.items[c.first_arg .. c.first_arg + c.arg_count];
            try self.write("(try task_rt.spawnClosure(");
            try emitExpr(AotError, self, c.callee, super_base);
            try self.write(", &.{");
            for (args, 0..) |arg, ai| {
                if (ai > 0) try self.write(", ");
                try self.write("rt.RtVal.from(");
                try emitExpr(AotError, self, arg, super_base);
                try self.write(")");
            }
            try self.write("}))");
        },
        .wait => |inner_id| {
            try self.write("(try task_rt.waitFuture(");
            try emitExpr(AotError, self, inner_id, super_base);
            try self.write("))");
        },
        else => return self.fail(expr.span.line, "unsupported expression construct in AOT mode"),
    }
}

fn emitCall(comptime AotError: type, self: anytype, line: usize, call: anytype, super_base: ?[]const u8) AotError!void {
    const callee = self.module.expressions.items[call.callee];
    const args = self.module.call_args.items[call.first_arg .. call.first_arg + call.arg_count];
    if (callee.kind == .member) {
        const m = callee.kind.member;
        const obj = self.module.expressions.items[m.object];
        if (obj.kind == .name and config.isSuperName(unprefix(obj.kind.name)) and super_base != null) {
            if (std.mem.eql(u8, unprefix(m.name), "__init__")) {
                try self.write("(try ");
                try self.writeIdent(super_base.?);
                try self.write("._init_on(tanna, &.{");
            } else {
                try self.write("(try ");
                try self.writeIdent(super_base.?);
                try self.write("._dispatch_static(tanna, \"");
                try self.write(unprefix(m.name));
                try self.write("\", &.{");
            }
            for (args, 0..) |arg, ai| {
                if (ai > 0) try self.write(", ");
                try self.write("rt.RtVal.from(");
                try emitExpr(AotError, self, arg, super_base);
                try self.write(")");
            }
            try self.write("}))");
            return;
        }
        if (obj.kind == .name) {
            if (self.stack_obj_classes.get(obj.kind.name)) |stk_cn| {
                try self.write("(try ");
                try self.writeIdent(stk_cn);
                try self.write("._dispatch_static(");
                try emitExpr(AotError, self, m.object, super_base);
                try self.write(", \"");
                try self.write(unprefix(m.name));
                try self.write("\", &.{");
                for (args, 0..) |arg, ai| {
                    if (ai > 0) try self.write(", ");
                    try self.write("rt.RtVal.from(");
                    try emitExpr(AotError, self, arg, super_base);
                    try self.write(")");
                }
                try self.write("}))");
                return;
            }
        }
        try self.write("(try rt.kiranaCallMethod(");
        try emitExpr(AotError, self, m.object, super_base);
        try self.write(", \"");
        try self.write(unprefix(m.name));
        try self.write("\", &.{");
        for (args, 0..) |arg, ai| {
            if (ai > 0) try self.write(", ");
            try self.write("rt.RtVal.from(");
            try emitExpr(AotError, self, arg, super_base);
            try self.write(")");
        }
        try self.write("}))");
        return;
    }

    if (callee.kind == .name) {
        const n = callee.kind.name;
        if (try aot_stdlib.emitHostIntrinsic(AotError, self, line, n, args, super_base, emitExpr)) return;
        if (config.isCoreBuiltinAny(n, .sleep)) {
            try self.write("kiranaSleepMs(");
            if (args.len == 1) try emitExpr(AotError, self, args[0], super_base) else try self.write("0");
            try self.write(")");
            return;
        }
        if (config.isCoreBuiltinAny(n, .range)) {
            if (args.len == 0 or args.len > 3) return self.fail(line, "range() requires 1 to 3 arguments");
            try self.write("(try rt.RtList.fromRange(");
            if (args.len == 1) try self.write("0, ") else {
                try emitExpr(AotError, self, args[0], super_base);
                try self.write(", ");
            }
            try emitExpr(AotError, self, if (args.len == 1) args[0] else args[1], super_base);
            try self.write(", ");
            if (args.len == 3) try emitExpr(AotError, self, args[2], super_base) else try self.write("1");
            try self.write("))");
            return;
        }
        if (config.isCoreBuiltinAny(n, .type_query)) {
            try self.write("rt.kiranaTypeName(");
            if (args.len == 1) try emitExpr(AotError, self, args[0], super_base) else try self.write("rt.RtVal.none");
            try self.write(")");
            return;
        }
        if (config.conversionBuiltin(n)) |cid| {
            if (args.len == 0) {
                switch (cid) {
                    .conv_list => {
                        try self.write("rt.RtList.create(&.{})");
                        return;
                    },
                    .conv_tuple => {
                        try self.write("rt.RtList.createTuple(&.{})");
                        return;
                    },
                    .conv_set => {
                        try self.write("rt.RtList.createSet(&.{})");
                        return;
                    },
                    else => {},
                }
            }
            if (cid == .conv_list and args.len == 1) {
                const inner = self.module.expressions.items[args[0]];
                if (inner.kind == .call and self.module.expressions.items[inner.kind.call.callee].kind == .name and config.isCoreBuiltinAny(self.module.expressions.items[inner.kind.call.callee].kind.name, .range)) {
                    try emitExpr(AotError, self, args[0], super_base);
                    return;
                }
            }
            const needs_try = cid == .conv_int or cid == .conv_float;
            const helper = switch (cid) {
                .conv_int => "(try rt.kiranaToInt(",
                .conv_float => "(try rt.kiranaToFloat(",
                .conv_str => "rt.kiranaToStr(",
                .conv_bool => "rt.kiranaToBool(",
                .conv_list => "rt.kiranaToList(",
                .conv_tuple => "rt.kiranaToTuple(",
                .conv_set => "rt.kiranaToSet(",
                else => return self.fail(line, "unsupported conversion builtin in AOT mode"),
            };
            try self.write(helper);
            if (args.len == 1) try emitExpr(AotError, self, args[0], super_base) else try self.write("@as(rt.RtVal, .none)");
            try self.write(if (needs_try) "))" else ")");
            return;
        }
        if (config.isCoreBuiltinAny(n, .print)) {
            if (args.len == 1) {
                const arg0 = self.module.expressions.items[args[0]];
                if (arg0.kind == .formatted_string) {
                    try aot_stdlib.emitPrintFormatted(AotError, self, line, arg0.kind.formatted_string, super_base, emitExpr);
                    return;
                }
                try self.write("kiranaPrint(");
                try emitExpr(AotError, self, args[0], super_base);
                try self.write(")");
                return;
            }
            try self.write("rt.kiranaPrintMany(.{");
            for (args, 0..) |arg, ai| {
                if (ai > 0) try self.write(", ");
                try emitExpr(AotError, self, arg, super_base);
            }
            try self.write("})");
            return;
        }
        if (self.isClassName(n)) {
            try self.write("(try ");
            try self.writeIdent(n);
            try self.write(".init(&.{");
            try emitClassInitArgs(AotError, self, n, call, args, super_base);
            try self.write("}))");
            return;
        }
        // Indirect closure/decorated function calls (or local variable shadowing a top-level fn)
        if ((self.active_locals != null and self.active_locals.?.contains(n)) or self.decorated_fns.contains(n) or self.closure_locals.contains(n) or !self.top_level_fns.contains(n)) {
            try self.write("(try rt.kiranaCallValue(");
            try emitExpr(AotError, self, call.callee, super_base);
            try self.write(", &.{");
            for (args, 0..) |arg, ai| {
                if (ai > 0) try self.write(", ");
                try self.write("rt.RtVal.from(");
                try emitExpr(AotError, self, arg, super_base);
                try self.write(")");
            }
            try self.write("}))");
            return;
        }
        // Direct call to a known top-level Kirana function (fast unboxed Zig path with defaults, named args & *rest!)
        const fn_idx = self.top_level_fns.get(n).?;
        const f = self.module.statements.items[fn_idx].kind.function;
        const params = self.module.parameters.items[f.params_first .. f.params_first + f.params_count];
        const kw_count = call.keyword_count;
        const pos_count = args.len - kw_count;
        const kw_names = if (kw_count > 0) self.module.call_keywords.items[call.keyword_first .. call.keyword_first + kw_count] else &[_][]const u8{};
        try self.write(if (self.pure_fns.contains(n)) "(_kfn_" else "(try _kfn_");
        try self.writeIdent(n);
        try self.write("(");
        for (params, 0..) |p, pi| {
            if (pi > 0) try self.write(", ");
            if (p.kind == .variadic) {
                try self.write("rt.RtList.create(&.{");
                if (pos_count > pi) {
                    for (args[pi..pos_count], 0..) |varg, vi| {
                        if (vi > 0) try self.write(", ");
                        try self.write("rt.RtVal.from(");
                        try emitExpr(AotError, self, varg, super_base);
                        try self.write(")");
                    }
                }
                try self.write("})");
                continue;
            }
            if (p.kind == .keyword_variadic) {
                try self.write("rt.RtDict.create(&.{");
                var emitted_kw: usize = 0;
                for (kw_names) |kwn| {
                    const bare_k = unprefix(kwn);
                    var is_named = false;
                    for (params) |np| if (np.kind == .positional and std.mem.eql(u8, unprefix(np.name), bare_k)) {
                        is_named = true;
                        break;
                    };
                    if (is_named) continue;
                    if (emitted_kw > 0) try self.write(", ");
                    emitted_kw += 1;
                    try self.write("rt.RtVal.from(\"");
                    try self.write(bare_k);
                    try self.write("\")");
                }
                try self.write("}, &.{");
                emitted_kw = 0;
                for (kw_names, 0..) |kwn, ki| {
                    const bare_k = unprefix(kwn);
                    var is_named = false;
                    for (params) |np| if (np.kind == .positional and std.mem.eql(u8, unprefix(np.name), bare_k)) {
                        is_named = true;
                        break;
                    };
                    if (is_named) continue;
                    if (emitted_kw > 0) try self.write(", ");
                    emitted_kw += 1;
                    try self.write("rt.RtVal.from(");
                    try emitExpr(AotError, self, args[pos_count + ki], super_base);
                    try self.write(")");
                }
                try self.write("})");
                continue;
            }
            var matched_kw: ?ast.ExprId = null;
            for (kw_names, 0..) |kwn, ki| {
                if (std.mem.eql(u8, unprefix(kwn), unprefix(p.name))) {
                    matched_kw = args[pos_count + ki];
                    break;
                }
            }
            const pzt = self.paramZigType(p);
            try self.write("rt.coerce(");
            try self.write(pzt);
            try self.write(", ");
            if (matched_kw) |kw_expr| {
                try emitExpr(AotError, self, kw_expr, super_base);
            } else if (pi < pos_count) {
                try emitExpr(AotError, self, args[pi], super_base);
            } else if (p.default_expr) |de| {
                try emitExpr(AotError, self, de, super_base);
            } else if (p.default_value) |dv| {
                var dvbuf: [32]u8 = undefined;
                try self.write(std.fmt.bufPrint(&dvbuf, "{d}", .{dv}) catch unreachable);
            } else {
                try self.write("0");
            }
            try self.write(")");
        }
        try self.write("))");
        return;
    }

    // Any other callee expression (e.g. returned closure `make_adder(5)(3)`)
    try self.write("(try rt.kiranaCallValue(");
    try emitExpr(AotError, self, call.callee, super_base);
    try self.write(", &.{");
    for (args, 0..) |arg, ai| {
        if (ai > 0) try self.write(", ");
        try self.write("rt.RtVal.from(");
        try emitExpr(AotError, self, arg, super_base);
        try self.write(")");
    }
    try self.write("}))");
}

fn findClassInitParams(module: *const ast.Module, class_name: []const u8) ?[]const ast.Parameter {
    var cur: ?[]const u8 = class_name;
    var depth: usize = 0;
    while (cur) |cn| : (depth += 1) {
        if (depth > 16) return null;
        var found = false;
        for (module.statements.items) |st| {
            if (st.kind == .class_decl and (std.mem.eql(u8, st.kind.class_decl.name, cn) or std.mem.eql(u8, unprefix(st.kind.class_decl.name), unprefix(cn)))) {
                const c = st.kind.class_decl;
                found = true;
                var mi = c.body_first;
                while (mi < c.body_first + c.body_count and mi < module.statements.items.len) {
                    const mst = module.statements.items[mi];
                    if (mst.kind == .function) {
                        const mf = mst.kind.function;
                        const mname = unprefix(mf.method_name orelse mf.name);
                        if (std.mem.eql(u8, mname, "__init__")) {
                            return module.parameters.items[mf.params_first .. mf.params_first + mf.params_count];
                        }
                    }
                    mi = aot_helpers.nextStmtIdx(module, mst, mi);
                }
                cur = c.base;
                break;
            }
        }
        if (!found) return null;
    }
    return null;
}

fn emitClassInitArgs(comptime AotError: type, self: anytype, class_name: []const u8, call: anytype, args: []const ast.ExprId, super_base: ?[]const u8) AotError!void {
    if (call.keyword_count == 0) {
        for (args, 0..) |arg, ai| {
            if (ai > 0) try self.write(", ");
            try self.write("rt.RtVal.from(");
            try emitExpr(AotError, self, arg, super_base);
            try self.write(")");
        }
        return;
    }
    const params = findClassInitParams(self.module, class_name) orelse {
        for (args, 0..) |arg, ai| {
            if (ai > 0) try self.write(", ");
            try self.write("rt.RtVal.from(");
            try emitExpr(AotError, self, arg, super_base);
            try self.write(")");
        }
        return;
    };
    const kw_count = call.keyword_count;
    const pos_count = args.len - kw_count;
    const kw_names = self.module.call_keywords.items[call.keyword_first .. call.keyword_first + kw_count];
    for (params, 0..) |p, pi| {
        if (pi > 0) try self.write(", ");
        var matched_kw: ?ast.ExprId = null;
        for (kw_names, 0..) |kwn, ki| {
            if (std.mem.eql(u8, unprefix(kwn), unprefix(p.name))) {
                matched_kw = args[pos_count + ki];
                break;
            }
        }
        try self.write("rt.RtVal.from(");
        if (matched_kw) |kw_expr| {
            try emitExpr(AotError, self, kw_expr, super_base);
        } else if (pi < pos_count) {
            try emitExpr(AotError, self, args[pi], super_base);
        } else if (p.default_expr) |de| {
            try emitExpr(AotError, self, de, super_base);
        } else if (p.default_value) |dv| {
            var dvbuf: [32]u8 = undefined;
            try self.write(std.fmt.bufPrint(&dvbuf, "{d}", .{dv}) catch unreachable);
        } else {
            try self.write("@as(rt.RtVal, .none)");
        }
        try self.write(")");
    }
}
