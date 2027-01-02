//! FFI v2: Lossless 64-bit opaque pointer handle table, expanded C-ABI call signatures,
//! and thread-safe C-to-Kirana callback event trampoline for VM execution.

const std = @import("std");
const builtin = @import("builtin");
const is_freestanding = builtin.os.tag == .freestanding;
const Value = @import("kirana_vm_value").Value;
const Error = @import("errors.zig").RuntimeError;
const ffi = @import("ffi_runtime.zig");
const buffers = @import("buffer_runtime.zig");
const state = @import("state_helpers.zig");
const object_storage = @import("object_storage.zig");

const max_ptrs: usize = 4096;
var ptr_lock: if (is_freestanding) u8 else std.atomic.Value(u32) = if (is_freestanding) 0 else std.atomic.Value(u32).init(0);
var ptr_slots: [max_ptrs]?*anyopaque = @splat(null);
var ptr_used: [max_ptrs]bool = @splat(false);
var ptr_owner: [max_ptrs]usize = @splat(0);
var trampoline_slot: usize = 0;

const EventItem = struct { cb_id: i64, arg1: i64, arg2: i64 };
const max_events: usize = 4096;
var ev_lock: if (is_freestanding) u8 else std.atomic.Value(u32) = if (is_freestanding) 0 else std.atomic.Value(u32).init(0);
var ev_ring: [max_events]EventItem = undefined;
var ev_head: usize = 0;
var ev_tail: usize = 0;

