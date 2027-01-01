//! Strict zero-GC, zero-RtVal, zero-OS-runtime static subset checker for `--embedded`.
//! Validates Kirana AST against an external `BoardMap` and records only the
//! hardware peripherals actually referenced so unused drivers compile to 0 bytes.

const std = @import("std");
const ast = @import("kirana_ast");
const types = @import("kirana_types");
const board_map = @import("board_map.zig");

pub const CheckError = std.mem.Allocator.Error || error{EmbeddedCheckFailed};

pub const CheckDiag = struct {
    line: usize = 0,
    message: []const u8 = "",
    hint: []const u8 = "",
};

pub const HwKind = enum { pin, uart, i2c, spi, pwm, adc };

pub const HwVarBinding = struct {
    kind: HwKind,
    logical_name: []const u8,
};

pub const CheckResult = struct {
    uses_delay_ms: bool = false,
    uses_delay_us: bool = false,
    used_pins: std.StringHashMapUnmanaged(void) = .empty,
    used_uarts: std.StringHashMapUnmanaged(void) = .empty,
    used_i2cs: std.StringHashMapUnmanaged(void) = .empty,
    used_spis: std.StringHashMapUnmanaged(void) = .empty,
    used_pwms: std.StringHashMapUnmanaged(void) = .empty,
    used_adcs: std.StringHashMapUnmanaged(void) = .empty,
    hw_vars: std.StringHashMapUnmanaged(HwVarBinding) = .empty,

    pub fn deinit(self: *CheckResult, alloc: std.mem.Allocator) void {
        self.used_pins.deinit(alloc);
        self.used_uarts.deinit(alloc);
        self.used_i2cs.deinit(alloc);
        self.used_spis.deinit(alloc);
        self.used_pwms.deinit(alloc);
        self.used_adcs.deinit(alloc);
        self.hw_vars.deinit(alloc);
    }
};

pub fn check(allocator: std.mem.Allocator, module: *const ast.Module, map: *const board_map.BoardMap, diag: ?*CheckDiag) CheckError!CheckResult {
    var res = CheckResult{};
    errdefer res.deinit(allocator);
    var checker = Checker{ .allocator = allocator, .module = module, .map = map, .res = &res, .diag = diag };
    try checker.checkRange(0, module.statements.items.len);
    return res;
}

