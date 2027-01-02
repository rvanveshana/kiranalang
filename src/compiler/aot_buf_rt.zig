//! Embedded AOT Typed Buffer & Safe Stdout Runtime (`kirana_aot_buf_rt.zig`).
//! Always lightweight (zero sockets/TLS/process/thread/file-table dependencies).

const std = @import("std");
const builtin = @import("builtin");
const rt = @import("kirana_aot_rt.zig");
const RtVal = rt.RtVal;
const KiranaError = rt.KiranaError;
const is_wasm = builtin.os.tag == .freestanding;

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
        if (rt.kirana_log_file) |log_p| {
            if (log_p.len > 0) {
                if (std.Io.Dir.cwd().openFile(rt.kirana_io, log_p, .{ .mode = .read_write })) |f| {
                    defer f.close(rt.kirana_io);
                    const end_pos = f.length(rt.kirana_io) catch 0;
                    _ = f.writePositional(rt.kirana_io, &.{s}, end_pos) catch {};
                } else |_| {
                    std.Io.Dir.cwd().writeFile(rt.kirana_io, .{ .sub_path = log_p, .data = s }) catch {};
                }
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
        if (std.mem.eql(u8, s, "u8") or std.mem.eql(u8, s, "bytes")) return .u8;
        if (std.mem.eql(u8, s, "i32")) return .i32;
        if (std.mem.eql(u8, s, "i64")) return .i64;
        return if (std.mem.eql(u8, s, "f32")) .f32 else .f64;
    }

    pub fn name(self: DType) []const u8 {
        return switch (self) {
            .u8 => "u8",
            .i32 => "i32",
            .i64 => "i64",
            .f32 => "f32",
            .f64 => "f64",
        };
    }
};

