//! Embedded AOT Core Runtime (`kirana_aot_rt.zig`) with deterministic heap tracking/RC
//! cleanup, structured exceptions (`KiranaError`), closures/cells, context managers,
//! dynamic `RtVal`, collections, buffers, strings, and polymorphic operators.

const std = @import("std");
const builtin = @import("builtin");
const is_wasm = builtin.os.tag == .freestanding;

pub var kirana_io: std.Io = undefined;
var rt_arena_storage: [16 * 1024 * 1024]u8 = undefined;
var rt_fba = std.heap.FixedBufferAllocator.init(&rt_arena_storage);

pub fn allocator() std.mem.Allocator {
    return if (is_wasm) rt_fba.allocator() else std.heap.smp_allocator;
}

// --- Deterministic Heap Tracking & Cleanup ---

pub const CleanupKind = enum { list, dict, buf, cell, closure, object, bytes };
const TrackedEntry = struct { ptr: usize, len: usize = 0, kind: CleanupKind };
pub var is_multithreaded: bool = false;
fn Slab(comptime T: type) type {
    return struct { next: ?*@This() = null, used: usize = 0, items: [256]T = undefined };
}
var obj_slab: ?*Slab(RtObject) = null;
var list_slab: ?*Slab(RtList) = null;
var dict_slab: ?*Slab(RtDict) = null;
var heap_lock: std.atomic.Value(bool) = .init(false);
var tracked_entries: std.ArrayListUnmanaged(TrackedEntry) = .empty;
var live_allocs: std.atomic.Value(usize) = .init(0);
fn slabAlloc(comptime T: type, head: *?*Slab(T)) *T {
    if (is_wasm) return allocator().create(T) catch @panic("OOM");
    lockHeap();
    defer unlockHeap();
    const s = if (head.* != null and head.*.?.used < 256) head.*.? else blk: {
        const ns = std.heap.smp_allocator.create(Slab(T)) catch @panic("OOM");
        ns.* = .{ .next = head.* };
        head.* = ns;
        break :blk ns;
    };
    const p = &s.items[s.used];
    s.used += 1;
    return p;
}
fn lockHeap() void {
    if (!is_wasm and is_multithreaded) while (heap_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
}
fn unlockHeap() void { if (!is_wasm and is_multithreaded) heap_lock.store(false, .release); }
pub fn heapLiveCount() i64 { return @intCast(live_allocs.load(.acquire)); }

pub fn trackObject(ptr: *anyopaque, kind: CleanupKind) void {
    if (is_wasm) return;
    lockHeap();
    defer unlockHeap();
    tracked_entries.append(std.heap.smp_allocator, .{ .ptr = @intFromPtr(ptr), .kind = kind }) catch {};
    _ = live_allocs.fetchAdd(1, .monotonic);
}

pub fn trackBytes(slice: []u8) void {
    if (is_wasm or slice.len == 0) return;
    lockHeap();
    defer unlockHeap();
    tracked_entries.append(std.heap.smp_allocator, .{ .ptr = @intFromPtr(slice.ptr), .len = slice.len, .kind = .bytes }) catch {};
    _ = live_allocs.fetchAdd(1, .monotonic);
}

pub fn deinitRuntime() void {
    if (is_wasm) return;
    lockHeap();
    const items = tracked_entries.items;
    var i: usize = items.len;
    while (i > 0) {
        i -= 1;
        const entry = items[i];
        switch (entry.kind) {
            .list, .dict, .object => {},
            .buf => {
                const b: *RtBuf = @ptrFromInt(entry.ptr);
                if (b.data.len > 0) std.heap.smp_allocator.free(b.data);
                std.heap.smp_allocator.destroy(b);
            },
            .cell => std.heap.smp_allocator.destroy(@as(*RtCell, @ptrFromInt(entry.ptr))),
            .closure => {
                const cl: *RtClosure = @ptrFromInt(entry.ptr);
                if (cl.env_free) |free_fn| if (cl.env) |env| free_fn(env);
                std.heap.smp_allocator.destroy(cl);
            },
            .bytes => std.heap.smp_allocator.free(@as([*]u8, @ptrFromInt(entry.ptr))[0..entry.len]),
        }
    }
    tracked_entries.deinit(std.heap.smp_allocator);
    tracked_entries = .empty;
    while (obj_slab) |s| { obj_slab = s.next; for (s.items[0..s.used]) |*o| if (o.fields.size > 0) o.fields.deinit(std.heap.smp_allocator); std.heap.smp_allocator.destroy(s); }
    while (list_slab) |s| { list_slab = s.next; for (s.items[0..s.used]) |*l| l.items.deinit(std.heap.smp_allocator); std.heap.smp_allocator.destroy(s); }
    while (dict_slab) |s| { dict_slab = s.next; for (s.items[0..s.used]) |*d| { d.int_map.deinit(std.heap.smp_allocator); d.map.deinit(std.heap.smp_allocator); } std.heap.smp_allocator.destroy(s); }
    live_allocs.store(0, .release);
    unlockHeap();
}

// --- Structured Exceptions (`KiranaError`) ---

pub const KiranaError = error{KiranaException};

pub const RtException = struct {
    name: []const u8 = "Exception",
    message: []const u8 = "",
    payload: RtVal = .none,
};

pub threadlocal var active_exception: RtException = .{};

pub fn throwBuiltin(name: []const u8, msg: []const u8) KiranaError {
    active_exception = .{ .name = name, .message = msg, .payload = .{ .str_v = name } };
    return error.KiranaException;
}

pub fn throwValue(v: anytype) KiranaError {
    const rv = RtVal.from(v);
    const name = switch (rv) {
        .str_v => |s| s,
        else => kiranaToStr(rv),
    };
    active_exception = .{ .name = name, .message = name, .payload = rv };
    return error.KiranaException;
}

pub fn exceptionMatches(expected: []const u8) bool {
    const raised = active_exception.name;
    if (std.mem.eql(u8, raised, expected)) return true;
    if (std.mem.eql(u8, expected, "BaseException") or std.mem.eql(u8, expected, "Exception")) return true;
    if (std.mem.eql(u8, expected, "ArithmeticError")) return std.mem.eql(u8, raised, "ZeroDivisionError") or std.mem.eql(u8, raised, "OverflowError");
    if (std.mem.eql(u8, expected, "LookupError")) return std.mem.eql(u8, raised, "IndexError") or std.mem.eql(u8, raised, "KeyError");
    return false;
}

pub fn exceptionMatchesVal(expected: anytype) bool {
    const ev = RtVal.from(expected);
    if (ev == .str_v) return exceptionMatches(ev.str_v);
    return active_exception.payload.eql(ev);
}

pub fn reportUnhandledException() noreturn {
    if (!is_wasm) {
        if (active_exception.message.len > 0 and !std.mem.eql(u8, active_exception.message, active_exception.name)) {
            std.debug.print("Unhandled {s}: {s}\n", .{ active_exception.name, active_exception.message });
        } else {
            std.debug.print("Unhandled Exception: {s}\n", .{active_exception.name});
        }
        deinitRuntime();
        std.process.exit(1);
    }
    @panic("Unhandled KiranaException");
}

// --- Closures, Cells & Reflection Metadata ---

pub const FnMeta = struct {
    name: []const u8,
    arity: i64,
    fixed_count: i64,
    params: []const []const u8,
    param_types: []const []const u8,
    return_type: []const u8,
    has_varargs: bool = false,
    has_kwargs: bool = false,
};

pub const RtCell = struct {
    value: RtVal = .none,

    pub fn create(initial: anytype) *RtCell {
        const c = allocator().create(RtCell) catch @panic("OOM");
        c.* = .{ .value = RtVal.from(initial) };
        trackObject(c, .cell);
        return c;
    }
};

pub const ClosureCallFn = *const fn (?*anyopaque, []const RtVal) KiranaError!RtVal;
pub const EnvFreeFn = *const fn (*anyopaque) void;

pub const RtClosure = struct {
    env: ?*anyopaque = null,
    env_free: ?EnvFreeFn = null,
    call_fn: ClosureCallFn,
    meta: ?*const FnMeta = null,

    pub fn create(env: ?*anyopaque, env_free: ?EnvFreeFn, call_fn: ClosureCallFn, meta: ?*const FnMeta) *RtClosure {
        const cl = allocator().create(RtClosure) catch @panic("OOM");
        cl.* = .{ .env = env, .env_free = env_free, .call_fn = call_fn, .meta = meta };
        trackObject(cl, .closure);
        return cl;
    }

    pub fn invoke(self: *const RtClosure, args: []const RtVal) KiranaError!RtVal {
        return self.call_fn(self.env, args);
    }
};

pub fn kiranaCallValue(callee: anytype, args: []const RtVal) KiranaError!RtVal {
    const T = @TypeOf(callee);
    if (T == *RtClosure or T == *const RtClosure) return callee.invoke(args);
    const rv = RtVal.from(callee);
    if (rv == .closure_v) return rv.closure_v.invoke(args);
    return throwBuiltin("TypeError", "object is not callable");
}

pub fn kiranaFnMeta(callee: anytype) *RtDict {
    const rv = RtVal.from(callee);
    const dict = RtDict.create(&.{}, &.{});
    const meta = if (rv == .closure_v) rv.closure_v.meta else null;
    if (meta) |m| {
        const plist = RtList.create(&.{});
        const tdict = RtDict.create(&.{}, &.{});
        for (m.params, 0..) |p, i| {
            plist.append(p);
            const pt = if (i < m.param_types.len) m.param_types[i] else "dynamic";
            tdict.update(p, pt);
        }
        dict.update("name", m.name);
        dict.update("arity", m.arity);
        dict.update("fixed_count", m.fixed_count);
        dict.update("params", plist);
        dict.update("param_types", tdict);
        dict.update("return_type", m.return_type);
        dict.update("has_varargs", m.has_varargs);
        dict.update("has_kwargs", m.has_kwargs);
    }
    return dict;
}

pub const MethodDispatchFn = *const fn (*RtObject, []const u8, []const RtVal) KiranaError!RtVal;

pub const RtObject = struct {
    class_name: []const u8,
    inline_keys: [4][]const u8 = undefined,
    inline_vals: [4]RtVal = undefined,
    inline_len: u8 = 0,
    fields: std.StringHashMapUnmanaged(RtVal) = .empty,
    dispatch: MethodDispatchFn,

    pub inline fn create(class_name: []const u8, dispatch: MethodDispatchFn) *RtObject {
        const obj = slabAlloc(RtObject, &obj_slab);
        obj.* = .{ .class_name = class_name, .dispatch = dispatch };
        return obj;
    }

    pub inline fn getField(self: *const RtObject, name: []const u8) RtVal {
        for (self.inline_keys[0..self.inline_len], 0..) |k, i| if (k.ptr == name.ptr or std.mem.eql(u8, k, name)) return self.inline_vals[i];
        return if (self.fields.size > 0) (self.fields.get(name) orelse .none) else .none;
    }

    pub inline fn setField(self: *RtObject, name: []const u8, val: anytype) void {
        const rv = RtVal.from(val);
        for (self.inline_keys[0..self.inline_len], 0..) |k, i| if (k.ptr == name.ptr or std.mem.eql(u8, k, name)) {
            self.inline_vals[i] = rv;
            return;
        };
        if (self.inline_len < 4) {
            self.inline_keys[self.inline_len] = name;
            self.inline_vals[self.inline_len] = rv;
            self.inline_len += 1;
            return;
        }
        self.fields.put(allocator(), name, rv) catch @panic("OOM");
    }

    pub inline fn call(self: *RtObject, method: []const u8, args: []const RtVal) KiranaError!RtVal {
        return self.dispatch(self, method, args);
    }
};

// --- Context Manager Helpers (`with`) ---

fn ContextEnterRet(comptime T: type) type {
    if (T == *RtObject or T == RtVal) return RtVal;
    if (@typeInfo(T) == .@"struct") {
        if (@hasDecl(T, "__enter__")) {
            const R = @TypeOf(@as(*T, undefined).__enter__());
            const P = if (@typeInfo(R) == .error_union) @typeInfo(R).error_union.payload else R;
            return if (P == void) T else P;
        }
    }
    return T;
}

pub fn kiranaContextEnter(mgr: anytype) KiranaError!ContextEnterRet(@TypeOf(mgr.*)) {
    const T = @TypeOf(mgr.*);
    if (T == *RtObject) {
        const res = mgr.*.call("__enter__", &.{}) catch return RtVal.from(mgr.*);
        return if (res == .none) RtVal.from(mgr.*) else res;
    }
    if (T == RtVal) {
        if (mgr.* == .object_v) {
            const res = mgr.*.object_v.call("__enter__", &.{}) catch return mgr.*;
            return if (res == .none) mgr.* else res;
        }
        return mgr.*;
    }
    if (@typeInfo(T) == .@"struct") {
        if (@hasDecl(T, "__enter__")) {
            const R = @TypeOf(mgr.__enter__());
            if (@typeInfo(R) == .error_union) {
                const res = try mgr.__enter__();
                if (@TypeOf(res) != void) return res;
            } else if (R != void) {
                return mgr.__enter__();
            } else {
                mgr.__enter__();
            }
        }
    }
    return mgr.*;
}

pub inline fn coerce(comptime T: type, v: anytype) T {
    const V = @TypeOf(v);
    if (V == T) return v;
    if (T == RtVal) return RtVal.from(v);
    if (T == i64) return RtVal.from(v).asInt();
    if (T == f64) return RtVal.from(v).asFloat();
    if (T == bool) return RtVal.from(v).truthy();
    if (T == []const u8) return kiranaToStr(v);
    if (T == *RtList) return if (V == RtVal and v == .list_v) v.list_v else RtList.create(&.{});
    if (T == *RtDict) return if (V == RtVal and v == .dict_v) v.dict_v else RtDict.create(&.{}, &.{});
    if (T == *RtClosure) return if (V == RtVal and v == .closure_v) v.closure_v else @panic("expected callable");
    if (T == *RtObject) return if (V == RtVal and v == .object_v) v.object_v else @panic("expected object");
    return v;
}

pub fn kiranaContextExit(mgr: anytype) void {
    const T = @TypeOf(mgr.*);
    if (T == *RtObject) {
        _ = mgr.*.call("__exit__", &.{}) catch {};
        return;
    }
    if (T == RtVal) {
        if (mgr.* == .object_v) _ = mgr.*.object_v.call("__exit__", &.{}) catch {};
        return;
    }
    if (@typeInfo(T) == .@"struct") {
        if (@hasDecl(T, "__exit__")) {
            const R = @TypeOf(mgr.__exit__());
            if (@typeInfo(R) == .error_union) {
                _ = mgr.__exit__() catch {};
            } else _ = mgr.__exit__();
        }
    }
}

// --- Dynamic Value (`RtVal`) ---

pub const RtVal = union(enum) {
    none,
    bool_v: bool,
    int_v: i64,
    float_v: f64,
    str_v: []const u8,
    list_v: *RtList,
    dict_v: *RtDict,
    buf_v: *RtBuf,
    closure_v: *RtClosure,
    object_v: *RtObject,
    ptr_v: ?*anyopaque,

    pub inline fn from(v: anytype) RtVal {
        const T = @TypeOf(v);
        if (T == RtVal) return v;
        if (T == void) return .none;
        if (T == bool) return .{ .bool_v = v };
        if (T == i64 or T == comptime_int) return .{ .int_v = @intCast(v) };
        if (T == f64 or T == comptime_float) return .{ .float_v = @floatCast(v) };
        if (T == []const u8 or T == [:0]const u8) return .{ .str_v = v };
        if (T == *RtList) return .{ .list_v = v };
        if (T == *RtDict) return .{ .dict_v = v };
        if (T == *RtBuf) return .{ .buf_v = v };
        if (T == *RtClosure) return .{ .closure_v = v };
        if (T == *RtObject) return .{ .object_v = v };
        if (T == ?*anyopaque) return .{ .ptr_v = v };
        if (@typeInfo(T) == .pointer) {
            const child = @typeInfo(T).pointer.child;
            if (child == u8) return .{ .str_v = v };
            if (@typeInfo(child) == .array and @typeInfo(child).array.child == u8) return .{ .str_v = v };
            return .{ .ptr_v = @ptrCast(@constCast(v)) };
        }
        return .none;
    }

    pub inline fn asInt(self: RtVal) i64 {
        return switch (self) {
            .int_v => |n| n,
            .float_v => |f| if (!std.math.isFinite(f)) 0 else if (f <= -9223372036854775808.0) std.math.minInt(i64) else if (f >= 9223372036854774784.0) std.math.maxInt(i64) else @intFromFloat(f),
            .bool_v => |b| if (b) 1 else 0,
            else => 0,
        };
    }
    pub inline fn asFloat(self: RtVal) f64 {
        return switch (self) { .float_v => |f| f, .int_v => |n| @floatFromInt(n), else => 0.0 };
    }
    pub inline fn asPtr(self: RtVal) ?*anyopaque {
        return switch (self) { .ptr_v => |p| p, .int_v => |n| if (n == 0) null else @ptrFromInt(@as(usize, @intCast(n))), else => null };
    }

    pub inline fn truthy(self: RtVal) bool {
        return switch (self) {
            .none => false,
            .bool_v => |b| b,
            .int_v => |n| n != 0,
            .float_v => |f| f != 0.0,
            .str_v => |s| s.len != 0,
            .list_v => |l| l.items.items.len != 0,
            .dict_v => |d| d.length() != 0,
            .ptr_v => |p| p != null,
            else => true,
        };
    }

    pub fn eql(a: RtVal, b: RtVal) bool {
        return eqlDepth(a, b, 0);
    }

    fn eqlDepth(a: RtVal, b: RtVal, depth: usize) bool {
        if (depth > 16) return false;
        if (@as(std.meta.Tag(RtVal), a) != @as(std.meta.Tag(RtVal), b)) {
            if ((a == .int_v or a == .float_v) and (b == .int_v or b == .float_v)) return a.asFloat() == b.asFloat();
            return false;
        }
        return switch (a) {
            .none => true,
            .bool_v => |x| x == b.bool_v,
            .int_v => |x| x == b.int_v,
            .float_v => |x| x == b.float_v,
            .str_v => |x| std.mem.eql(u8, x, b.str_v),
            .list_v => |x| blk: {
                if (x == b.list_v) break :blk true;
                if (x.items.items.len != b.list_v.items.items.len) break :blk false;
                for (x.items.items, b.list_v.items.items) |av, bv| if (!eqlDepth(av, bv, depth + 1)) break :blk false;
                break :blk true;
            },
            .dict_v => |x| blk: {
                if (x == b.dict_v) break :blk true;
                if (x.length() != b.dict_v.length()) break :blk false;
                if (x.int_only) {
                    var it = x.int_map.iterator();
                    while (it.next()) |e| {
                        const bv = b.dict_v.getOpt(.{ .int_v = e.key_ptr.* }) orelse break :blk false;
                        if (!eqlDepth(.{ .int_v = e.value_ptr.* }, bv, depth + 1)) break :blk false;
                    }
                    break :blk true;
                }
                var it = x.map.iterator();
                while (it.next()) |e| {
                    const bv = b.dict_v.getOpt(e.key_ptr.*) orelse break :blk false;
                    if (!eqlDepth(e.value_ptr.*, bv, depth + 1)) break :blk false;
                }
                break :blk true;
            },
            .buf_v => |x| x == b.buf_v,
            .closure_v => |x| x == b.closure_v,
            .object_v => |x| x == b.object_v,
            .ptr_v => |x| x == b.ptr_v,
        };
    }

    pub fn items(self: RtVal) *RtList {
        return if (self == .dict_v) self.dict_v.items() else RtList.create(&.{});
    }
    pub fn keys(self: RtVal) *RtList {
        return if (self == .dict_v) self.dict_v.keys() else RtList.create(&.{});
    }
    pub fn values(self: RtVal) *RtList {
        return if (self == .dict_v) self.dict_v.values() else RtList.create(&.{});
    }
    pub fn contains(self: RtVal, k: anytype) bool {
        return switch (self) {
            .dict_v => |d| d.contains(k),
            .list_v => |l| l.contains(k),
            else => false,
        };
    }
    pub fn get(self: RtVal, k: anytype) KiranaError!RtVal {
        return switch (self) {
            .dict_v => |d| d.get(k),
            .list_v => |l| l.get(RtVal.from(k).asInt()),
            else => .none,
        };
    }
    pub fn set(self: RtVal, k: anytype, v: anytype) KiranaError!void {
        switch (self) {
            .dict_v => |d| d.update(k, v),
            .list_v => |l| try l.set(RtVal.from(k).asInt(), v),
            else => {},
        }
    }
    pub fn append(self: RtVal, v: anytype) void {
        if (self == .list_v) self.list_v.append(v);
    }

    inline fn mixInt(n: i64) u64 {
        const x: u64 = @bitCast(n);
        return (x ^ (x >> 30)) *% 0xbf58476d1ce4e5b9;
    }

    pub inline fn hash(self: RtVal) u64 {
        return switch (self) {
            .none => 0,
            .bool_v => |b| if (b) 1 else 2,
            .int_v => |n| mixInt(n),
            .float_v => |f| blk: {
                if (f == 0.0) break :blk mixInt(0);
                if (std.math.isFinite(f) and f >= -9223372036854775808.0 and f <= 9223372036854774784.0) {
                    const iv: i64 = @intFromFloat(f);
                    if (@as(f64, @floatFromInt(iv)) == f) break :blk mixInt(iv);
                }
                break :blk mixInt(@bitCast(f));
            },
            .str_v => |s| std.hash.Wyhash.hash(0, s),
            .list_v => |p| @intFromPtr(p),
            .dict_v => |p| @intFromPtr(p),
            .buf_v => |p| @intFromPtr(p),
            .closure_v => |p| @intFromPtr(p),
            .object_v => |p| @intFromPtr(p),
            .ptr_v => |p| if (p) |ptr| @intFromPtr(ptr) else 0,
        };
    }
};

pub const RtValContext = struct {
    pub inline fn hash(_: RtValContext, k: RtVal) u64 {
        return k.hash();
    }
    pub inline fn eql(_: RtValContext, a: RtVal, b: RtVal) bool {
        if (a == .int_v and b == .int_v) return a.int_v == b.int_v;
        if (a == .str_v and b == .str_v) return std.mem.eql(u8, a.str_v, b.str_v);
        return a.eql(b);
    }
};

// --- Collections (`RtList`, `RtDict`, `RtBuf`) ---

pub const RtList = struct {
    items: std.ArrayListUnmanaged(RtVal) = .empty,

    pub inline fn create(initial: []const RtVal) *RtList {
        const a = allocator();
        const self = slabAlloc(RtList, &list_slab);
        self.* = .{};
        if (initial.len > 0) self.items.appendSlice(a, initial) catch @panic("OOM");
        return self;
    }

    pub fn append(self: *RtList, v: anytype) void {
        self.items.append(allocator(), RtVal.from(v)) catch @panic("OOM");
    }

    pub fn insert(self: *RtList, idx: i64, v: anytype) void {
        const pos: usize = @intCast(@max(0, @min(idx, @as(i64, @intCast(self.items.items.len)))));
        self.items.insert(allocator(), pos, RtVal.from(v)) catch @panic("OOM");
    }

    pub fn remove(self: *RtList, v: anytype) void {
        const target = RtVal.from(v);
        for (self.items.items, 0..) |it, i| if (it.eql(target)) {
            _ = self.items.orderedRemove(i);
            return;
        };
    }

    pub fn get(self: *const RtList, idx: i64) KiranaError!RtVal {
        const len: i64 = @intCast(self.items.items.len);
        const i = if (idx < 0) len + idx else idx;
        if (i < 0 or i >= len) return throwBuiltin("IndexError", "list index out of range");
        return self.items.items[@intCast(i)];
    }

    pub fn set(self: *RtList, idx_in: anytype, v: anytype) KiranaError!void {
        const idx = RtVal.from(idx_in).asInt();
        const len: i64 = @intCast(self.items.items.len);
        const i = if (idx < 0) len + idx else idx;
        if (i < 0 or i >= len) return throwBuiltin("IndexError", "list assignment index out of range");
        self.items.items[@intCast(i)] = RtVal.from(v);
    }

    pub fn pop(self: *RtList) KiranaError!RtVal { return self.items.pop() orelse throwBuiltin("IndexError", "pop from empty list"); }
    pub fn length(self: *const RtList) i64 { return @intCast(self.items.items.len); }
    pub fn count(self: *const RtList) i64 { return self.length(); }
    pub fn reverse(self: *RtList) void { std.mem.reverse(RtVal, self.items.items); }
    pub fn sort(self: *RtList) void {
        std.mem.sort(RtVal, self.items.items, {}, struct {
            fn lessThan(_: void, a: RtVal, b: RtVal) bool {
                if (a == .str_v and b == .str_v) return std.mem.order(u8, a.str_v, b.str_v) == .lt;
                return a.asFloat() < b.asFloat();
            }
        }.lessThan);
    }
    pub fn clear(self: *RtList) void { self.items.clearRetainingCapacity(); }
    pub fn contains(self: *const RtList, needle: anytype) bool {
        const target = RtVal.from(needle);
        for (self.items.items) |it| if (it.eql(target)) return true;
        return false;
    }
    pub fn createSet(initial: []const RtVal) *RtList {
        const list = create(&.{});
        for (initial) |it| if (!list.contains(it)) list.append(it);
        return list;
    }
    pub fn fromRange(start: i64, stop: i64, step: i64) KiranaError!*RtList {
        if (step == 0) return throwBuiltin("ZeroDivisionError", "range() step must not be zero");
        const list = create(&.{});
        const cnt: usize = if (step > 0) (if (start < stop) @intCast(@divTrunc(stop - start - 1, step) + 1) else 0) else (if (start > stop) @intCast(@divTrunc(start - stop - 1, -step) + 1) else 0);
        if (cnt > 0) {
            list.items.ensureTotalCapacity(allocator(), cnt) catch @panic("OOM");
            var cur = start;
            for (0..cnt) |_| {
                list.items.appendAssumeCapacity(.{ .int_v = cur });
                cur += step;
            }
        }
        return list;
    }
    pub fn slice(self: *const RtList, start: ?i64, end: ?i64) *RtList {
        const len = self.items.items.len;
        const s = ops.clampBound(start, len, 0);
        const e = ops.clampBound(end, len, len);
        return if (s < e) create(self.items.items[s..e]) else create(&.{});
    }
    pub fn unionSet(self: *const RtList, other: *const RtList) *RtList {
        const out = createSet(self.items.items);
        for (other.items.items) |it| if (!out.contains(it)) out.append(it);
        return out;
    }
    pub fn intersectionSet(self: *const RtList, other: *const RtList) *RtList {
        const out = create(&.{});
        for (self.items.items) |it| if (other.contains(it) and !out.contains(it)) out.append(it);
        return out;
    }
    pub fn differenceSet(self: *const RtList, other: *const RtList) *RtList {
        const out = create(&.{});
        for (self.items.items) |it| if (!other.contains(it) and !out.contains(it)) out.append(it);
        return out;
    }
};

const IntKeyCtx = struct {
    pub inline fn hash(_: @This(), k: i64) u64 { const x: u64 = @bitCast(k); return (x ^ (x >> 30)) *% 0xbf58476d1ce4e5b9; }
    pub inline fn eql(_: @This(), a: i64, b: i64) bool { return a == b; }
};

pub const RtDict = struct {
    int_map: std.HashMapUnmanaged(i64, i64, IntKeyCtx, 80) = .empty,
    map: std.HashMapUnmanaged(RtVal, RtVal, RtValContext, 80) = .empty,
    int_only: bool = true,

    pub inline fn create(ks: []const RtVal, vs: []const RtVal) *RtDict {
        const a = allocator();
        const self = slabAlloc(RtDict, &dict_slab);
        var all_int = true;
        for (ks, vs) |k, v| if (k != .int_v or v != .int_v) { all_int = false; break; };
        self.* = .{ .int_only = all_int };
        if (ks.len > 0) {
            if (all_int) {
                self.int_map.ensureTotalCapacity(a, @intCast(ks.len)) catch @panic("OOM");
                for (ks, vs) |k, v| self.int_map.putAssumeCapacity(k.int_v, v.int_v);
            } else {
                self.map.ensureTotalCapacity(a, @intCast(ks.len)) catch @panic("OOM");
                for (ks, vs) |k, v| self.map.putAssumeCapacity(k, v);
            }
        }
        return self;
    }
    pub fn ensureDynamic(self: *RtDict) void {
        if (self.int_only) self.promote();
    }
    fn promote(self: *RtDict) void {
        const a = allocator();
        if (self.int_map.count() > 0) {
            self.map.ensureTotalCapacity(a, self.int_map.count()) catch @panic("OOM");
            var it = self.int_map.iterator();
            while (it.next()) |e| self.map.putAssumeCapacity(.{ .int_v = e.key_ptr.* }, .{ .int_v = e.value_ptr.* });
            self.int_map.deinit(a);
            self.int_map = .empty;
        }
        self.int_only = false;
    }
    pub inline fn update(self: *RtDict, k: anytype, v: anytype) void {
        const kv = RtVal.from(k);
        const vv = RtVal.from(v);
        if (self.int_only) {
            if (kv == .int_v and vv == .int_v) { self.int_map.put(allocator(), kv.int_v, vv.int_v) catch @panic("OOM"); return; }
            self.promote();
        }
        self.map.put(allocator(), kv, vv) catch @panic("OOM");
    }
    pub fn set(self: *RtDict, k: anytype, v: anytype) KiranaError!void { self.update(k, v); }
    pub inline fn getOpt(self: *const RtDict, k: RtVal) ?RtVal {
        if (self.int_only) return if (k == .int_v) (if (self.int_map.get(k.int_v)) |v| .{ .int_v = v } else null) else null;
        return self.map.get(k);
    }
    pub inline fn get(self: *const RtDict, k: anytype) RtVal { return self.getOpt(RtVal.from(k)) orelse .none; }
    pub fn getRequired(self: *const RtDict, k: anytype) KiranaError!RtVal { return self.getOpt(RtVal.from(k)) orelse throwBuiltin("KeyError", "key not found"); }
    pub inline fn contains(self: *const RtDict, k: anytype) bool { return self.getOpt(RtVal.from(k)) != null; }
    pub inline fn length(self: *const RtDict) i64 { return @intCast(if (self.int_only) self.int_map.count() else self.map.count()); }
    pub fn pop(self: *RtDict, k: anytype) KiranaError!RtVal {
        const kv = RtVal.from(k);
        if (self.int_only) return if (kv == .int_v) (if (self.int_map.fetchRemove(kv.int_v)) |r| .{ .int_v = r.value } else throwBuiltin("KeyError", "key not found")) else throwBuiltin("KeyError", "key not found");
        const r = self.map.fetchRemove(kv) orelse return throwBuiltin("KeyError", "key not found");
        return r.value;
    }
    pub fn remove(self: *RtDict, k: anytype) void {
        const kv = RtVal.from(k);
        if (self.int_only) { if (kv == .int_v) _ = self.int_map.remove(kv.int_v); } else _ = self.map.remove(kv);
    }
    pub fn clear(self: *RtDict) void { self.int_map.clearRetainingCapacity(); self.map.clearRetainingCapacity(); }
    pub fn keys(self: *const RtDict) *RtList {
        const out = RtList.create(&.{});
        if (self.int_only) { var it = self.int_map.keyIterator(); while (it.next()) |k| out.append(k.*); return out; }
        var it = self.map.keyIterator();
        while (it.next()) |k| out.append(k.*);
        return out;
    }
    pub fn values(self: *const RtDict) *RtList {
        const out = RtList.create(&.{});
        if (self.int_only) { var it = self.int_map.valueIterator(); while (it.next()) |v| out.append(v.*); return out; }
        var it = self.map.valueIterator();
        while (it.next()) |v| out.append(v.*);
        return out;
    }
    pub fn items(self: *const RtDict) *RtList {
        const out = RtList.create(&.{});
        if (self.int_only) { var it = self.int_map.iterator(); while (it.next()) |e| out.append(RtList.create(&.{ .{ .int_v = e.key_ptr.* }, .{ .int_v = e.value_ptr.* } })); return out; }
        var it = self.map.iterator();
        while (it.next()) |e| out.append(RtList.create(&.{ e.key_ptr.*, e.value_ptr.* }));
        return out;
    }
};

const ops = @import("kirana_aot_ops_rt.zig");
pub const DType = ops.DType;
pub const RtBuf = ops.RtBuf;
pub const jsonEncode = @import("kirana_aot_json_rt.zig").jsonEncode;
pub const jsonDecode = @import("kirana_aot_json_rt.zig").jsonDecode;
pub const kiranaAdd = ops.kiranaAdd;
pub const kiranaSub = ops.kiranaSub;
pub const kiranaMul = ops.kiranaMul;
pub const kiranaLt = ops.kiranaLt;
pub const kiranaLe = ops.kiranaLe;
pub const kiranaGt = ops.kiranaGt;
pub const kiranaGe = ops.kiranaGe;
pub const kiranaEq = ops.kiranaEq;
pub const kiranaContains = ops.kiranaContains;
pub const kiranaSlice = ops.kiranaSlice;
pub const hasLiveStdout = @import("kirana_aot_file_rt.zig").hasLiveStdout;
pub const writeSafeStdout = @import("kirana_aot_file_rt.zig").writeSafeStdout;
pub const kiranaIter = ops.kiranaIter;
pub const kiranaToInt = ops.kiranaToInt;
pub const kiranaToFloat = ops.kiranaToFloat;
pub const kiranaToBool = ops.kiranaToBool;
pub const kiranaToStr = ops.kiranaToStr;
pub const kiranaToList = ops.kiranaToList;
pub const kiranaToSet = ops.kiranaToSet;
pub const kiranaTypeName = ops.kiranaTypeName;
pub const kiranaStrStrip = ops.kiranaStrStrip;
pub const kiranaStrUpper = ops.kiranaStrUpper;
pub const kiranaStrLower = ops.kiranaStrLower;
pub const kiranaStrFind = ops.kiranaStrFind;
pub const kiranaStrReplace = ops.kiranaStrReplace;
pub const kiranaStrSplit = ops.kiranaStrSplit;
pub const kiranaStrJoin = ops.kiranaStrJoin;
pub const kiranaFormat = ops.kiranaFormat;
pub const kiranaLen = ops.kiranaLen;
pub const kiranaDiv = ops.kiranaDiv;
pub const kiranaMod = ops.kiranaMod;
pub const kiranaModPos = ops.kiranaModPos;
pub const kiranaFloorDiv = ops.kiranaFloorDiv;
pub const kiranaPow = ops.kiranaPow;
pub const kiranaShl = ops.kiranaShl;
pub const kiranaShr = ops.kiranaShr;
pub const kiranaCoalesce = ops.kiranaCoalesce;
pub const kiranaGet = ops.kiranaGet;
pub const kiranaDictGet = ops.kiranaDictGet;
pub const kiranaGetAttr = ops.kiranaGetAttr;
pub const kiranaSetAttr = ops.kiranaSetAttr;
pub const kiranaCallMethod = ops.kiranaCallMethod;
pub const bufGet = ops.bufGet;
pub const bufSet = ops.bufSet;
pub const kiranaWriteStr = ops.kiranaWriteStr;
pub const kiranaWriteVal = ops.kiranaWriteVal;
pub const kiranaPrint = ops.kiranaPrint;
pub const kiranaPrintMany = ops.kiranaPrintMany;
pub const kiranaMonotonicMs = ops.kiranaMonotonicMs;
pub const kiranaWallMs = ops.kiranaWallMs;
pub const kiranaSleepMs = ops.kiranaSleepMs;