const Checker = struct {
    allocator: std.mem.Allocator,
    module: *const ast.Module,
    map: *const board_map.BoardMap,
    res: *CheckResult,
    diag: ?*CheckDiag,

    fn fail(self: *Checker, line: usize, msg: []const u8, hint: []const u8) CheckError {
        if (self.diag) |d| d.* = .{ .line = line, .message = msg, .hint = hint };
        return error.EmbeddedCheckFailed;
    }

    fn checkRange(self: *Checker, first: usize, count: usize) CheckError!void {
        var idx = first;
        const end = @min(first + count, self.module.statements.items.len);
        while (idx < end) {
            const stmt = self.module.statements.items[idx];
            const line = stmt.span.line;
            switch (stmt.kind) {
                .function => |f| {
                    if (f.decorators_count > 0) return self.fail(line, "decorators are not supported in --embedded mode", "remove decorators or compile for desktop target");
                    const params = self.module.parameters.items[f.params_first .. f.params_first + f.params_count];
                    for (params) |p| {
                        if (p.kind != .positional) return self.fail(line, "variadic *args/**kwargs are forbidden in --embedded mode", "use fixed statically typed parameters");
                        if (p.annotation) |ann| {
                            if (types.parseSizedType(ann) == null and types.parseFixedArrayType(ann) == null) {
                                return self.fail(line, "parameter uses dynamic/non-embedded type", "use u8, u16, u32, i32, i64, f32, f64, usize, bool, or array[T, N]");
                            }
                        } else {
                            return self.fail(line, "all function parameters require explicit static types in --embedded mode", "annotate parameter with e.g. u8, u32, i32, f32, or bool");
                        }
                    }
                    if (f.return_type) |rt_ann| {
                        if (types.parseSizedType(rt_ann) == null) {
                            return self.fail(line, "return type must be a static primitive type in --embedded mode", "use void, bool, u8, u16, u32, i32, i64, f32, f64, or usize");
                        }
                    }
                    try self.checkRange(f.body_first, f.body_count);
                    idx = @max(idx + 1, f.body_first + f.body_count);
                },
                .class_decl => return self.fail(line, "heap classes/objects are forbidden in --embedded mode", "use top-level functions and fixed-size array[T, N] buffers"),
                .try_stmt, .raise_stmt => return self.fail(line, "dynamic exceptions (try/except/raise) are forbidden in --embedded mode", "return explicit status codes (e.g. i32 or bool)"),
                .yield_stmt => return self.fail(line, "generators ('yield') are forbidden in --embedded mode", "use explicit state variables or fixed loops"),
                .context => return self.fail(line, "context managers ('with') are forbidden in --embedded mode", "manage hardware resources explicitly"),
                .import => return self.fail(line, "desktop stdlib imports are forbidden in --embedded mode", "use Pin, Uart, I2c, Spi, Pwm, Adc, Delay, or extern_symbols from board.map.json"),
                .control => |c| {
                    if (std.mem.eql(u8, c.keyword, "match")) {
                        return self.fail(line, "'match' statement is not supported in --embedded mode", "use if/elif/else chains");
                    }
                    if (std.mem.eql(u8, c.keyword, "for")) {
                        const iter_id = c.iterable orelse return self.fail(line, "missing iterable in for loop", "use bounded `for i in range(N):`");
                        const iter_e = self.module.expressions.items[iter_id];
                        if (iter_e.kind != .call or !self.isName(iter_e.kind.call.callee, "range")) {
                            return self.fail(line, "dynamic iterators are forbidden in --embedded mode", "use bounded `for i in range(N):` loops");
                        }
                        try self.checkExpr(iter_id);
                    } else if (c.condition) |cond| {
                        try self.checkExpr(cond);
                    }
                    try self.checkRange(c.body_first, c.body_count);
                    var next_i = @max(idx + 1, c.body_first + c.body_count);
                    if (c.else_count > 0) {
                        try self.checkRange(c.else_first, c.else_count);
                        next_i = @max(next_i, c.else_first + c.else_count);
                    }
                    idx = next_i;
                },
                .return_stmt => |opt_e| {
                    if (opt_e) |e| try self.checkExpr(e);
                    idx += 1;
                },
                .expression => |e| {
                    try self.checkExpr(e);
                    idx += 1;
                },
                .transfer => idx += 1,
            }
        }
    }

    fn isName(self: *const Checker, expr_id: ast.ExprId, expected: []const u8) bool {
        const e = self.module.expressions.items[expr_id];
        return e.kind == .name and std.mem.eql(u8, e.kind.name, expected);
    }

    fn checkHwConstructor(self: *Checker, line: usize, ctor: []const u8, args: []const ast.ExprId) CheckError!?HwVarBinding {
        const maybe_kind: ?HwKind = if (std.mem.eql(u8, ctor, "Pin")) .pin else if (std.mem.eql(u8, ctor, "Uart")) .uart else if (std.mem.eql(u8, ctor, "I2c")) .i2c else if (std.mem.eql(u8, ctor, "Spi")) .spi else if (std.mem.eql(u8, ctor, "Pwm")) .pwm else if (std.mem.eql(u8, ctor, "Adc")) .adc else null;
        const kind = maybe_kind orelse return null;
        if (args.len != 1) return self.fail(line, "hardware constructor requires a single logical name string", "example: led = Pin(\"LED\")");
        const arg_e = self.module.expressions.items[args[0]];
        if (arg_e.kind != .string) return self.fail(line, "hardware logical name must be a compile-time string literal", "pass a string literal matching board.map.json");
        const logical = board_map.unquoteAstString(arg_e.kind.string);
        switch (kind) {
            .pin => {
                if (self.map.findPin(logical) == null) return self.fail(line, "logical Pin name not found in board.map.json", "add this pin under \"pins\" in your board.map.json");
                try self.res.used_pins.put(self.allocator, logical, {});
            },
            .uart => {
                if (self.map.findUart(logical) == null) return self.fail(line, "logical Uart name not found in board.map.json", "add this UART under \"uarts\" in your board.map.json");
                try self.res.used_uarts.put(self.allocator, logical, {});
            },
            .i2c => {
                if (self.map.findI2c(logical) == null) return self.fail(line, "logical I2c name not found in board.map.json", "add this bus under \"i2cs\" in your board.map.json");
                try self.res.used_i2cs.put(self.allocator, logical, {});
            },
            .spi => {
                if (self.map.findSpi(logical) == null) return self.fail(line, "logical Spi name not found in board.map.json", "add this bus under \"spis\" in your board.map.json");
                try self.res.used_spis.put(self.allocator, logical, {});
            },
            .pwm => {
                if (self.map.findPwm(logical) == null) return self.fail(line, "logical Pwm name not found in board.map.json", "add this channel under \"pwms\" in your board.map.json");
                try self.res.used_pwms.put(self.allocator, logical, {});
            },
            .adc => {
                if (self.map.findAdc(logical) == null) return self.fail(line, "logical Adc name not found in board.map.json", "add this channel under \"adcs\" in your board.map.json");
                try self.res.used_adcs.put(self.allocator, logical, {});
            },
        }
        return .{ .kind = kind, .logical_name = logical };
    }

    fn checkExpr(self: *Checker, expr_id: ast.ExprId) CheckError!void {
        const expr = self.module.expressions.items[expr_id];
        const line = expr.span.line;
        switch (expr.kind) {
            .integer, .float, .boolean, .none, .name, .string => {},
            .formatted_string => return self.fail(line, "f-string interpolation requires heap allocation and is forbidden in --embedded mode", "write fixed literals or bytes via Uart.write_str / Uart.write_byte"),
            .map, .set, .tuple => return self.fail(line, "dynamic dict/set/tuple collections are forbidden in --embedded mode", "use fixed-size array[T, N] buffers"),
            .array => return self.fail(line, "untyped dynamic list literals are forbidden in --embedded mode", "declare fixed-size arrays with an explicit annotation like `buf: array[u8, 16] = [...]`"),
            .lambda => return self.fail(line, "closures/lambdas are forbidden in --embedded mode", "use top-level functions"),
            .spawn, .wait => return self.fail(line, "OS threads/async tasks are forbidden in --embedded mode", "use deterministic polling or hardware interrupts"),
            .slice => return self.fail(line, "heap slicing is forbidden in --embedded mode", "index fixed arrays directly with `buf[i]`"),
            .unary => |u| try self.checkExpr(u.operand),
            .binary => |b| {
                if (b.op == .in_op or b.op == .coalesce or b.op == .power) {
                    return self.fail(line, "dynamic operator is not supported in --embedded mode", "use static arithmetic, bitwise, and comparison operators");
                }
                try self.checkExpr(b.left);
                try self.checkExpr(b.right);
            },
            .ternary => |c| {
                try self.checkExpr(c.cond);
                try self.checkExpr(c.then_expr);
                try self.checkExpr(c.else_expr);
            },
            .index => |ix| {
                try self.checkExpr(ix.object);
                try self.checkExpr(ix.index);
            },
            .member => |m| try self.checkExpr(m.object),
            .assignment => |a| {
                if (a.target) |tgt| {
                    const tgt_e = self.module.expressions.items[tgt];
                    if (tgt_e.kind != .index) {
                        return self.fail(line, "dynamic object attribute assignment is forbidden in --embedded mode", "assign to typed variables or fixed array indices `buf[i] = v`");
                    }
                    try self.checkExpr(tgt);
                    try self.checkExpr(a.value);
                    return;
                }
                if (a.annotation) |ann| {
                    if (types.parseFixedArrayType(ann)) |fa| {
                        const val_e = self.module.expressions.items[a.value];
                        if (val_e.kind == .array) {
                            const items = self.module.collection_items.items[val_e.kind.array.first .. val_e.kind.array.first + val_e.kind.array.count];
                            if (items.len > fa.len) return self.fail(line, "fixed array initializer exceeds declared capacity", "reduce initializer count or increase array[T, N] length");
                            for (items) |it| try self.checkExpr(it);
                            return;
                        }
                    } else if (types.parseSizedType(ann) == null) {
                        return self.fail(line, "variable uses dynamic/non-embedded type", "use u8, u16, u32, i32, i64, f32, f64, usize, bool, or array[T, N]");
                    }
                }
                const val_e = self.module.expressions.items[a.value];
                if (val_e.kind == .call) {
                    const callee_e = self.module.expressions.items[val_e.kind.call.callee];
                    if (callee_e.kind == .name) {
                        const cargs = self.module.call_args.items[val_e.kind.call.first_arg .. val_e.kind.call.first_arg + val_e.kind.call.arg_count];
                        if (try self.checkHwConstructor(line, callee_e.kind.name, cargs)) |binding| {
                            try self.res.hw_vars.put(self.allocator, a.name, binding);
                            return;
                        }
                    }
                }
                try self.checkExpr(a.value);
            },
            .call => |c| {
                const cargs = self.module.call_args.items[c.first_arg .. c.first_arg + c.arg_count];
                const callee_e = self.module.expressions.items[c.callee];
                if (callee_e.kind == .name) {
                    const nm = callee_e.kind.name;
                    if (std.mem.eql(u8, nm, "print") or std.mem.eql(u8, nm, "input") or std.mem.eql(u8, nm, "str") or std.mem.eql(u8, nm, "list") or std.mem.eql(u8, nm, "dict")) {
                        return self.fail(line, "desktop runtime builtin is forbidden in --embedded mode", "use Uart.write_str / Uart.write_byte or static primitives");
                    }
                    if (try self.checkHwConstructor(line, nm, cargs)) |_| return;
                    for (cargs) |arg| try self.checkExpr(arg);
                    return;
                }
                if (callee_e.kind == .member) {
                    const recv_e = self.module.expressions.items[callee_e.kind.member.object];
                    const method = callee_e.kind.member.name;
                    if (recv_e.kind == .name and std.mem.eql(u8, recv_e.kind.name, "Delay")) {
                        if (std.mem.eql(u8, method, "ms")) {
                            self.res.uses_delay_ms = true;
                        } else if (std.mem.eql(u8, method, "us")) {
                            self.res.uses_delay_us = true;
                        } else {
                            return self.fail(line, "unknown Delay method (expected Delay.ms or Delay.us)", "use Delay.ms(n) or Delay.us(n)");
                        }
                        for (cargs) |arg| try self.checkExpr(arg);
                        return;
                    }
                    if (recv_e.kind == .call) {
                        const rc = self.module.expressions.items[recv_e.kind.call.callee];
                        if (rc.kind == .name) {
                            const rargs = self.module.call_args.items[recv_e.kind.call.first_arg .. recv_e.kind.call.first_arg + recv_e.kind.call.arg_count];
                            _ = try self.checkHwConstructor(line, rc.kind.name, rargs);
                        }
                    }
                    for (cargs) |arg| try self.checkExpr(arg);
                    return;
                }
                return self.fail(line, "indirect/dynamic call is forbidden in --embedded mode", "call named functions or hardware methods directly");
            },
        }
    }
};
