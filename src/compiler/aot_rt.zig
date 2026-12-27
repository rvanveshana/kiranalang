const std = @import("std");
const builtin = @import("builtin");
const is_wasm = builtin.os.tag == .freestanding;

pub var kirana_io: std.Io = undefined;
var rt_arena_storage: [16 * 1024 * 1024]u8 = undefined;
var rt_fba = std.heap.FixedBufferAllocator.init(&rt_arena_storage);

pub fn allocator() std.mem.Allocator {
    return if (is_wasm) rt_fba.allocator() else std.heap.smp_allocator;
}

pub const RtVal = union(enum) {
    none,
    bool_v: bool,
    int_v: i64,
    float_v: f64,
    str_v: []const u8,
    list_v: *RtList,
    dict_v: *RtDict,
    buf_v: *RtBuf,

    pub fn from(v: anytype) RtVal {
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
        if (@typeInfo(T) == .pointer) {
            const child = @typeInfo(T).pointer.child;
            if (child == u8) return .{ .str_v = v };
            if (@typeInfo(child) == .array and @typeInfo(child).array.child == u8) return .{ .str_v = v };
        }
        return .none;
    }

    pub fn asInt(self: RtVal) i64 {
        return switch (self) {
            .int_v => |n| n,
            .float_v => |f| @intFromFloat(f),
            .bool_v => |b| if (b) 1 else 0,
            else => 0,
        };
    }

    pub fn asFloat(self: RtVal) f64 {
        return switch (self) {
            .float_v => |f| f,
            .int_v => |n| @floatFromInt(n),
            else => 0.0,
        };
    }

    pub fn truthy(self: RtVal) bool {
        return switch (self) {
            .none => false,
            .bool_v => |b| b,
            .int_v => |n| n != 0,
            .float_v => |f| f != 0.0,
            else => true,
        };
    }

    pub fn eql(a: RtVal, b: RtVal) bool {
        return switch (a) {
            .none => b == .none,
            .bool_v => |av| switch (b) {
                .bool_v => |bv| av == bv,
                else => false,
            },
            .int_v => |av| switch (b) {
                .int_v => |bv| av == bv,
                .float_v => |bv| @as(f64, @floatFromInt(av)) == bv,
                else => false,
            },
            .float_v => |av| switch (b) {
                .float_v => |bv| av == bv,
                .int_v => |bv| av == @as(f64, @floatFromInt(bv)),
                else => false,
            },
            .str_v => |av| switch (b) {
                .str_v => |bv| std.mem.eql(u8, av, bv),
                else => false,
            },
            .list_v => |av| b == .list_v and av == b.list_v,
            .dict_v => |av| b == .dict_v and av == b.dict_v,
            .buf_v => |av| b == .buf_v and av == b.buf_v,
        };
    }

    pub fn hash(self: RtVal) u64 {
        return switch (self) {
            .none => 0x1,
            .bool_v => |b| if (b) 0x3 else 0x2,
            .int_v => |n| std.hash.Wyhash.hash(0, std.mem.asBytes(&n)),
            .float_v => |f| std.hash.Wyhash.hash(0, std.mem.asBytes(&f)),
            .str_v => |s| std.hash.Wyhash.hash(1, s),
            .list_v => |p| @intFromPtr(p),
            .dict_v => |p| @intFromPtr(p),
            .buf_v => |p| @intFromPtr(p),
        };
    }
};

pub const RtValContext = struct {
    pub fn hash(_: RtValContext, k: RtVal) u64 {
        return k.hash();
    }
    pub fn eql(_: RtValContext, a: RtVal, b: RtVal) bool {
        return a.eql(b);
    }
};