fn lockPtrs() void {
    if (comptime is_freestanding) return;
    while (ptr_lock.cmpxchgWeak(0, 1, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
}
fn unlockPtrs() void {
    if (comptime is_freestanding) return;
    ptr_lock.store(0, .release);
}
fn lockEvents() void {
    if (comptime is_freestanding) return;
    while (ev_lock.cmpxchgWeak(0, 1, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
}
fn unlockEvents() void {
    if (comptime is_freestanding) return;
    ev_lock.store(0, .release);
}

fn storePtrOwned(owner: usize, raw: ?*anyopaque) Error!Value {
    const p = raw orelse return Value.fromInt(0);
    lockPtrs();
    defer unlockPtrs();
    for (&ptr_used, 0..) |*u, i| {
        if (!u.*) {
            u.* = true;
            ptr_slots[i] = p;
            ptr_owner[i] = owner;
            return Value.fromInt(@intCast(i + 1));
        }
    }
    return error.OutOfMemory;
}

fn storePtr(raw: ?*anyopaque) Error!Value {
    return storePtrOwned(0, raw);
}

pub fn closeOwned(vm: anytype) void {
    if (comptime is_freestanding) return;
    const owner = @intFromPtr(vm);
    if (owner == 0) return;
    lockPtrs();
    defer unlockPtrs();
    for (&ptr_used, 0..) |*u, i| {
        if (u.* and ptr_owner[i] == owner) {
            u.* = false;
            ptr_slots[i] = null;
            ptr_owner[i] = 0;
        }
    }
}

fn loadPtr(handle: Value) Error!?*anyopaque {
    if (handle.isNil()) return null;
    if (!handle.isInt()) return error.TypeGuardFailed;
    const raw = handle.asInt();
    if (raw == 0) return null;
    if (raw < 0 or raw > @as(i64, @intCast(max_ptrs))) return error.InvalidIndex;
    lockPtrs();
    defer unlockPtrs();
    const idx: usize = @intCast(raw - 1);
    if (!ptr_used[idx]) return error.InvalidIndex;
    return ptr_slots[idx];
}

pub fn ptrNull() Value {
    return Value.fromInt(0);
}

pub fn ptrIsNull(handle: Value) Error!Value {
    if (handle.isNil()) return Value.fromBool(true);
    if (!handle.isInt()) return error.TypeGuardFailed;
    return Value.fromBool(handle.asInt() == 0);
}

pub fn ptrRelease(handle: Value) Error!Value {
    if (!handle.isInt()) return error.TypeGuardFailed;
    const raw = handle.asInt();
    if (raw <= 0 or raw > @as(i64, @intCast(max_ptrs))) return Value.nil();
    lockPtrs();
    defer unlockPtrs();
    const idx: usize = @intCast(raw - 1);
    if (idx + 1 == trampoline_slot) return Value.nil();
    ptr_used[idx] = false;
    ptr_slots[idx] = null;
    ptr_owner[idx] = 0;
    return Value.nil();
}

pub fn bufPtr(vm: anytype, buf_handle: Value) Error!Value {
    const buf = try buffers.resolve(vm, buf_handle);
    if (buf.data.len == 0) return Value.fromInt(0);
    return storePtrOwned(vm.resourceOwnerId(), @ptrCast(buf.data.ptr));
}

fn cCallbackTrampoline(cb_id: i64, arg1: i64, arg2: i64) callconv(.c) void {
    lockEvents();
    defer unlockEvents();
    const next = (ev_tail + 1) % max_events;
    if (next != ev_head) {
        ev_ring[ev_tail] = .{ .cb_id = cb_id, .arg1 = arg1, .arg2 = arg2 };
        ev_tail = next;
    }
}

pub fn callbackTrampoline() Error!Value {
    if (is_freestanding) return Value.fromInt(0);
    lockPtrs();
    defer unlockPtrs();
    if (trampoline_slot != 0) return Value.fromInt(@intCast(trampoline_slot));
    for (&ptr_used, 0..) |*u, i| {
        if (!u.*) {
            u.* = true;
            ptr_slots[i] = @ptrCast(@constCast(&cCallbackTrampoline));
            ptr_owner[i] = 0;
            trampoline_slot = i + 1;
            return Value.fromInt(@intCast(trampoline_slot));
        }
    }
    return error.OutOfMemory;
}

pub fn pollEvent(vm: anytype) Error!Value {
    lockEvents();
    if (ev_head == ev_tail) {
        unlockEvents();
        return Value.nil();
    }
    const item = ev_ring[ev_head];
    ev_head = (ev_head + 1) % max_events;
    unlockEvents();
    const arr_slot = try object_storage.newArray(vm);
    const collections = @import("kirana_vm_collections");
    try collections.append(vm.arrays[arr_slot], Value.tryFromInt(item.cb_id) catch return error.IntegerOutOfRange);
    try collections.append(vm.arrays[arr_slot], Value.tryFromInt(item.arg1) catch return error.IntegerOutOfRange);
    try collections.append(vm.arrays[arr_slot], Value.tryFromInt(item.arg2) catch return error.IntegerOutOfRange);
    return Value.fromHandle(.array, arr_slot) catch error.InvalidInstruction;
}

fn dupeCString(vm: anytype, text: []const u8) Error![:0]u8 {
    if (std.mem.indexOfScalar(u8, text, 0) != null) return error.IoError;
    const z = vm.allocator.allocSentinel(u8, text.len, 0) catch return error.OutOfMemory;
    @memcpy(z[0..text.len], text);
    return z;
}

pub fn callCStr0(vm: anytype, h: Value, sym: []const u8) Error!Value {
    if (is_freestanding) return error.IoError;
    const lib = try ffi.resolveLib(vm, h);
    const f = try ffi.lookupSymbol(*const fn () callconv(.c) ?[*:0]const u8, lib, sym);
    const ptr = f() orelse return state.internString(vm, "");
    return state.internString(vm, std.mem.span(ptr));
}

pub fn callPtr0(vm: anytype, h: Value, sym: []const u8) Error!Value {
    if (is_freestanding) return error.IoError;
    const lib = try ffi.resolveLib(vm, h);
    const f = try ffi.lookupSymbol(*const fn () callconv(.c) ?*anyopaque, lib, sym);
    return storePtr(f());
}

pub fn callPtr1(vm: anytype, h: Value, sym: []const u8, p1: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    const lib = try ffi.resolveLib(vm, h);
    const f = try ffi.lookupSymbol(*const fn (?*anyopaque) callconv(.c) ?*anyopaque, lib, sym);
    return storePtr(f(try loadPtr(p1)));
}

pub fn callVoidPtr(vm: anytype, h: Value, sym: []const u8, p1: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    const lib = try ffi.resolveLib(vm, h);
    const f = try ffi.lookupSymbol(*const fn (?*anyopaque) callconv(.c) void, lib, sym);
    f(try loadPtr(p1));
    return Value.nil();
}

pub fn callPtrI64(vm: anytype, h: Value, sym: []const u8, p1: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    const lib = try ffi.resolveLib(vm, h);
    const f = try ffi.lookupSymbol(*const fn (?*anyopaque) callconv(.c) i64, lib, sym);
    return Value.tryFromInt(f(try loadPtr(p1))) catch error.IntegerOutOfRange;
}

pub fn callPtrI64I64(vm: anytype, h: Value, sym: []const u8, p1: Value, a: Value, b: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    if (!a.isInt() or !b.isInt()) return error.TypeGuardFailed;
    const lib = try ffi.resolveLib(vm, h);
    const f = try ffi.lookupSymbol(*const fn (?*anyopaque, i64, i64) callconv(.c) i64, lib, sym);
    return Value.tryFromInt(f(try loadPtr(p1), a.asInt(), b.asInt())) catch error.IntegerOutOfRange;
}

pub fn callPtrI64I64I64(vm: anytype, h: Value, sym: []const u8, p1: Value, a: Value, b: Value, c: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    if (!a.isInt() or !b.isInt() or !c.isInt()) return error.TypeGuardFailed;
    const lib = try ffi.resolveLib(vm, h);
    const f = try ffi.lookupSymbol(*const fn (?*anyopaque, i64, i64, i64) callconv(.c) i64, lib, sym);
    return Value.tryFromInt(f(try loadPtr(p1), a.asInt(), b.asInt(), c.asInt())) catch error.IntegerOutOfRange;
}

pub fn callPtrCStrI64(vm: anytype, h: Value, sym: []const u8, p1: Value, s: []const u8) Error!Value {
    if (is_freestanding) return error.IoError;
    const lib = try ffi.resolveLib(vm, h);
    const f = try ffi.lookupSymbol(*const fn (?*anyopaque, [*:0]const u8) callconv(.c) i64, lib, sym);
    const z = try dupeCString(vm, s);
    defer vm.allocator.free(z);
    return Value.tryFromInt(f(try loadPtr(p1), z.ptr)) catch error.IntegerOutOfRange;
}

pub fn callPtrCStrPtr(vm: anytype, h: Value, sym: []const u8, p1: Value, s: []const u8) Error!Value {
    if (is_freestanding) return error.IoError;
    const lib = try ffi.resolveLib(vm, h);
    const f = try ffi.lookupSymbol(*const fn (?*anyopaque, [*:0]const u8) callconv(.c) ?*anyopaque, lib, sym);
    const z = try dupeCString(vm, s);
    defer vm.allocator.free(z);
    return storePtr(f(try loadPtr(p1), z.ptr));
}

pub fn callPtrCStrI64I64(vm: anytype, h: Value, sym: []const u8, s: []const u8, a: Value, b: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    if (!a.isInt() or !b.isInt()) return error.TypeGuardFailed;
    const lib = try ffi.resolveLib(vm, h);
    const f = try ffi.lookupSymbol(*const fn ([*:0]const u8, i64, i64) callconv(.c) ?*anyopaque, lib, sym);
    const z = try dupeCString(vm, s);
    defer vm.allocator.free(z);
    return storePtr(f(z.ptr, a.asInt(), b.asInt()));
}

pub fn callPtrPtrI64(vm: anytype, h: Value, sym: []const u8, p1: Value, p2: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    const lib = try ffi.resolveLib(vm, h);
    const f = try ffi.lookupSymbol(*const fn (?*anyopaque, ?*anyopaque) callconv(.c) i64, lib, sym);
    return Value.tryFromInt(f(try loadPtr(p1), try loadPtr(p2))) catch error.IntegerOutOfRange;
}

pub fn callPtrCStrCStrI64(vm: anytype, h: Value, sym: []const u8, p1: Value, s1: []const u8, s2: []const u8) Error!Value {
    if (is_freestanding) return error.IoError;
    const lib = try ffi.resolveLib(vm, h);
    const f = try ffi.lookupSymbol(*const fn (?*anyopaque, [*:0]const u8, [*:0]const u8) callconv(.c) i64, lib, sym);
    const z1 = try dupeCString(vm, s1);
    defer vm.allocator.free(z1);
    const z2 = try dupeCString(vm, s2);
    defer vm.allocator.free(z2);
    return Value.tryFromInt(f(try loadPtr(p1), z1.ptr, z2.ptr)) catch error.IntegerOutOfRange;
}

pub fn callPtrI64CStrI64(vm: anytype, h: Value, sym: []const u8, p1: Value, a: Value, s: []const u8) Error!Value {
    if (is_freestanding) return error.IoError;
    if (!a.isInt()) return error.TypeGuardFailed;
    const lib = try ffi.resolveLib(vm, h);
    const f = try ffi.lookupSymbol(*const fn (?*anyopaque, i64, [*:0]const u8) callconv(.c) i64, lib, sym);
    const z = try dupeCString(vm, s);
    defer vm.allocator.free(z);
    return Value.tryFromInt(f(try loadPtr(p1), a.asInt(), z.ptr)) catch error.IntegerOutOfRange;
}

pub fn callPtrI64CStrRet(vm: anytype, h: Value, sym: []const u8, p1: Value, a: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    if (!a.isInt()) return error.TypeGuardFailed;
    const lib = try ffi.resolveLib(vm, h);
    const f = try ffi.lookupSymbol(*const fn (?*anyopaque, i64) callconv(.c) ?[*:0]const u8, lib, sym);
    const res = f(try loadPtr(p1), a.asInt()) orelse return state.internString(vm, "");
    return state.internString(vm, std.mem.span(res));
}

pub fn callPtrBufI64(vm: anytype, h: Value, sym: []const u8, p1: Value, buf_handle: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    const lib = try ffi.resolveLib(vm, h);
    const buf = try buffers.resolve(vm, buf_handle);
    const f = try ffi.lookupSymbol(*const fn (?*anyopaque, ?[*]u8, usize) callconv(.c) i64, lib, sym);
    const ptr: ?[*]u8 = if (buf.data.len == 0) null else buf.data.ptr;
    return Value.tryFromInt(f(try loadPtr(p1), ptr, buf.data.len)) catch error.IntegerOutOfRange;
}

pub fn callPtrCb(vm: anytype, h: Value, sym: []const u8, p1: Value, cb_ptr: Value, user_id: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    if (!user_id.isInt()) return error.TypeGuardFailed;
    const lib = try ffi.resolveLib(vm, h);
    const f = try ffi.lookupSymbol(*const fn (?*anyopaque, ?*const anyopaque, i64) callconv(.c) i64, lib, sym);
    return Value.tryFromInt(f(try loadPtr(p1), try loadPtr(cb_ptr), user_id.asInt())) catch error.IntegerOutOfRange;
}

pub fn callPtrBuf2I64(vm: anytype, h: Value, sym: []const u8, p1: Value, b1_h: Value, b2_h: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    const lib = try ffi.resolveLib(vm, h);
    const b1 = try buffers.resolve(vm, b1_h);
    const b2 = try buffers.resolve(vm, b2_h);
    const f = try ffi.lookupSymbol(*const fn (?*anyopaque, ?[*]u8, usize, ?[*]u8, usize) callconv(.c) i64, lib, sym);
    const p_in: ?[*]u8 = if (b1.data.len == 0) null else b1.data.ptr;
    const p_out: ?[*]u8 = if (b2.data.len == 0) null else b2.data.ptr;
    return Value.tryFromInt(f(try loadPtr(p1), p_in, b1.data.len, p_out, b2.data.len)) catch error.IntegerOutOfRange;
}

pub fn callPtrI64BufI64(vm: anytype, h: Value, sym: []const u8, p1: Value, a: Value, buf_h: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    if (!a.isInt()) return error.TypeGuardFailed;
    const lib = try ffi.resolveLib(vm, h);
    const buf = try buffers.resolve(vm, buf_h);
    const f = try ffi.lookupSymbol(*const fn (?*anyopaque, i64, ?[*]u8, usize) callconv(.c) i64, lib, sym);
    const ptr: ?[*]u8 = if (buf.data.len == 0) null else buf.data.ptr;
    return Value.tryFromInt(f(try loadPtr(p1), a.asInt(), ptr, buf.data.len)) catch error.IntegerOutOfRange;
}

pub fn callPtrI64F64I64(vm: anytype, h: Value, sym: []const u8, p1: Value, a: Value, fv: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    if (!a.isInt()) return error.TypeGuardFailed;
    const val: f64 = if (fv.isFloat()) fv.asFloat() else if (fv.isInt()) @floatFromInt(fv.asInt()) else return error.TypeGuardFailed;
    const lib = try ffi.resolveLib(vm, h);
    const f = try ffi.lookupSymbol(*const fn (?*anyopaque, i64, f64) callconv(.c) i64, lib, sym);
    return Value.tryFromInt(f(try loadPtr(p1), a.asInt(), val)) catch error.IntegerOutOfRange;
}

pub fn callPtrI64F64Ret(vm: anytype, h: Value, sym: []const u8, p1: Value, a: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    if (!a.isInt()) return error.TypeGuardFailed;
    const lib = try ffi.resolveLib(vm, h);
    const f = try ffi.lookupSymbol(*const fn (?*anyopaque, i64) callconv(.c) f64, lib, sym);
    return Value.fromFloat(f(try loadPtr(p1), a.asInt()));
}

pub fn callPtrCStrBufI64(vm: anytype, h: Value, sym: []const u8, p1: Value, s: []const u8, buf_h: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    const lib = try ffi.resolveLib(vm, h);
    const buf = try buffers.resolve(vm, buf_h);
    const f = try ffi.lookupSymbol(*const fn (?*anyopaque, [*:0]const u8, ?[*]u8, usize) callconv(.c) i64, lib, sym);
    const z = try dupeCString(vm, s);
    defer vm.allocator.free(z);
    const ptr: ?[*]u8 = if (buf.data.len == 0) null else buf.data.ptr;
    return Value.tryFromInt(f(try loadPtr(p1), z.ptr, ptr, buf.data.len)) catch error.IntegerOutOfRange;
}

pub fn callPtrCStrRet(vm: anytype, h: Value, sym: []const u8, p1: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    const lib = try ffi.resolveLib(vm, h);
    const f = try ffi.lookupSymbol(*const fn (?*anyopaque) callconv(.c) ?[*:0]const u8, lib, sym);
    const res = f(try loadPtr(p1)) orelse return state.internString(vm, "");
    return state.internString(vm, std.mem.span(res));
}

pub fn callPtrI64_1(vm: anytype, h: Value, sym: []const u8, p1: Value, a: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    if (!a.isInt()) return error.TypeGuardFailed;
    const lib = try ffi.resolveLib(vm, h);
    const f = try ffi.lookupSymbol(*const fn (?*anyopaque, i64) callconv(.c) i64, lib, sym);
    return Value.tryFromInt(f(try loadPtr(p1), a.asInt())) catch error.IntegerOutOfRange;
}

pub fn callPtrI64I64I64Buf(vm: anytype, h: Value, sym: []const u8, p1: Value, a: Value, b: Value, c: Value, buf_h: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    if (!a.isInt() or !b.isInt() or !c.isInt()) return error.TypeGuardFailed;
    const lib = try ffi.resolveLib(vm, h);
    const buf = try buffers.resolve(vm, buf_h);
    const f = try ffi.lookupSymbol(*const fn (?*anyopaque, i64, i64, i64, ?[*]u8, usize) callconv(.c) i64, lib, sym);
    const ptr: ?[*]u8 = if (buf.data.len == 0) null else buf.data.ptr;
    return Value.tryFromInt(f(try loadPtr(p1), a.asInt(), b.asInt(), c.asInt(), ptr, buf.data.len)) catch error.IntegerOutOfRange;
}

pub fn callPtrI64F64F64F64(vm: anytype, h: Value, sym: []const u8, p1: Value, a: Value, x: Value, y: Value, z: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    if (!a.isInt()) return error.TypeGuardFailed;
    const fx: f64 = if (x.isFloat()) x.asFloat() else if (x.isInt()) @floatFromInt(x.asInt()) else return error.TypeGuardFailed;
    const fy: f64 = if (y.isFloat()) y.asFloat() else if (y.isInt()) @floatFromInt(y.asInt()) else return error.TypeGuardFailed;
    const fz: f64 = if (z.isFloat()) z.asFloat() else if (z.isInt()) @floatFromInt(z.asInt()) else return error.TypeGuardFailed;
    const lib = try ffi.resolveLib(vm, h);
    const f = try ffi.lookupSymbol(*const fn (?*anyopaque, i64, f64, f64, f64) callconv(.c) i64, lib, sym);
    return Value.tryFromInt(f(try loadPtr(p1), a.asInt(), fx, fy, fz)) catch error.IntegerOutOfRange;
}
