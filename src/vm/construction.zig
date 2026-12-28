const collections = @import("kirana_vm_collections");
const object_storage = @import("object_storage.zig");
const state_helpers = @import("state_helpers.zig");
const value_runtime = @import("value_runtime.zig");
const Value = @import("kirana_vm_value").Value;

pub fn instance(comptime Error: type, self: anytype, operand: i64, class_count: usize) Error!void {
    if (operand < 0 or operand >= @as(i64, @intCast(class_count))) return error.InvalidFunction;
    const slot = try object_storage.newInstance(self, @intCast(operand));
    try state_helpers.push(self, try value_runtime.makeHandle(.instance, slot));
}

pub fn collection(comptime Error: type, self: anytype, operand: i64, is_tuple: bool, is_set: bool) Error!void {
    if (operand < 0 or self.stack_top < @as(usize, @intCast(operand))) return error.InvalidInstruction;
    const count: usize = @intCast(operand);
    const slot = try object_storage.newArray(self);
    if (!is_set and count > 0) try self.arrays[slot].ensureUnusedCapacity(count);
    for (0..count) |index| {
        const value = self.stack[self.stack_top - count + index];
        if (is_set) try collections.appendUnique(self.arrays[slot], value) else try collections.append(self.arrays[slot], value);
    }
    self.stack_top -= count;
    const kind: Value.ObjectKind = if (is_tuple) .tuple else if (is_set) .set else .array;
    try state_helpers.push(self, try value_runtime.makeHandle(kind, slot));
}

pub fn exception(comptime Error: type, self: anytype) Error!void {
    if (self.stack_top == 0) return error.StackUnderflow;
    const name = self.stringSlice(self.stack[self.stack_top - 1]) orelse return error.TypeGuardFailed;
    const slot = object_storage.newException(self, name) catch return error.OutOfMemory;
    self.stack_top -= 1;
    try state_helpers.push(self, Value.fromHandle(.exception, slot) catch return error.InvalidInstruction);
}

pub fn closure(comptime Error: type, self: anytype, operand: i64, functions: anytype) Error!void {
    if (operand < 0 or operand >= @as(i64, @intCast(functions.len))) return error.InvalidFunction;
    const function_index: usize = @intCast(operand);
    const count = functions[function_index].capture_count;
    if (self.stack_top < count) return error.StackUnderflow;
    const slot = try object_storage.newClosure(self, function_index, count);
    for (0..count) |capture| {
        const value = self.stack[self.stack_top - count + capture];
        self.closures[slot].captures[capture] = if (value.handleKind() == .cell) value else try value_runtime.makeHandle(.cell, try object_storage.newCell(self, value));
    }
    self.stack_top -= count;
    try state_helpers.push(self, try value_runtime.makeHandle(.closure, slot));
}

pub fn dictionary(comptime Error: type, self: anytype, operand: i64) Error!void {
    if (operand < 0) return error.InvalidInstruction;
    const count: usize = @intCast(operand);
    if (count > self.stack_top / 2) return error.InvalidInstruction;
    const slot = self.dict_count;
    _ = try object_storage.newDict(self);
    for (0..count) |index| {
        try collections.put(self.dicts[slot], self.stack[self.stack_top - count * 2 + index * 2], self.stack[self.stack_top - count * 2 + index * 2 + 1]);
    }
    self.stack_top -= count * 2;
    try state_helpers.push(self, try value_runtime.makeHandle(.dictionary, slot));
}
