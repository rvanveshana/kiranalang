//! Cross-platform C-ABI Foreign Function Interface (`kirana.ffi`).
//! Allows external native libraries (DB drivers, tensor/GPU kernels, UI bindings)
//! to be loaded at runtime with zero-copy access to Kirana ManagedBuffers.

const std = @import("std");
const builtin = @import("builtin");
const is_freestanding = builtin.os.tag == .freestanding;
const Value = @import("kirana_vm_value").Value;
const Error = @import("errors.zig").RuntimeError;
const buffers = @import("buffer_runtime.zig");

const WinDynLib = struct {
    handle: std.os.windows.HMODULE,

    extern "kernel32" fn LoadLibraryW(lpLibFileName: [*:0]const u16) callconv(.winapi) ?std.os.windows.HMODULE;
    extern "kernel32" fn FreeLibrary(hLibModule: std.os.windows.HMODULE) callconv(.winapi) std.os.windows.BOOL;
    extern "kernel32" fn GetProcAddress(hModule: std.os.windows.HMODULE, lpProcName: [*:0]const u8) callconv(.winapi) ?std.os.windows.FARPROC;

    pub fn open(path: []const u8) Error!WinDynLib {
        var wide_buf: [4096:0]u16 = undefined;
        const wide_len = std.unicode.utf8ToUtf16Le(&wide_buf, path) catch return error.IoError;
        wide_buf[wide_len] = 0;
        const h = LoadLibraryW(wide_buf[0..wide_len :0]) orelse return error.IoError;
        return .{ .handle = h };
    }

    pub fn close(self: *WinDynLib) void {
        _ = FreeLibrary(self.handle);
    }

    pub fn lookup(self: *WinDynLib, comptime T: type, name: [:0]const u8) ?T {
        const proc = GetProcAddress(self.handle, name.ptr) orelse return null;
        return @ptrCast(@alignCast(proc));
    }
};

pub const NativeLib = if (is_freestanding)
    struct {
        pub fn open(_: []const u8) Error!@This() {
            return error.IoError;
        }
        pub fn close(_: *@This()) void {}
        pub fn lookup(_: *@This(), comptime T: type, _: [:0]const u8) ?T {
            return null;
        }
    }
else if (builtin.os.tag == .windows)
    WinDynLib
else
    std.DynLib;

const FnI64_1 = *const fn (i64) callconv(.c) i64;
const FnI64_2 = *const fn (i64, i64) callconv(.c) i64;
const FnF64_2 = *const fn (f64, f64) callconv(.c) f64;
const FnCStrI64 = *const fn ([*:0]const u8) callconv(.c) i64;
const FnBufI64 = *const fn (?[*]u8, usize, u8) callconv(.c) i64;
const FnBufF64 = *const fn (?[*]u8, usize, u8) callconv(.c) f64;
const FnBuf2I64 = *const fn (?[*]u8, usize, ?[*]u8, usize, u8) callconv(.c) i64;

fn validateName(name: []const u8) Error!void {
    if (name.len == 0 or name.len > 255 or std.mem.indexOfScalar(u8, name, 0) != null) return error.IoError;
}

fn toNumF64(val: Value) Error!f64 {
    if (val.isFloat()) return val.asFloat();
    if (val.isInt()) return @floatFromInt(val.asInt());
    return error.TypeGuardFailed;
}

const max_ffi_libs: usize = 256;
const max_cached_syms: usize = 16;
const SymEntry = struct {
    len: u8 = 0,
    name: [64]u8 = undefined,
    ptr: ?*const anyopaque = null,
};
const FfiSlot = struct {
    in_use: bool = false,
    closing: bool = false,
    owner: usize = 0,
    refs: u32 = 0,
    in_flight: u32 = 0,
    path_len: u16 = 0,
    path_buf: [512]u8 = undefined,
    lib: NativeLib = undefined,
    syms: [max_cached_syms]SymEntry = @splat(.{}),
    sym_next: usize = 0,
    fn matches(self: *const FfiSlot, owner: usize, p: []const u8) bool {
        return self.in_use and !self.closing and self.owner == owner and self.path_len == p.len and std.mem.eql(u8, self.path_buf[0..self.path_len], p);
    }
};
var ffi_slots: [max_ffi_libs]FfiSlot = @splat(.{});
var ffi_lock: if (is_freestanding) u8 else std.atomic.Value(u32) = if (is_freestanding) 0 else std.atomic.Value(u32).init(0);