pub const RtList = struct {
    items: std.ArrayListUnmanaged(RtVal) = .empty,

    pub fn create(initial: []const RtVal) *RtList {
        const a = allocator();
        const self = a.create(RtList) catch @panic("OOM");
        self.* = .{};
        if (initial.len > 0) self.items.appendSlice(a, initial) catch @panic("OOM");
        return self;
    }

    pub fn length(self: *const RtList) i64 {
        return @intCast(self.items.items.len);
    }

    pub fn append(self: *RtList, v: anytype) void {
        self.items.append(allocator(), RtVal.from(v)) catch @panic("OOM");
    }

    pub fn pop(self: *RtList) RtVal {
        return self.items.pop() orelse .none;
    }

    pub fn get(self: *const RtList, idx: i64) RtVal {
        if (idx < 0 or idx >= @as(i64, @intCast(self.items.items.len))) @panic("IndexError");
        return self.items.items[@intCast(idx)];
    }

    pub fn set(self: *RtList, idx: i64, v: anytype) void {
        if (idx < 0 or idx >= @as(i64, @intCast(self.items.items.len))) @panic("IndexError");
        self.items.items[@intCast(idx)] = RtVal.from(v);
    }

    pub fn reverse(self: *RtList) void {
        std.mem.reverse(RtVal, self.items.items);
    }

    pub fn sort(self: *RtList) void {
        std.mem.sort(RtVal, self.items.items, {}, struct {
            fn lessThan(_: void, a: RtVal, b: RtVal) bool {
                return a.asFloat() < b.asFloat();
            }
        }.lessThan);
    }

    pub fn clear(self: *RtList) void {
        self.items.clearRetainingCapacity();
    }

    pub fn contains(self: *const RtList, needle: anytype) bool {
        const target = RtVal.from(needle);
        for (self.items.items) |it| if (it.eql(target)) return true;
        return false;
    }
};

pub const RtDict = struct {
    map: std.HashMapUnmanaged(RtVal, RtVal, RtValContext, 80) = .empty,

    pub fn create(keys: []const RtVal, vals: []const RtVal) *RtDict {
        const a = allocator();
        const self = a.create(RtDict) catch @panic("OOM");
        self.* = .{};
        for (keys, vals) |k, v| self.map.put(a, k, v) catch @panic("OOM");
        return self;
    }

    pub fn update(self: *RtDict, k: anytype, v: anytype) void {
        self.map.put(allocator(), RtVal.from(k), RtVal.from(v)) catch @panic("OOM");
    }

    pub fn get(self: *const RtDict, k: anytype) RtVal {
        return self.map.get(RtVal.from(k)) orelse @panic("KeyError");
    }

    pub fn contains(self: *const RtDict, k: anytype) bool {
        return self.map.contains(RtVal.from(k));
    }

    pub fn length(self: *const RtDict) i64 {
        return @intCast(self.map.count());
    }

    pub fn clear(self: *RtDict) void {
        self.map.clearRetainingCapacity();
    }
};

pub const DType = enum(u8) { u8 = 0, i32 = 1, i64 = 2, f32 = 3, f64 = 4 };

