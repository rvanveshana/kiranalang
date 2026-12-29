const std = @import("std");
const collections = @import("kirana_vm_collections");
const object_storage = @import("object_storage.zig");
const state_helpers = @import("state_helpers.zig");
const string_runtime = @import("strings.zig");
const value_runtime = @import("value_runtime.zig");

fn clampSliceBound(raw: i64, len: usize) usize {
    const len_i: i64 = @intCast(len);
    var pos = if (raw < 0) len_i + raw else raw;
    if (pos < 0) pos = 0;
    if (pos > len_i) pos = len_i;
    return @intCast(pos);
}

pub fn slice(comptime Error: type, self: anytype) Error!void {
    if (self.stack_top < 3) return error.StackUnderflow;
    const finish = self.stack[self.stack_top - 1];
    const begin = self.stack[self.stack_top - 2];
    const handle = self.stack[self.stack_top - 3];
    self.stack_top -= 3;
    const begin_opt: ?i64 = if (begin.isNil()) null else try value_runtime.requireInteger(begin);
    const finish_opt: ?i64 = if (finish.isNil()) null else try value_runtime.requireInteger(finish);
    if (handle.handleKind() == .string) {
        const text = self.stringSlice(handle) orelse return error.InvalidIndex;
        const cp_len = string_runtime.length(text);
        const start = if (begin_opt) |b| clampSliceBound(b, cp_len) else 0;
        const end = if (finish_opt) |e| clampSliceBound(e, cp_len) else cp_len;
        if (start >= end) {
            try state_helpers.push(self, try state_helpers.internString(self, ""));
            return;
        }
        const start_byte = string_runtime.offset(text, start) orelse text.len;
        const end_byte = if (end == cp_len) text.len else (string_runtime.offset(text, end) orelse text.len);
        try state_helpers.push(self, try state_helpers.internString(self, text[start_byte..end_byte]));
    } else if (value_runtime.arraySlot(handle)) |slot| {
        if (slot >= self.array_count) return error.InvalidIndex;
        const len = self.arrays[slot].len;
        const start = if (begin_opt) |b| clampSliceBound(b, len) else 0;
        const end = if (finish_opt) |e| clampSliceBound(e, len) else len;
        const result = try object_storage.newArray(self);
        if (start < end) {
            for (self.arrays[slot].items[start..end]) |value| try collections.append(self.arrays[result], value);
        }
        try state_helpers.push(self, try value_runtime.makeHandle(.array, result));
    } else return error.InvalidIndex;
}
