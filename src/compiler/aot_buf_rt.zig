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
        if (std.mem.eql(u8, s, "u8")) return .u8;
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

    pub fn dtypeName(v: anytype) []const u8 {
        return unwrap(v).dtype.name();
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
