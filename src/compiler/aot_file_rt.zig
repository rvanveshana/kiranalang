//! Embedded AOT File Handle Runtime (`kirana_aot_file_rt.zig`) for `kirana.files.File`.
//! Matches VM `src/vm/file_runtime.zig` semantics across Windows, Linux, and macOS.

const std = @import("std");
const builtin = @import("builtin");
const rt = @import("kirana_aot_rt.zig");
const RtVal = rt.RtVal;
const KiranaError = rt.KiranaError;

const is_wasm = builtin.os.tag == .freestanding;
const max_file_bytes: usize = 16 * 1024 * 1024;
const max_open_files: usize = 256;

const OpenSlot = struct {
    in_use: bool = false,
    file: std.Io.File = undefined,
    pos: u64 = 0,
    can_read: bool = false,
    can_write: bool = false,
    append: bool = false,
};

var slots: [max_open_files]OpenSlot = @splat(.{});
var slot_lock: std.atomic.Value(bool) = .init(false);

fn lockSlots() void {
    if (comptime is_wasm) return;
    var spins: u32 = 0;
    while (slot_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) {
        spins += 1;
        if (spins < 64) std.atomic.spinLoopHint() else std.Thread.yield() catch std.atomic.spinLoopHint();
    }
}

fn unlockSlots() void {
    slot_lock.store(false, .release);
}

fn slotIndex(handle_in: anytype) KiranaError!usize {
    const raw = RtVal.from(handle_in).asInt();
    if (raw <= 0 or raw > @as(i64, @intCast(max_open_files))) return rt.throwBuiltin("IoError", "invalid file handle");
    return @intCast(raw - 1);
}

pub fn fileOpen(path_in: anytype, mode_in: anytype) KiranaError!i64 {
    if (comptime is_wasm) return rt.throwBuiltin("IoError", "files unsupported on WASM");
    const sub_path = rt.kiranaToStr(path_in);
    const mode = rt.kiranaToStr(mode_in);
    if (sub_path.len == 0 or sub_path.len > 32768 or std.mem.indexOfScalar(u8, sub_path, 0) != null) {
        return rt.throwBuiltin("IoError", "invalid file path");
    }
    var can_read = false;
    var can_write = false;
    var append = false;
    var file: std.Io.File = undefined;
    if (std.mem.eql(u8, mode, "r") or std.mem.eql(u8, mode, "rt")) {
        can_read = true;
        file = std.Io.Dir.cwd().openFile(rt.kirana_io, sub_path, .{ .mode = .read_only }) catch return rt.throwBuiltin("IoError", "open failed");
    } else if (std.mem.eql(u8, mode, "r+") or std.mem.eql(u8, mode, "rt+")) {
        can_read = true;
        can_write = true;
        file = std.Io.Dir.cwd().openFile(rt.kirana_io, sub_path, .{ .mode = .read_write }) catch return rt.throwBuiltin("IoError", "open failed");
    } else if (std.mem.eql(u8, mode, "w") or std.mem.eql(u8, mode, "wt")) {
        can_write = true;
        file = std.Io.Dir.cwd().createFile(rt.kirana_io, sub_path, .{ .read = false, .truncate = true }) catch return rt.throwBuiltin("IoError", "open failed");
    } else if (std.mem.eql(u8, mode, "w+") or std.mem.eql(u8, mode, "wt+")) {
        can_read = true;
        can_write = true;
        file = std.Io.Dir.cwd().createFile(rt.kirana_io, sub_path, .{ .read = true, .truncate = true }) catch return rt.throwBuiltin("IoError", "open failed");
    } else if (std.mem.eql(u8, mode, "a") or std.mem.eql(u8, mode, "at")) {
        can_write = true;
        append = true;
        file = std.Io.Dir.cwd().createFile(rt.kirana_io, sub_path, .{ .read = false, .truncate = false }) catch return rt.throwBuiltin("IoError", "open failed");
    } else if (std.mem.eql(u8, mode, "a+") or std.mem.eql(u8, mode, "at+")) {
        can_read = true;
        can_write = true;
        append = true;
        file = std.Io.Dir.cwd().createFile(rt.kirana_io, sub_path, .{ .read = true, .truncate = false }) catch return rt.throwBuiltin("IoError", "open failed");
    } else if (std.mem.eql(u8, mode, "x") or std.mem.eql(u8, mode, "xt")) {
        can_write = true;
        file = std.Io.Dir.cwd().createFile(rt.kirana_io, sub_path, .{ .read = false, .truncate = false, .exclusive = true }) catch return rt.throwBuiltin("IoError", "open failed");
    } else if (std.mem.eql(u8, mode, "x+")) {
        can_read = true;
        can_write = true;
        file = std.Io.Dir.cwd().createFile(rt.kirana_io, sub_path, .{ .read = true, .truncate = false, .exclusive = true }) catch return rt.throwBuiltin("IoError", "open failed");
    } else {
        return rt.throwBuiltin("ValueError", "invalid file mode");
    }
    const start_pos: u64 = if (append) (file.length(rt.kirana_io) catch 0) else 0;
    lockSlots();
    defer unlockSlots();
    for (&slots, 0..) |*slot, i| {
        if (!slot.in_use) {
            slot.* = .{ .in_use = true, .file = file, .pos = start_pos, .can_read = can_read, .can_write = can_write, .append = append };
            return @intCast(i + 1);
        }
    }
    file.close(rt.kirana_io);
    return rt.throwBuiltin("IoError", "too many open files");
}

