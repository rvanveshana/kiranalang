//! Embedded AOT Polymorphic Operators, Strings, Conversions, Slicing & I/O (`kirana_aot_ops_rt.zig`).

const std = @import("std");
const builtin = @import("builtin");
const is_wasm = builtin.os.tag == .freestanding;
const rt = @import("kirana_aot_rt.zig");
const RtVal = rt.RtVal;
const RtList = rt.RtList;
const RtDict = rt.RtDict;
const KiranaError = rt.KiranaError;

fn isZigStr(comptime T: type) bool {
    if (T == []const u8 or T == []u8) return true;
    return @typeInfo(T) == .pointer and @typeInfo(@typeInfo(T).pointer.child) == .array and @typeInfo(@typeInfo(T).pointer.child).array.child == u8;
}

fn AddReturn(comptime TA: type, comptime TB: type) type {
    if (isZigStr(TA) or isZigStr(TB)) return []const u8;
    if (TA == RtVal or TB == RtVal) return RtVal;
    if (TA == f64 or TB == f64 or TA == comptime_float or TB == comptime_float) return f64;
    return i64;
}

fn isIntT(comptime T: type) bool { return T == i64 or T == comptime_int; }
fn isFloatT(comptime T: type) bool { return T == f64 or T == comptime_float; }

pub inline fn kiranaAdd(a: anytype, b: anytype) AddReturn(@TypeOf(a), @TypeOf(b)) {
    const TA = @TypeOf(a);
    const TB = @TypeOf(b);
    if (comptime isZigStr(TA) or isZigStr(TB)) {
        const out = std.mem.concat(rt.allocator(), u8, &.{ kiranaToStr(a), kiranaToStr(b) }) catch @panic("OOM");
        rt.trackBytes(out);
        return out;
    } else if (comptime isIntT(TA) and isIntT(TB)) {
        return @as(i64, a) + @as(i64, b);
    } else if (comptime isFloatT(TA) and isFloatT(TB)) {
        return @as(f64, a) + @as(f64, b);
    } else if (comptime TA == RtVal or TB == RtVal) {
        const av = RtVal.from(a);
        const bv = RtVal.from(b);
        if (av == .str_v or bv == .str_v) {
            const out = std.mem.concat(rt.allocator(), u8, &.{ kiranaToStr(av), kiranaToStr(bv) }) catch @panic("OOM");
            rt.trackBytes(out);
            return .{ .str_v = out };
        }
        return if (av == .float_v or bv == .float_v) .{ .float_v = av.asFloat() + bv.asFloat() } else .{ .int_v = av.asInt() + bv.asInt() };
    } else if (comptime AddReturn(TA, TB) == f64) {
        return RtVal.from(a).asFloat() + RtVal.from(b).asFloat();
    } else {
        return @as(i64, @intCast(a)) + @as(i64, @intCast(b));
    }
}

pub inline fn kiranaSub(a: anytype, b: anytype) RuntimeNum(@TypeOf(a), @TypeOf(b)) {
    const TA = @TypeOf(a);
    const TB = @TypeOf(b);
    const R = RuntimeNum(TA, TB);
    if (comptime isIntT(TA) and isIntT(TB)) return @as(i64, a) - @as(i64, b);
    if (comptime isFloatT(TA) and isFloatT(TB)) return @as(f64, a) - @as(f64, b);
    if (comptime R == RtVal) {
        const av = RtVal.from(a);
        const bv = RtVal.from(b);
        return if (av == .float_v or bv == .float_v) .{ .float_v = av.asFloat() - bv.asFloat() } else .{ .int_v = av.asInt() - bv.asInt() };
    } else if (comptime R == f64) {
        return RtVal.from(a).asFloat() - RtVal.from(b).asFloat();
    } else {
        return RtVal.from(a).asInt() - RtVal.from(b).asInt();
    }
}

pub inline fn kiranaMul(a: anytype, b: anytype) RuntimeNum(@TypeOf(a), @TypeOf(b)) {
    const TA = @TypeOf(a);
    const TB = @TypeOf(b);
    const R = RuntimeNum(TA, TB);
    if (comptime isIntT(TA) and isIntT(TB)) return @as(i64, a) * @as(i64, b);
    if (comptime isFloatT(TA) and isFloatT(TB)) return @as(f64, a) * @as(f64, b);
    if (comptime R == RtVal) {
        const av = RtVal.from(a);
        const bv = RtVal.from(b);
        return if (av == .float_v or bv == .float_v) .{ .float_v = av.asFloat() * bv.asFloat() } else .{ .int_v = av.asInt() * bv.asInt() };
    } else if (comptime R == f64) {
        return RtVal.from(a).asFloat() * RtVal.from(b).asFloat();
    } else {
        return RtVal.from(a).asInt() * RtVal.from(b).asInt();
    }
}

