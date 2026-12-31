const state_helpers = @import("state_helpers.zig");
const bytecode = @import("kirana_bytecode");
const Value = @import("kirana_vm_value").Value;

fn pushTraceFrame(self: anytype, call_site_ip: usize, callee_name: []const u8, callee_entry: usize) void {
    if (self.trace_count == 0) {
        if (self.trace_count < self.trace.len) {
            self.trace[0] = .{ .function = "<module>", .instruction = call_site_ip };
            self.trace_count = 1;
        }
    } else {
        self.trace[self.trace_count - 1].instruction = call_site_ip;
    }
    if (self.trace_count < self.trace.len) {
        self.trace[self.trace_count] = .{ .function = callee_name, .instruction = callee_entry };
        self.trace_count += 1;
    }
}

pub fn call(self: anytype, chunk: anytype, operand: i64, ip: *usize) !void {
    if (operand < 0 or operand >= @as(i64, @intCast(chunk.functions.items.len))) return error.InvalidFunction;
    if (self.frame_top + 1 >= self.frames.len) return error.CallStackOverflow;
    const fn_idx: usize = @intCast(operand);
    const function = &chunk.functions.items[fn_idx];
    if (self.stack_top < function.arity) return error.StackUnderflow;
    const base = self.stack_top - function.arity;
    self.frame_top += 1;
    self.frames[self.frame_top] = .{ .return_ip = ip.*, .base = base, .function_index = fn_idx };
    try self.frames[self.frame_top].ensureLocals(self.allocator, function.arity);
    const locals = self.frames[self.frame_top].localsSlice();
    for (0..function.arity) |i| locals[i] = self.stack[base + i];
    pushTraceFrame(self, ip.*, function.name, function.entry);
    ip.* = function.entry - 1;
}

pub fn callValue(self: anytype, chunk: anytype, arity_operand: i64, ip: *usize) !void {
    if (arity_operand < 0) return error.InvalidFunction;
    const arity: usize = @intCast(arity_operand);
    if (self.stack_top < arity + 1) return error.StackUnderflow;
    const handle = self.stack[self.stack_top - arity - 1];
    const function_index: usize = if (handle.handleKind() == .closure) {
        const slot = handle.handleIndex().?;
        if (slot >= self.closure_count) return error.InvalidFunction;
        const closure = self.closures[slot];
        if (closure.function_index >= chunk.functions.items.len) return error.InvalidFunction;
        const function = &chunk.functions.items[closure.function_index];
        try validateArity(function, arity);
        if (arity > function.arity or self.frame_top + 1 >= self.frames.len) return error.InvalidFunction;
        const base = self.stack_top - arity;
        self.frame_top += 1;
        self.frames[self.frame_top] = .{ .return_ip = ip.*, .base = base - 1, .captures = closure.captures, .closure_handle = handle, .function_index = closure.function_index };
        try self.frames[self.frame_top].ensureLocals(self.allocator, function.arity);
        const locals = self.frames[self.frame_top].localsSlice();
        for (0..function.arity) |i| locals[i] = if (i < arity) self.stack[base + i] else try Value.tryFromInt(function.defaults[i].?);
        pushTraceFrame(self, ip.*, function.name, function.entry);
        ip.* = function.entry - 1;
        return;
    } else blk: {
        if (handle.handleKind() != .function) return error.InvalidFunction;
        break :blk handle.handleIndex().?;
    };
    if (function_index >= chunk.functions.items.len) return error.InvalidFunction;
    const function = &chunk.functions.items[function_index];
    try validateArity(function, arity);
    if (arity > function.arity or self.frame_top + 1 >= self.frames.len) return error.InvalidFunction;
    const base = self.stack_top - arity;
    self.frame_top += 1;
    self.frames[self.frame_top] = .{ .return_ip = ip.*, .base = base - 1, .function_index = function_index };
    try self.frames[self.frame_top].ensureLocals(self.allocator, function.arity);
    const locals = self.frames[self.frame_top].localsSlice();
    for (0..function.arity) |i| locals[i] = if (i < arity) self.stack[base + i] else try Value.tryFromInt(function.defaults[i].?);
    pushTraceFrame(self, ip.*, function.name, function.entry);
    ip.* = function.entry - 1;
}