pub const RtBuf = struct {
    dtype: DType,
    len: usize,
    data: []u8,

    fn elemSize(dt: DType) usize {
        return switch (dt) {
            .u8 => 1,
            .i32, .f32 => 4,
            .i64, .f64 => 8,
        };
    }

    pub fn alloc(dtype_name: []const u8, count: i64) *RtBuf {
        const dt: DType = if (std.mem.eql(u8, dtype_name, "u8")) .u8 else if (std.mem.eql(u8, dtype_name, "i32")) .i32 else if (std.mem.eql(u8, dtype_name, "i64")) .i64 else if (std.mem.eql(u8, dtype_name, "f32")) .f32 else if (std.mem.eql(u8, dtype_name, "f64")) .f64 else @panic("TypeError");
        const n: usize = @intCast(count);
        const a = allocator();
        const bytes = a.alloc(u8, n * elemSize(dt)) catch @panic("OOM");
        @memset(bytes, 0);
        const self = a.create(RtBuf) catch @panic("OOM");
        self.* = .{ .dtype = dt, .len = n, .data = bytes };
        return self;
    }

    pub fn fromString(s: []const u8) *RtBuf {
        const b = alloc("u8", @intCast(s.len));
        if (s.len > 0) @memcpy(b.data, s);
        return b;
    }

    pub fn toString(self: *const RtBuf) []const u8 {
        return self.data;
    }

    pub fn length(self: *const RtBuf) i64 {
        return @intCast(self.len);
    }

    pub fn dtypeName(self: *const RtBuf) []const u8 {
        return @tagName(self.dtype);
    }

    pub fn fill(self: *RtBuf, v: anytype) void {
        const rv = RtVal.from(v);
        switch (self.dtype) {
            .u8 => @memset(self.data, @intCast(rv.asInt())),
            .i32 => {
                const x: i32 = @intCast(rv.asInt());
                for (0..self.len) |i| std.mem.writeInt(i32, self.data[i * 4 ..][0..4], x, .little);
            },
            .i64 => {
                const x: i64 = rv.asInt();
                for (0..self.len) |i| std.mem.writeInt(i64, self.data[i * 8 ..][0..8], x, .little);
            },
            .f32 => {
                const x: f32 = @floatCast(rv.asFloat());
                const bits: u32 = @bitCast(x);
                for (0..self.len) |i| std.mem.writeInt(u32, self.data[i * 4 ..][0..4], bits, .little);
            },
            .f64 => {
                const x: f64 = rv.asFloat();
                const bits: u64 = @bitCast(x);
                for (0..self.len) |i| std.mem.writeInt(u64, self.data[i * 8 ..][0..8], bits, .little);
            },
        }
    }

    pub fn dot(a: *const RtBuf, b: *const RtBuf) f64 {
        if (a.dtype != b.dtype or a.len != b.len) @panic("TypeError");
        var acc: f64 = 0.0;
        switch (a.dtype) {
            .f64 => {
                const ap: [*]align(1) const f64 = @ptrCast(a.data.ptr);
                const bp: [*]align(1) const f64 = @ptrCast(b.data.ptr);
                for (0..a.len) |i| acc += ap[i] * bp[i];
            },
            .f32 => {
                const ap: [*]align(1) const f32 = @ptrCast(a.data.ptr);
                const bp: [*]align(1) const f32 = @ptrCast(b.data.ptr);
                for (0..a.len) |i| acc += @as(f64, ap[i]) * @as(f64, bp[i]);
            },
            .i32 => for (0..a.len) |i| {
                const va: f64 = @floatFromInt(std.mem.readInt(i32, a.data[i * 4 ..][0..4], .little));
                const vb: f64 = @floatFromInt(std.mem.readInt(i32, b.data[i * 4 ..][0..4], .little));
                acc += va * vb;
            },
            .i64 => for (0..a.len) |i| {
                const va: f64 = @floatFromInt(std.mem.readInt(i64, a.data[i * 8 ..][0..8], .little));
                const vb: f64 = @floatFromInt(std.mem.readInt(i64, b.data[i * 8 ..][0..8], .little));
                acc += va * vb;
            },
            .u8 => for (0..a.len) |i| {
                acc += @as(f64, @floatFromInt(a.data[i])) * @as(f64, @floatFromInt(b.data[i]));
            },
        }
        return acc;
    }

    pub fn sum(self: *const RtBuf) f64 {
        var acc: f64 = 0.0;
        switch (self.dtype) {
            .f64 => {
                const ap: [*]align(1) const f64 = @ptrCast(self.data.ptr);
                for (0..self.len) |i| acc += ap[i];
            },
            .f32 => {
                const ap: [*]align(1) const f32 = @ptrCast(self.data.ptr);
                for (0..self.len) |i| acc += @as(f64, ap[i]);
            },
            .i32 => for (0..self.len) |i| {
                acc += @floatFromInt(std.mem.readInt(i32, self.data[i * 4 ..][0..4], .little));
            },
            .i64 => for (0..self.len) |i| {
                acc += @floatFromInt(std.mem.readInt(i64, self.data[i * 8 ..][0..8], .little));
            },
            .u8 => for (0..self.len) |i| {
                acc += @floatFromInt(self.data[i]);
            },
        }
        return acc;
    }
};

fn appendJsonVal(out: *std.ArrayListUnmanaged(u8), a: std.mem.Allocator, v: RtVal) void {
    switch (v) {
        .none => out.appendSlice(a, "null") catch {},
        .bool_v => |b| out.appendSlice(a, if (b) "true" else "false") catch {},
        .int_v => |n| {
            var tmp: [32]u8 = undefined;
            const s = std.fmt.bufPrint(&tmp, "{d}", .{n}) catch "";
            out.appendSlice(a, s) catch {};
        },
        .float_v => |f| {
            var tmp: [64]u8 = undefined;
            const s = std.fmt.bufPrint(&tmp, "{d}", .{f}) catch "";
            out.appendSlice(a, s) catch {};
        },
        .str_v => |s| {
            out.append(a, '"') catch {};
            for (s) |ch| switch (ch) {
                '"' => out.appendSlice(a, "\\\"") catch {},
                '\\' => out.appendSlice(a, "\\\\") catch {},
                '\n' => out.appendSlice(a, "\\n") catch {},
                '\r' => out.appendSlice(a, "\\r") catch {},
                '\t' => out.appendSlice(a, "\\t") catch {},
                else => out.append(a, ch) catch {},
            };
            out.append(a, '"') catch {};
        },
        .list_v => |l| {
            out.append(a, '[') catch {};
            for (l.items.items, 0..) |it, idx| {
                if (idx > 0) out.append(a, ',') catch {};
                appendJsonVal(out, a, it);
            }
            out.append(a, ']') catch {};
        },
        .dict_v => |d| {
            out.append(a, '{') catch {};
            var it = d.map.iterator();
            var first = true;
            while (it.next()) |entry| {
                if (!first) out.append(a, ',') catch {};
                first = false;
                appendJsonVal(out, a, entry.key_ptr.*);
                out.append(a, ':') catch {};
                appendJsonVal(out, a, entry.value_ptr.*);
            }
            out.append(a, '}') catch {};
        },
        .buf_v => out.appendSlice(a, "null") catch {},
    }
}

