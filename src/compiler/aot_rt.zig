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
            .bool_v => |av| b == .bool_v and av == b.bool_v,
            .int_v => |av| (b == .int_v and av == b.int_v) or (b == .float_v and @as(f64, @floatFromInt(av)) == b.float_v),
            .float_v => |av| (b == .float_v and av == b.float_v) or (b == .int_v and av == @as(f64, @floatFromInt(b.int_v))),
            .str_v => |av| b == .str_v and std.mem.eql(u8, av, b.str_v),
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

    pub fn createSet(initial: []const RtVal) *RtList {
        const list = create(&.{});
        for (initial) |it| if (!list.contains(it)) list.append(it);
        return list;
    }

    pub fn fromRange(start: i64, stop: i64, step: i64) *RtList {
        if (step == 0) @panic("ZeroDivisionError");
        const list = create(&.{});
        const count: usize = if (step > 0) (if (start < stop) @intCast(@divTrunc(stop - start - 1, step) + 1) else 0) else (if (start > stop) @intCast(@divTrunc(start - stop - 1, -step) + 1) else 0);
        if (count > 0) {
            list.items.ensureTotalCapacity(allocator(), count) catch @panic("OOM");
            var cur = start;
            for (0..count) |_| {
                list.items.appendAssumeCapacity(.{ .int_v = cur });
                cur += step;
            }
        }
        return list;
    }

    pub fn slice(self: *const RtList, start: i64, end: i64) *RtList {
        const len: i64 = @intCast(self.items.items.len);
        const s: usize = @intCast(@max(@min(if (start < 0) 0 else start, len), 0));
        const e: usize = @intCast(@max(@min(if (end < 0) len else end, len), @as(i64, @intCast(s))));
        return create(self.items.items[s..e]);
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

pub const RtDict = struct {
    map: std.HashMapUnmanaged(RtVal, RtVal, RtValContext, 80) = .empty,

    pub fn create(ks: []const RtVal, vs: []const RtVal) *RtDict {
        const a = allocator();
        const self = a.create(RtDict) catch @panic("OOM");
        self.* = .{};
        for (ks, vs) |k, v| self.map.put(a, k, v) catch @panic("OOM");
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

    pub fn keys(self: *const RtDict) *RtList {
        const out = RtList.create(&.{});
        var it = self.map.keyIterator();
        while (it.next()) |k| out.append(k.*);
        return out;
    }

    pub fn values(self: *const RtDict) *RtList {
        const out = RtList.create(&.{});
        var it = self.map.valueIterator();
        while (it.next()) |v| out.append(v.*);
        return out;
    }

    pub fn pop(self: *RtDict, k: anytype) RtVal {
        const kv = self.map.fetchRemove(RtVal.from(k)) orelse @panic("KeyError");
        return kv.value;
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
            .i32 => for (0..self.len) |i| std.mem.writeInt(i32, self.data[i * 4 ..][0..4], @intCast(rv.asInt()), .little),
            .i64 => for (0..self.len) |i| std.mem.writeInt(i64, self.data[i * 8 ..][0..8], rv.asInt(), .little),
            .f32 => for (0..self.len) |i| std.mem.writeInt(u32, self.data[i * 4 ..][0..4], @bitCast(@as(f32, @floatCast(rv.asFloat()))), .little),
            .f64 => for (0..self.len) |i| std.mem.writeInt(u64, self.data[i * 8 ..][0..8], @bitCast(rv.asFloat()), .little),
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
                acc += @as(f64, @floatFromInt(std.mem.readInt(i32, a.data[i * 4 ..][0..4], .little))) * @as(f64, @floatFromInt(std.mem.readInt(i32, b.data[i * 4 ..][0..4], .little)));
            },
            .i64 => for (0..a.len) |i| {
                acc += @as(f64, @floatFromInt(std.mem.readInt(i64, a.data[i * 8 ..][0..8], .little))) * @as(f64, @floatFromInt(std.mem.readInt(i64, b.data[i * 8 ..][0..8], .little)));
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
            if (self.pos < self.src.len and self.src[self.pos] == ',') self.pos += 1 else break;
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
            dict.update(k, self.parseVal());
            self.skipWs();
            if (self.pos < self.src.len and self.src[self.pos] == ',') self.pos += 1 else break;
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
    if (TA == []const u8 or (@typeInfo(TA) == .pointer and @typeInfo(TA).pointer.child == u8)) {
        const bs = kiranaToStr(b);
        return std.mem.concat(allocator(), u8, &.{ a, bs }) catch @panic("OOM");
    }
    if (TA == RtVal) {
        const bv = RtVal.from(b);
        return if (a == .float_v or bv == .float_v) .{ .float_v = a.asFloat() + bv.asFloat() } else .{ .int_v = a.asInt() + bv.asInt() };
    }
    return a + b;
}

pub fn kiranaEq(a: anytype, b: anytype) bool {
    return RtVal.from(a).eql(RtVal.from(b));
}

pub fn kiranaContains(col: anytype, item: anytype) bool {
    const T = @TypeOf(col);
    if (T == *RtList) return col.contains(item);
    if (T == *RtDict) return col.contains(item);
    if (T == RtVal) return switch (col) {
        .list_v => |l| l.contains(item),
        .dict_v => |d| d.contains(item),
        .str_v => |s| std.mem.indexOf(u8, s, kiranaToStr(item)) != null,
        else => false,
    };
    return std.mem.indexOf(u8, kiranaToStr(col), kiranaToStr(item)) != null;
}

pub fn kiranaSlice(obj: anytype, start: i64, end: i64) @TypeOf(obj) {
    const T = @TypeOf(obj);
    if (T == *RtList) return obj.slice(start, end);
    if (T == []const u8) {
        const len: i64 = @intCast(obj.len);
        const s: usize = @intCast(@max(@min(if (start < 0) 0 else start, len), 0));
        const e: usize = @intCast(@max(@min(if (end < 0) len else end, len), @as(i64, @intCast(s))));
        return obj[s..e];
    }
    return obj;
}

pub fn kiranaIter(obj: anytype) []const RtVal {
    const T = @TypeOf(obj);
    if (T == *RtList) return obj.items.items;
    if (T == *RtDict) return obj.keys().items.items;
    if (T == i64 or T == comptime_int) return RtList.fromRange(0, @intCast(obj), 1).items.items;
    if (T == RtVal) return switch (obj) {
        .list_v => |l| l.items.items,
        .dict_v => |d| d.keys().items.items,
        .int_v => |n| RtList.fromRange(0, n, 1).items.items,
        .str_v => |s| kiranaIter(s),
        else => &.{},
    };
    const s = kiranaToStr(obj);
    const out = RtList.create(&.{});
    var i: usize = 0;
    while (i < s.len) {
        const seq = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        const next = @min(i + seq, s.len);
        const cp = std.unicode.utf8Decode(s[i..next]) catch s[i];
        out.append(@as(i64, cp));
        i = next;
    }
    return out.items.items;
}

pub fn kiranaToInt(v: anytype) i64 {
    const rv = RtVal.from(v);
    if (rv == .str_v) return std.fmt.parseInt(i64, std.mem.trim(u8, rv.str_v, " \t\r\n"), 10) catch @panic("TypeError");
    return rv.asInt();
}
pub fn kiranaToFloat(v: anytype) f64 {
    const rv = RtVal.from(v);
    if (rv == .str_v) return std.fmt.parseFloat(f64, std.mem.trim(u8, rv.str_v, " \t\r\n")) catch @panic("TypeError");
    return rv.asFloat();
}
pub fn kiranaToBool(v: anytype) bool {
    const rv = RtVal.from(v);
    return switch (rv) {
        .str_v => |s| s.len != 0,
        .list_v => |l| l.items.items.len != 0,
        .dict_v => |d| d.map.count() != 0,
        else => rv.truthy(),
    };
}
pub fn kiranaToStr(v: anytype) []const u8 {
    const rv = RtVal.from(v);
    return switch (rv) {
        .str_v => |s| s,
        .none => "none",
        .bool_v => |b| if (b) "true" else "false",
        .int_v => |n| std.fmt.allocPrint(allocator(), "{d}", .{n}) catch "",
        .float_v => |f| std.fmt.allocPrint(allocator(), "{d}", .{f}) catch "",
        .list_v => "<list>",
        .dict_v => "<dict>",
        .buf_v => "<buffer>",
    };
}
pub fn kiranaToList(v: anytype) *RtList {
    return RtList.create(kiranaIter(v));
}
pub fn kiranaToSet(v: anytype) *RtList {
    return RtList.createSet(kiranaIter(v));
}
pub fn kiranaTypeName(v: anytype) []const u8 {
    return switch (RtVal.from(v)) {
        .none => "none",
        .bool_v => "bool",
        .int_v => "int",
        .float_v => "float",
        .str_v => "str",
        .list_v => "list",
        .dict_v => "dict",
        .buf_v => "buffer",
    };
}

pub fn kiranaStrStrip(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n");
}
pub fn kiranaStrUpper(s: []const u8) []const u8 {
    const out = allocator().alloc(u8, s.len) catch @panic("OOM");
    for (s, 0..) |c, i| out[i] = std.ascii.toUpper(c);
    return out;
}
pub fn kiranaStrLower(s: []const u8) []const u8 {
    const out = allocator().alloc(u8, s.len) catch @panic("OOM");
    for (s, 0..) |c, i| out[i] = std.ascii.toLower(c);
    return out;
}
pub fn kiranaStrFind(s: []const u8, needle: []const u8) i64 {
    return if (std.mem.indexOf(u8, s, needle)) |idx| @intCast(idx) else -1;
}
pub fn kiranaStrReplace(s: []const u8, from: []const u8, to: []const u8) []const u8 {
    return std.mem.replaceOwned(u8, allocator(), s, from, to) catch @panic("OOM");
}
pub fn kiranaStrSplit(s: []const u8, delim: []const u8) *RtList {
    const out = RtList.create(&.{});
    var it = std.mem.splitSequence(u8, s, delim);
    while (it.next()) |part| out.append(part);
    return out;
}
pub fn kiranaStrJoin(sep: []const u8, list: *const RtList) []const u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    for (list.items.items, 0..) |item, i| {
        if (i > 0) out.appendSlice(allocator(), sep) catch @panic("OOM");
        out.appendSlice(allocator(), kiranaToStr(item)) catch @panic("OOM");
    }
    return out.items;
}
pub fn kiranaRaise(v: anytype) noreturn {
    if (!is_wasm) {
        std.debug.print("Exception: {s}\n", .{kiranaToStr(v)});
        std.process.exit(1);
    }
    @panic("Exception");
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
            .list_v => |l| {
                kiranaWriteStr("[");
                for (l.items.items, 0..) |item, i| {
                    if (i > 0) kiranaWriteStr(", ");
                    kiranaWriteVal(item);
                }
                kiranaWriteStr("]");
            },
            .dict_v => |d| {
                kiranaWriteStr("{");
                var it = d.map.iterator();
                var first = true;
                while (it.next()) |entry| {
                    if (!first) kiranaWriteStr(", ");
                    first = false;
                    kiranaWriteVal(entry.key_ptr.*);
                    kiranaWriteStr(": ");
                    kiranaWriteVal(entry.value_ptr.*);
                }
                kiranaWriteStr("}");
            },
            .buf_v => kiranaWriteStr("<buffer>"),
        }
        return;
    }
    if (T == *RtList or T == *const RtList) {
        kiranaWriteVal(RtVal{ .list_v = @constCast(v) });
        return;
    }
    if (T == *RtDict or T == *const RtDict) {
        kiranaWriteVal(RtVal{ .dict_v = @constCast(v) });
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
pub fn kiranaPrintMany(args: anytype) void {
    inline for (args, 0..) |a, i| {
        if (i > 0) kiranaWriteStr(" ");
        kiranaWriteVal(a);
    }
    kiranaWriteStr("\n");
}
pub fn kiranaMonotonicMs() i64 {
    return if (is_wasm) 0 else @intCast(@divTrunc(std.Io.Clock.now(.awake, kirana_io).nanoseconds, std.time.ns_per_ms));
}
pub fn kiranaWallMs() i64 {
    return if (is_wasm) 0 else @intCast(@divTrunc(std.Io.Clock.now(.real, kirana_io).nanoseconds, std.time.ns_per_ms));
}
pub fn kiranaSleepMs(ms: i64) i64 {
    if (!is_wasm and ms > 0) kirana_io.sleep(std.Io.Duration.fromMilliseconds(@intCast(ms)), .awake) catch {};
    return 0;
}
