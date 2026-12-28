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
