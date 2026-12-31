//! Thread-safe shared memory primitives for inter-thread communication:
//! - SharedInt: lock-free atomic 64-bit integer (get/set/add/cas)
//! - SharedDict: lock-guarded concurrent key-value map (put/get/has/del/len)
//! Both are reference-counted and safely transferable across async tasks and channels.

const std = @import("std");
const builtin = @import("builtin");
const is_freestanding = builtin.os.tag == .freestanding;
const Value = @import("kirana_vm_value").Value;
const Error = @import("errors.zig").RuntimeError;
const state = @import("state_helpers.zig");

fn backingAllocator(vm: anytype) std.mem.Allocator {
    return if (is_freestanding) vm.allocator else std.heap.smp_allocator;
}

pub const SharedInt = struct {
    refs: std.atomic.Value(usize) = .init(1),
    value: if (is_freestanding) i64 else std.atomic.Value(i64),

    pub fn create(vm: anytype, initial: i64) Error!*SharedInt {
        const alloc = backingAllocator(vm);
        const self = alloc.create(SharedInt) catch return error.OutOfMemory;
        self.* = .{ .value = if (is_freestanding) initial else .init(initial) };
        return self;
    }

    pub fn load(self: *const SharedInt) i64 {
        return if (is_freestanding) self.value else self.value.load(.acquire);
    }

    pub fn store(self: *SharedInt, v: i64) void {
        if (is_freestanding) self.value = v else self.value.store(v, .release);
    }

    pub fn fetchAdd(self: *SharedInt, delta: i64) i64 {
        if (is_freestanding) {
            const prev = self.value;
            self.value = prev +% delta;
            return prev;
        }
        return self.value.fetchAdd(delta, .acq_rel);
    }

    pub fn cas(self: *SharedInt, expected: i64, new_val: i64) bool {
        if (is_freestanding) {
            if (self.value != expected) return false;
            self.value = new_val;
            return true;
        }
        return self.value.cmpxchgStrong(expected, new_val, .acq_rel, .acquire) == null;
    }

    pub fn retain(self: *SharedInt) void {
        _ = self.refs.fetchAdd(1, .acq_rel);
    }

    pub fn release(self: *SharedInt, alloc: std.mem.Allocator) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        alloc.destroy(self);
    }
};

const StoredVal = union(enum) {
    none,
    bool_v: bool,
    int_v: i64,
    float_v: f64,
    str_v: []u8,

    fn deinit(self: StoredVal, alloc: std.mem.Allocator) void {
        if (self == .str_v) alloc.free(self.str_v);
    }
};

pub const SharedDict = struct {
    refs: std.atomic.Value(usize) = .init(1),
    locked: std.atomic.Value(bool) = .init(false),
    alloc: std.mem.Allocator,
    map: std.StringHashMapUnmanaged(StoredVal) = .empty,

    pub fn create(vm: anytype) Error!*SharedDict {
        const alloc = backingAllocator(vm);
        const self = alloc.create(SharedDict) catch return error.OutOfMemory;
        self.* = .{ .alloc = alloc };
        return self;
    }

    pub fn retain(self: *SharedDict) void {
        _ = self.refs.fetchAdd(1, .acq_rel);
    }

    pub fn release(self: *SharedDict) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        var it = self.map.iterator();
        while (it.next()) |entry| {
            self.alloc.free(entry.key_ptr.*);
            entry.value_ptr.deinit(self.alloc);
        }
        self.map.deinit(self.alloc);
        self.alloc.destroy(self);
    }

    fn lock(self: *SharedDict) void {
        if (comptime @import("builtin").os.tag == .freestanding) return;
        var spins: u32 = 0;
        while (self.locked.cmpxchgWeak(false, true, .acquire, .monotonic) != null) {
            spins += 1;
            if (spins < 64) std.atomic.spinLoopHint() else std.Thread.yield() catch std.atomic.spinLoopHint();
        }
    }

    fn unlock(self: *SharedDict) void {
        self.locked.store(false, .release);
    }
};

pub fn resolveInt(vm: anytype, handle: Value) Error!*SharedInt {
    if (handle.handleKind() != .shared_int) return error.TypeGuardFailed;
    const slot = handle.handleIndex() orelse return error.InvalidInstruction;
    if (slot >= vm.shared_ints.items.len) return error.InvalidInstruction;
    return vm.shared_ints.items[slot];
}

pub fn attachInt(vm: anytype, shared: *SharedInt) Error!Value {
    if (vm.shared_ints.items.len >= 4096) return error.TaskLimit;
    const slot = vm.shared_ints.items.len;
    vm.shared_ints.append(vm.allocator, shared) catch return error.OutOfMemory;
    shared.retain();
    return Value.fromHandle(.shared_int, slot) catch return error.TaskLimit;
}

pub fn resolveDict(vm: anytype, handle: Value) Error!*SharedDict {
    if (handle.handleKind() != .shared_dict) return error.TypeGuardFailed;
    const slot = handle.handleIndex() orelse return error.InvalidInstruction;
    if (slot >= vm.shared_dicts.items.len) return error.InvalidInstruction;
    return vm.shared_dicts.items[slot];
}