pub const RtBuf = struct {
    gc: rt.GcHeader = .{ .kind = .buf },
    dtype: DType,
    len: usize,
    data: []u8,

    pub fn alloc(dtype_in: anytype, count_in: anytype) *RtBuf {
        const a = rt.allocator();
        const dt = DType.parse(rt.kiranaToStr(dtype_in));
        const cnt: usize = @intCast(@max(0, RtVal.from(count_in).asInt()));
        const byte_len = cnt * dt.elemSize();
        rt.gcMaybeCollect(@sizeOf(RtBuf) + byte_len);
        const bytes = a.alloc(u8, byte_len) catch @panic("OOM");
        @memset(bytes, 0);
        const self = a.create(RtBuf) catch @panic("OOM");
        self.* = .{ .dtype = dt, .len = cnt, .data = bytes };
        rt.gcRegisterObj(@intFromPtr(self), &self.gc, .buf, @sizeOf(RtBuf) + byte_len);
        return self;
    }

    pub fn fromString(s_in: anytype) *RtBuf {
        const s = rt.kiranaToStr(s_in);
        const b = alloc("u8", @as(i64, @intCast(s.len)));
        @memcpy(b.data, s);
        return b;
    }

    fn unwrap(v: anytype) *RtBuf {
        return if (@TypeOf(v) == *RtBuf) v else if (@TypeOf(v) == *const RtBuf) @constCast(v) else v.buf_v;
    }

    pub fn toString(v: anytype) []const u8 {
        return rt.dupeTracked(unwrap(v).data);
    }

    pub fn dtypeName(v: anytype) []const u8 {
        return unwrap(v).dtype.name();
    }

    pub fn free(v: anytype) RtVal {
        if (is_wasm) return .none;
        const b: *RtBuf = if (@TypeOf(v) == *RtBuf) v else if (@TypeOf(v) == *const RtBuf) @constCast(v) else blk: {
            const rv = RtVal.from(v);
            if (rv != .buf_v) return .none;
            break :blk rv.buf_v;
        };
        if (b.data.len > 0) {
            const old_len = b.data.len;
            std.heap.smp_allocator.free(b.data);
            b.data = &.{};
            b.len = 0;
            rt.gcNoteBufFreed(&b.gc, old_len);
        }
        return .none;
    }

    pub fn slice(v: anytype, start_in: anytype, end_in: anytype) KiranaError!*RtBuf {
        const self = unwrap(v);
        const raw_start = RtVal.from(start_in).asInt();
        const raw_end = RtVal.from(end_in).asInt();
        const len_i: i64 = @intCast(self.len);
        const s_i = @max(0, @min(raw_start, len_i));
        const e_i = @max(s_i, @min(raw_end, len_i));
        const s: usize = @intCast(s_i);
        const e: usize = @intCast(e_i);
        const out_len = e - s;
        const es = self.dtype.elemSize();
        const out = alloc(self.dtype.name(), @as(i64, @intCast(out_len)));
        if (out_len > 0) @memcpy(out.data, self.data[s * es .. e * es]);
        return out;
    }

    pub fn concat(a_in: anytype, b_in: anytype) KiranaError!*RtBuf {
        const a = unwrap(a_in);
        const b = unwrap(b_in);
        if (a.dtype != b.dtype) return rt.throwBuiltin("TypeError", "buffer concat requires matching dtypes");
        const out = alloc(a.dtype.name(), @as(i64, @intCast(a.len + b.len)));
        if (a.data.len > 0) @memcpy(out.data[0..a.data.len], a.data);
        if (b.data.len > 0) @memcpy(out.data[a.data.len .. a.data.len + b.data.len], b.data);
        return out;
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

pub fn bufSetI64Str(b_in: anytype, idx_in: anytype, dec_in: anytype) KiranaError!void {
    const b: *RtBuf = if (@TypeOf(b_in) == *RtBuf) b_in else if (@TypeOf(b_in) == RtVal and b_in == .buf_v) b_in.buf_v else return rt.throwBuiltin("TypeError", "expected buffer");
    if (b.dtype != .i64) return rt.throwBuiltin("TypeError", "set_i64_str requires i64 buffer");
    const i_raw = RtVal.from(idx_in).asInt();
    if (i_raw < 0 or @as(usize, @intCast(i_raw)) >= b.len) return rt.throwBuiltin("IndexError", "buffer index out of range");
    const parsed = std.fmt.parseInt(i64, std.mem.trim(u8, rt.kiranaToStr(dec_in), " \t\r\n"), 10) catch return rt.throwBuiltin("ValueError", "invalid i64 decimal");
    const i: usize = @intCast(i_raw);
    std.mem.writeInt(i64, b.data[i * 8 ..][0..8], parsed, .little);
}

pub fn bufGetI64Str(b_in: anytype, idx_in: anytype) KiranaError![]const u8 {
    const b: *RtBuf = if (@TypeOf(b_in) == *RtBuf) b_in else if (@TypeOf(b_in) == RtVal and b_in == .buf_v) b_in.buf_v else return rt.throwBuiltin("TypeError", "expected buffer");
    if (b.dtype != .i64) return rt.throwBuiltin("TypeError", "get_i64_str requires i64 buffer");
    const i_raw = RtVal.from(idx_in).asInt();
    if (i_raw < 0 or @as(usize, @intCast(i_raw)) >= b.len) return rt.throwBuiltin("IndexError", "buffer index out of range");
    const i: usize = @intCast(i_raw);
    const val = std.mem.readInt(i64, b.data[i * 8 ..][0..8], .little);
    const out = std.fmt.allocPrint(rt.allocator(), "{d}", .{val}) catch @panic("OOM");
    rt.trackBytes(out);
    return out;
}

pub fn kiranaEncodeUtf8(s_in: anytype) *rt.RtList {
    const s = rt.kiranaToStr(s_in);
    const out = rt.RtList.create(&.{});
    for (s) |byte| out.append(@as(i64, byte));
    return out;
}

pub fn kiranaDecodeUtf8(list_in: anytype) KiranaError![]const u8 {
    const lst: *rt.RtList = if (@TypeOf(list_in) == *rt.RtList) list_in else if (@TypeOf(list_in) == RtVal and list_in == .list_v) list_in.list_v else return rt.throwBuiltin("TypeError", "expected byte list");
    const bytes = rt.allocator().alloc(u8, lst.items.items.len) catch return rt.throwBuiltin("MemoryError", "OOM");
    for (lst.items.items, 0..) |item, i| {
        const n = item.asInt();
        if (n < 0 or n > 255) {
            rt.allocator().free(bytes);
            return rt.throwBuiltin("TypeError", "byte out of range");
        }
        bytes[i] = @intCast(n);
    }
    if (!std.unicode.utf8ValidateSlice(bytes)) {
        rt.allocator().free(bytes);
        return rt.throwBuiltin("ValueError", "invalid UTF-8");
    }
    rt.trackBytes(bytes);
    return bytes;
}

pub fn kiranaLog(level_in: anytype, msg_in: anytype) void {
    if (comptime is_wasm) return;
    std.debug.print("[{s}] {s}\n", .{ rt.kiranaToStr(level_in), rt.kiranaToStr(msg_in) });
}

pub fn kiranaAssertEqual(a: anytype, b: anytype) KiranaError!void {
    if (!rt.kiranaEq(a, b)) return rt.throwBuiltin("AssertionError", "assertion failed");
}

pub fn kiranaRangeList(start_in: anytype, stop_in: anytype, step_in: anytype) KiranaError!*rt.RtList {
    return rt.RtList.fromRange(RtVal.from(start_in).asInt(), RtVal.from(stop_in).asInt(), RtVal.from(step_in).asInt());
}

pub fn kiranaBitAnd(a: anytype, b: anytype) i64 {
    return RtVal.from(a).asInt() & RtVal.from(b).asInt();
}
pub fn kiranaBitOr(a: anytype, b: anytype) i64 {
    return RtVal.from(a).asInt() | RtVal.from(b).asInt();
}
pub fn kiranaBitXor(a: anytype, b: anytype) i64 {
    return RtVal.from(a).asInt() ^ RtVal.from(b).asInt();
}
pub fn kiranaBitNot(a: anytype) i64 {
    return ~RtVal.from(a).asInt();
}

pub fn kiranaHasMethod(obj_in: anytype, name_in: anytype) bool {
    const rv = RtVal.from(obj_in);
    const nm = rt.kiranaToStr(name_in);
    if (rv == .object_v) return rv.object_v.getField(nm) != .none;
    return false;
}

pub fn kiranaIsMissingArg(v: anytype) bool {
    return RtVal.from(v) == .none;
}

pub fn kiranaStdinLine() KiranaError![]const u8 {
    if (comptime is_wasm) return "";
    var stdin_file = std.Io.File.stdin();
    var out: std.ArrayListUnmanaged(u8) = .empty;
    var byte: [1]u8 = undefined;
    var pos: u64 = 0;
    while (out.items.len < 65536) {
        const n = stdin_file.readStreaming(rt.kirana_io, &.{byte[0..]}) catch break;
        if (n == 0) break;
        pos += n;
        if (byte[0] == '\n') break;
        if (byte[0] != '\r') out.append(rt.allocator(), byte[0]) catch return rt.throwBuiltin("MemoryError", "OOM");
    }
    const owned = out.toOwnedSlice(rt.allocator()) catch return rt.throwBuiltin("MemoryError", "OOM");
    rt.trackBytes(owned);
    return owned;
}