pub fn fileRead(handle_in: anytype, max_in: anytype) KiranaError![]const u8 {
    if (comptime is_wasm) return rt.throwBuiltin("IoError", "files unsupported on WASM");
    const idx = try slotIndex(handle_in);
    const limit_req = RtVal.from(max_in).asInt();
    lockSlots();
    if (!slots[idx].in_use or !slots[idx].can_read) {
        unlockSlots();
        return rt.throwBuiltin("IoError", "file not open for reading");
    }
    const file = slots[idx].file;
    var pos = slots[idx].pos;
    unlockSlots();
    var out: std.ArrayListUnmanaged(u8) = .empty;
    var chunk: [4096]u8 = undefined;
    const target_max: usize = if (limit_req <= 0) max_file_bytes else @min(@as(usize, @intCast(limit_req)), max_file_bytes);
    while (out.items.len < target_max) {
        const want = @min(chunk.len, target_max - out.items.len);
        const n = file.readPositional(rt.kirana_io, &.{chunk[0..want]}, pos) catch {
            out.deinit(std.heap.smp_allocator);
            return rt.throwBuiltin("IoError", "file read failed");
        };
        if (n == 0) break;
        out.appendSlice(std.heap.smp_allocator, chunk[0..n]) catch {
            out.deinit(std.heap.smp_allocator);
            return rt.throwBuiltin("MemoryError", "OOM");
        };
        pos += n;
    }
    lockSlots();
    if (slots[idx].in_use) slots[idx].pos = pos;
    unlockSlots();
    const owned = out.toOwnedSlice(std.heap.smp_allocator) catch return rt.throwBuiltin("MemoryError", "OOM");
    rt.trackBytes(owned);
    return owned;
}

pub fn fileReadline(handle_in: anytype) KiranaError![]const u8 {
    if (comptime is_wasm) return rt.throwBuiltin("IoError", "files unsupported on WASM");
    const idx = try slotIndex(handle_in);
    lockSlots();
    if (!slots[idx].in_use or !slots[idx].can_read) {
        unlockSlots();
        return rt.throwBuiltin("IoError", "file not open for reading");
    }
    const file = slots[idx].file;
    var pos = slots[idx].pos;
    unlockSlots();
    var out: std.ArrayListUnmanaged(u8) = .empty;
    var chunk: [512]u8 = undefined;
    while (out.items.len < max_file_bytes) {
        const n = file.readPositional(rt.kirana_io, &.{chunk[0..]}, pos) catch {
            out.deinit(std.heap.smp_allocator);
            return rt.throwBuiltin("IoError", "file readline failed");
        };
        if (n == 0) break;
        if (std.mem.indexOfScalar(u8, chunk[0..n], '\n')) |nl| {
            out.appendSlice(std.heap.smp_allocator, chunk[0 .. nl + 1]) catch {
                out.deinit(std.heap.smp_allocator);
                return rt.throwBuiltin("MemoryError", "OOM");
            };
            pos += nl + 1;
            break;
        }
        out.appendSlice(std.heap.smp_allocator, chunk[0..n]) catch {
            out.deinit(std.heap.smp_allocator);
            return rt.throwBuiltin("MemoryError", "OOM");
        };
        pos += n;
    }
    lockSlots();
    if (slots[idx].in_use) slots[idx].pos = pos;
    unlockSlots();
    const owned = out.toOwnedSlice(std.heap.smp_allocator) catch return rt.throwBuiltin("MemoryError", "OOM");
    rt.trackBytes(owned);
    return owned;
}