pub fn attachDict(vm: anytype, shared: *SharedDict) Error!Value {
    if (vm.shared_dicts.items.len >= 4096) return error.TaskLimit;
    const slot = vm.shared_dicts.items.len;
    vm.shared_dicts.append(vm.allocator, shared) catch return error.OutOfMemory;
    shared.retain();
    return Value.fromHandle(.shared_dict, slot) catch return error.TaskLimit;
}

pub fn newInt(vm: anytype, initial: Value) Error!Value {
    if (!initial.isInt()) return error.TypeGuardFailed;
    const shared = try SharedInt.create(vm, initial.asInt());
    defer shared.release(backingAllocator(vm));
    return attachInt(vm, shared);
}

pub fn intGet(vm: anytype, handle: Value) Error!Value {
    const shared = try resolveInt(vm, handle);
    return Value.tryFromInt(shared.load()) catch return error.IntegerOutOfRange;
}

pub fn intSet(vm: anytype, handle: Value, val: Value) Error!Value {
    if (!val.isInt()) return error.TypeGuardFailed;
    const shared = try resolveInt(vm, handle);
    shared.store(val.asInt());
    return Value.nil();
}

pub fn intAdd(vm: anytype, handle: Value, delta: Value) Error!Value {
    if (!delta.isInt()) return error.TypeGuardFailed;
    const shared = try resolveInt(vm, handle);
    const prev = shared.fetchAdd(delta.asInt());
    const next = std.math.add(i64, prev, delta.asInt()) catch return error.IntegerOutOfRange;
    return Value.tryFromInt(next) catch return error.IntegerOutOfRange;
}

pub fn intCas(vm: anytype, handle: Value, expected: Value, new_val: Value) Error!Value {
    if (!expected.isInt() or !new_val.isInt()) return error.TypeGuardFailed;
    const shared = try resolveInt(vm, handle);
    return Value.fromBool(shared.cas(expected.asInt(), new_val.asInt()));
}

pub fn newDict(vm: anytype) Error!Value {
    const shared = try SharedDict.create(vm);
    defer shared.release();
    return attachDict(vm, shared);
}

fn cloneValue(vm: anytype, alloc: std.mem.Allocator, val: Value) Error!StoredVal {
    if (val.isNil()) return .none;
    if (val.isBool()) return .{ .bool_v = val.asBool() };
    if (val.isInt()) return .{ .int_v = val.asInt() };
    if (val.isFloat()) return .{ .float_v = val.asFloat() };
    if (vm.stringSlice(val)) |s| {
        const dup = alloc.dupe(u8, s) catch return error.OutOfMemory;
        return .{ .str_v = dup };
    }
    return error.UnsupportedTransfer;
}

pub fn dictPut(vm: anytype, handle: Value, key: []const u8, val: Value) Error!Value {
    const shared = try resolveDict(vm, handle);
    const stored = try cloneValue(vm, shared.alloc, val);
    errdefer stored.deinit(shared.alloc);
    shared.lock();
    defer shared.unlock();
    if (shared.map.getPtr(key)) |existing| {
        existing.deinit(shared.alloc);
        existing.* = stored;
    } else {
        const kdup = shared.alloc.dupe(u8, key) catch return error.OutOfMemory;
        shared.map.put(shared.alloc, kdup, stored) catch {
            shared.alloc.free(kdup);
            return error.OutOfMemory;
        };
    }
    return Value.nil();
}

pub fn dictGet(vm: anytype, handle: Value, key: []const u8) Error!Value {
    const shared = try resolveDict(vm, handle);
    shared.lock();
    defer shared.unlock();
    const entry = shared.map.get(key) orelse return Value.nil();
    return switch (entry) {
        .none => Value.nil(),
        .bool_v => |b| Value.fromBool(b),
        .int_v => |n| Value.tryFromInt(n) catch return error.IntegerOutOfRange,
        .float_v => |f| Value.fromFloat(f),
        .str_v => |s| state.internString(vm, s),
    };
}

pub fn dictHas(vm: anytype, handle: Value, key: []const u8) Error!Value {
    const shared = try resolveDict(vm, handle);
    shared.lock();
    defer shared.unlock();
    return Value.fromBool(shared.map.contains(key));
}

pub fn dictDel(vm: anytype, handle: Value, key: []const u8) Error!Value {
    const shared = try resolveDict(vm, handle);
    shared.lock();
    defer shared.unlock();
    if (shared.map.fetchRemove(key)) |kv| {
        shared.alloc.free(kv.key);
        kv.value.deinit(shared.alloc);
        return Value.fromBool(true);
    }
    return Value.fromBool(false);
}

pub fn dictLen(vm: anytype, handle: Value) Error!Value {
    const shared = try resolveDict(vm, handle);
    shared.lock();
    defer shared.unlock();
    return Value.tryFromInt(@intCast(shared.map.count())) catch return error.IntegerOutOfRange;
}