inline fn kiranaCmp(a: anytype, b: anytype) i8 {
    const TA = @TypeOf(a);
    const TB = @TypeOf(b);
    if (comptime isIntT(TA) and isIntT(TB)) {
        const ai: i64 = a;
        const bi: i64 = b;
        return if (ai < bi) -1 else if (ai > bi) 1 else 0;
    }
    if (comptime isFloatT(TA) and isFloatT(TB)) {
        const af: f64 = a;
        const bf: f64 = b;
        return if (af < bf) -1 else if (af > bf) 1 else 0;
    }
    const av = RtVal.from(a);
    const bv = RtVal.from(b);
    if (av == .str_v and bv == .str_v) return switch (std.mem.order(u8, av.str_v, bv.str_v)) {
        .lt => -1,
        .eq => 0,
        .gt => 1,
    };
    const af = av.asFloat();
    const bf = bv.asFloat();
    return if (af < bf) -1 else if (af > bf) 1 else 0;
}
pub inline fn kiranaLt(a: anytype, b: anytype) bool { return kiranaCmp(a, b) < 0; }
pub inline fn kiranaLe(a: anytype, b: anytype) bool { return kiranaCmp(a, b) <= 0; }
pub inline fn kiranaGt(a: anytype, b: anytype) bool { return kiranaCmp(a, b) > 0; }
pub inline fn kiranaGe(a: anytype, b: anytype) bool { return kiranaCmp(a, b) >= 0; }
pub fn kiranaShl(a: anytype, b: anytype) i64 {
    const bi = RtVal.from(b).asInt();
    return if (bi < 0 or bi >= 63) 0 else RtVal.from(a).asInt() << @intCast(bi);
}
pub fn kiranaShr(a: anytype, b: anytype) i64 {
    const ai = RtVal.from(a).asInt();
    const bi = RtVal.from(b).asInt();
    return if (bi < 0 or bi >= 63) (if (ai < 0) -1 else 0) else ai >> @intCast(bi);
}