pub fn jsonEncode(v: anytype) []const u8 {
    const a = allocator();
    var out: std.ArrayListUnmanaged(u8) = .empty;
    appendJsonVal(&out, a, RtVal.from(v));
    return out.toOwnedSlice(a) catch "";
}

const JsonParser = struct {
    src: []const u8,
    pos: usize = 0,

    fn skipWs(self: *JsonParser) void {
        while (self.pos < self.src.len and (self.src[self.pos] == ' ' or self.src[self.pos] == '\t' or self.src[self.pos] == '\n' or self.src[self.pos] == '\r')) self.pos += 1;
    }

    fn parseVal(self: *JsonParser) RtVal {
        self.skipWs();
        if (self.pos >= self.src.len) @panic("JsonError");
        return switch (self.src[self.pos]) {
            '"' => .{ .str_v = self.parseStr() },
            '[' => self.parseArr(),
            '{' => self.parseObj(),
            't' => blk: {
                self.pos += 4;
                break :blk .{ .bool_v = true };
            },
            'f' => blk: {
                self.pos += 5;
                break :blk .{ .bool_v = false };
            },
            'n' => blk: {
                self.pos += 4;
                break :blk .none;
            },
            else => self.parseNum(),
        };
    }

    fn parseStr(self: *JsonParser) []const u8 {
        self.pos += 1;
        const start = self.pos;
        while (self.pos < self.src.len and self.src[self.pos] != '"') {
            if (self.src[self.pos] == '\\') self.pos += 1;
            self.pos += 1;
        }
        const s = self.src[start..self.pos];
        if (self.pos < self.src.len) self.pos += 1;
        return s;
    }

    fn parseNum(self: *JsonParser) RtVal {
        const start = self.pos;
        var is_float = false;
        while (self.pos < self.src.len) {
            const c = self.src[self.pos];
            if ((c >= '0' and c <= '9') or c == '-' or c == '+') {
                self.pos += 1;
            } else if (c == '.' or c == 'e' or c == 'E') {
                is_float = true;
                self.pos += 1;
            } else break;
        }
        const slice = self.src[start..self.pos];
        if (is_float) return .{ .float_v = std.fmt.parseFloat(f64, slice) catch 0.0 };
        return .{ .int_v = std.fmt.parseInt(i64, slice, 10) catch 0 };
    }

    fn parseArr(self: *JsonParser) RtVal {
        self.pos += 1;
        const list = RtList.create(&.{});
        self.skipWs();
        if (self.pos < self.src.len and self.src[self.pos] == ']') {
            self.pos += 1;
            return .{ .list_v = list };
        }
        while (self.pos < self.src.len) {
            list.append(self.parseVal());
            self.skipWs();
            if (self.pos < self.src.len and self.src[self.pos] == ',') {
                self.pos += 1;
            } else break;
        }
        if (self.pos < self.src.len and self.src[self.pos] == ']') self.pos += 1;
        return .{ .list_v = list };
    }

    fn parseObj(self: *JsonParser) RtVal {
        self.pos += 1;
        const dict = RtDict.create(&.{}, &.{});
        self.skipWs();
        if (self.pos < self.src.len and self.src[self.pos] == '}') {
            self.pos += 1;
            return .{ .dict_v = dict };
        }
        while (self.pos < self.src.len) {
            self.skipWs();
            const k = self.parseStr();
            self.skipWs();
            if (self.pos < self.src.len and self.src[self.pos] == ':') self.pos += 1;
            const v = self.parseVal();
            dict.update(k, v);
            self.skipWs();
            if (self.pos < self.src.len and self.src[self.pos] == ',') {
                self.pos += 1;
            } else break;
        }
        if (self.pos < self.src.len and self.src[self.pos] == '}') self.pos += 1;
        return .{ .dict_v = dict };
    }
};

