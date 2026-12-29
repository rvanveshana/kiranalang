const std = @import("std");
const ast = @import("kirana_ast");
const config = @import("kirana_config");
const aot_helpers = @import("aot_helpers.zig");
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
            try self.write(std.fmt.bufPrint(&buf, "{d}", .{v}) catch unreachable);
        },
        .boolean => |v| try self.write(if (v) "true" else "false"),
        .none => try self.write("rt.RtVal.none"),
        inline .array, .tuple => |arr| {
            try self.write("rt.RtList.create(&.{");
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
            try self.write("kiranaGet(");
            try emitExpr(AotError, self, ix.object, super_base);
            try self.write(", ");
            try emitExpr(AotError, self, ix.index, super_base);
            try self.write(")");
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
        .string => |raw| try emitDecodedZigString(AotError, self, raw),
        .name => |n| {
            if (self.isReceiverIdent(n)) try self.write("tanna") else try self.writeIdent(n);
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
            if (obj.kind == .name and (std.mem.eql(u8, obj.kind.name, "super") or std.mem.endsWith(u8, obj.kind.name, ":super")) and super_base != null) {
                try self.write("tanna._super.");
                try self.writeIdent(m.name);
            } else {
                try emitExpr(AotError, self, m.object, super_base);
                try self.write(".");
                if (obj.kind == .name) {
                    const hops = self.inheritedFieldSuperHops(obj.kind.name, m.name);
                    for (0..hops) |_| try self.write("_super.");
                }
                try self.writeIdent(m.name);
            }
        },
        .unary => |u| {
            try self.write(switch (u.op) {
                .negate => "(-",
                .not => "(!",
                .bit_not => "(~",
            });
            try emitExpr(AotError, self, u.operand, super_base);
            try self.write(")");
        },
        .ternary => |t| {
            try self.write("(if (rt.RtVal.from(");
            try emitExpr(AotError, self, t.cond, super_base);
            try self.write(").truthy()) ");
            try emitExpr(AotError, self, t.then_expr, super_base);
            try self.write(" else ");
            try emitExpr(AotError, self, t.else_expr, super_base);
            try self.write(")");
        },
        .binary => |b| {
            if (b.op == .add) {
                try self.write("kiranaAdd(");
                try emitExpr(AotError, self, b.left, super_base);
                try self.write(", ");
                try emitExpr(AotError, self, b.right, super_base);
                try self.write(")");
            } else if (b.op == .divide) {
                try self.write("kiranaDiv(");
                try emitExpr(AotError, self, b.left, super_base);
                try self.write(", ");
                try emitExpr(AotError, self, b.right, super_base);
                try self.write(")");
            } else if (b.op == .modulo) {
                try self.write("rt.kiranaMod(");
                try emitExpr(AotError, self, b.left, super_base);
                try self.write(", ");
                try emitExpr(AotError, self, b.right, super_base);
                try self.write(")");
            } else if (b.op == .floor_div) {
                try self.write("rt.kiranaFloorDiv(");
                try emitExpr(AotError, self, b.left, super_base);
                try self.write(", ");
                try emitExpr(AotError, self, b.right, super_base);
                try self.write(")");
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
            } else if (b.op == .bit_and or b.op == .bit_or or b.op == .bit_xor or b.op == .shl or b.op == .shr) {
                try self.write("(");
                try emitExpr(AotError, self, b.left, super_base);
                try self.write(switch (b.op) {
                    .bit_and => " & ",
                    .bit_or => " | ",
                    .bit_xor => " ^ ",
                    .shl => " << @intCast(",
                    .shr => " >> @intCast(",
                    else => unreachable,
                });
                try emitExpr(AotError, self, b.right, super_base);
                try self.write(if (b.op == .shl or b.op == .shr) "))" else ")");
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
            } else if (b.op == .in_op) {
                try self.write("rt.kiranaContains(");
                try emitExpr(AotError, self, b.right, super_base);
                try self.write(", ");
                try emitExpr(AotError, self, b.left, super_base);
                try self.write(")");
            } else {
                try self.write("(");
                try emitExpr(AotError, self, b.left, super_base);
                try self.write(switch (b.op) {
                    .subtract => " - ",
                    .multiply => " * ",
                    .less => " < ",
                    .less_equal => " <= ",
                    .greater => " > ",
                    .greater_equal => " >= ",
                    .logic_and => " and ",
                    .logic_or => " or ",
                    else => return self.fail(expr.span.line, "unsupported binary operator in AOT mode"),
                });
                try emitExpr(AotError, self, b.right, super_base);
                try self.write(")");
            }
        },
        .call => |call| try emitCall(AotError, self, expr.span.line, call, super_base),
        .lambda => return self.fail(expr.span.line, "lambdas/closures are not supported in AOT mode"),
        .spawn, .wait => return self.fail(expr.span.line, "async/await is not supported in AOT mode"),
        else => return self.fail(expr.span.line, "unsupported expression construct in AOT mode"),
    }
}

