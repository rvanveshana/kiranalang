//! Contiguous raw byte & typed numeric buffers (`u8`, `i32`, `i64`, `f32`, `f64`)
//! for zero-boxing binary I/O, DB wire protocols, FFI, and tensor math.

const std = @import("std");
const Value = @import("kirana_vm_value").Value;
const Error = @import("errors.zig").RuntimeError;
const heap = @import("heap.zig");
const storage = @import("object_storage.zig");
const state = @import("state_helpers.zig");

pub fn resolve(vm: anytype, handle: Value) Error!*heap.ManagedBuffer {
    if (handle.handleKind() != .buffer) return error.TypeGuardFailed;
    const slot = handle.handleIndex() orelse return error.InvalidInstruction;
    if (slot >= vm.buffer_count or !vm.collector.isManaged(@ptrCast(vm.buffers[slot]))) return error.InvalidInstruction;
    return vm.buffers[slot];
}

pub fn alloc(vm: anytype, dtype_name: []const u8, len_val: i64) Error!Value {
    if (len_val < 0) return error.InvalidIndex;
    const dtype = heap.BufferDType.parse(dtype_name) orelse return error.TypeGuardFailed;
    const slot = try storage.newBuffer(vm, dtype, @intCast(len_val));
    return Value.fromHandle(.buffer, slot) catch return error.InvalidInstruction;
}

pub fn fromString(vm: anytype, text: []const u8) Error!Value {
    const slot = try storage.newBuffer(vm, .u8, text.len);
    if (text.len != 0) @memcpy(vm.buffers[slot].data, text);
    return Value.fromHandle(.buffer, slot) catch return error.InvalidInstruction;
}

pub fn toString(vm: anytype, handle: Value) Error!Value {
    const buf = try resolve(vm, handle);
    if (buf.dtype != .u8) return error.TypeGuardFailed;
    if (!std.unicode.utf8ValidateSlice(buf.data)) return error.InvalidUtf8;
    return state.internString(vm, buf.data);
}

pub fn length(vm: anytype, handle: Value) Error!Value {
    const buf = try resolve(vm, handle);
    return Value.tryFromInt(@intCast(buf.len)) catch return error.IntegerOutOfRange;
}

pub fn dtypeName(vm: anytype, handle: Value) Error!Value {
    const buf = try resolve(vm, handle);
    return state.internString(vm, buf.dtype.name());
}

fn readElement(buf: *const heap.ManagedBuffer, idx: usize) Error!Value {
    const off = idx * buf.dtype.elemSize();
    return switch (buf.dtype) {
        .u8 => Value.fromInt(buf.data[off]),
        .i32 => Value.fromInt(std.mem.readInt(i32, buf.data[off..][0..4], .little)),
        .i64 => blk: {
            const raw = std.mem.readInt(i64, buf.data[off..][0..8], .little);
            break :blk Value.tryFromInt(raw) catch return error.IntegerOutOfRange;
        },
        .f32 => blk: {
            const bits = std.mem.readInt(u32, buf.data[off..][0..4], .little);
            break :blk Value.fromFloat(@as(f64, @as(f32, @bitCast(bits))));
        },
        .f64 => blk: {
            const bits = std.mem.readInt(u64, buf.data[off..][0..8], .little);
            break :blk Value.fromFloat(@as(f64, @bitCast(bits)));
        },
    };
}

fn writeElement(buf: *heap.ManagedBuffer, idx: usize, val: Value) Error!void {
    const off = idx * buf.dtype.elemSize();
    switch (buf.dtype) {
        .u8 => {
            if (!val.isInt()) return error.TypeGuardFailed;
            const n = val.asInt();
            if (n < 0 or n > 255) return error.IntegerOutOfRange;
            buf.data[off] = @intCast(n);
        },
        .i32 => {
            if (!val.isInt()) return error.TypeGuardFailed;
            const n = val.asInt();
            if (n < std.math.minInt(i32) or n > std.math.maxInt(i32)) return error.IntegerOutOfRange;
            std.mem.writeInt(i32, buf.data[off..][0..4], @intCast(n), .little);
        },
        .i64 => {
            if (!val.isInt()) return error.TypeGuardFailed;
            std.mem.writeInt(i64, buf.data[off..][0..8], val.asInt(), .little);
        },
        .f32 => {
            const f: f32 = if (val.isFloat()) @floatCast(val.asFloat()) else if (val.isInt()) @floatFromInt(val.asInt()) else return error.TypeGuardFailed;
            std.mem.writeInt(u32, buf.data[off..][0..4], @bitCast(f), .little);
        },
        .f64 => {
            const f: f64 = if (val.isFloat()) val.asFloat() else if (val.isInt()) @floatFromInt(val.asInt()) else return error.TypeGuardFailed;
            std.mem.writeInt(u64, buf.data[off..][0..8], @bitCast(f), .little);
        },
    }
}

