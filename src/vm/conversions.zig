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

pub inline fn isTruthy(vm: anytype, val: Value) bool {
    if (!val.isHandle()) return val.truthy();
    const kind = val.handleKind() orelse return true;
    const slot = val.handleIndex() orelse return false;
    return switch (kind) {
        .string => slot < vm.strings.items.len and vm.strings.items[slot].bytes.len != 0,
        .array, .tuple, .set => slot < vm.array_count and vm.arrays[slot].len != 0,
        .dictionary => slot < vm.dict_count and vm.dicts[slot].len != 0,
        else => true,
    };
}

pub fn toBool(vm: anytype, val: Value) Value {
    return Value.fromBool(isTruthy(vm, val));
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
        .instance => {
            if (slot < vm.instance_count) {
                if (vm.active_chunk) |chunk| {
                    const cls_idx = vm.instances[slot].class_index;
                    if (cls_idx < chunk.classes.items.len) {
                        if (depth < 4) {
                            if (@import("kirana_bytecode").lookupMethod(chunk.classes.items, chunk.methods.items, cls_idx, "__str__")) |fn_idx| {
                                if (fn_idx < chunk.functions.items.len and chunk.functions.items[fn_idx].arity == 0) {
                                    var decl_cls = cls_idx;
                                    for (chunk.methods.items) |m| if (m.function_index == fn_idx) {
                                        decl_cls = m.class_index;
                                        break;
                                    };
                                    const str_val = try @import("execution.zig").invokeMethodZeroArg(vm, chunk, fn_idx, decl_cls, val);
                                    try formatValueInto(vm, out, str_val, depth + 1);
                                    return;
                                }
                            }
                        }
                        const raw_cls = chunk.classes.items[cls_idx].name;
                        const clean_cls = if (std.mem.startsWith(u8, raw_cls, "@m")) (if (std.mem.indexOfScalar(u8, raw_cls, ':')) |c| raw_cls[c + 1 ..] else raw_cls) else raw_cls;
                        out.append(vm.allocator, '<') catch return error.OutOfMemory;
                        out.appendSlice(vm.allocator, clean_cls) catch return error.OutOfMemory;
                        out.appendSlice(vm.allocator, " instance>") catch return error.OutOfMemory;
                        return;
                    }
                }
            }
            out.appendSlice(vm.allocator, "<instance>") catch return error.OutOfMemory;
        },
        .exception => {
            if (slot < vm.exception_count) {
                out.appendSlice(vm.allocator, vm.exceptions[slot].name) catch return error.OutOfMemory;
                return;
            }
            out.appendSlice(vm.allocator, "<exception>") catch return error.OutOfMemory;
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

pub fn printTop(vm: anytype, comptime is_freestanding: bool) Error!void {
    if (vm.stack_top == 0) return error.StackUnderflow;
    const value = vm.stack[vm.stack_top - 1];
    vm.stack_top -= 1;
    var tmp: [64]u8 = undefined;
    var owned_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer owned_buf.deinit(vm.allocator);
    const slice: []const u8 = if (value.handleKind() == .string) blk_s: {
        const slot = value.handleIndex().?;
        if (slot >= vm.strings.items.len) return error.InvalidInstruction;
        break :blk_s vm.strings.items[slot].bytes;
    } else if (value.isInt())
        std.fmt.bufPrint(&tmp, "{d}", .{value.asInt()}) catch ""
    else if (value.isBool())
        (if (value.asBool()) "true" else "false")
    else if (value.isFloat())
        std.fmt.bufPrint(&tmp, "{d}", .{value.asFloat()}) catch ""
    else if (value.isNil())
        "none"
    else blk_f: {
        try formatValueInto(vm, &owned_buf, value, 0);
        break :blk_f owned_buf.items;
    };
    if (vm.output_buffer != null or vm.output_hook != null) {
        if (vm.output_hook) |hook| {
            hook(slice);
            hook("\n");
        }
        if (vm.output_buffer) |buf| {
            buf.appendSlice(vm.allocator, slice) catch return error.OutOfMemory;
            buf.append(vm.allocator, '\n') catch return error.OutOfMemory;
        }
    } else if (!is_freestanding) {
        if (vm.host_io) |io| {
            var stdout_file = std.Io.File.stdout();
            var out_buf: [512]u8 = undefined;
            var w = stdout_file.writer(io, &out_buf);
            w.interface.writeAll(slice) catch {};
            w.interface.writeByte('\n') catch {};
            w.interface.flush() catch {};
        } else {
            std.debug.print("{s}\n", .{slice});
        }
    }
    vm.pub_printed = true;
}

fn fillSequence(vm: anytype, val: Value, slot: usize, unique: bool) Error!void {
    if (val.isNil()) return;
    if (vm.stringSlice(val)) |s| {
        var i: usize = 0;
        while (i < s.len) {
            const seq = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
            const next = @min(i + seq, s.len);
            const ch_val = try state.internString(vm, s[i..next]);
            if (unique) try collections.appendUnique(vm.arrays[slot], ch_val) else try collections.append(vm.arrays[slot], ch_val);
            i = next;
        }
        return;
    }
    const kind = val.handleKind() orelse return error.TypeGuardFailed;
    const src_slot = val.handleIndex() orelse return error.InvalidInstruction;
    switch (kind) {
        .array, .tuple, .set => {
            if (src_slot >= vm.array_count) return error.InvalidInstruction;
            const src = vm.arrays[src_slot];
            if (!unique) {
                if (src.len > 0) {
                    try vm.arrays[slot].ensureUnusedCapacity(src.len);
                    @memcpy(vm.arrays[slot].items[0..src.len], src.items[0..src.len]);
                    vm.arrays[slot].len = src.len;
                }
            } else {
                for (src.items[0..src.len]) |item| try collections.appendUnique(vm.arrays[slot], item);
            }
        },
        .dictionary => {
            if (src_slot >= vm.dict_count) return error.InvalidInstruction;
            const dict = vm.dicts[src_slot];
            if (!unique and dict.len > 0) try vm.arrays[slot].ensureUnusedCapacity(dict.len);
            for (dict.occupied, 0..) |occ, i| {
                if (!occ) continue;
                if (unique) try collections.appendUnique(vm.arrays[slot], dict.keys[i]) else {
                    vm.arrays[slot].items[vm.arrays[slot].len] = dict.keys[i];
                    vm.arrays[slot].len += 1;
                }
            }
        },
        else => return error.TypeGuardFailed,
    }
}

pub fn toList(vm: anytype, val: Value) Error!Value {
    const slot = try storage.newArray(vm);
    try fillSequence(vm, val, slot, false);
    vm.collector.recordBytes(vm.arrays[slot].len * @sizeOf(Value));
    return Value.fromHandle(.array, slot) catch return error.InvalidInstruction;
}

pub fn toTuple(vm: anytype, val: Value) Error!Value {
    const slot = try storage.newArray(vm);
    try fillSequence(vm, val, slot, false);
    vm.collector.recordBytes(vm.arrays[slot].len * @sizeOf(Value));
    return Value.fromHandle(.tuple, slot) catch return error.InvalidInstruction;
}

pub fn toSet(vm: anytype, val: Value) Error!Value {
    const slot = try storage.newArray(vm);
    try fillSequence(vm, val, slot, true);
    vm.collector.recordBytes(vm.arrays[slot].len * @sizeOf(Value));
    return Value.fromHandle(.set, slot) catch return error.InvalidInstruction;
}

pub fn rangeList(vm: anytype, start_val: Value, stop_val: Value, step_val: Value) Error!Value {
    if (!start_val.isInt() or !stop_val.isInt() or !step_val.isInt()) return error.TypeGuardFailed;
    const start = start_val.asInt();
    const stop = stop_val.asInt();
    const step = step_val.asInt();
    if (step == 0) return error.DivisionByZero;
    const count: usize = if (step > 0) blk: {
        if (start >= stop) break :blk 0;
        const diff: u64 = @intCast(stop - start);
        const ustep: u64 = @intCast(step);
        const total = (diff - 1) / ustep + 1;
        if (total > max_range_items) return error.OutOfMemory;
        break :blk @intCast(total);
    } else blk: {
        if (start <= stop) break :blk 0;
        const diff: u64 = @intCast(start - stop);
        const ustep: u64 = @intCast(-step);
        const total = (diff - 1) / ustep + 1;
        if (total > max_range_items) return error.OutOfMemory;
        break :blk @intCast(total);
    };
    const slot = try storage.newArray(vm);
    if (count > 0) {
        try vm.arrays[slot].ensureUnusedCapacity(count);
        const dst = vm.arrays[slot].items[0..count];
        var cur = start;
        for (dst) |*item| {
            item.* = Value.fromInt(cur);
            cur += step;
        }
        vm.arrays[slot].len = count;
    }
    vm.collector.recordBytes(count * @sizeOf(Value));
    return Value.fromHandle(.array, slot) catch return error.InvalidInstruction;
}