fn emitCall(comptime AotError: type, self: anytype, line: usize, call: anytype, super_base: ?[]const u8) AotError!void {
    const callee = self.module.expressions.items[call.callee];
    const args = self.module.call_args.items[call.first_arg .. call.first_arg + call.arg_count];
    if (callee.kind == .member) {
        const m = callee.kind.member;
        if (std.mem.eql(u8, m.name, "get") and args.len == 1) {
            try self.write("kiranaGet(");
            try emitExpr(AotError, self, m.object, super_base);
            try self.write(", ");
            try emitExpr(AotError, self, args[0], super_base);
            try self.write(")");
            return;
        }
        if (args.len == 0) {
            if (std.mem.eql(u8, m.name, "strip")) {
                try self.write("rt.kiranaStrStrip(");
                try emitExpr(AotError, self, m.object, super_base);
                try self.write(")");
                return;
            }
            if (std.mem.eql(u8, m.name, "upper")) {
                try self.write("rt.kiranaStrUpper(");
                try emitExpr(AotError, self, m.object, super_base);
                try self.write(")");
                return;
            }
            if (std.mem.eql(u8, m.name, "lower")) {
                try self.write("rt.kiranaStrLower(");
                try emitExpr(AotError, self, m.object, super_base);
                try self.write(")");
                return;
            }
        } else if (args.len == 1) {
            if (std.mem.eql(u8, m.name, "find")) {
                try self.write("rt.kiranaStrFind(");
                try emitExpr(AotError, self, m.object, super_base);
                try self.write(", ");
                try emitExpr(AotError, self, args[0], super_base);
                try self.write(")");
                return;
            }
            if (std.mem.eql(u8, m.name, "split")) {
                try self.write("rt.kiranaStrSplit(");
                try emitExpr(AotError, self, m.object, super_base);
                try self.write(", ");
                try emitExpr(AotError, self, args[0], super_base);
                try self.write(")");
                return;
            }
            if (std.mem.eql(u8, m.name, "join")) {
                try self.write("rt.kiranaStrJoin(");
                try emitExpr(AotError, self, m.object, super_base);
                try self.write(", ");
                try emitExpr(AotError, self, args[0], super_base);
                try self.write(")");
                return;
            }
            if (std.mem.eql(u8, m.name, "union") or std.mem.eql(u8, m.name, "intersection") or std.mem.eql(u8, m.name, "difference")) {
                try emitExpr(AotError, self, m.object, super_base);
                try self.write(if (std.mem.eql(u8, m.name, "union")) ".unionSet(" else if (std.mem.eql(u8, m.name, "intersection")) ".intersectionSet(" else ".differenceSet(");
                try emitExpr(AotError, self, args[0], super_base);
                try self.write(")");
                return;
            }
        } else if (args.len == 2 and std.mem.eql(u8, m.name, "replace")) {
            try self.write("rt.kiranaStrReplace(");
            try emitExpr(AotError, self, m.object, super_base);
            try self.write(", ");
            try emitExpr(AotError, self, args[0], super_base);
            try self.write(", ");
            try emitExpr(AotError, self, args[1], super_base);
            try self.write(")");
            return;
        }
    }
    if (callee.kind == .name) {
        const n = callee.kind.name;
        if (try emitStdlibCall(AotError, self, n, args, super_base)) return;
        if (std.mem.eql(u8, n, "__kirana_monotonic")) {
            try self.write("kiranaMonotonicMs()");
            return;
        }
        if (std.mem.eql(u8, n, "__kirana_wall_time")) {
            try self.write("kiranaWallMs()");
            return;
        }
        if (std.mem.startsWith(u8, n, "__kirana_")) {
            return self.fail(line, "runtime host intrinsic is not supported in AOT mode");
        }
        if (config.isCoreBuiltinAny(n, .sleep)) {
            try self.write("kiranaSleepMs(");
            if (args.len == 1) try emitExpr(AotError, self, args[0], super_base) else try self.write("0");
            try self.write(")");
            return;
        }
        if (config.isCoreBuiltinAny(n, .range)) {
            if (args.len == 0 or args.len > 3) return self.fail(line, "range() requires 1 to 3 arguments");
            try self.write("rt.RtList.fromRange(");
            if (args.len == 1) try self.write("0, ") else {
                try emitExpr(AotError, self, args[0], super_base);
                try self.write(", ");
            }
            try emitExpr(AotError, self, if (args.len == 1) args[0] else args[1], super_base);
            try self.write(", ");
            if (args.len == 3) try emitExpr(AotError, self, args[2], super_base) else try self.write("1");
            try self.write(")");
            return;
        }
        if (config.isCoreBuiltinAny(n, .type_query)) {
            try self.write("rt.kiranaTypeName(");
            if (args.len == 1) try emitExpr(AotError, self, args[0], super_base) else try self.write("rt.RtVal.none");
            try self.write(")");
            return;
        }
        if (config.conversionBuiltin(n)) |cid| {
            // Fast-path list(range(...)) directly to RtList.fromRange without redundant copy.
            if (cid == .conv_list and args.len == 1) {
                const inner = self.module.expressions.items[args[0]];
                if (inner.kind == .call and self.module.expressions.items[inner.kind.call.callee].kind == .name and config.isCoreBuiltinAny(self.module.expressions.items[inner.kind.call.callee].kind.name, .range)) {
                    try emitExpr(AotError, self, args[0], super_base);
                    return;
                }
            }
            const helper = switch (cid) {
                .conv_int => "rt.kiranaToInt(",
                .conv_float => "rt.kiranaToFloat(",
                .conv_str => "rt.kiranaToStr(",
                .conv_bool => "rt.kiranaToBool(",
                .conv_list, .conv_tuple => "rt.kiranaToList(",
                .conv_set => "rt.kiranaToSet(",
                else => return self.fail(line, "unsupported conversion builtin in AOT mode"),
            };
            try self.write(helper);
            if (args.len == 1) try emitExpr(AotError, self, args[0], super_base) else try self.write("rt.RtVal.none");
            try self.write(")");
            return;
        }
        if (config.isCoreBuiltinAny(n, .print)) {
            if (args.len == 1) {
                const arg0 = self.module.expressions.items[args[0]];
                if (arg0.kind == .formatted_string) {
                    try emitPrintFormatted(AotError, self, line, arg0.kind.formatted_string, super_base);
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
            try self.writeIdent(n);
            try self.write(".init(");
            for (args, 0..) |arg, ai| {
                if (ai > 0) try self.write(", ");
                try emitExpr(AotError, self, arg, super_base);
            }
            try self.write(")");
            return;
        }
    }
    try emitExpr(AotError, self, call.callee, super_base);
    try self.write("(");
    for (args, 0..) |arg, ai| {
        if (ai > 0) try self.write(", ");
        try emitExpr(AotError, self, arg, super_base);
    }
    try self.write(")");
}

fn emitZigEscapedBytes(comptime AotError: type, self: anytype, bytes: []const u8) AotError!void {
    try self.write("\"");
    for (bytes) |ch| switch (ch) {
        '\\' => try self.write("\\\\"),
        '"' => try self.write("\\\""),
        '\n' => try self.write("\\n"),
        '\r' => try self.write("\\r"),
        '\t' => try self.write("\\t"),
        0 => try self.write("\\x00"),
        else => try self.write(&.{ch}),
    };
    try self.write("\"");
}

fn emitDecodedZigString(comptime AotError: type, self: anytype, raw: []const u8) AotError!void {
    if (raw.len < 2) {
        try self.write("\"\"");
        return;
    }
    const is_raw = raw[0] == 'r' or raw[0] == 'R';
    const content_start: usize = if (is_raw) 1 else 0;
    const quote = raw[content_start];
    const triple = raw.len >= content_start + 6 and raw[content_start] == quote and raw[content_start + 1] == quote and raw[content_start + 2] == quote;
    const start = content_start + @as(usize, if (triple) 3 else 1);
    const end = raw.len - @as(usize, if (triple) 3 else 1);
    if (start >= end) {
        try self.write("\"\"");
        return;
    }
    try self.write("\"");
    var i = start;
    while (i < end) : (i += 1) {
        const ch = if (!is_raw and raw[i] == '\\' and i + 1 < end) blk: {
            i += 1;
            break :blk switch (raw[i]) {
                'n' => @as(u8, '\n'),
                'r' => '\r',
                't' => '\t',
                '\\' => '\\',
                '\'' => '\'',
                '"' => '"',
                else => raw[i],
            };
        } else raw[i];
        switch (ch) {
            '\\' => try self.write("\\\\"),
            '"' => try self.write("\\\""),
            '\n' => try self.write("\\n"),
            '\r' => try self.write("\\r"),
            '\t' => try self.write("\\t"),
            0 => try self.write("\\x00"),
            else => try self.write(&.{ch}),
        }
    }
    try self.write("\"");
}

fn emitPrintFormatted(comptime AotError: type, self: anytype, line: usize, fmt: anytype, super_base: ?[]const u8) AotError!void {
    const tmpl = fmt.template;
    if (tmpl.len < 3) return self.fail(line, "malformed f-string in AOT mode");
    const inner = tmpl[2 .. tmpl.len - 1];
    try self.write("_ = blk_fmt: {\n");
    var i: usize = 0;
    var arg_idx: usize = 0;
    var lit_start: usize = 0;
    while (i < inner.len) {
        if (inner[i] == '{' and i + 1 < inner.len and inner[i + 1] == '{') {
            if (i > lit_start) {
                try self.write("kiranaWriteStr(");
                try emitZigEscapedBytes(AotError, self, inner[lit_start..i]);
                try self.write("); ");
            }
            try self.write("kiranaWriteStr(\"{\"); ");
            i += 2;
            lit_start = i;
        } else if (inner[i] == '}' and i + 1 < inner.len and inner[i + 1] == '}') {
            if (i > lit_start) {
                try self.write("kiranaWriteStr(");
                try emitZigEscapedBytes(AotError, self, inner[lit_start..i]);
                try self.write("); ");
            }
            try self.write("kiranaWriteStr(\"}\"); ");
            i += 2;
            lit_start = i;
        } else if (inner[i] == '{') {
            if (i > lit_start) {
                try self.write("kiranaWriteStr(");
                try emitZigEscapedBytes(AotError, self, inner[lit_start..i]);
                try self.write("); ");
            }
            const close = std.mem.indexOfScalarPos(u8, inner, i + 1, '}') orelse return self.fail(line, "unclosed '{' in f-string");
            if (arg_idx >= fmt.arg_count) return self.fail(line, "f-string placeholder count mismatch");
            try self.write("kiranaWriteVal(");
            try emitExpr(AotError, self, self.module.format_args.items[fmt.first_arg + arg_idx], super_base);
            try self.write("); ");
            arg_idx += 1;
            i = close + 1;
            lit_start = i;
        } else i += 1;
    }
    if (lit_start < inner.len) {
        try self.write("kiranaWriteStr(");
        try emitZigEscapedBytes(AotError, self, inner[lit_start..]);
        try self.write("); ");
    }
    try self.write("kiranaWriteStr(\"\\n\"); break :blk_fmt; }");
}

fn emitStdlibCall(comptime AotError: type, self: anytype, raw_name: []const u8, args: []const ast.ExprId, super_base: ?[]const u8) AotError!bool {
    if (!std.mem.startsWith(u8, raw_name, "@m")) return false;
    const name = unprefix(raw_name);
    const Unary = struct { k: []const u8, z: []const u8 };
    if (args.len == 0) {
        if (std.mem.eql(u8, name, "monotonic_ms")) {
            try self.write("kiranaMonotonicMs()");
            return true;
        }
        if (std.mem.eql(u8, name, "wall_ms") or std.mem.eql(u8, name, "now_ms")) {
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
            try emitExpr(AotError, self, args[0], super_base);
            try self.write(")");
            return true;
        };
    } else if (args.len == 2) {
        if (std.mem.eql(u8, name, "write") or std.mem.eql(u8, name, "write_line")) {
            try self.write("proc_rt.procWrite(");
            try emitExpr(AotError, self, args[0], super_base);
            try self.write(", ");
            try emitExpr(AotError, self, args[1], super_base);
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
            try emitExpr(AotError, self, args[0], super_base);
            try self.write(", ");
            try emitExpr(AotError, self, args[1], super_base);
            try self.write(")");
            return true;
        };
    } else if (args.len == 3 and std.mem.eql(u8, name, "read_until")) {
        try self.write("proc_rt.procReadUntil(");
        try emitExpr(AotError, self, args[0], super_base);
        try self.write(", ");
        try emitExpr(AotError, self, args[1], super_base);
        try self.write(", ");
        try emitExpr(AotError, self, args[2], super_base);
        try self.write(")");
        return true;
    }
    return false;
}