pub inline fn kiranaEq(a: anytype, b: anytype) bool {
    if (comptime isIntT(@TypeOf(a)) and isIntT(@TypeOf(b))) return @as(i64, a) == @as(i64, b);
    if (comptime isFloatT(@TypeOf(a)) and isFloatT(@TypeOf(b))) return @as(f64, a) == @as(f64, b);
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

pub fn clampBound(raw: ?i64, len: usize, default: usize) usize {
    const v = raw orelse return default;
    const li: i64 = @intCast(len);
    const p = if (v < 0) li + v else v;
    return @intCast(@max(@min(p, li), 0));
}

fn utf8ByteOffset(s: []const u8, cp_idx: usize) usize {
    var i: usize = 0;
    var cp: usize = 0;
    while (i < s.len and cp < cp_idx) : (cp += 1) i = @min(i + (std.unicode.utf8ByteSequenceLength(s[i]) catch 1), s.len);
    return i;
}

fn SliceReturn(comptime T: type) type {
    if (T == *RtList or T == *const RtList) return *RtList;
    if (T == RtVal) return RtVal;
    if (T == []const u8 or T == []u8) return []const u8;
    if (@typeInfo(T) == .pointer and @typeInfo(@typeInfo(T).pointer.child) == .array) return []const u8;
    return T;
}

fn toOptI64(v: anytype) ?i64 {
    const T = @TypeOf(v);
    if (T == @TypeOf(null)) return null;
    if (T == ?i64) return v;
    if (T == RtVal) return if (v == .none) null else v.asInt();
    return @intCast(v);
}

pub fn kiranaSlice(obj: anytype, start_in: anytype, end_in: anytype) SliceReturn(@TypeOf(obj)) {
    const start = toOptI64(start_in);
    const end = toOptI64(end_in);
    const T = @TypeOf(obj);
    if (T == *RtList or T == *const RtList) return obj.slice(start, end);
    if (T == RtVal) return switch (obj) {
        .list_v => |l| .{ .list_v = l.slice(start, end) },
        .str_v => |s| .{ .str_v = kiranaSlice(s, start, end) },
        else => obj,
    };
    if (T == []const u8 or T == []u8 or (@typeInfo(T) == .pointer and @typeInfo(@typeInfo(T).pointer.child) == .array)) {
        const str: []const u8 = obj;
        const cp_len = std.unicode.utf8CountCodepoints(str) catch str.len;
        const s = clampBound(start, cp_len, 0);
        const e = clampBound(end, cp_len, cp_len);
        if (s >= e) return "";
        return str[utf8ByteOffset(str, s)..utf8ByteOffset(str, e)];
    }
    return obj;
}

pub fn kiranaIter(obj: anytype) []const RtVal {
    const T = @TypeOf(obj);
    if (T == *RtList) return obj.items.items;
    if (T == *RtDict) return obj.keys().items.items;
    if (T == i64 or T == comptime_int) return (RtList.fromRange(0, @intCast(obj), 1) catch return &.{}).items.items;
    if (T == RtVal) return switch (obj) {
        .list_v => |l| l.items.items,
        .dict_v => |d| d.keys().items.items,
        .int_v => |n| (RtList.fromRange(0, n, 1) catch return &.{}).items.items,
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

pub fn kiranaToInt(v: anytype) KiranaError!i64 {
    const rv = RtVal.from(v);
    if (rv == .str_v) return std.fmt.parseInt(i64, std.mem.trim(u8, rv.str_v, " \t\r\n"), 10) catch rt.throwBuiltin("ValueError", "invalid int literal");
    return rv.asInt();
}
pub fn kiranaToFloat(v: anytype) KiranaError!f64 {
    const rv = RtVal.from(v);
    if (rv == .str_v) return std.fmt.parseFloat(f64, std.mem.trim(u8, rv.str_v, " \t\r\n")) catch rt.throwBuiltin("ValueError", "invalid float literal");
    return rv.asFloat();
}
pub fn kiranaToBool(v: anytype) bool {
    return RtVal.from(v).truthy();
}
pub fn kiranaToStr(v: anytype) []const u8 {
    const T = @TypeOf(v);
    if (comptime @typeInfo(T) == .@"struct" and T != RtVal) {
        if (comptime @hasDecl(T, "__str__")) {
            var copy = v;
            const R = @TypeOf(copy.__str__());
            if (@typeInfo(R) == .error_union) {
                if (copy.__str__()) |res| return kiranaToStr(res) else |_| return "<error>";
            } else return kiranaToStr(copy.__str__());
        }
        return "<" ++ @typeName(T) ++ " instance>";
    }
    if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one and @typeInfo(@typeInfo(T).pointer.child) == .@"struct") {
        const C = @typeInfo(T).pointer.child;
        if (comptime C != RtList and C != RtDict and C != rt.RtBuf and C != rt.RtClosure and C != rt.RtCell and C != rt.RtObject) {
            if (comptime @hasDecl(C, "__str__")) {
                const R = @TypeOf(v.__str__());
                if (@typeInfo(R) == .error_union) {
                    if (v.__str__()) |res| return kiranaToStr(res) else |_| return "<error>";
                } else return kiranaToStr(v.__str__());
            }
            return "<" ++ @typeName(C) ++ " instance>";
        }
    }
    const rv = RtVal.from(v);
    return switch (rv) {
        .str_v => |s| s,
        .none => "none",
        .bool_v => |b| if (b) "true" else "false",
        .int_v => |n| blk: {
            const out = std.fmt.allocPrint(rt.allocator(), "{d}", .{n}) catch break :blk "";
            rt.trackBytes(out);
            break :blk out;
        },
        .float_v => |f| blk: {
            const out = std.fmt.allocPrint(rt.allocator(), "{d}", .{f}) catch break :blk "";
            rt.trackBytes(out);
            break :blk out;
        },
        .list_v => |l| blk: {
            var out: std.ArrayListUnmanaged(u8) = .empty;
            out.append(rt.allocator(), '[') catch break :blk "[]";
            for (l.items.items, 0..) |it, idx| {
                if (idx > 0) out.appendSlice(rt.allocator(), ", ") catch {};
                out.appendSlice(rt.allocator(), kiranaToStr(it)) catch {};
            }
            out.append(rt.allocator(), ']') catch {};
            const owned = out.toOwnedSlice(rt.allocator()) catch break :blk "[]";
            rt.trackBytes(owned);
            break :blk owned;
        },
        .dict_v => |d| blk: {
            d.ensureDynamic();
            var out: std.ArrayListUnmanaged(u8) = .empty;
            out.append(rt.allocator(), '{') catch break :blk "{}";
            var it = d.map.iterator();
            var first = true;
            while (it.next()) |e| {
                if (!first) out.appendSlice(rt.allocator(), ", ") catch {};
                first = false;
                out.appendSlice(rt.allocator(), kiranaToStr(e.key_ptr.*)) catch {};
                out.appendSlice(rt.allocator(), ": ") catch {};
                out.appendSlice(rt.allocator(), kiranaToStr(e.value_ptr.*)) catch {};
            }
            out.append(rt.allocator(), '}') catch {};
            const owned = out.toOwnedSlice(rt.allocator()) catch break :blk "{}";
            rt.trackBytes(owned);
            break :blk owned;
        },
        .buf_v => "<buffer>",
        .closure_v => "<function>",
        .object_v => |o| blk: {
            if (o.call("__str__", &.{})) |res| {
                if (res == .str_v) break :blk res.str_v;
            } else |_| {}
            break :blk o.class_name;
        },
        .ptr_v => "<ptr>",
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
        .closure_v => "function",
        .object_v => |o| o.class_name,
        .ptr_v => "ptr",
    };
}

pub fn kiranaStrStrip(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n");
}
pub fn kiranaStrUpper(s: []const u8) []const u8 {
    const out = rt.allocator().alloc(u8, s.len) catch @panic("OOM");
    for (s, 0..) |c, i| out[i] = std.ascii.toUpper(c);
    rt.trackBytes(out);
    return out;
}
pub fn kiranaStrLower(s: []const u8) []const u8 {
    const out = rt.allocator().alloc(u8, s.len) catch @panic("OOM");
    for (s, 0..) |c, i| out[i] = std.ascii.toLower(c);
    rt.trackBytes(out);
    return out;
}
pub fn kiranaStrFind(s: []const u8, needle: []const u8) i64 {
    const byte_idx = std.mem.indexOf(u8, s, needle) orelse return -1;
    return @intCast(std.unicode.utf8CountCodepoints(s[0..byte_idx]) catch byte_idx);
}
pub fn kiranaStrReplace(s: []const u8, from: []const u8, to: []const u8) []const u8 {
    if (from.len == 0) return s;
    const out = std.mem.replaceOwned(u8, rt.allocator(), s, from, to) catch @panic("OOM");
    rt.trackBytes(out);
    return out;
}
pub fn kiranaStrSplit(s: []const u8, delim: []const u8) *RtList {
    const out = RtList.create(&.{});
    if (delim.len == 0) {
        var i: usize = 0;
        while (i < s.len) {
            const clen = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
            const end = @min(i + clen, s.len);
            out.append(s[i..end]);
            i = end;
        }
        return out;
    }
    var it = std.mem.splitSequence(u8, s, delim);
    while (it.next()) |part| out.append(part);
    return out;
}
pub fn kiranaStrJoin(sep: []const u8, list: *const RtList) []const u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    for (list.items.items, 0..) |item, i| {
        if (i > 0) out.appendSlice(rt.allocator(), sep) catch @panic("OOM");
        out.appendSlice(rt.allocator(), kiranaToStr(item)) catch @panic("OOM");
    }
    const owned = out.toOwnedSlice(rt.allocator()) catch @panic("OOM");
    rt.trackBytes(owned);
    return owned;
}

pub fn kiranaFormat(parts: []const RtVal) []const u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    for (parts) |p| out.appendSlice(rt.allocator(), kiranaToStr(p)) catch @panic("OOM");
    const owned = out.toOwnedSlice(rt.allocator()) catch @panic("OOM");
    rt.trackBytes(owned);
    return owned;
}

