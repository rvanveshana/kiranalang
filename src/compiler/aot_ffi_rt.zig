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

const max_libs: usize = 64;
var libs: [max_libs]?NativeLib = @splat(null);
var ffi_lock: std.atomic.Value(bool) = .init(false);

fn lockFfi() void {
    while (ffi_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
}
fn unlockFfi() void {
    ffi_lock.store(false, .release);
}

pub fn open(path: []const u8) KiranaError!i64 {
    if (is_wasm) return rt.throwBuiltin("IoError", "FFI unsupported on WASM");
    const lib = NativeLib.open(path) catch return rt.throwBuiltin("IoError", "failed to load dynamic library");
    lockFfi();
    defer unlockFfi();
    for (&libs, 0..) |*slot, i| if (slot.* == null) {
        slot.* = lib;
        return @intCast(i);
    };
    var tmp = lib;
    tmp.close();
    return rt.throwBuiltin("IoError", "too many open FFI libraries");
}

pub fn close(handle: i64) void {
    if (is_wasm or handle < 0 or handle >= max_libs) return;
    lockFfi();
    defer unlockFfi();
    const idx: usize = @intCast(handle);
    if (libs[idx]) |*lib| {
        lib.close();
        libs[idx] = null;
    }
}

pub fn closeAny(x: anytype) void {
    const T = @TypeOf(x);
    if (T == i64) close(x) else if (T == rt.RtVal) close(x.asInt()) else x.close();
}

fn lookupFn(comptime T: type, handle: i64, sym: []const u8) KiranaError!T {
    if (is_wasm or handle < 0 or handle >= max_libs) return rt.throwBuiltin("IoError", "invalid FFI handle");
    const idx: usize = @intCast(handle);
    if (libs[idx] == null) return rt.throwBuiltin("IoError", "closed FFI handle");
    var zbuf: [256]u8 = undefined;
    if (sym.len >= zbuf.len) return rt.throwBuiltin("ValueError", "symbol too long");
    @memcpy(zbuf[0..sym.len], sym);
    zbuf[sym.len] = 0;
    const zname: [:0]const u8 = zbuf[0..sym.len :0];
    return libs[idx].?.lookup(T, zname) orelse rt.throwBuiltin("AttributeError", "FFI symbol not found");
}

pub fn hasSymbol(handle: i64, sym: []const u8) bool {
    _ = lookupFn(*const anyopaque, handle, sym) catch return false;
    return true;
}

pub fn callI64_1(h: i64, sym: []const u8, a: i64) KiranaError!i64 {
    const f = try lookupFn(*const fn (i64) callconv(.c) i64, h, sym);
    return f(a);
}
pub fn callI64_2(h: i64, sym: []const u8, a: i64, b: i64) KiranaError!i64 {
    const f = try lookupFn(*const fn (i64, i64) callconv(.c) i64, h, sym);
    return f(a, b);
}
pub fn callF64_2(h: i64, sym: []const u8, a: f64, b: f64) KiranaError!f64 {
    const f = try lookupFn(*const fn (f64, f64) callconv(.c) f64, h, sym);
    return f(a, b);
}
pub fn callCstrI64(h: i64, sym: []const u8, s: []const u8) KiranaError!i64 {
    const f = try lookupFn(*const fn ([*:0]const u8) callconv(.c) i64, h, sym);
    const z = std.heap.smp_allocator.dupeZ(u8, s) catch return rt.throwBuiltin("MemoryError", "OOM");
    defer std.heap.smp_allocator.free(z);
    return f(z.ptr);
}
pub fn callBufI64(h: i64, sym: []const u8, b: *RtBuf) KiranaError!i64 {
    const f = try lookupFn(*const fn (?[*]u8, usize, u8) callconv(.c) i64, h, sym);
    return f(if (b.data.len == 0) null else b.data.ptr, b.len, @backingInt(b.dtype));
}
pub fn callBufF64(h: i64, sym: []const u8, b: *RtBuf) KiranaError!f64 {
    const f = try lookupFn(*const fn (?[*]u8, usize, u8) callconv(.c) f64, h, sym);
    return f(if (b.data.len == 0) null else b.data.ptr, b.len, @backingInt(b.dtype));
}
pub fn callBuf2I64(h: i64, sym: []const u8, a: *RtBuf, b: *RtBuf) KiranaError!i64 {
    const f = try lookupFn(*const fn (?[*]u8, usize, u8, ?[*]u8, usize, u8) callconv(.c) i64, h, sym);
    return f(if (a.data.len == 0) null else a.data.ptr, a.len, @backingInt(a.dtype), if (b.data.len == 0) null else b.data.ptr, b.len, @backingInt(b.dtype));
}

pub fn deinitFfi() void {
    if (is_wasm) return;
    for (0..max_libs) |i| close(@intCast(i));
}