pub fn get(vm: anytype, handle: Value, index_val: Value) Error!Value {
    const buf = try resolve(vm, handle);
    if (!index_val.isInt()) return error.TypeGuardFailed;
    const raw = index_val.asInt();
    if (raw < 0 or raw >= @as(i64, @intCast(buf.len))) return error.InvalidIndex;
    return readElement(buf, @intCast(raw));
}

pub fn set(vm: anytype, handle: Value, index_val: Value, val: Value) Error!Value {
    const buf = try resolve(vm, handle);
    if (!index_val.isInt()) return error.TypeGuardFailed;
    const raw = index_val.asInt();
    if (raw < 0 or raw >= @as(i64, @intCast(buf.len))) return error.InvalidIndex;
    try writeElement(buf, @intCast(raw), val);
    return Value.nil();
}

pub fn fill(vm: anytype, handle: Value, val: Value) Error!Value {
    const buf = try resolve(vm, handle);
    var i: usize = 0;
    while (i < buf.len) : (i += 1) try writeElement(buf, i, val);
    return Value.nil();
}

pub fn slice(vm: anytype, handle: Value, start_val: Value, end_val: Value) Error!Value {
    const buf = try resolve(vm, handle);
    if (!start_val.isInt() or !end_val.isInt()) return error.TypeGuardFailed;
    const len_i: i64 = @intCast(buf.len);
    const s = @max(@as(i64, 0), @min(start_val.asInt(), len_i));
    const e = @max(s, @min(end_val.asInt(), len_i));
    const out_len: usize = @intCast(e - s);
    const slot = try storage.newBuffer(vm, buf.dtype, out_len);
    if (out_len != 0) {
        const es = buf.dtype.elemSize();
        const byte_start: usize = @intCast(s);
        @memcpy(vm.buffers[slot].data, buf.data[byte_start * es .. (byte_start + out_len) * es]);
    }
    return Value.fromHandle(.buffer, slot) catch return error.InvalidInstruction;
}

pub fn concat(vm: anytype, left_handle: Value, right_handle: Value) Error!Value {
    const left = try resolve(vm, left_handle);
    const right = try resolve(vm, right_handle);
    if (left.dtype != right.dtype) return error.TypeGuardFailed;
    const total = std.math.add(usize, left.len, right.len) catch return error.OutOfMemory;
    const slot = try storage.newBuffer(vm, left.dtype, total);
    const dest = vm.buffers[slot].data;
    if (left.data.len != 0) @memcpy(dest[0..left.data.len], left.data);
    if (right.data.len != 0) @memcpy(dest[left.data.len .. left.data.len + right.data.len], right.data);
    return Value.fromHandle(.buffer, slot) catch return error.InvalidInstruction;
}

pub fn sum(vm: anytype, handle: Value) Error!Value {
    const buf = try resolve(vm, handle);
    switch (buf.dtype) {
        .f32 => {
            var acc: f64 = 0.0;
            var i: usize = 0;
            while (i < buf.len) : (i += 1) {
                const bits = std.mem.readInt(u32, buf.data[i * 4 ..][0..4], .little);
                acc += @as(f64, @as(f32, @bitCast(bits)));
            }
            return Value.fromFloat(acc);
        },
        .f64 => {
            var acc: f64 = 0.0;
            var i: usize = 0;
            while (i < buf.len) : (i += 1) {
                const bits = std.mem.readInt(u64, buf.data[i * 8 ..][0..8], .little);
                acc += @as(f64, @bitCast(bits));
            }
            return Value.fromFloat(acc);
        },
        else => {
            var acc: i64 = 0;
            var i: usize = 0;
            while (i < buf.len) : (i += 1) {
                const v = try readElement(buf, i);
                acc = std.math.add(i64, acc, v.asInt()) catch return error.IntegerOutOfRange;
            }
            return Value.tryFromInt(acc) catch return error.IntegerOutOfRange;
        },
    }
}