pub fn fileWrite(handle_in: anytype, text_in: anytype) KiranaError!i64 {
    if (comptime is_wasm) return rt.throwBuiltin("IoError", "files unsupported on WASM");
    const idx = try slotIndex(handle_in);
    const data = rt.kiranaToStr(text_in);
    lockSlots();
    if (!slots[idx].in_use or !slots[idx].can_write) {
        unlockSlots();
        return rt.throwBuiltin("IoError", "file not open for writing");
    }
    const file = slots[idx].file;
    var pos = if (slots[idx].append) (file.length(rt.kirana_io) catch slots[idx].pos) else slots[idx].pos;
    unlockSlots();
    var written: usize = 0;
    while (written < data.len) {
        const n = file.writePositional(rt.kirana_io, &.{data[written..]}, pos) catch return rt.throwBuiltin("IoError", "file write failed");
        if (n == 0) break;
        written += n;
        pos += n;
    }
    lockSlots();
    if (slots[idx].in_use) slots[idx].pos = pos;
    unlockSlots();
    return @intCast(written);
}

pub fn fileFlush(handle_in: anytype) KiranaError!void {
    if (comptime is_wasm) return;
    const idx = try slotIndex(handle_in);
    lockSlots();
    const ok = slots[idx].in_use;
    const file = slots[idx].file;
    unlockSlots();
    if (!ok) return rt.throwBuiltin("IoError", "file closed");
    file.sync(rt.kirana_io) catch {};
}

pub fn fileSeek(handle_in: anytype, offset_in: anytype) KiranaError!i64 {
    if (comptime is_wasm) return rt.throwBuiltin("IoError", "files unsupported on WASM");
    const idx = try slotIndex(handle_in);
    const off = RtVal.from(offset_in).asInt();
    if (off < 0) return rt.throwBuiltin("ValueError", "negative seek offset");
    lockSlots();
    defer unlockSlots();
    if (!slots[idx].in_use) return rt.throwBuiltin("IoError", "file closed");
    slots[idx].pos = @intCast(off);
    return off;
}

pub fn fileTell(handle_in: anytype) KiranaError!i64 {
    if (comptime is_wasm) return rt.throwBuiltin("IoError", "files unsupported on WASM");
    const idx = try slotIndex(handle_in);
    lockSlots();
    defer unlockSlots();
    if (!slots[idx].in_use) return rt.throwBuiltin("IoError", "file closed");
    return @intCast(slots[idx].pos);
}

pub fn fileClose(handle_in: anytype) void {
    if (comptime is_wasm) return;
    const raw = RtVal.from(handle_in).asInt();
    if (raw <= 0 or raw > @as(i64, @intCast(max_open_files))) return;
    const idx: usize = @intCast(raw - 1);
    lockSlots();
    if (!slots[idx].in_use) {
        unlockSlots();
        return;
    }
    const file = slots[idx].file;
    slots[idx] = .{};
    unlockSlots();
    file.close(rt.kirana_io);
}

var stdout_probe_state: u8 = 0;

pub fn hasLiveStdout() bool {
    if (comptime builtin.os.tag != .windows) return true;
    const win32 = struct {
        extern "kernel32" fn GetStdHandle(nStdHandle: u32) callconv(.winapi) ?*anyopaque;
        extern "kernel32" fn GetFileType(hFile: ?*anyopaque) callconv(.winapi) u32;
    };
    const st = @atomicLoad(u8, &stdout_probe_state, .acquire);
    if (st != 0) return st == 1;
    const h = win32.GetStdHandle(0xFFFFFFF5);
    const invalid: ?*anyopaque = @ptrFromInt(std.math.maxInt(usize));
    const ok = (h != null and h != invalid and win32.GetFileType(h) != 0);
    @atomicStore(u8, &stdout_probe_state, if (ok) 1 else 2, .release);
    return ok;
}

