//! Built-in data type conversions (`int`, `float`, `str`, `bool`, `list`, `tuple`, `set`)
//! and first-class `range(...)` list materialization.

const std = @import("std");
const Value = @import("kirana_vm_value").Value;
const Error = @import("errors.zig").RuntimeError;
const collections = @import("kirana_vm_collections");
const state = @import("state_helpers.zig");
const storage = @import("object_storage.zig");

const max_range_items: usize = 1_000_000;

pub fn toInt(vm: anytype, val: Value) Error!Value {
    if (val.isInt()) return val;
    if (val.isBool()) return Value.fromInt(if (val.asBool()) 1 else 0);
    if (val.isFloat()) {
        const f = val.asFloat();
        if (!std.math.isFinite(f)) return error.IntegerOutOfRange;
        if (f < @as(f64, @floatFromInt(Value.min_int)) or f > @as(f64, @floatFromInt(Value.max_int))) return error.IntegerOutOfRange;
        return Value.tryFromInt(@intFromFloat(f)) catch return error.IntegerOutOfRange;
    }
    if (vm.stringSlice(val)) |s| {
        const trimmed = std.mem.trim(u8, s, " \t\r\n");
        if (trimmed.len == 0) return error.TypeGuardFailed;
        const parsed = std.fmt.parseInt(i64, trimmed, 10) catch return error.TypeGuardFailed;
        return Value.tryFromInt(parsed) catch return error.IntegerOutOfRange;
    }
    return error.TypeGuardFailed;
}

pub fn toFloat(vm: anytype, val: Value) Error!Value {
    if (val.isFloat()) return val;
    if (val.isInt()) return Value.fromFloat(@floatFromInt(val.asInt()));
    if (val.isBool()) return Value.fromFloat(if (val.asBool()) 1.0 else 0.0);
    if (vm.stringSlice(val)) |s| {
        const trimmed = std.mem.trim(u8, s, " \t\r\n");
        if (trimmed.len == 0) return error.TypeGuardFailed;
        const parsed = std.fmt.parseFloat(f64, trimmed) catch return error.TypeGuardFailed;
        return Value.fromFloat(parsed);
    }
    return error.TypeGuardFailed;
}

pub fn toBool(vm: anytype, val: Value) Value {
    if (vm.stringSlice(val)) |s| return Value.fromBool(s.len != 0);
    if (val.handleKind()) |kind| {
        const slot = val.handleIndex() orelse return Value.fromBool(false);
        return switch (kind) {
            .array, .tuple, .set => Value.fromBool(slot < vm.array_count and vm.arrays[slot].len != 0),
            .dictionary => Value.fromBool(slot < vm.dict_count and vm.dicts[slot].len != 0),
            else => Value.fromBool(true),
        };
    }
    return Value.fromBool(val.truthy());
}

pub fn formatValueInto(vm: anytype, out: *std.ArrayListUnmanaged(u8), val: Value, depth: usize) Error!void {
    if (depth > 32) {
        out.appendSlice(vm.allocator, "...") catch return error.OutOfMemory;
        return;
    }
    if (val.isNil()) {
        out.appendSlice(vm.allocator, "none") catch return error.OutOfMemory;
        return;
    }
    if (val.isBool()) {
        out.appendSlice(vm.allocator, if (val.asBool()) "true" else "false") catch return error.OutOfMemory;
        return;
    }
    if (val.isInt()) {
        var buf: [64]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, "{d}", .{val.asInt()}) catch return error.OutOfMemory;
        out.appendSlice(vm.allocator, text) catch return error.OutOfMemory;
        return;
    }
    if (val.isFloat()) {
        var buf: [64]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, "{d}", .{val.asFloat()}) catch return error.OutOfMemory;
        out.appendSlice(vm.allocator, text) catch return error.OutOfMemory;
        return;
    }
    if (vm.stringSlice(val)) |s| {
        out.appendSlice(vm.allocator, s) catch return error.OutOfMemory;
        return;
    }
    const kind = val.handleKind() orelse {
        out.appendSlice(vm.allocator, "<value>") catch return error.OutOfMemory;
        return;
    };
    const slot = val.handleIndex() orelse return error.InvalidInstruction;
    switch (kind) {
        .array, .tuple, .set => {
            if (slot >= vm.array_count) return error.InvalidInstruction;
            const arr = vm.arrays[slot];
            const open: u8 = if (kind == .array) '[' else if (kind == .tuple) '(' else '{';
            const close: u8 = if (kind == .array) ']' else if (kind == .tuple) ')' else '}';
            out.append(vm.allocator, open) catch return error.OutOfMemory;
            for (arr.items[0..arr.len], 0..) |item, i| {
                if (i > 0) out.appendSlice(vm.allocator, ", ") catch return error.OutOfMemory;
                try formatValueInto(vm, out, item, depth + 1);
            }
            out.append(vm.allocator, close) catch return error.OutOfMemory;
        },
        .dictionary => {
            if (slot >= vm.dict_count) return error.InvalidInstruction;
            const dict = vm.dicts[slot];
            out.append(vm.allocator, '{') catch return error.OutOfMemory;
            var first = true;
            for (dict.occupied, 0..) |occ, i| {
                if (!occ) continue;
                if (!first) out.appendSlice(vm.allocator, ", ") catch return error.OutOfMemory;
                first = false;
                try formatValueInto(vm, out, dict.keys[i], depth + 1);
                out.appendSlice(vm.allocator, ": ") catch return error.OutOfMemory;
                try formatValueInto(vm, out, dict.values[i], depth + 1);
            }
            out.append(vm.allocator, '}') catch return error.OutOfMemory;
        },
        else => {
            out.append(vm.allocator, '<') catch return error.OutOfMemory;
            out.appendSlice(vm.allocator, @tagName(kind)) catch return error.OutOfMemory;
            out.append(vm.allocator, '>') catch return error.OutOfMemory;
        },
    }
}