pub fn dot(vm: anytype, a_handle: Value, b_handle: Value) Error!Value {
    const a = try resolve(vm, a_handle);
    const b = try resolve(vm, b_handle);
    if (a.dtype != b.dtype or a.len != b.len) return error.TypeGuardFailed;
    var acc: f64 = 0.0;
    var i: usize = 0;
    switch (a.dtype) {
        .f32 => while (i < a.len) : (i += 1) {
            const va: f32 = @bitCast(std.mem.readInt(u32, a.data[i * 4 ..][0..4], .little));
            const vb: f32 = @bitCast(std.mem.readInt(u32, b.data[i * 4 ..][0..4], .little));
            acc += @as(f64, va) * @as(f64, vb);
        },
        .f64 => while (i < a.len) : (i += 1) {
            const va: f64 = @bitCast(std.mem.readInt(u64, a.data[i * 8 ..][0..8], .little));
            const vb: f64 = @bitCast(std.mem.readInt(u64, b.data[i * 8 ..][0..8], .little));
            acc += va * vb;
        },
        .i32 => while (i < a.len) : (i += 1) {
            const va: f64 = @floatFromInt(std.mem.readInt(i32, a.data[i * 4 ..][0..4], .little));
            const vb: f64 = @floatFromInt(std.mem.readInt(i32, b.data[i * 4 ..][0..4], .little));
            acc += va * vb;
        },
        .i64 => while (i < a.len) : (i += 1) {
            const va: f64 = @floatFromInt(std.mem.readInt(i64, a.data[i * 8 ..][0..8], .little));
            const vb: f64 = @floatFromInt(std.mem.readInt(i64, b.data[i * 8 ..][0..8], .little));
            acc += va * vb;
        },
        .u8 => while (i < a.len) : (i += 1) {
            acc += @as(f64, @floatFromInt(a.data[i])) * @as(f64, @floatFromInt(b.data[i]));
        },
    }
    return Value.fromFloat(acc);
}

/// Set a full 64-bit signed integer stored inside an `i64` buffer from decimal string
/// (enables 64-bit DB IDs / timestamps beyond 48-bit inline NaN-boxed ints).
pub fn setI64Str(vm: anytype, handle: Value, index_val: Value, decimal: []const u8) Error!Value {
    const buf = try resolve(vm, handle);
    if (buf.dtype != .i64) return error.TypeGuardFailed;
    if (!index_val.isInt()) return error.TypeGuardFailed;
    const raw = index_val.asInt();
    if (raw < 0 or raw >= @as(i64, @intCast(buf.len))) return error.InvalidIndex;
    const parsed = std.fmt.parseInt(i64, decimal, 10) catch return error.IntegerOutOfRange;
    const off: usize = @intCast(raw * 8);
    std.mem.writeInt(i64, buf.data[off..][0..8], parsed, .little);
    return Value.nil();
}

pub fn getI64Str(vm: anytype, handle: Value, index_val: Value) Error!Value {
    const buf = try resolve(vm, handle);
    if (buf.dtype != .i64) return error.TypeGuardFailed;
    if (!index_val.isInt()) return error.TypeGuardFailed;
    const raw = index_val.asInt();
    if (raw < 0 or raw >= @as(i64, @intCast(buf.len))) return error.InvalidIndex;
    const off: usize = @intCast(raw * 8);
    const val = std.mem.readInt(i64, buf.data[off..][0..8], .little);
    var out_buf: [32]u8 = undefined;
    const formatted = std.fmt.bufPrint(&out_buf, "{d}", .{val}) catch return error.OutOfMemory;
    return state.internString(vm, formatted);
}

pub fn free(vm: anytype, handle: Value) Error!Value {
    if (handle.isNil()) return Value.nil();
    const buf = try resolve(vm, handle);
    if (buf.data.len > 0) {
        vm.allocator.free(buf.data);
        buf.data = &.{};
        buf.len = 0;
    }
    return Value.nil();
}
