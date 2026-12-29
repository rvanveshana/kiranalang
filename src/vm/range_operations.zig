const bytecode = @import("kirana_bytecode");
const object_storage = @import("object_storage.zig");
const string_runtime = @import("strings.zig");
const value_runtime = @import("value_runtime.zig");
const Value = @import("kirana_vm_value").Value;

pub fn condition(comptime Error: type, self: anytype) Error!void {
    if (self.stack_top < 3) return error.StackUnderflow;
    const step_value_raw = self.stack[self.stack_top - 1];
    const limit = self.stack[self.stack_top - 2];
    const current = self.stack[self.stack_top - 3];
    const step_value: i64 = if (step_value_raw.isInt()) step_value_raw.asInt() else try value_runtime.requireInteger(step_value_raw);
    if (step_value == 0) return error.DivisionByZero;
    const limit_value: i64 = if (limit.isInt()) limit.asInt() else try value_runtime.requireInteger(limit);
    const current_value: i64 = if (current.isInt()) current.asInt() else try value_runtime.requireInteger(current);
    self.stack[self.stack_top - 3] = Value.fromBool(if (step_value < 0) current_value > limit_value else current_value < limit_value);
    self.stack_top -= 2;
}

pub fn step(comptime Error: type, self: anytype, operand: i64) Error!void {
    if (operand < 0) return error.InvalidInstruction;
    const encoded_slots: u64 = @intCast(operand);
    const current_slot: usize = @intCast(encoded_slots >> 32);
    const step_slot: usize = @intCast(encoded_slots & 0xffffffff);
    const locals = self.frames[self.frame_top].localsSlice();
    if (current_slot >= locals.len or step_slot >= locals.len) return error.InvalidLocal;
    const current_value = locals[current_slot];
    const step_value = locals[step_slot];
    const current = if (current_value.isInt()) current_value.asInt() else try value_runtime.requireInteger(current_value);
    const increment = if (step_value.isInt()) step_value.asInt() else try value_runtime.requireInteger(step_value);
    locals[current_slot] = try value_runtime.integer(current +| increment);
}

inline fn writeTarget(comptime Error: type, self: anytype, locals: []Value, slot: usize, val: Value) Error!void {
    const dst = &locals[slot];
    if (dst.handleKind() == .cell) {
        self.cells[dst.handleIndex().?].value = val;
        try object_storage.writeBarrierValue(self, dst.*, val);
    } else {
        dst.* = val;
    }
}

pub fn rangeStep(comptime Error: type, self: anytype, info: bytecode.RangeLoopInfo, ensure_target: bool) Error!bool {
    if (ensure_target) try self.frames[self.frame_top].ensureLocals(self.allocator, @as(usize, info.target_slot) + 1);
    const locals = self.frames[self.frame_top].localsSlice();
    if (info.current_slot >= locals.len or info.limit_slot >= locals.len or info.step_slot >= locals.len or info.target_slot >= locals.len) return error.InvalidLocal;
    const cur_v = locals[info.current_slot];
    const lim_v = locals[info.limit_slot];
    const step_v = locals[info.step_slot];
    const cur = if (cur_v.isInt()) cur_v.asInt() else try value_runtime.requireInteger(cur_v);
    const lim = if (lim_v.isInt()) lim_v.asInt() else try value_runtime.requireInteger(lim_v);
    const inc = if (step_v.isInt()) step_v.asInt() else try value_runtime.requireInteger(step_v);
    if (inc == 0) return error.DivisionByZero;
    const more = if (inc < 0) cur > lim else cur < lim;
    if (!more) return false;
    try writeTarget(Error, self, locals, info.target_slot, Value.fromInt(cur));
    locals[info.current_slot] = try value_runtime.integer(cur +| inc);
    return true;
}