fn RuntimeNum(comptime A: type, comptime B: type) type {
    if (A == f64 or B == f64 or A == comptime_float or B == comptime_float) return f64;
    if (A == RtVal or B == RtVal) return RtVal;
    return i64;
}

pub fn kiranaLen(v: anytype) i64 {
    const T = @TypeOf(v);
    if (T == *RtList or T == *const RtList) return v.length();
    if (T == *RtDict or T == *const RtDict) return v.length();
    if (T == *rt.RtBuf or T == *const rt.RtBuf) return @intCast(v.len);
    if (T == []const u8 or T == []u8) return @intCast(std.unicode.utf8CountCodepoints(v) catch v.len);
    if (@typeInfo(T) == .pointer and @typeInfo(@typeInfo(T).pointer.child) == .array) {
        const slice: []const u8 = v;
        return @intCast(std.unicode.utf8CountCodepoints(slice) catch slice.len);
    }
    if (T == RtVal) return switch (v) {
        .str_v => |s| @intCast(std.unicode.utf8CountCodepoints(s) catch s.len),
        .list_v => |l| l.length(),
        .dict_v => |d| d.length(),
        .buf_v => |b| @intCast(b.len),
        else => 0,
    };
    return 0;
}

pub fn kiranaDiv(a: anytype, b: anytype) KiranaError!RuntimeNum(@TypeOf(a), @TypeOf(b)) {
    const R = RuntimeNum(@TypeOf(a), @TypeOf(b));
    if (R == RtVal) {
        const av = RtVal.from(a);
        const bv = RtVal.from(b);
        if (av == .float_v or bv == .float_v) {
            const bf = bv.asFloat();
            if (bf == 0.0) return rt.throwBuiltin("ZeroDivisionError", "float division by zero");
            return .{ .float_v = av.asFloat() / bf };
        }
        const ai = av.asInt();
        const bi = bv.asInt();
        if (bi == 0) return rt.throwBuiltin("ZeroDivisionError", "integer division by zero");
        if (ai == std.math.minInt(i64) and bi == -1) return rt.throwBuiltin("OverflowError", "integer overflow");
        return .{ .int_v = @divTrunc(ai, bi) };
    }
    if (R == f64) {
        const af: f64 = RtVal.from(a).asFloat();
        const bf: f64 = RtVal.from(b).asFloat();
        if (bf == 0.0) return rt.throwBuiltin("ZeroDivisionError", "float division by zero");
        return af / bf;
    }
    const ai: i64 = @intCast(a);
    const bi: i64 = @intCast(b);
    if (bi == 0) return rt.throwBuiltin("ZeroDivisionError", "integer division by zero");
    if (ai == std.math.minInt(i64) and bi == -1) return rt.throwBuiltin("OverflowError", "integer overflow");
    return @divTrunc(ai, bi);
}
pub inline fn kiranaModPos(a: anytype, comptime b: i64) i64 {
    const ai: i64 = if (@TypeOf(a) == i64) a else RtVal.from(a).asInt();
    return if (ai >= 0) @intCast(@as(u64, @intCast(ai)) % @as(u64, @intCast(b))) else @rem(ai, b);
}
pub inline fn kiranaMod(a: anytype, b: anytype) KiranaError!RuntimeNum(@TypeOf(a), @TypeOf(b)) {
    const R = RuntimeNum(@TypeOf(a), @TypeOf(b));
    if (R == RtVal) {
        const av = RtVal.from(a);
        const bv = RtVal.from(b);
        if (av == .float_v or bv == .float_v) {
            const bf = bv.asFloat();
            if (bf == 0.0) return rt.throwBuiltin("ZeroDivisionError", "float modulo by zero");
            return .{ .float_v = @rem(av.asFloat(), bf) };
        }
        const ai = av.asInt();
        const bi = bv.asInt();
        if (bi == 0) return rt.throwBuiltin("ZeroDivisionError", "integer modulo by zero");
        if (ai == std.math.minInt(i64) and bi == -1) return .{ .int_v = 0 };
        return .{ .int_v = @rem(ai, bi) };
    }
    if (R == f64) {
        const af: f64 = RtVal.from(a).asFloat();
        const bf: f64 = RtVal.from(b).asFloat();
        if (bf == 0.0) return rt.throwBuiltin("ZeroDivisionError", "float modulo by zero");
        return @rem(af, bf);
    }
    const ai: i64 = @intCast(a);
    const bi: i64 = @intCast(b);
    if (bi == 0) return rt.throwBuiltin("ZeroDivisionError", "integer modulo by zero");
    if (ai == std.math.minInt(i64) and bi == -1) return 0;
    return @rem(ai, bi);
}
pub fn kiranaFloorDiv(a: anytype, b: anytype) KiranaError!RuntimeNum(@TypeOf(a), @TypeOf(b)) {
    const R = RuntimeNum(@TypeOf(a), @TypeOf(b));
    if (R == RtVal) {
        const av = RtVal.from(a);
        const bv = RtVal.from(b);
        if (av == .float_v or bv == .float_v) {
            const bf = bv.asFloat();
            if (bf == 0.0) return rt.throwBuiltin("ZeroDivisionError", "float floor division by zero");
            return .{ .float_v = @floor(av.asFloat() / bf) };
        }
        const ai = av.asInt();
        const bi = bv.asInt();
        if (bi == 0) return rt.throwBuiltin("ZeroDivisionError", "integer floor division by zero");
        if (ai == std.math.minInt(i64) and bi == -1) return rt.throwBuiltin("OverflowError", "integer floor division overflow");
        return .{ .int_v = @divFloor(ai, bi) };
    }
    if (R == f64) {
        const af: f64 = RtVal.from(a).asFloat();
        const bf: f64 = RtVal.from(b).asFloat();
        if (bf == 0.0) return rt.throwBuiltin("ZeroDivisionError", "float floor division by zero");
        return @floor(af / bf);
    }
    const ai: i64 = @intCast(a);
    const bi: i64 = @intCast(b);
    if (bi == 0) return rt.throwBuiltin("ZeroDivisionError", "integer floor division by zero");
    if (ai == std.math.minInt(i64) and bi == -1) return rt.throwBuiltin("OverflowError", "integer floor division overflow");
    return @divFloor(ai, bi);
}
pub fn kiranaPow(a: anytype, b: anytype) f64 {
    return std.math.pow(f64, RtVal.from(a).asFloat(), RtVal.from(b).asFloat());
}
pub fn kiranaCoalesce(a: anytype, b: anytype) RtVal {
    const av = RtVal.from(a);
    return if (av == .none) RtVal.from(b) else av;
}

