//! Embedded AOT Dynamic C-ABI FFI Runtime (`kirana_aot_ffi_rt.zig`).
//! Cross-platform dynamic library loader (Win32 LoadLibraryW / POSIX std.DynLib)
//! with zero-copy `RtBuf` marshaling and deterministic cleanup.

const std = @import("std");
const builtin = @import("builtin");
const is_wasm = builtin.os.tag == .freestanding;
const is_windows = builtin.os.tag == .windows;
const rt = @import("kirana_aot_rt.zig");
const RtBuf = rt.RtBuf;
const KiranaError = rt.KiranaError;

const WinDynLib = struct {
    handle: *anyopaque,
    extern "kernel32" fn LoadLibraryW(lpLibFileName: [*:0]const u16) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn GetProcAddress(hModule: *anyopaque, lpProcName: [*:0]const u8) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn FreeLibrary(hLibModule: *anyopaque) callconv(.winapi) c_int;

    fn open(path: []const u8) !WinDynLib {
        const w = try std.unicode.utf8ToUtf16LeAllocZ(std.heap.smp_allocator, path);
        defer std.heap.smp_allocator.free(w);
        const h = LoadLibraryW(w.ptr) orelse return error.FileNotFound;
        return .{ .handle = h };
    }
    fn close(self: *WinDynLib) void {
        _ = FreeLibrary(self.handle);
    }
    fn lookup(self: *WinDynLib, comptime T: type, name: [:0]const u8) ?T {
        const ptr = GetProcAddress(self.handle, name.ptr) orelse return null;
        return @ptrCast(@alignCast(ptr));
    }
};

const NativeLib = if (is_wasm) struct {
    fn open(_: []const u8) !@This() {
        return error.Unsupported;
    }
    fn close(_: *@This()) void {}
    fn lookup(_: *@This(), comptime _: type, _: [:0]const u8) ?*anyopaque {
        return null;
    }
} else if (is_windows) WinDynLib else std.DynLib;

const max_libs: usize = 256;
const max_cached_syms: usize = 16;
const SymEntry = struct {
    len: u8 = 0,
    name: [64]u8 = undefined,
    ptr: ?*const anyopaque = null,
};
const LibSlot = struct {
    lib: ?NativeLib = null,
    refs: u32 = 0,
    path_len: u16 = 0,
    path_buf: [512]u8 = undefined,
    syms: [max_cached_syms]SymEntry = @splat(.{}),
    sym_next: usize = 0,
    fn matches(self: *const LibSlot, p: []const u8) bool {
        return self.lib != null and self.path_len == p.len and std.mem.eql(u8, self.path_buf[0..self.path_len], p);
    }
};
var libs: [max_libs]LibSlot = @splat(.{});
var ffi_lock: std.atomic.Value(bool) = .init(false);