pub fn toStr(vm: anytype, val: Value) Error!Value {
    if (val.handleKind() == .string) return val;
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(vm.allocator);
    try formatValueInto(vm, &out, val, 0);
    return state.internString(vm, out.items);
}

fn collectIterable(vm: anytype, val: Value, out: *std.ArrayListUnmanaged(Value)) Error!void {
    if (val.isNil()) return;
    if (vm.stringSlice(val)) |s| {
        var i: usize = 0;
        while (i < s.len) {
            const seq = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
            const next = @min(i + seq, s.len);
            const ch_val = try state.internString(vm, s[i..next]);
            out.append(vm.allocator, ch_val) catch return error.OutOfMemory;
            i = next;
        }
        return;
    }
    const kind = val.handleKind() orelse return error.TypeGuardFailed;
    const slot = val.handleIndex() orelse return error.InvalidInstruction;
    switch (kind) {
        .array, .tuple, .set => {
            if (slot >= vm.array_count) return error.InvalidInstruction;
            const arr = vm.arrays[slot];
            out.appendSlice(vm.allocator, arr.items[0..arr.len]) catch return error.OutOfMemory;
        },
        .dictionary => {
            if (slot >= vm.dict_count) return error.InvalidInstruction;
            const dict = vm.dicts[slot];
            for (dict.occupied, 0..) |occ, i| {
                if (occ) out.append(vm.allocator, dict.keys[i]) catch return error.OutOfMemory;
            }
        },
        else => return error.TypeGuardFailed,
    }
}

pub fn toList(vm: anytype, val: Value) Error!Value {
    var items: std.ArrayListUnmanaged(Value) = .empty;
    defer items.deinit(vm.allocator);
    try collectIterable(vm, val, &items);
    const slot = try storage.newArray(vm);
    for (items.items) |item| try collections.append(vm.arrays[slot], item);
    vm.collector.recordBytes(items.items.len * @sizeOf(Value));
    return Value.fromHandle(.array, slot) catch return error.InvalidInstruction;
}

pub fn toTuple(vm: anytype, val: Value) Error!Value {
    var items: std.ArrayListUnmanaged(Value) = .empty;
    defer items.deinit(vm.allocator);
    try collectIterable(vm, val, &items);
    const slot = try storage.newArray(vm);
    for (items.items) |item| try collections.append(vm.arrays[slot], item);
    vm.collector.recordBytes(items.items.len * @sizeOf(Value));
    return Value.fromHandle(.tuple, slot) catch return error.InvalidInstruction;
}

pub fn toSet(vm: anytype, val: Value) Error!Value {
    var items: std.ArrayListUnmanaged(Value) = .empty;
    defer items.deinit(vm.allocator);
    try collectIterable(vm, val, &items);
    const slot = try storage.newArray(vm);
    for (items.items) |item| try collections.appendUnique(vm.arrays[slot], item);
    vm.collector.recordBytes(vm.arrays[slot].len * @sizeOf(Value));
    return Value.fromHandle(.set, slot) catch return error.InvalidInstruction;
}

pub fn rangeList(vm: anytype, start_val: Value, stop_val: Value, step_val: Value) Error!Value {
    if (!start_val.isInt() or !stop_val.isInt() or !step_val.isInt()) return error.TypeGuardFailed;
    const start = start_val.asInt();
    const stop = stop_val.asInt();
    const step = step_val.asInt();
    if (step == 0) return error.DivisionByZero;
    const slot = try storage.newArray(vm);
    var cur = start;
    var count: usize = 0;
    while (if (step > 0) cur < stop else cur > stop) {
        if (count >= max_range_items) return error.OutOfMemory;
        try collections.append(vm.arrays[slot], Value.tryFromInt(cur) catch return error.IntegerOutOfRange);
        cur += step;
        count += 1;
    }
    vm.collector.recordBytes(count * @sizeOf(Value));
    return Value.fromHandle(.array, slot) catch return error.InvalidInstruction;
}