fn utf8CodepointAt(s: []const u8, raw_i: i64) KiranaError!i64 {
    const cp_len: i64 = @intCast(std.unicode.utf8CountCodepoints(s) catch s.len);
    const idx = if (raw_i < 0) cp_len + raw_i else raw_i;
    if (idx < 0 or idx >= cp_len) return rt.throwBuiltin("IndexError", "string index out of range");
    const target: usize = @intCast(idx);
    var bi: usize = 0;
    var ci: usize = 0;
    while (bi < s.len) : (ci += 1) {
        const clen = std.unicode.utf8ByteSequenceLength(s[bi]) catch 1;
        if (ci == target) return if (bi + clen <= s.len) @intCast(std.unicode.utf8Decode(s[bi .. bi + clen]) catch s[bi]) else s[bi];
        bi += @min(clen, s.len - bi);
    }
    return rt.throwBuiltin("IndexError", "string index out of range");
}
pub fn kiranaGet(obj: anytype, key: anytype) KiranaError!RtVal {
    const T = @TypeOf(obj);
    if (T == *RtDict) return obj.getRequired(key);
    if (T == *RtList) return obj.get(RtVal.from(key).asInt());
    if (T == []const u8 or T == []u8) return .{ .int_v = try utf8CodepointAt(obj, RtVal.from(key).asInt()) };
    if (T == RtVal) return switch (obj) {
        .dict_v => |d| d.getRequired(key),
        .list_v => |l| l.get(RtVal.from(key).asInt()),
        .str_v => |s| .{ .int_v = try utf8CodepointAt(s, RtVal.from(key).asInt()) },
        else => .none,
    };
    return .none;
}
pub fn kiranaDictGet(obj: anytype, key: anytype) RtVal {
    const T = @TypeOf(obj);
    if (T == *RtDict or T == *const RtDict) return obj.get(key);
    return if (T == RtVal and obj == .dict_v) obj.dict_v.get(key) else .none;
}

