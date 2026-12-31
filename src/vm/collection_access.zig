const std = @import("std");
const collections = @import("kirana_vm_collections");
const Value = @import("kirana_vm_value").Value;
const object_storage = @import("object_storage.zig");
const string_runtime = @import("strings.zig");
const state_helpers = @import("state_helpers.zig");
const value_runtime = @import("value_runtime.zig");

pub fn getProperty(comptime Error: type, self: anytype, operand: i64) Error!void {
    if (self.stack_top == 0 or operand < 0) return error.StackUnderflow;
    const handle = self.stack[self.stack_top - 1];
    const slot = value_runtime.instanceSlot(handle) orelse return error.InvalidFunction;
    if (slot >= self.instance_count) return error.InvalidFunction;
    self.stack[self.stack_top - 1] = collections.get(&self.instances[slot].fields, try value_runtime.integer(operand)) orelse return error.MissingKey;
}

pub fn setProperty(comptime Error: type, self: anytype, operand: i64) Error!void {
    if (self.stack_top < 2 or operand < 0) return error.StackUnderflow;
    const handle = self.stack[self.stack_top - 2];
    const value = self.stack[self.stack_top - 1];
    const slot = value_runtime.instanceSlot(handle) orelse return error.InvalidFunction;
    if (slot >= self.instance_count) return error.InvalidFunction;
    try collections.put(&self.instances[slot].fields, try value_runtime.integer(operand), value);
    try object_storage.writeBarrierValue(self, handle, value);
    self.stack_top -= 2;
}

pub fn index(comptime Error: type, self: anytype) Error!void {
    if (self.stack_top < 2) return error.StackUnderflow;
    const key = self.stack[self.stack_top - 1];
    const handle = self.stack[self.stack_top - 2];
    self.stack_top -= 2;
    if (handle.handleKind() == .string) {
        const slot = handle.handleIndex().?;
        const raw_pos = try value_runtime.requireInteger(key);
        if (slot >= self.strings.items.len) {
            self.setErrorDetailFmt("IndexError: string index {d} out of range", .{raw_pos});
            return error.InvalidIndex;
        }
        const text = self.strings.items[slot].bytes;
        const pos: i64 = if (raw_pos < 0) @as(i64, @intCast(string_runtime.length(text))) + raw_pos else raw_pos;
        if (pos < 0) {
            self.setErrorDetailFmt("IndexError: string index {d} out of range", .{raw_pos});
            return error.InvalidIndex;
        }
        const codepoint = string_runtime.at(text, @intCast(pos)) orelse {
            self.setErrorDetailFmt("IndexError: string index {d} out of range", .{raw_pos});
            return error.InvalidIndex;
        };
        try state_helpers.push(self, try value_runtime.integer(codepoint));
    } else if (handle.handleKind() == .dictionary) {
        const slot = handle.handleIndex().?;
        if (slot >= self.dict_count) return error.InvalidInstruction;
        const value = collections.get(self.dicts[slot], key) orelse if (key.handleKind() == .string) blk: {
            const requested = self.stringSlice(key) orelse return error.InvalidInstruction;
            var found: ?Value = null;
            for (self.dicts[slot].occupied, 0..) |occupied, dict_index| if (occupied) {
                const candidate = self.dicts[slot].keys[dict_index];
                if (candidate.handleKind() == .string and std.mem.eql(u8, self.stringSlice(candidate) orelse return error.InvalidInstruction, requested)) {
                    found = self.dicts[slot].values[dict_index];
                    break;
                }
            };
            break :blk found;
        } else null;
        const result = value orelse {
            if (self.stringSlice(key)) |ks| {
                self.setErrorDetailFmt("KeyError: key '{s}' not found in dict", .{ks});
            } else if (key.isInt()) {
                self.setErrorDetailFmt("KeyError: key {d} not found in dict", .{key.asInt()});
            }
            return error.MissingKey;
        };
        try state_helpers.push(self, result);
    } else if (value_runtime.arraySlot(handle)) |slot| {
        if (slot >= self.array_count) return error.InvalidInstruction;
        const raw_pos = try value_runtime.requireInteger(key);
        const len: i64 = @intCast(self.arrays[slot].len);
        const pos = if (raw_pos < 0) len + raw_pos else raw_pos;
        if (pos < 0 or pos >= len) {
            self.setErrorDetailFmt("IndexError: {s} index {d} out of range (length {d})", .{ if (handle.handleKind() == .tuple) "tuple" else "list", raw_pos, len });
            return error.InvalidIndex;
        }
        try state_helpers.push(self, self.arrays[slot].items[@intCast(pos)]);
    } else return error.InvalidInstruction;
}

pub fn dictGetOrContains(comptime Error: type, self: anytype, chunk: anytype, is_contains: bool, ip: *usize) Error!void {
    if (self.stack_top < 2) return error.StackUnderflow;
    const key = self.stack[self.stack_top - 1];
    const handle = self.stack[self.stack_top - 2];
    if (!is_contains and handle.handleKind() == .instance) {
        const inst_slot = handle.handleIndex() orelse return error.InvalidInstruction;
        if (inst_slot < self.instance_count) {
            if (@import("kirana_bytecode").lookupMethod(chunk.classes.items, chunk.methods.items, self.instances[inst_slot].class_index, "get")) |m_fn| {
                const fn_info = chunk.functions.items[m_fn];
                if (fn_info.kwargs_index != null and fn_info.fixed_count == 1) {
                    const empty_kw = try object_storage.newDict(self);
                    try state_helpers.push(self, Value.fromHandle(.dictionary, empty_kw) catch return error.InvalidInstruction);
                }
                try @import("call_runtime.zig").invoke(self, .call_method, chunk, @intCast(m_fn), ip);
                return;
            }
        }
    }
    const slot = value_runtime.dictSlot(handle) orelse return error.InvalidInstruction;
    if (slot >= self.dict_count) return error.InvalidInstruction;
    const result = collections.get(self.dicts[slot], key);
    self.stack[self.stack_top - 2] = if (is_contains) Value.fromBool(result != null) else result orelse Value.nil();
    self.stack_top -= 1;
}