fn lockLibs() void {
    if (comptime is_freestanding) return;
    while (ffi_lock.cmpxchgWeak(0, 1, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
}
fn unlockLibs() void {
    if (comptime is_freestanding) return;
    ffi_lock.store(0, .release);
}

fn tryOpenCandidate(buf: []u8, dir: []const u8, file: []const u8) ?NativeLib {
    const sep = if (dir.len == 0 or dir[dir.len - 1] == '/' or dir[dir.len - 1] == '\\') "" else "/";
    const full = std.fmt.bufPrint(buf, "{s}{s}{s}", .{ dir, sep, file }) catch return null;
    return NativeLib.open(full) catch null;
}

fn openWithDiscovery(vm: anytype, raw_path: []const u8) Error!NativeLib {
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
    const cand1 = if (has_ext) raw_path else std.fmt.bufPrint(&fname_buf, "{s}{s}{s}", .{ prefix, raw_path, ext }) catch return error.IoError;
    const cand2: ?[]const u8 = if (!has_ext and prefix.len > 0) (std.fmt.bufPrint(&fname2_buf, "{s}{s}", .{ raw_path, ext }) catch null) else null;
    if (!has_sep) {
        if (NativeLib.open(cand1)) |lib| return lib else |_| {}
        if (cand2) |c2| if (NativeLib.open(c2)) |lib| return lib else |_| {};
    }
    var pbuf: [2048]u8 = undefined;
    // 1. Executable directory and adjacent lib/ folders
    var exe_buf: [1024]u8 = undefined;
    if (vm.host_io) |io| {
        if (std.process.executableDirPath(io, &exe_buf)) |exe_len| {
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
    // 2. KIRANA_LIB_DIRS environment variable
    if (!is_freestanding) {
        if (vm.environ.getAlloc(vm.allocator, "KIRANA_LIB_DIRS")) |env_dirs| {
            defer vm.allocator.free(env_dirs);
            const delim: u8 = if (builtin.os.tag == .windows) ';' else ':';
            var it = std.mem.splitScalar(u8, env_dirs, delim);
            while (it.next()) |raw_dir| {
                const dir = std.mem.trim(u8, raw_dir, " \t\"");
                if (dir.len == 0) continue;
                const subs = [_][]const u8{ "", "/../dist/lib", "/../zig-out/bin", "/../zig-out/lib" };
                for (subs) |sub| {
                    var dbuf: [1200]u8 = undefined;
                    const d = std.fmt.bufPrint(&dbuf, "{s}{s}", .{ dir, sub }) catch continue;
                    if (tryOpenCandidate(&pbuf, d, cand1)) |lib| return lib;
                    if (cand2) |c2| if (tryOpenCandidate(&pbuf, d, c2)) |lib| return lib;
                }
            }
        } else |_| {}
    }
    // 3. CWD & standard KEP-003 sibling package layouts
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
    return error.IoError;
}

pub fn open(vm: anytype, path: []const u8) Error!Value {
    if (is_freestanding) return error.IoError;
    if (path.len == 0 or path.len > 4096 or std.mem.indexOfScalar(u8, path, 0) != null) return error.IoError;
    const owner = vm.resourceOwnerId();
    if (path.len <= 512) {
        lockLibs();
        for (&ffi_slots, 0..) |*slot, idx| {
            if (slot.matches(owner, path)) {
                slot.refs +|= 1;
                unlockLibs();
                return Value.tryFromInt(@intCast(idx)) catch return error.IntegerOutOfRange;
            }
        }
        unlockLibs();
    }
    var lib = try openWithDiscovery(vm, path);
    errdefer lib.close();
    lockLibs();
    defer unlockLibs();
    if (path.len <= 512) {
        for (&ffi_slots, 0..) |*slot, idx| {
            if (slot.matches(owner, path)) {
                slot.refs +|= 1;
                lib.close();
                return Value.tryFromInt(@intCast(idx)) catch return error.IntegerOutOfRange;
            }
        }
    }
    for (&ffi_slots, 0..) |*slot, idx| {
        if (!slot.in_use) {
            slot.* = .{ .in_use = true, .owner = owner, .refs = 1, .lib = lib };
            if (path.len <= 512) {
                @memcpy(slot.path_buf[0..path.len], path);
                slot.path_len = @intCast(path.len);
            }
            return Value.tryFromInt(@intCast(idx)) catch return error.IntegerOutOfRange;
        }
    }
    return error.OutOfMemory;
}

pub fn close(_: anytype, handle: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    if (!handle.isInt()) return error.TypeGuardFailed;
    const raw = handle.asInt();
    if (raw < 0 or raw >= @as(i64, @intCast(max_ffi_libs))) return error.InvalidIndex;
    const idx: usize = @intCast(raw);
    lockLibs();
    if (!ffi_slots[idx].in_use) {
        unlockLibs();
        return error.InvalidIndex;
    }
    if (ffi_slots[idx].refs > 1) {
        ffi_slots[idx].refs -= 1;
        unlockLibs();
        return Value.nil();
    }
    if (ffi_slots[idx].in_flight > 0) {
        ffi_slots[idx].closing = true;
        ffi_slots[idx].refs = 0;
        unlockLibs();
        return Value.nil();
    }
    var lib = ffi_slots[idx].lib;
    ffi_slots[idx] = .{};
    unlockLibs();
    lib.close();
    return Value.nil();
}

pub fn closeOwned(vm: anytype) void {
    if (is_freestanding) return;
    @import("ffi_pointers.zig").closeOwned(vm);
    const owner = @intFromPtr(vm);
    var to_close: [max_ffi_libs]NativeLib = undefined;
    var count: usize = 0;
    lockLibs();
    for (&ffi_slots) |*slot| {
        if (slot.in_use and slot.owner == owner) {
            if (slot.in_flight > 0) {
                slot.closing = true;
                slot.refs = 0;
            } else {
                to_close[count] = slot.lib;
                count += 1;
                slot.* = .{};
            }
        }
    }
    unlockLibs();
    for (to_close[0..count]) |*lib| lib.close();
}

pub fn resolveLib(_: anytype, handle: Value) Error!*NativeLib {
    if (is_freestanding) return error.IoError;
    if (!handle.isInt()) return error.TypeGuardFailed;
    const raw = handle.asInt();
    if (raw < 0 or raw >= @as(i64, @intCast(max_ffi_libs))) return error.InvalidIndex;
    const idx: usize = @intCast(raw);
    lockLibs();
    defer unlockLibs();
    return if (ffi_slots[idx].in_use and !ffi_slots[idx].closing) &ffi_slots[idx].lib else error.IoError;
}

pub fn lookupSymbol(comptime FnType: type, lib: *NativeLib, symbol: []const u8) Error!FnType {
    try validateName(symbol);
    const slot: *FfiSlot = @fieldParentPtr("lib", lib);
    lockLibs();
    if (symbol.len <= 64) {
        for (slot.syms) |entry| {
            if (entry.ptr != null and entry.len == symbol.len and std.mem.eql(u8, entry.name[0..entry.len], symbol)) {
                unlockLibs();
                return @ptrCast(@alignCast(entry.ptr.?));
            }
        }
    }
    var zbuf: [256:0]u8 = undefined;
    @memcpy(zbuf[0..symbol.len], symbol);
    zbuf[symbol.len] = 0;
    const raw_ptr = lib.lookup(*const anyopaque, zbuf[0..symbol.len :0]) orelse {
        unlockLibs();
        return error.IoError;
    };
    if (symbol.len <= 64) {
        const dst = &slot.syms[slot.sym_next];
        slot.sym_next = (slot.sym_next + 1) % max_cached_syms;
        @memcpy(dst.name[0..symbol.len], symbol);
        dst.len = @intCast(symbol.len);
        dst.ptr = raw_ptr;
    }
    unlockLibs();
    return @ptrCast(@alignCast(raw_ptr));
}

pub fn hasSymbol(vm: anytype, handle: Value, symbol: []const u8) Error!Value {
    if (is_freestanding) return Value.fromBool(false);
    const lib = try resolveLib(vm, handle);
    try validateName(symbol);
    var zbuf: [256:0]u8 = undefined;
    @memcpy(zbuf[0..symbol.len], symbol);
    zbuf[symbol.len] = 0;
    const found = lib.lookup(*const anyopaque, zbuf[0..symbol.len :0]) != null;
    return Value.fromBool(found);
}

pub fn callI64_1(vm: anytype, handle: Value, symbol: []const u8, a: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    if (!a.isInt()) return error.TypeGuardFailed;
    const lib = try resolveLib(vm, handle);
    const func = try lookupSymbol(FnI64_1, lib, symbol);
    return Value.tryFromInt(func(a.asInt())) catch return error.IntegerOutOfRange;
}

pub fn callI64_2(vm: anytype, handle: Value, symbol: []const u8, a: Value, b: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    if (!a.isInt() or !b.isInt()) return error.TypeGuardFailed;
    const lib = try resolveLib(vm, handle);
    const func = try lookupSymbol(FnI64_2, lib, symbol);
    return Value.tryFromInt(func(a.asInt(), b.asInt())) catch return error.IntegerOutOfRange;
}

pub fn callF64_2(vm: anytype, handle: Value, symbol: []const u8, a: Value, b: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    const lib = try resolveLib(vm, handle);
    const func = try lookupSymbol(FnF64_2, lib, symbol);
    return Value.fromFloat(func(try toNumF64(a), try toNumF64(b)));
}

pub fn callCStrI64(vm: anytype, handle: Value, symbol: []const u8, text: []const u8) Error!Value {
    if (is_freestanding) return error.IoError;
    if (std.mem.indexOfScalar(u8, text, 0) != null) return error.IoError;
    const lib = try resolveLib(vm, handle);
    const func = try lookupSymbol(FnCStrI64, lib, symbol);
    const zstr = vm.allocator.alloc(u8, text.len + 1) catch return error.OutOfMemory;
    defer vm.allocator.free(zstr);
    @memcpy(zstr[0..text.len], text);
    zstr[text.len] = 0;
    return Value.tryFromInt(func(@ptrCast(zstr.ptr))) catch return error.IntegerOutOfRange;
}

pub fn callBufI64(vm: anytype, handle: Value, symbol: []const u8, buf_handle: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    const lib = try resolveLib(vm, handle);
    const buf = try buffers.resolve(vm, buf_handle);
    const func = try lookupSymbol(FnBufI64, lib, symbol);
    const ptr: ?[*]u8 = if (buf.data.len == 0) null else buf.data.ptr;
    return Value.tryFromInt(func(ptr, buf.len, @backingInt(buf.dtype))) catch return error.IntegerOutOfRange;
}

pub fn callBufF64(vm: anytype, handle: Value, symbol: []const u8, buf_handle: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    const lib = try resolveLib(vm, handle);
    const buf = try buffers.resolve(vm, buf_handle);
    const func = try lookupSymbol(FnBufF64, lib, symbol);
    const ptr: ?[*]u8 = if (buf.data.len == 0) null else buf.data.ptr;
    return Value.fromFloat(func(ptr, buf.len, @backingInt(buf.dtype)));
}

pub fn callBuf2I64(vm: anytype, handle: Value, symbol: []const u8, a_handle: Value, b_handle: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    const lib = try resolveLib(vm, handle);
    const a = try buffers.resolve(vm, a_handle);
    const b = try buffers.resolve(vm, b_handle);
    if (a.dtype != b.dtype) return error.TypeGuardFailed;
    const func = try lookupSymbol(FnBuf2I64, lib, symbol);
    const a_ptr: ?[*]u8 = if (a.data.len == 0) null else a.data.ptr;
    const b_ptr: ?[*]u8 = if (b.data.len == 0) null else b.data.ptr;
    return Value.tryFromInt(func(a_ptr, a.len, b_ptr, b.len, @backingInt(a.dtype))) catch return error.IntegerOutOfRange;
}
