const std = @import("std");
const bytecode = @import("kirana_bytecode");
const config = @import("kirana_config");
const collections = @import("kirana_vm_collections");
const conversions = @import("conversions.zig");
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
        if (left.len + right.len > config.max_string_bytes) return error.StringTooLong;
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

pub fn valuesEqual(self: anytype, lhs: Value, rhs: Value, depth: usize) bool {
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
        .set => blk: {
            if (li >= self.array_count or ri >= self.array_count) break :blk false;
            const a = self.arrays[li].items[0..self.arrays[li].len];
            const b = self.arrays[ri].items[0..self.arrays[ri].len];
            if (a.len != b.len) break :blk false;
            for (a) |av| {
                var found = false;
                for (b) |bv| if (valuesEqual(self, av, bv, depth + 1)) {
                    found = true;
                    break;
                };
                if (!found) break :blk false;
            }
            break :blk true;
        },
        .dictionary => blk: {
            if (li >= self.dict_count or ri >= self.dict_count) break :blk false;
            const da = self.dicts[li];
            const db = self.dicts[ri];
            if (da.len != db.len) break :blk false;
            for (da.occupied, 0..) |occ, idx| if (occ) {
                const bv = collections.get(db, da.keys[idx]) orelse break :blk false;
                if (!valuesEqual(self, da.values[idx], bv, depth + 1)) break :blk false;
            };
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
    if (op == .logic_and or op == .logic_or) {
        const lt = conversions.isTruthy(self, lhs);
        const rt = conversions.isTruthy(self, rhs);
        self.stack[self.stack_top - 2] = Value.fromBool(if (op == .logic_and) (lt and rt) else (lt or rt));
        self.stack_top -= 1;
        return;
    }
    if ((lhs.isFloat() or lhs.isInt()) and (rhs.isFloat() or rhs.isInt()) and (lhs.isFloat() or rhs.isFloat())) {
        const left = if (lhs.isFloat()) lhs.asFloat() else @as(f64, @floatFromInt(lhs.asInt()));
        const right = if (rhs.isFloat()) rhs.asFloat() else @as(f64, @floatFromInt(rhs.asInt()));
        self.stack[self.stack_top - 2] = switch (op) {
            .less => Value.fromBool(left < right),
            .less_equal => Value.fromBool(left <= right),
            .greater => Value.fromBool(left > right),
            .greater_equal => Value.fromBool(left >= right),
            else => return error.InvalidInstruction,
        };
        self.stack_top -= 1;
        return;
    }
    self.stack[self.stack_top - 2] = switch (op) {
        .less => Value.fromBool((try values.requireInteger(lhs)) < (try values.requireInteger(rhs))),
        .less_equal => Value.fromBool((try values.requireInteger(lhs)) <= (try values.requireInteger(rhs))),
        .greater => Value.fromBool((try values.requireInteger(lhs)) > (try values.requireInteger(rhs))),
        .greater_equal => Value.fromBool((try values.requireInteger(lhs)) >= (try values.requireInteger(rhs))),
        else => return error.InvalidInstruction,
    };
    self.stack_top -= 1;
}
