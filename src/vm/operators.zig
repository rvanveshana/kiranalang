const std = @import("std");
const bytecode = @import("kirana_bytecode");
const Value = @import("kirana_vm_value").Value;
const values = @import("value_runtime.zig");
const state = @import("state_helpers.zig");
const errors = @import("errors.zig");

pub fn binary(self: anytype, op: bytecode.OpCode) errors.RuntimeError!void {
    if (self.stack_top < 2) return error.StackUnderflow;
    const rhs = self.stack[self.stack_top - 1];
    const lhs = self.stack[self.stack_top - 2];
    if (op == .add and lhs.handleKind() == .string and rhs.handleKind() == .string) {
        const left_slot = lhs.handleIndex().?;
        const right_slot = rhs.handleIndex().?;
        if (left_slot >= self.strings.items.len or right_slot >= self.strings.items.len) return error.InvalidInstruction;
        const left = self.strings.items[left_slot].bytes;
        const right = self.strings.items[right_slot].bytes;
        const combined = try self.allocator.alloc(u8, left.len + right.len);
        defer self.allocator.free(combined);
        @memcpy(combined[0..left.len], left);
        @memcpy(combined[left.len..], right);
        self.stack[self.stack_top - 2] = try state.internString(self, combined);
        self.stack_top -= 1;
        return;
    }
    if ((lhs.isFloat() or lhs.isInt()) and (rhs.isFloat() or rhs.isInt()) and (lhs.isFloat() or rhs.isFloat())) {
        const left = if (lhs.isFloat()) lhs.asFloat() else @as(f64, @floatFromInt(lhs.asInt()));
        const right = if (rhs.isFloat()) rhs.asFloat() else @as(f64, @floatFromInt(rhs.asInt()));
        if (op == .divide and right == 0.0) return error.DivisionByZero;
        self.stack[self.stack_top - 2] = Value.fromFloat(switch (op) {
            .add => left + right,
            .subtract => left - right,
            .multiply => left * right,
            .divide => left / right,
            else => return error.InvalidInstruction,
        });
        self.stack_top -= 1;
        return;
    }
    const left = try values.requireInteger(lhs);
    const right = try values.requireInteger(rhs);
    const operation: @import("kirana_vm_value").integer_arithmetic.Operation = switch (op) {
        .add => .add,
        .subtract => .subtract,
        .multiply => .multiply,
        .divide => .divide,
        else => return error.InvalidInstruction,
    };
    const result = try @import("kirana_vm_value").integer_arithmetic.evaluate(operation, left, right);
    self.stack[self.stack_top - 2] = try values.integer(result);
    self.stack_top -= 1;
}

fn valuesEqual(self: anytype, lhs: Value, rhs: Value, depth: usize) bool {
    if (Value.eql(lhs, rhs)) return true;
    if (depth > 16) return false;
    if ((lhs.isFloat() or lhs.isInt()) and (rhs.isFloat() or rhs.isInt()) and (lhs.isFloat() or rhs.isFloat())) {
        const l = if (lhs.isFloat()) lhs.asFloat() else @as(f64, @floatFromInt(lhs.asInt()));
        const r = if (rhs.isFloat()) rhs.asFloat() else @as(f64, @floatFromInt(rhs.asInt()));
        return l == r;
    }
    const lk = lhs.handleKind() orelse return false;
    const rk = rhs.handleKind() orelse return false;
    if (lk != rk) return false;
    const li = lhs.handleIndex() orelse return false;
    const ri = rhs.handleIndex() orelse return false;
    return switch (lk) {
        .string => li < self.strings.items.len and ri < self.strings.items.len and std.mem.eql(u8, self.strings.items[li].bytes, self.strings.items[ri].bytes),
        .array, .tuple => blk: {
            if (li >= self.array_count or ri >= self.array_count) break :blk false;
            const a = self.arrays[li].items[0..self.arrays[li].len];
            const b = self.arrays[ri].items[0..self.arrays[ri].len];
            if (a.len != b.len) break :blk false;
            for (a, b) |av, bv| if (!valuesEqual(self, av, bv, depth + 1)) break :blk false;
            break :blk true;
        },
        else => false,
    };
}

pub fn compare(self: anytype, op: bytecode.OpCode) errors.RuntimeError!void {
    if (self.stack_top < 2) return error.StackUnderflow;
    const rhs = self.stack[self.stack_top - 1];
    const lhs = self.stack[self.stack_top - 2];
    if (op == .equal or op == .not_equal) {
        const same = valuesEqual(self, lhs, rhs, 0);
        self.stack[self.stack_top - 2] = Value.fromBool(if (op == .equal) same else !same);
        self.stack_top -= 1;
        return;
    }
    if ((lhs.isFloat() or lhs.isInt()) and (rhs.isFloat() or rhs.isInt()) and (lhs.isFloat() or rhs.isFloat())) {
        const left = if (lhs.isFloat()) lhs.asFloat() else @as(f64, @floatFromInt(lhs.asInt()));
        const right = if (rhs.isFloat()) rhs.asFloat() else @as(f64, @floatFromInt(rhs.asInt()));
        self.stack[self.stack_top - 2] = switch (op) {
            .equal => Value.fromBool(left == right),
            .not_equal => Value.fromBool(left != right),
            .less => Value.fromBool(left < right),
            .less_equal => Value.fromBool(left <= right),
            .greater => Value.fromBool(left > right),
            .greater_equal => Value.fromBool(left >= right),
            .logic_and => Value.fromBool(lhs.truthy() and rhs.truthy()),
            .logic_or => Value.fromBool(lhs.truthy() or rhs.truthy()),
            else => return error.InvalidInstruction,
        };
        self.stack_top -= 1;
        return;
    }
    self.stack[self.stack_top - 2] = switch (op) {
        .equal => Value.fromBool(Value.eql(lhs, rhs)),
        .not_equal => Value.fromBool(!Value.eql(lhs, rhs)),
        .less => Value.fromBool((try values.requireInteger(lhs)) < (try values.requireInteger(rhs))),
        .less_equal => Value.fromBool((try values.requireInteger(lhs)) <= (try values.requireInteger(rhs))),
        .greater => Value.fromBool((try values.requireInteger(lhs)) > (try values.requireInteger(rhs))),
        .greater_equal => Value.fromBool((try values.requireInteger(lhs)) >= (try values.requireInteger(rhs))),
        .logic_and => Value.fromBool(lhs.truthy() and rhs.truthy()),
        .logic_or => Value.fromBool(lhs.truthy() or rhs.truthy()),
        else => return error.InvalidInstruction,
    };
    self.stack_top -= 1;
}