pub fn bufGet(b_in: anytype, idx_in: anytype) KiranaError!RtVal {
    const b: *rt.RtBuf = if (@TypeOf(b_in) == *rt.RtBuf) b_in else if (@TypeOf(b_in) == RtVal and b_in == .buf_v) b_in.buf_v else return rt.throwBuiltin("TypeError", "expected buffer");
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
    const b: *rt.RtBuf = if (@TypeOf(b_in) == *rt.RtBuf) b_in else if (@TypeOf(b_in) == RtVal and b_in == .buf_v) b_in.buf_v else return rt.throwBuiltin("TypeError", "expected buffer");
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

pub fn kiranaWriteStr(s: []const u8) void {
    if (is_wasm) return;
    rt.writeSafeStdout(s);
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
                d.ensureDynamic();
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
            .closure_v => kiranaWriteStr("<function>"),
            .object_v => |o| kiranaWriteStr(kiranaToStr(RtVal{ .object_v = o })),
            .ptr_v => kiranaWriteStr("<ptr>"),
        }
        return;
    }
    if (T == *rt.RtObject or T == *const rt.RtObject) {
        kiranaWriteStr(kiranaToStr(RtVal{ .object_v = @constCast(v) }));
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
    if (T == []const u8 or T == [:0]const u8) {
        rt.writeSafeStdout(v);
    } else if (@typeInfo(T) == .pointer and @typeInfo(T).pointer.child == u8) {
        rt.writeSafeStdout(v);
    } else if (@typeInfo(T) == .pointer and @typeInfo(@typeInfo(T).pointer.child) == .array and @typeInfo(@typeInfo(T).pointer.child).array.child == u8) {
        rt.writeSafeStdout(v);
    } else if (T == bool) {
        rt.writeSafeStdout(if (v) "true" else "false");
    } else {
        var nbuf: [64]u8 = undefined;
        const txt = std.fmt.bufPrint(&nbuf, "{d}", .{v}) catch return;
        rt.writeSafeStdout(txt);
    }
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
pub fn kiranaMonotonicMs() i64 { return if (is_wasm) 0 else @intCast(@divTrunc(std.Io.Clock.now(.awake, rt.kirana_io).nanoseconds, std.time.ns_per_ms)); }
pub fn kiranaWallMs() i64 { return if (is_wasm) 0 else @intCast(@divTrunc(std.Io.Clock.now(.real, rt.kirana_io).nanoseconds, std.time.ns_per_ms)); }
pub fn kiranaSleepMs(ms: i64) i64 {
    if (!is_wasm and ms > 0) rt.kirana_io.sleep(std.Io.Duration.fromMilliseconds(@intCast(ms)), .awake) catch {};
    return 0;
}

pub inline fn kiranaGetAttr(obj: anytype, name: []const u8) RtVal {
    const T = @TypeOf(obj);
    return if (T == *rt.RtObject or T == *const rt.RtObject) obj.getField(name) else if (T == RtVal and obj == .object_v) obj.object_v.getField(name) else .none;
}
pub inline fn kiranaSetAttr(obj: anytype, name: []const u8, val: anytype) void {
    const T = @TypeOf(obj);
    if (T == *rt.RtObject) obj.setField(name, val) else if (T == RtVal and obj == .object_v) obj.object_v.setField(name, val);
}

pub inline fn kiranaCallMethod(recv: anytype, comptime name: []const u8, args: []const RtVal) KiranaError!RtVal {
    const T = @TypeOf(recv);
    if (comptime T == *rt.RtObject) return recv.call(name, args);
    if (comptime T == *RtDict) {
        if (comptime std.mem.eql(u8, name, "get")) return if (args.len >= 1) (recv.getOpt(args[0]) orelse (if (args.len >= 2) args[1] else .none)) else .none;
        if (comptime std.mem.eql(u8, name, "update")) { if (args.len >= 2) recv.update(args[0], args[1]); return .none; }
        if (comptime std.mem.eql(u8, name, "contains")) return .{ .bool_v = if (args.len >= 1) recv.contains(args[0]) else false };
    }
    const rv = RtVal.from(recv);
    switch (rv) {
        .object_v => |obj| return obj.call(name, args),
        .str_v => |s| {
            if (std.mem.eql(u8, name, "strip")) return .{ .str_v = kiranaStrStrip(s) };
            if (std.mem.eql(u8, name, "upper")) return .{ .str_v = kiranaStrUpper(s) };
            if (std.mem.eql(u8, name, "lower")) return .{ .str_v = kiranaStrLower(s) };
            if (std.mem.eql(u8, name, "length") or std.mem.eql(u8, name, "count")) return .{ .int_v = kiranaLen(s) };
            if (std.mem.eql(u8, name, "find") and args.len >= 1) return .{ .int_v = kiranaStrFind(s, kiranaToStr(args[0])) };
            if (std.mem.eql(u8, name, "split") and args.len >= 1) return .{ .list_v = kiranaStrSplit(s, kiranaToStr(args[0])) };
            if (std.mem.eql(u8, name, "join") and args.len >= 1) return .{ .str_v = kiranaStrJoin(s, if (args[0] == .list_v) args[0].list_v else RtList.create(&.{})) };
            if (std.mem.eql(u8, name, "replace") and args.len >= 2) return .{ .str_v = kiranaStrReplace(s, kiranaToStr(args[0]), kiranaToStr(args[1])) };
            if ((std.mem.eql(u8, name, "startswith") or std.mem.eql(u8, name, "starts_with")) and args.len >= 1) return .{ .bool_v = std.mem.startsWith(u8, s, kiranaToStr(args[0])) };
            if ((std.mem.eql(u8, name, "endswith") or std.mem.eql(u8, name, "ends_with")) and args.len >= 1) return .{ .bool_v = std.mem.endsWith(u8, s, kiranaToStr(args[0])) };
            return rt.throwBuiltin("AttributeError", name);
        },
        .list_v => |l| {
            if (std.mem.eql(u8, name, "append") and args.len >= 1) { l.append(args[0]); return .none; }
            if (std.mem.eql(u8, name, "insert") and args.len >= 2) { l.insert(args[0].asInt(), args[1]); return .none; }
            if (std.mem.eql(u8, name, "remove") and args.len >= 1) { l.remove(args[0]); return .none; }
            if (std.mem.eql(u8, name, "clear")) { l.clear(); return .none; }
            if (std.mem.eql(u8, name, "pop")) return try l.pop();
            if (std.mem.eql(u8, name, "reverse")) { l.reverse(); return .none; }
            if (std.mem.eql(u8, name, "sort")) { l.sort(); return .none; }
            if (std.mem.eql(u8, name, "length") or std.mem.eql(u8, name, "count")) return .{ .int_v = l.length() };
            if (std.mem.eql(u8, name, "contains") and args.len >= 1) return .{ .bool_v = l.contains(args[0]) };
            if (std.mem.eql(u8, name, "union") and args.len >= 1 and args[0] == .list_v) return .{ .list_v = l.unionSet(args[0].list_v) };
            if (std.mem.eql(u8, name, "intersection") and args.len >= 1 and args[0] == .list_v) return .{ .list_v = l.intersectionSet(args[0].list_v) };
            if (std.mem.eql(u8, name, "difference") and args.len >= 1 and args[0] == .list_v) return .{ .list_v = l.differenceSet(args[0].list_v) };
            return rt.throwBuiltin("AttributeError", name);
        },
        .dict_v => |d| {
            if (std.mem.eql(u8, name, "get") and args.len >= 1) return d.getOpt(args[0]) orelse (if (args.len >= 2) args[1] else .none);
            if (std.mem.eql(u8, name, "contains") and args.len >= 1) return .{ .bool_v = d.contains(args[0]) };
            if (std.mem.eql(u8, name, "remove") and args.len >= 1) { d.remove(args[0]); return .none; }
            if (std.mem.eql(u8, name, "clear")) { d.clear(); return .none; }
            if (std.mem.eql(u8, name, "update") and args.len >= 2) { d.update(args[0], args[1]); return .none; }
            if (std.mem.eql(u8, name, "pop") and args.len >= 1) return try d.pop(args[0]);
            if (std.mem.eql(u8, name, "keys")) return .{ .list_v = d.keys() };
            if (std.mem.eql(u8, name, "values")) return .{ .list_v = d.values() };
            if (std.mem.eql(u8, name, "items")) return .{ .list_v = d.items() };
            if (std.mem.eql(u8, name, "length") or std.mem.eql(u8, name, "count")) return .{ .int_v = d.length() };
            return rt.throwBuiltin("AttributeError", name);
        },
        else => return rt.throwBuiltin("AttributeError", name),
    }
}

pub const DType = enum(u8) {
    u8 = 0, i32 = 1, i64 = 2, f32 = 3, f64 = 4,
    pub fn elemSize(self: DType) usize { return switch (self) { .u8 => 1, .i32, .f32 => 4, .i64, .f64 => 8 }; }
    pub fn parse(s: []const u8) DType {
        if (std.mem.eql(u8, s, "u8")) return .u8;
        if (std.mem.eql(u8, s, "i32")) return .i32;
        if (std.mem.eql(u8, s, "i64")) return .i64;
        return if (std.mem.eql(u8, s, "f32")) .f32 else .f64;
    }
};

pub const RtBuf = struct {
    dtype: DType, len: usize, data: []u8,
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
    pub fn fromString(s: []const u8) *RtBuf { const b = alloc("u8", @as(i64, @intCast(s.len))); @memcpy(b.data, s); return b; }
    fn unwrap(v: anytype) *RtBuf { return if (@TypeOf(v) == *RtBuf) v else if (@TypeOf(v) == *const RtBuf) @constCast(v) else v.buf_v; }
    pub fn toString(v: anytype) []const u8 { return unwrap(v).data; }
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
            .f64 => for (@as([*]align(1) const f64, @ptrCast(self.data.ptr))[0..self.len]) |x| { acc += x; },
            .f32 => for (@as([*]align(1) const f32, @ptrCast(self.data.ptr))[0..self.len]) |x| { acc += @as(f64, x); },
            .i32 => for (0..self.len) |i| { acc += @floatFromInt(std.mem.readInt(i32, self.data[i * 4 ..][0..4], .little)); },
            .i64 => for (0..self.len) |i| { acc += @floatFromInt(std.mem.readInt(i64, self.data[i * 8 ..][0..8], .little)); },
            .u8 => for (self.data[0..self.len]) |x| { acc += @floatFromInt(x); },
        }
        return acc;
    }
};