pub fn callMethod(self: anytype, chunk: anytype, operand: i64, ip: *usize) !void {
    if (operand < 0 or operand >= @as(i64, @intCast(chunk.functions.items.len))) return error.InvalidFunction;
    if (self.frame_top + 1 >= self.frames.len) return error.CallStackOverflow;
    var function = &chunk.functions.items[@intCast(operand)];
    const supplied_arity = function.arity;
    if (self.stack_top < supplied_arity + 1) return error.StackUnderflow;
    const base = self.stack_top - supplied_arity - 1;
    const receiver = self.stack[base];
    if (receiver.handleKind() != .instance) return error.InvalidFunction;
    const instance_slot = receiver.handleIndex() orelse return error.InvalidFunction;
    if (instance_slot >= self.instance_count) return error.InvalidFunction;
    const class_index = self.instances[instance_slot].class_index;
    const resolved = bytecode.lookupMethod(chunk.classes.items, chunk.methods.items, class_index, function.method_name orelse return error.InvalidFunction) orelse return error.InvalidFunction;
    if (resolved >= chunk.functions.items.len) return error.InvalidFunction;
    const target_fn = &chunk.functions.items[resolved];
    if (supplied_arity > target_fn.arity) return error.InvalidFunction;
    if (supplied_arity < target_fn.arity) {
        for (supplied_arity..target_fn.arity) |mi| {
            if (!target_fn.has_default[mi]) return error.InvalidFunction;
        }
    }
    var declaring_class: ?usize = null;
    var method_visibility: u8 = 0;
    for (chunk.methods.items) |method| if (method.function_index == resolved) {
        declaring_class = method.class_index;
        method_visibility = method.visibility;
        break;
    };
    const caller = self.frames[self.frame_top].owner_class;
    if (method_visibility == 1 and !bytecode.canAccessProtected(chunk.classes.items, declaring_class orelse return error.InvalidFunction, caller)) return error.InvalidFunction;
    function = target_fn;
    self.frame_top += 1;
    self.frames[self.frame_top] = .{ .return_ip = ip.*, .base = base, .owner_class = declaring_class orelse return error.InvalidFunction, .function_index = resolved };
    try self.frames[self.frame_top].ensureLocals(self.allocator, function.arity + 1);
    const locals = self.frames[self.frame_top].localsSlice();
    locals[0] = receiver;
    for (0..supplied_arity) |index| locals[index + 1] = self.stack[base + index + 1];
    for (supplied_arity..function.arity) |index| locals[index + 1] = Value.missingArg();
    pushTraceFrame(self, ip.*, function.name, function.entry);
    ip.* = function.entry - 1;
}

pub fn callSuper(self: anytype, chunk: anytype, operand: i64, ip: *usize) !void {
    if (operand < 0 or operand >= @as(i64, @intCast(chunk.functions.items.len))) return error.InvalidFunction;
    if (self.frame_top + 1 >= self.frames.len) return error.CallStackOverflow;
    const requested = &chunk.functions.items[@intCast(operand)];
    const supplied_arity = requested.arity;
    if (self.stack_top < supplied_arity + 1) return error.StackUnderflow;
    const receiver = self.stack[self.stack_top - supplied_arity - 1];
    const instance_slot = receiver.handleIndex() orelse return error.InvalidFunction;
    if (receiver.handleKind() != .instance or instance_slot >= self.instance_count) return error.InvalidFunction;
    const owner = self.frames[self.frame_top].owner_class orelse return error.InvalidFunction;
    const base = chunk.classes.items[owner].base orelse return error.InvalidFunction;
    const resolved = bytecode.lookupMethod(chunk.classes.items, chunk.methods.items, base, requested.method_name orelse return error.InvalidFunction) orelse return error.InvalidFunction;
    const function = &chunk.functions.items[resolved];
    if (supplied_arity > function.arity) return error.InvalidFunction;
    if (supplied_arity < function.arity) {
        for (supplied_arity..function.arity) |mi| {
            if (!function.has_default[mi]) return error.InvalidFunction;
        }
    }
    const call_base = self.stack_top - supplied_arity - 1;
    self.frame_top += 1;
    self.frames[self.frame_top] = .{ .return_ip = ip.*, .base = call_base, .owner_class = base, .function_index = resolved };
    try self.frames[self.frame_top].ensureLocals(self.allocator, function.arity + 1);
    const locals = self.frames[self.frame_top].localsSlice();
    locals[0] = receiver;
    for (0..supplied_arity) |index| locals[index + 1] = self.stack[call_base + index + 1];
    for (supplied_arity..function.arity) |index| locals[index + 1] = Value.missingArg();
    pushTraceFrame(self, ip.*, function.name, function.entry);
    ip.* = function.entry - 1;
}

fn validateArity(function: *const bytecode.FunctionInfo, arity: usize) !void {
    if (arity > function.arity or function.arity > function.defaults.len) return error.InvalidFunction;
    for (arity..function.arity) |index| if (function.defaults[index] == null) return error.InvalidFunction;
}

const CallKind = enum { call, call_method, call_super, call_value };

pub fn invoke(self: anytype, kind: CallKind, chunk: *const bytecode.Chunk, operand: i64, ip: *usize) @import("errors.zig").RuntimeError!void {
    try state_helpers.ensureCallCapacity(self);
    switch (kind) {
        .call => call(self, chunk, operand, ip) catch |err| if (!state_helpers.handleFaultWithError(self, ip, err)) return err,
        .call_method => callMethod(self, chunk, operand, ip) catch |err| if (!state_helpers.handleFaultWithError(self, ip, err)) return err,
        .call_super => callSuper(self, chunk, operand, ip) catch |err| if (!state_helpers.handleFaultWithError(self, ip, err)) return err,
        .call_value => callValue(self, chunk, operand, ip) catch |err| if (!state_helpers.handleFaultWithError(self, ip, err)) return err,
    }
}