pub fn writeSafeStdout(s: []const u8) void {
    if (comptime is_wasm) return;
    if (s.len == 0) return;
    if (!hasLiveStdout()) {
        const net_rt = @import("kirana_aot_net_http_rt.zig");
        const log_v = net_rt.envGet("KIRANA_LOG_FILE");
        if (log_v == .str_v and log_v.str_v.len > 0) {
            const log_p = log_v.str_v;
            if (std.Io.Dir.cwd().openFile(rt.kirana_io, log_p, .{ .mode = .read_write })) |f| {
                defer f.close(rt.kirana_io);
                const end_pos = f.length(rt.kirana_io) catch 0;
                _ = f.writePositional(rt.kirana_io, &.{s}, end_pos) catch {};
            } else |_| {
                std.Io.Dir.cwd().writeFile(rt.kirana_io, .{ .sub_path = log_p, .data = s }) catch {};
            }
        }
        return;
    }
    var stdout_file = std.Io.File.stdout();
    var buf: [512]u8 = undefined;
    var w = stdout_file.writer(rt.kirana_io, &buf);
    w.interface.writeAll(s) catch {};
    w.interface.flush() catch {};
}

pub const DType = enum(u8) {
    u8 = 0,
    i32 = 1,
    i64 = 2,
    f32 = 3,
    f64 = 4,

    pub fn elemSize(self: DType) usize {
        return switch (self) {
            .u8 => 1,
            .i32, .f32 => 4,
            .i64, .f64 => 8,
        };
    }

    pub fn parse(s: []const u8) DType {
        if (std.mem.eql(u8, s, "u8")) return .u8;
        if (std.mem.eql(u8, s, "i32")) return .i32;
        if (std.mem.eql(u8, s, "i64")) return .i64;
        return if (std.mem.eql(u8, s, "f32")) .f32 else .f64;
    }
};

pub const RtBuf = struct {
    dtype: DType,
    len: usize,
    data: []u8,

    pub fn alloc(dtype_s: []const u8, count_in: anytype) *RtBuf {
        const a = rt.allocator();
        const dt = DType.parse(dtype_s);
        const cnt: usize = @intCast(@max(0, RtVal.from(count_in).asInt()));
        const bytes = a.alloc(u8, cnt * dt.elemSize()) catch @panic("OOM");
        @memset(bytes, 0);
        const self = a.create(RtBuf) catch @panic("OOM");
        self.* = .{ .dtype = dt, .len = cnt, .data = bytes };
        rt.trackObject(self, .buf);
        return self;
    }

    pub fn fromString(s: []const u8) *RtBuf {
        const b = alloc("u8", @as(i64, @intCast(s.len)));
        @memcpy(b.data, s);
        return b;
    }

    fn unwrap(v: anytype) *RtBuf {
        return if (@TypeOf(v) == *RtBuf) v else if (@TypeOf(v) == *const RtBuf) @constCast(v) else v.buf_v;
    }

    pub fn toString(v: anytype) []const u8 {
        return unwrap(v).data;
    }

    pub fn fill(v: anytype, val: anytype) void {
        const self = unwrap(v);
        const rv = RtVal.from(val);
        switch (self.dtype) {
            .f64 => @memset(@as([*]align(1) f64, @ptrCast(self.data.ptr))[0..self.len], rv.asFloat()),
            .f32 => @memset(@as([*]align(1) f32, @ptrCast(self.data.ptr))[0..self.len], @floatCast(rv.asFloat())),
            .i64 => @memset(@as([*]align(1) i64, @ptrCast(self.data.ptr))[0..self.len], rv.asInt()),
            .i32 => @memset(@as([*]align(1) i32, @ptrCast(self.data.ptr))[0..self.len], @intCast(rv.asInt())),
            .u8 => @memset(self.data[0..self.len], @intCast(rv.asInt() & 0xff)),
        }
    }

    pub fn dot(a_in: anytype, b_in: anytype) f64 {
        const a = unwrap(a_in);
        const b = unwrap(b_in);
        const n = @min(a.len, b.len);
        var acc: f64 = 0.0;
        if (a.dtype == .f64 and b.dtype == .f64) {
            for (@as([*]align(1) const f64, @ptrCast(a.data.ptr))[0..n], @as([*]align(1) const f64, @ptrCast(b.data.ptr))[0..n]) |x, y| acc += x * y;
        } else if (a.dtype == .f32 and b.dtype == .f32) {
            for (@as([*]align(1) const f32, @ptrCast(a.data.ptr))[0..n], @as([*]align(1) const f32, @ptrCast(b.data.ptr))[0..n]) |x, y| acc += @as(f64, x) * @as(f64, y);
        } else if (a.dtype == .i64 and b.dtype == .i64) {
            for (0..n) |i| acc += @floatFromInt(std.mem.readInt(i64, a.data[i * 8 ..][0..8], .little) *% std.mem.readInt(i64, b.data[i * 8 ..][0..8], .little));
        } else {
            for (0..n) |i| acc += @floatFromInt(@as(i64, a.data[i]) * @as(i64, b.data[i]));
        }
        return acc;
    }

    pub fn sum(v: anytype) f64 {
        const self = unwrap(v);
        var acc: f64 = 0.0;
        switch (self.dtype) {
            .f64 => for (@as([*]align(1) const f64, @ptrCast(self.data.ptr))[0..self.len]) |x| {
                acc += x;
            },
            .f32 => for (@as([*]align(1) const f32, @ptrCast(self.data.ptr))[0..self.len]) |x| {
                acc += @as(f64, x);
            },
            .i32 => for (0..self.len) |i| {
                acc += @floatFromInt(std.mem.readInt(i32, self.data[i * 4 ..][0..4], .little));
            },
            .i64 => for (0..self.len) |i| {
                acc += @floatFromInt(std.mem.readInt(i64, self.data[i * 8 ..][0..8], .little));
            },
            .u8 => for (self.data[0..self.len]) |x| {
                acc += @floatFromInt(x);
            },
        }
        return acc;
    }
};