fn lockFfi() void {
    while (ffi_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
}
fn unlockFfi() void {
    ffi_lock.store(false, .release);
}

fn tryOpenCandidate(buf: []u8, dir: []const u8, file: []const u8) ?NativeLib {
    const sep = if (dir.len == 0 or dir[dir.len - 1] == '/' or dir[dir.len - 1] == '\\') "" else "/";
    const full = std.fmt.bufPrint(buf, "{s}{s}{s}", .{ dir, sep, file }) catch return null;
    return NativeLib.open(full) catch null;
}

fn openWithDiscovery(raw_path: []const u8) ?NativeLib {
    if (NativeLib.open(raw_path)) |lib| return lib else |_| {}
    const has_sep = std.mem.indexOfAny(u8, raw_path, "/\\") != null;
    const ext = switch (builtin.os.tag) {
        .windows => ".dll",
        .macos => ".dylib",
        else => ".so",
    };
    const prefix = if (builtin.os.tag == .windows) "" else "lib";
    var fname_buf: [256]u8 = undefined;
    var fname2_buf: [256]u8 = undefined;
    const has_ext = std.mem.endsWith(u8, raw_path, ext) or std.mem.endsWith(u8, raw_path, ".dll") or std.mem.endsWith(u8, raw_path, ".so") or std.mem.endsWith(u8, raw_path, ".dylib");
    const cand1 = if (has_ext) raw_path else std.fmt.bufPrint(&fname_buf, "{s}{s}{s}", .{ prefix, raw_path, ext }) catch return null;
    const cand2: ?[]const u8 = if (!has_ext and prefix.len > 0) (std.fmt.bufPrint(&fname2_buf, "{s}{s}", .{ raw_path, ext }) catch null) else null;
    if (!has_sep) {
        if (NativeLib.open(cand1)) |lib| return lib else |_| {}
        if (cand2) |c2| if (NativeLib.open(c2)) |lib| return lib else |_| {};
    }
    var pbuf: [2048]u8 = undefined;
    var exe_buf: [1024]u8 = undefined;
    if (!is_wasm) {
        if (std.process.executableDirPath(rt.kirana_io, &exe_buf)) |exe_len| {
            const exe_dir = exe_buf[0..exe_len];
            const exe_subs = [_][]const u8{ "", "/lib", "/../lib" };
            for (exe_subs) |sub| {
                var dbuf: [1200]u8 = undefined;
                const d = std.fmt.bufPrint(&dbuf, "{s}{s}", .{ exe_dir, sub }) catch continue;
                if (tryOpenCandidate(&pbuf, d, cand1)) |lib| return lib;
                if (cand2) |c2| if (tryOpenCandidate(&pbuf, d, c2)) |lib| return lib;
            }
        } else |_| {}
    }
    const local_dirs = [_][]const u8{ ".", "lib", "dist/lib", "zig-out/bin", "zig-out/lib" };
    for (local_dirs) |d| {
        if (tryOpenCandidate(&pbuf, d, cand1)) |lib| return lib;
        if (cand2) |c2| if (tryOpenCandidate(&pbuf, d, c2)) |lib| return lib;
    }
    if (!has_sep) {
        const stem = if (std.mem.endsWith(u8, raw_path, ext)) raw_path[0 .. raw_path.len - ext.len] else raw_path;
        const sib_subs = [_][]const u8{ "/dist/lib", "/zig-out/bin", "/zig-out/lib" };
        for (sib_subs) |sub| {
            var dbuf: [512]u8 = undefined;
            const d = std.fmt.bufPrint(&dbuf, "../{s}{s}", .{ stem, sub }) catch continue;
            if (tryOpenCandidate(&pbuf, d, cand1)) |lib| return lib;
            if (cand2) |c2| if (tryOpenCandidate(&pbuf, d, c2)) |lib| return lib;
        }
    }
    return null;
}

pub fn open(path_in: anytype) KiranaError!i64 {
    const path = rt.kiranaToStr(path_in);
    if (is_wasm) return rt.throwBuiltin("IoError", "FFI unsupported on WASM");
    lockFfi();
    if (path.len <= 512) {
        for (&libs, 0..) |*slot, i| {
            if (slot.matches(path)) {
                slot.refs +|= 1;
                unlockFfi();
                return @intCast(i);
            }
        }
    }
    unlockFfi();
    const lib = openWithDiscovery(path) orelse return rt.throwBuiltin("IoError", "failed to load dynamic library");
    lockFfi();
    defer unlockFfi();
    if (path.len <= 512) {
        for (&libs, 0..) |*slot, i| {
            if (slot.matches(path)) {
                slot.refs +|= 1;
                var dup = lib;
                dup.close();
                return @intCast(i);
            }
        }
    }
    for (&libs, 0..) |*slot, i| if (slot.lib == null) {
        slot.lib = lib;
        slot.refs = 1;
        if (path.len <= 512) {
            @memcpy(slot.path_buf[0..path.len], path);
            slot.path_len = @intCast(path.len);
        } else {
            slot.path_len = 0;
        }
        return @intCast(i);
    };
    var tmp = lib;
    tmp.close();
    return rt.throwBuiltin("IoError", "too many open FFI libraries");
}

pub fn close(handle_in: anytype) void {
    const handle = rt.RtVal.from(handle_in).asInt();
    if (is_wasm or handle < 0 or handle >= max_libs) return;
    lockFfi();
    defer unlockFfi();
    const idx: usize = @intCast(handle);
    if (libs[idx].lib != null) {
        if (libs[idx].refs > 1) {
            libs[idx].refs -= 1;
            return;
        }
        libs[idx].lib.?.close();
        libs[idx] = .{};
    }
}

fn lookupFn(comptime T: type, handle: i64, sym: []const u8) KiranaError!T {
    if (is_wasm or handle < 0 or handle >= max_libs) return rt.throwBuiltin("IoError", "invalid FFI handle");
    const idx: usize = @intCast(handle);
    lockFfi();
    defer unlockFfi();
    if (libs[idx].lib == null) return rt.throwBuiltin("IoError", "closed FFI handle");
    if (sym.len <= 64) {
        for (libs[idx].syms) |entry| {
            if (entry.ptr != null and entry.len == sym.len and std.mem.eql(u8, entry.name[0..entry.len], sym)) {
                return @ptrCast(@alignCast(entry.ptr.?));
            }
        }
    }
    var zbuf: [256]u8 = undefined;
    if (sym.len >= zbuf.len or std.mem.indexOfScalar(u8, sym, 0) != null) return rt.throwBuiltin("ValueError", "invalid symbol");
    @memcpy(zbuf[0..sym.len], sym);
    zbuf[sym.len] = 0;
    const zname: [:0]const u8 = zbuf[0..sym.len :0];
    const raw_ptr = libs[idx].lib.?.lookup(*const anyopaque, zname) orelse return rt.throwBuiltin("AttributeError", "FFI symbol not found");
    if (sym.len <= 64) {
        const dst = &libs[idx].syms[libs[idx].sym_next];
        libs[idx].sym_next = (libs[idx].sym_next + 1) % max_cached_syms;
        @memcpy(dst.name[0..sym.len], sym);
        dst.len = @intCast(sym.len);
        dst.ptr = raw_ptr;
    }
    return @ptrCast(@alignCast(raw_ptr));
}

pub fn hasSymbol(handle: i64, sym: []const u8) bool {
    _ = lookupFn(*const anyopaque, handle, sym) catch return false;
    return true;
}

inline fn callNative(f: anytype, args: anytype) @typeInfo(@typeInfo(@TypeOf(f)).pointer.child).@"fn".return_type.? {
    rt.gcEnterNative();
    defer rt.gcLeaveNative();
    return @call(.auto, f, args);
}

pub fn callI64_1(h: i64, sym: []const u8, a: i64) KiranaError!i64 {
    const f = try lookupFn(*const fn (i64) callconv(.c) i64, h, sym);
    return callNative(f, .{a});
}
pub fn callI64_2(h: i64, sym: []const u8, a: i64, b: i64) KiranaError!i64 {
    const f = try lookupFn(*const fn (i64, i64) callconv(.c) i64, h, sym);
    return callNative(f, .{ a, b });
}
pub fn callF64_2(h: i64, sym: []const u8, a: f64, b: f64) KiranaError!f64 {
    const f = try lookupFn(*const fn (f64, f64) callconv(.c) f64, h, sym);
    return callNative(f, .{ a, b });
}
fn allocZ(s: []const u8) KiranaError![:0]u8 {
    if (std.mem.indexOfScalar(u8, s, 0) != null) return rt.throwBuiltin("ValueError", "embedded NUL in C string");
    const z = std.heap.smp_allocator.allocSentinel(u8, s.len, 0) catch return rt.throwBuiltin("MemoryError", "OOM");
    @memcpy(z[0..s.len], s);
    return z;
}

pub fn callCstrI64(h: i64, sym: []const u8, s: []const u8) KiranaError!i64 {
    const f = try lookupFn(*const fn ([*:0]const u8) callconv(.c) i64, h, sym);
    const z = try allocZ(s);
    defer std.heap.smp_allocator.free(z);
    return callNative(f, .{z.ptr});
}
fn extractBuf(v: anytype) KiranaError!*RtBuf {
    const T = @TypeOf(v);
    if (T == *RtBuf) return v;
    if (T == rt.RtVal and v == .buf_v) return v.buf_v;
    return rt.throwBuiltin("TypeError", "expected kirana buffer");
}

pub fn callBufI64(h: i64, sym: []const u8, b_in: anytype) KiranaError!i64 {
    const b = try extractBuf(b_in);
    defer std.mem.doNotOptimizeAway(&b);
    const f = try lookupFn(*const fn (?[*]u8, usize, u8) callconv(.c) i64, h, sym);
    return callNative(f, .{ if (b.data.len == 0) null else b.data.ptr, b.len, @backingInt(b.dtype) });
}
pub fn callBufF64(h: i64, sym: []const u8, b_in: anytype) KiranaError!f64 {
    const b = try extractBuf(b_in);
    defer std.mem.doNotOptimizeAway(&b);
    const f = try lookupFn(*const fn (?[*]u8, usize, u8) callconv(.c) f64, h, sym);
    return callNative(f, .{ if (b.data.len == 0) null else b.data.ptr, b.len, @backingInt(b.dtype) });
}
pub fn callBuf2I64(h: i64, sym: []const u8, a_in: anytype, b_in: anytype) KiranaError!i64 {
    const a = try extractBuf(a_in);
    const b = try extractBuf(b_in);
    defer std.mem.doNotOptimizeAway(&a);
    defer std.mem.doNotOptimizeAway(&b);
    if (a.dtype != b.dtype) return rt.throwBuiltin("TypeError", "buffer dtype mismatch");
    const f = try lookupFn(*const fn (?[*]u8, usize, ?[*]u8, usize, u8) callconv(.c) i64, h, sym);
    return callNative(f, .{ if (a.data.len == 0) null else a.data.ptr, a.len, if (b.data.len == 0) null else b.data.ptr, b.len, @backingInt(a.dtype) });
}

// --- Lossless 64-bit Pointer Handle Table & C-Callback Event Queue ---

const max_ptrs: usize = 4096;
var ptr_lock: std.atomic.Value(u32) = std.atomic.Value(u32).init(0);
var ptr_slots: [max_ptrs]?*anyopaque = @splat(null);
var ptr_used: [max_ptrs]bool = @splat(false);

const EventItem = struct { cb_id: i64, arg1: i64, arg2: i64 };
const max_events: usize = 4096;
var ev_lock: std.atomic.Value(u32) = std.atomic.Value(u32).init(0);
var ev_ring: [max_events]EventItem = undefined;
var ev_head: usize = 0;
var ev_tail: usize = 0;

fn lockSpin(l: *std.atomic.Value(u32)) void {
    if (is_wasm) return;
    while (l.cmpxchgWeak(0, 1, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
}
fn unlockSpin(l: *std.atomic.Value(u32)) void {
    if (is_wasm) return;
    l.store(0, .release);
}

fn storePtr(raw: ?*anyopaque) KiranaError!i64 {
    const p = raw orelse return 0;
    lockSpin(&ptr_lock);
    defer unlockSpin(&ptr_lock);
    for (&ptr_used, 0..) |*u, i| if (!u.*) {
        u.* = true;
        ptr_slots[i] = p;
        return @intCast(i + 1);
    };
    return rt.throwBuiltin("MemoryError", "FFI pointer table full");
}

fn loadPtr(h: i64) KiranaError!?*anyopaque {
    if (h == 0) return null;
    if (h < 0 or h > @as(i64, @intCast(max_ptrs))) return rt.throwBuiltin("IndexError", "invalid FFI pointer handle");
    lockSpin(&ptr_lock);
    defer unlockSpin(&ptr_lock);
    const idx: usize = @intCast(h - 1);
    if (!ptr_used[idx]) return rt.throwBuiltin("IndexError", "released FFI pointer handle");
    return ptr_slots[idx];
}

pub fn ptrNull() i64 {
    return 0;
}
pub fn ptrIsNull(h: i64) bool {
    return h == 0;
}
pub fn ptrRelease(h: i64) void {
    if (h <= 0 or h > @as(i64, @intCast(max_ptrs))) return;
    lockSpin(&ptr_lock);
    defer unlockSpin(&ptr_lock);
    const idx: usize = @intCast(h - 1);
    ptr_used[idx] = false;
    ptr_slots[idx] = null;
}
pub fn bufPtr(b_in: anytype) KiranaError!i64 {
    const b = try extractBuf(b_in);
    if (b.data.len == 0) return 0;
    return storePtr(@ptrCast(b.data.ptr));
}

fn cCallbackTrampoline(cb_id: i64, arg1: i64, arg2: i64) callconv(.c) void {
    lockSpin(&ev_lock);
    defer unlockSpin(&ev_lock);
    const next = (ev_tail + 1) % max_events;
    if (next != ev_head) {
        ev_ring[ev_tail] = .{ .cb_id = cb_id, .arg1 = arg1, .arg2 = arg2 };
        ev_tail = next;
    }
}

pub fn callbackTrampoline() KiranaError!i64 {
    if (is_wasm) return 0;
    return storePtr(@ptrCast(@constCast(&cCallbackTrampoline)));
}

pub fn pollEvent() rt.RtVal {
    lockSpin(&ev_lock);
    if (ev_head == ev_tail) {
        unlockSpin(&ev_lock);
        return .none;
    }
    const item = ev_ring[ev_head];
    ev_head = (ev_head + 1) % max_events;
    unlockSpin(&ev_lock);
    return rt.RtVal.from(rt.RtList.create(&.{ rt.RtVal.from(item.cb_id), rt.RtVal.from(item.arg1), rt.RtVal.from(item.arg2) }));
}

fn dupeOwnedCstr(ptr: ?[*:0]const u8) []const u8 {
    const p = ptr orelse return "";
    const dup = rt.allocator().dupe(u8, std.mem.span(p)) catch @panic("OOM");
    rt.trackBytes(dup);
    return dup;
}

pub fn callCStr0(h: i64, sym: []const u8) KiranaError![]const u8 {
    const f = try lookupFn(*const fn () callconv(.c) ?[*:0]const u8, h, sym);
    return dupeOwnedCstr(callNative(f, .{}));
}
pub fn callPtr0(h: i64, sym: []const u8) KiranaError!i64 {
    const f = try lookupFn(*const fn () callconv(.c) ?*anyopaque, h, sym);
    return storePtr(callNative(f, .{}));
}
pub fn callPtr1(h: i64, sym: []const u8, p1: i64) KiranaError!i64 {
    const f = try lookupFn(*const fn (?*anyopaque) callconv(.c) ?*anyopaque, h, sym);
    return storePtr(callNative(f, .{try loadPtr(p1)}));
}
pub fn callVoidPtr(h: i64, sym: []const u8, p1: i64) KiranaError!void {
    const f = try lookupFn(*const fn (?*anyopaque) callconv(.c) void, h, sym);
    callNative(f, .{try loadPtr(p1)});
}
pub fn callPtrI64(h: i64, sym: []const u8, p1: i64) KiranaError!i64 {
    const f = try lookupFn(*const fn (?*anyopaque) callconv(.c) i64, h, sym);
    return callNative(f, .{try loadPtr(p1)});
}
pub fn callPtrI64I64(h: i64, sym: []const u8, p1: i64, a: i64, b: i64) KiranaError!i64 {
    const f = try lookupFn(*const fn (?*anyopaque, i64, i64) callconv(.c) i64, h, sym);
    return callNative(f, .{ try loadPtr(p1), a, b });
}
pub fn callPtrI64I64I64(h: i64, sym: []const u8, p1: i64, a: i64, b: i64, c: i64) KiranaError!i64 {
    const f = try lookupFn(*const fn (?*anyopaque, i64, i64, i64) callconv(.c) i64, h, sym);
    return callNative(f, .{ try loadPtr(p1), a, b, c });
}
pub fn callPtrCStrI64(h: i64, sym: []const u8, p1: i64, s: []const u8) KiranaError!i64 {
    const f = try lookupFn(*const fn (?*anyopaque, [*:0]const u8) callconv(.c) i64, h, sym);
    const z = try allocZ(s);
    defer std.heap.smp_allocator.free(z);
    return callNative(f, .{ try loadPtr(p1), z.ptr });
}
pub fn callPtrCStrPtr(h: i64, sym: []const u8, p1: i64, s: []const u8) KiranaError!i64 {
    const f = try lookupFn(*const fn (?*anyopaque, [*:0]const u8) callconv(.c) ?*anyopaque, h, sym);
    const z = try allocZ(s);
    defer std.heap.smp_allocator.free(z);
    return storePtr(callNative(f, .{ try loadPtr(p1), z.ptr }));
}
pub fn callPtrCStrI64I64(h: i64, sym: []const u8, s: []const u8, a: i64, b: i64) KiranaError!i64 {
    const f = try lookupFn(*const fn ([*:0]const u8, i64, i64) callconv(.c) ?*anyopaque, h, sym);
    const z = try allocZ(s);
    defer std.heap.smp_allocator.free(z);
    return storePtr(callNative(f, .{ z.ptr, a, b }));
}
pub fn callPtrPtrI64(h: i64, sym: []const u8, p1: i64, p2: i64) KiranaError!i64 {
    const f = try lookupFn(*const fn (?*anyopaque, ?*anyopaque) callconv(.c) i64, h, sym);
    return callNative(f, .{ try loadPtr(p1), try loadPtr(p2) });
}
pub fn callPtrCStrCStrI64(h: i64, sym: []const u8, p1: i64, s1: []const u8, s2: []const u8) KiranaError!i64 {
    const f = try lookupFn(*const fn (?*anyopaque, [*:0]const u8, [*:0]const u8) callconv(.c) i64, h, sym);
    const z1 = try allocZ(s1);
    defer std.heap.smp_allocator.free(z1);
    const z2 = try allocZ(s2);
    defer std.heap.smp_allocator.free(z2);
    return callNative(f, .{ try loadPtr(p1), z1.ptr, z2.ptr });
}
pub fn callPtrI64CStrI64(h: i64, sym: []const u8, p1: i64, a: i64, s: []const u8) KiranaError!i64 {
    const f = try lookupFn(*const fn (?*anyopaque, i64, [*:0]const u8) callconv(.c) i64, h, sym);
    const z = try allocZ(s);
    defer std.heap.smp_allocator.free(z);
    return callNative(f, .{ try loadPtr(p1), a, z.ptr });
}
pub fn callPtrI64CStrRet(h: i64, sym: []const u8, p1: i64, a: i64) KiranaError![]const u8 {
    const f = try lookupFn(*const fn (?*anyopaque, i64) callconv(.c) ?[*:0]const u8, h, sym);
    return dupeOwnedCstr(callNative(f, .{ try loadPtr(p1), a }));
}
pub fn callPtrBufI64(h: i64, sym: []const u8, p1: i64, b_in: anytype) KiranaError!i64 {
    const b = try extractBuf(b_in);
    defer std.mem.doNotOptimizeAway(&b);
    const f = try lookupFn(*const fn (?*anyopaque, ?[*]u8, usize) callconv(.c) i64, h, sym);
    return callNative(f, .{ try loadPtr(p1), if (b.data.len == 0) null else b.data.ptr, b.data.len });
}
pub fn callPtrCb(h: i64, sym: []const u8, p1: i64, cb_ptr: i64, user_id: i64) KiranaError!i64 {
    const f = try lookupFn(*const fn (?*anyopaque, ?*const anyopaque, i64) callconv(.c) i64, h, sym);
    return callNative(f, .{ try loadPtr(p1), try loadPtr(cb_ptr), user_id });
}
pub fn callPtrBuf2I64(h: i64, sym: []const u8, p1: i64, b1_in: anytype, b2_in: anytype) KiranaError!i64 {
    const b1 = try extractBuf(b1_in);
    const b2 = try extractBuf(b2_in);
    defer std.mem.doNotOptimizeAway(&b1);
    defer std.mem.doNotOptimizeAway(&b2);
    const f = try lookupFn(*const fn (?*anyopaque, ?[*]u8, usize, ?[*]u8, usize) callconv(.c) i64, h, sym);
    return callNative(f, .{ try loadPtr(p1), if (b1.data.len == 0) null else b1.data.ptr, b1.data.len, if (b2.data.len == 0) null else b2.data.ptr, b2.data.len });
}
pub fn callPtrI64BufI64(h: i64, sym: []const u8, p1: i64, a: i64, b_in: anytype) KiranaError!i64 {
    const b = try extractBuf(b_in);
    defer std.mem.doNotOptimizeAway(&b);
    const f = try lookupFn(*const fn (?*anyopaque, i64, ?[*]u8, usize) callconv(.c) i64, h, sym);
    return callNative(f, .{ try loadPtr(p1), a, if (b.data.len == 0) null else b.data.ptr, b.data.len });
}
pub fn callPtrI64F64I64(h: i64, sym: []const u8, p1: i64, a: i64, val: anytype) KiranaError!i64 {
    const f = try lookupFn(*const fn (?*anyopaque, i64, f64) callconv(.c) i64, h, sym);
    return callNative(f, .{ try loadPtr(p1), a, rt.RtVal.from(val).asFloat() });
}
pub fn callPtrI64F64Ret(h: i64, sym: []const u8, p1: i64, a: i64) KiranaError!f64 {
    const f = try lookupFn(*const fn (?*anyopaque, i64) callconv(.c) f64, h, sym);
    return callNative(f, .{ try loadPtr(p1), a });
}
pub fn callPtrCStrBufI64(h: i64, sym: []const u8, p1: i64, s_in: anytype, b_in: anytype) KiranaError!i64 {
    const s = rt.kiranaToStr(s_in);
    const b = try extractBuf(b_in);
    defer std.mem.doNotOptimizeAway(&b);
    const f = try lookupFn(*const fn (?*anyopaque, [*:0]const u8, ?[*]u8, usize) callconv(.c) i64, h, sym);
    const z = try allocZ(s);
    defer std.heap.smp_allocator.free(z);
    return callNative(f, .{ try loadPtr(p1), z.ptr, if (b.data.len == 0) null else b.data.ptr, b.data.len });
}
pub fn callPtrCStrRet(h: i64, sym: []const u8, p1: i64) KiranaError![]const u8 {
    const f = try lookupFn(*const fn (?*anyopaque) callconv(.c) ?[*:0]const u8, h, sym);
    return dupeOwnedCstr(callNative(f, .{try loadPtr(p1)}));
}
pub fn callPtrI64_1(h: i64, sym: []const u8, p1: i64, a: i64) KiranaError!i64 {
    const f = try lookupFn(*const fn (?*anyopaque, i64) callconv(.c) i64, h, sym);
    return callNative(f, .{ try loadPtr(p1), a });
}
pub fn callPtrI64I64I64Buf(h: i64, sym: []const u8, p1: i64, a: i64, b: i64, c: i64, buf_in: anytype) KiranaError!i64 {
    const buf = try extractBuf(buf_in);
    defer std.mem.doNotOptimizeAway(&buf);
    const f = try lookupFn(*const fn (?*anyopaque, i64, i64, i64, ?[*]u8, usize) callconv(.c) i64, h, sym);
    return callNative(f, .{ try loadPtr(p1), a, b, c, if (buf.data.len == 0) null else buf.data.ptr, buf.data.len });
}
pub fn callPtrI64F64F64F64(h: i64, sym: []const u8, p1: i64, a: i64, x: anytype, y: anytype, z: anytype) KiranaError!i64 {
    const f = try lookupFn(*const fn (?*anyopaque, i64, f64, f64, f64) callconv(.c) i64, h, sym);
    return callNative(f, .{ try loadPtr(p1), a, rt.RtVal.from(x).asFloat(), rt.RtVal.from(y).asFloat(), rt.RtVal.from(z).asFloat() });
}

pub fn deinitFfi() void {
    if (is_wasm) return;
    lockFfi();
    defer unlockFfi();
    for (&libs) |*slot| {
        if (slot.lib != null) {
            slot.lib.?.close();
            slot.* = .{};
        }
    }
}
