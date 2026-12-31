const state_helpers = @import("state_helpers.zig");
const conversions = @import("conversions.zig");
const value_runtime = @import("value_runtime.zig");
const Value = @import("kirana_vm_value").Value;

pub fn duplicate(comptime Error: type, self: anytype) Error!void {
    if (self.stack_top == 0) return error.StackUnderflow;
    try state_helpers.push(self, self.stack[self.stack_top - 1]);
}

pub fn discard(comptime Error: type, self: anytype) Error!void {
    if (self.stack_top == 0) return error.StackUnderflow;
    self.stack_top -= 1;
}

fn valueTypeLabel(v: Value) []const u8 {
    if (v.isNil()) return "none";
    if (v.isBool()) return "bool";
    if (v.isInt()) return "int";
    if (v.isFloat()) return "float";
    return if (v.handleKind()) |k| switch (k) {
        .string => "str",
        .array => "list",
        .tuple => "tuple",
        .set => "set",
        .dictionary => "dict",
        .function, .closure => "function",
        .instance => "instance",
        else => @tagName(k),
    } else "value";
}

pub fn guardFloat(comptime Error: type, self: anytype) Error!void {
    if (self.stack_top == 0 or !self.stack[self.stack_top - 1].isFloat()) {
        if (self.stack_top > 0) self.setErrorDetailFmt("TypeError: expected 'float', got '{s}'", .{valueTypeLabel(self.stack[self.stack_top - 1])});
        return error.TypeGuardFailed;
    }
}

pub fn guardInteger(comptime Error: type, self: anytype) Error!void {
    if (self.stack_top == 0 or !self.stack[self.stack_top - 1].isInt()) {
        if (self.stack_top > 0) self.setErrorDetailFmt("TypeError: expected 'int', got '{s}'", .{valueTypeLabel(self.stack[self.stack_top - 1])});
        return error.TypeGuardFailed;
    }
}

pub fn guardBoolean(comptime Error: type, self: anytype) Error!void {
    if (self.stack_top == 0) return error.TypeGuardFailed;
    const value = self.stack[self.stack_top - 1];
    if (!value.isBool() and (!value.isInt() or (value.asInt() != 0 and value.asInt() != 1))) {
        self.setErrorDetailFmt("TypeError: expected 'bool', got '{s}'", .{valueTypeLabel(value)});
        return error.TypeGuardFailed;
    }
}

pub fn guardString(comptime Error: type, self: anytype) Error!void {
    if (self.stack_top == 0 or self.stack[self.stack_top - 1].handleKind() != .string) {
        if (self.stack_top > 0) self.setErrorDetailFmt("TypeError: expected 'str', got '{s}'", .{valueTypeLabel(self.stack[self.stack_top - 1])});
        return error.TypeGuardFailed;
    }
}

pub fn negate(comptime Error: type, self: anytype) Error!void {
    if (self.stack_top == 0) return error.StackUnderflow;
    const value = self.stack[self.stack_top - 1];
    self.stack[self.stack_top - 1] = if (value.isFloat()) Value.fromFloat(-value.asFloat()) else try value_runtime.integer(-(try value_runtime.requireInteger(value)));
}

pub fn logicalNot(comptime Error: type, self: anytype) Error!void {
    if (self.stack_top == 0) return error.StackUnderflow;
    self.stack[self.stack_top - 1] = Value.fromBool(!conversions.isTruthy(self, self.stack[self.stack_top - 1]));
}