pub fn bufGet(b_in: anytype, idx_in: anytype) KiranaError!RtVal {
    const b: *RtBuf = if (@TypeOf(b_in) == *RtBuf) b_in else if (@TypeOf(b_in) == RtVal and b_in == .buf_v) b_in.buf_v else return rt.throwBuiltin("TypeError", "expected buffer");
    const i_raw = RtVal.from(idx_in).asInt();
    if (i_raw < 0 or @as(usize, @intCast(i_raw)) >= b.len) return rt.throwBuiltin("IndexError", "buffer index out of range");
    const i: usize = @intCast(i_raw);
    return switch (b.dtype) {
        .u8 => .{ .int_v = b.data[i] },
        .i32 => .{ .int_v = std.mem.readInt(i32, b.data[i * 4 ..][0..4], .little) },
        .i64 => .{ .int_v = std.mem.readInt(i64, b.data[i * 8 ..][0..8], .little) },
        .f32 => .{ .float_v = @as([*]align(1) const f32, @ptrCast(b.data.ptr))[i] },
        .f64 => .{ .float_v = @as([*]align(1) const f64, @ptrCast(b.data.ptr))[i] },
    };
}

pub fn bufSet(b_in: anytype, idx_in: anytype, v_in: anytype) KiranaError!void {
    const b: *RtBuf = if (@TypeOf(b_in) == *RtBuf) b_in else if (@TypeOf(b_in) == RtVal and b_in == .buf_v) b_in.buf_v else return rt.throwBuiltin("TypeError", "expected buffer");
    const i_raw = RtVal.from(idx_in).asInt();
    if (i_raw < 0 or @as(usize, @intCast(i_raw)) >= b.len) return rt.throwBuiltin("IndexError", "buffer index out of range");
    const i: usize = @intCast(i_raw);
    const rv = RtVal.from(v_in);
    switch (b.dtype) {
        .u8 => b.data[i] = @intCast(rv.asInt() & 0xff),
        .i32 => std.mem.writeInt(i32, b.data[i * 4 ..][0..4], @intCast(rv.asInt()), .little),
        .i64 => std.mem.writeInt(i64, b.data[i * 8 ..][0..8], rv.asInt(), .little),
        .f32 => @as([*]align(1) f32, @ptrCast(b.data.ptr))[i] = @floatCast(rv.asFloat()),
        .f64 => @as([*]align(1) f64, @ptrCast(b.data.ptr))[i] = rv.asFloat(),
    }
}