pub fn iterStep(comptime Error: type, self: anytype, info: bytecode.IterLoopInfo, ensure_target: bool) Error!bool {
    if (ensure_target) try self.frames[self.frame_top].ensureLocals(self.allocator, @as(usize, info.target_slot) + 1);
    const locals = self.frames[self.frame_top].localsSlice();
    if (info.collection_slot >= locals.len or info.index_slot >= locals.len or info.target_slot >= locals.len) return error.InvalidLocal;
    const col = locals[info.collection_slot];
    const idx_raw = locals[info.index_slot];
    const idx_i = if (idx_raw.isInt()) idx_raw.asInt() else try value_runtime.requireInteger(idx_raw);
    if (idx_i < 0) return error.InvalidIndex;
    const idx: usize = @intCast(idx_i);

    if (info.mode != .auto) {
        const dict_slot = value_runtime.dictSlot(col) orelse return error.InvalidInstruction;
        if (dict_slot >= self.dict_count) return error.InvalidInstruction;
        const d = self.dicts[dict_slot];
        var pos = idx;
        while (pos < d.occupied.len and !d.occupied[pos]) : (pos += 1) {}
        if (pos >= d.occupied.len) return false;
        const val = if (info.mode == .dict_values) d.values[pos] else d.keys[pos];
        try writeTarget(Error, self, locals, info.target_slot, val);
        locals[info.index_slot] = try value_runtime.integer(@intCast(pos + 1));
        return true;
    }

    if (value_runtime.arraySlot(col)) |slot| {
        if (slot >= self.array_count) return error.InvalidInstruction;
        const arr = self.arrays[slot];
        if (idx >= arr.len) return false;
        try writeTarget(Error, self, locals, info.target_slot, arr.items[idx]);
        locals[info.index_slot] = try value_runtime.integer(@intCast(idx + 1));
        return true;
    }
    if (value_runtime.dictSlot(col)) |dict_slot| {
        if (dict_slot >= self.dict_count) return error.InvalidInstruction;
        const d = self.dicts[dict_slot];
        var pos = idx;
        while (pos < d.occupied.len and !d.occupied[pos]) : (pos += 1) {}
        if (pos >= d.occupied.len) return false;
        try writeTarget(Error, self, locals, info.target_slot, d.keys[pos]);
        locals[info.index_slot] = try value_runtime.integer(@intCast(pos + 1));
        return true;
    }
    if (col.handleKind() == .string) {
        const slot = col.handleIndex().?;
        if (slot >= self.strings.items.len) return error.InvalidInstruction;
        const bytes = self.strings.items[slot].bytes;
        if (idx >= bytes.len) return false;
        const cp = string_runtime.codepoint(bytes, idx) orelse return false;
        try writeTarget(Error, self, locals, info.target_slot, try value_runtime.integer(cp.value));
        locals[info.index_slot] = try value_runtime.integer(@intCast(idx + cp.width));
        return true;
    }
    if (col.isInt()) {
        const limit = col.asInt();
        if (limit < 0) return error.InvalidInstruction;
        if (idx_i >= limit) return false;
        try writeTarget(Error, self, locals, info.target_slot, idx_raw);
        locals[info.index_slot] = try value_runtime.integer(idx_i + 1);
        return true;
    }
    return error.InvalidInstruction;
}

pub fn addLocalIntSlow(comptime Error: type, self: anytype, operand: i64, ip: *usize) Error!void {
    if (operand < 0) return error.InvalidLocal;
    const slot: usize = @intCast(operand >> 8);
    const delta: i8 = @bitCast(@as(u8, @truncate(@as(u64, @intCast(operand)))));
    try @import("frame_access.zig").loadLocal(Error, self, @intCast(slot));
    try @import("state_helpers.zig").push(self, Value.fromInt(delta));
    try @import("arithmetic_operations.zig").binary(Error, self, .add, ip);
    try @import("frame_access.zig").storeLocal(Error, self, @intCast(slot));
    self.stack_top -= 1;
}

pub fn compareBranchSlow(comptime Error: type, self: anytype, op: bytecode.OpCode, target_opnd: i64, ip: *usize, code_len: usize) Error!void {
    const cmp_op: bytecode.OpCode = switch (op) {
        .jump_if_lt, .jump_if_not_lt => .less,
        .jump_if_le, .jump_if_not_le => .less_equal,
        .jump_if_gt, .jump_if_not_gt => .greater,
        .jump_if_ge, .jump_if_not_ge => .greater_equal,
        else => return error.InvalidInstruction,
    };
    const jump_on_true = switch (op) {
        .jump_if_lt, .jump_if_le, .jump_if_gt, .jump_if_ge => true,
        else => false,
    };
    try @import("arithmetic_operations.zig").compare(Error, self, cmp_op, ip);
    if (self.stack_top == 0) return error.StackUnderflow;
    const cond = self.stack[self.stack_top - 1].truthy();
    self.stack_top -= 1;
    if (cond == jump_on_true) {
        try @import("control_flow.zig").jump(Error, target_opnd, ip, code_len);
    }
}

pub fn tailCallSlow(comptime Error: type, self: anytype, chunk: *const bytecode.Chunk, operand: i64, ip: *usize) Error!void {
    if (operand < 0 or operand >= @as(i64, @intCast(chunk.functions.items.len))) return error.InvalidFunction;
    const fn_idx: usize = @intCast(operand);
    const function = &chunk.functions.items[fn_idx];
    if (self.stack_top < function.arity or function.entry == 0) return error.StackUnderflow;
    if (self.frame_top == 0 or (self.handlers.items.len > 0 and self.handlers.items[self.handlers.items.len - 1].frame_top >= self.frame_top)) return @import("call_runtime.zig").invoke(self, .call, chunk, operand, ip);
    const arg_base = self.stack_top - function.arity;
    const frame = &self.frames[self.frame_top];
    try frame.ensureLocals(self.allocator, function.arity);
    const locals = frame.localsSlice();
    for (0..function.arity) |i| locals[i] = self.stack[arg_base + i];
    frame.local_count = function.arity;
    frame.captures = &.{};
    frame.owner_class = null;
    frame.function_index = fn_idx;
    self.stack_top = frame.base;
    if (self.trace_count > 0) self.trace[self.trace_count - 1] = .{ .function = function.name, .instruction = function.entry };
    ip.* = function.entry - 1;
}