pub fn jsonDecode(s: []const u8) RtVal {
    var p = JsonParser{ .src = s };
    return p.parseVal();
}

pub fn kiranaAdd(a: anytype, b: anytype) @TypeOf(a) {
    const TA = @TypeOf(a);
    const TB = @TypeOf(b);
    if (TA == i64 and TB == i64) return a + b;
    if (TA == f64 and TB == f64) return a + b;
    if (TA == i64 and TB == RtVal) return a + b.asInt();
    if (TA == f64 and TB == RtVal) return a + b.asFloat();
    if (TA == RtVal) {
        const bv = RtVal.from(b);
        return if (a == .float_v or bv == .float_v) .{ .float_v = a.asFloat() + bv.asFloat() } else .{ .int_v = a.asInt() + bv.asInt() };
    }
    return a + b;
}

pub fn kiranaDiv(a: anytype, b: anytype) @TypeOf(a) {
    if (@typeInfo(@TypeOf(a)) == .float or @typeInfo(@TypeOf(b)) == .float) return a / b;
    return @divTrunc(a, b);
}

pub fn kiranaGet(obj: anytype, key: anytype) RtVal {
    const T = @TypeOf(obj);
    if (T == *RtDict) return obj.get(key);
    if (T == *RtList) return obj.get(RtVal.from(key).asInt());
    if (T == RtVal) return switch (obj) {
        .dict_v => |d| d.get(key),
        .list_v => |l| l.get(RtVal.from(key).asInt()),
        else => .none,
    };
    return .none;
}

pub fn kiranaWriteStr(s: []const u8) void {
    if (is_wasm) return;
    var stdout_file = std.Io.File.stdout();
    var buf: [512]u8 = undefined;
    var w = stdout_file.writer(kirana_io, &buf);
    w.interface.writeAll(s) catch {};
    w.interface.flush() catch {};
}

pub fn kiranaWriteVal(v: anytype) void {
    if (is_wasm) return;
    const T = @TypeOf(v);
    if (T == RtVal) {
        switch (v) {
            .none => kiranaWriteStr("none"),
            .bool_v => |b| kiranaWriteStr(if (b) "true" else "false"),
            .int_v => |n| kiranaWriteVal(n),
            .float_v => |f| kiranaWriteVal(f),
            .str_v => |s| kiranaWriteStr(s),
            .list_v => kiranaWriteStr("<array>"),
            .dict_v => kiranaWriteStr("<dict>"),
            .buf_v => kiranaWriteStr("<buffer>"),
        }
        return;
    }
    var stdout_file = std.Io.File.stdout();
    var buf: [512]u8 = undefined;
    var w = stdout_file.writer(kirana_io, &buf);
    if (T == []const u8 or T == [:0]const u8) {
        w.interface.writeAll(v) catch {};
    } else if (@typeInfo(T) == .pointer and @typeInfo(T).pointer.child == u8) {
        w.interface.writeAll(v) catch {};
    } else if (@typeInfo(T) == .pointer and @typeInfo(@typeInfo(T).pointer.child) == .array and @typeInfo(@typeInfo(T).pointer.child).array.child == u8) {
        w.interface.writeAll(v) catch {};
    } else if (T == bool) {
        w.interface.writeAll(if (v) "true" else "false") catch {};
    } else {
        w.interface.print("{d}", .{v}) catch {};
    }
    w.interface.flush() catch {};
}

pub fn kiranaPrint(v: anytype) void {
    kiranaWriteVal(v);
    kiranaWriteStr("\n");
}

pub fn kiranaMonotonicMs() i64 {
    if (is_wasm) return 0;
    return @intCast(@divTrunc(std.Io.Clock.now(.awake, kirana_io).nanoseconds, std.time.ns_per_ms));
}

pub fn kiranaWallMs() i64 {
    if (is_wasm) return 0;
    return @intCast(@divTrunc(std.Io.Clock.now(.real, kirana_io).nanoseconds, std.time.ns_per_ms));
}

pub fn kiranaSleepMs(ms: i64) i64 {
    if (!is_wasm and ms > 0) kirana_io.sleep(std.Io.Duration.fromMilliseconds(@intCast(ms)), .awake) catch {};
    return 0;
}
