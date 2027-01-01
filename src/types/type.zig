const std = @import("std");
const config = @import("kirana_config");

pub const Kind = enum { dynamic, none, boolean, integer, float, string, function, never, unknown };
pub const Type = struct { kind: Kind, name: []const u8 };
pub const TypeId = u32;
pub const Guard = enum { none, check_integer, check_float, check_boolean, check_string, box_dynamic };

pub const SizedKind = enum {
    void_t,
    bool_t,
    u8_t,
    u16_t,
    u32_t,
    i32_t,
    i64_t,
    f32_t,
    f64_t,
    usize_t,

    pub fn zigName(self: SizedKind) []const u8 {
        return switch (self) {
            .void_t => "void",
            .bool_t => "bool",
            .u8_t => "u8",
            .u16_t => "u16",
            .u32_t => "u32",
            .i32_t => "i32",
            .i64_t => "i64",
            .f32_t => "f32",
            .f64_t => "f64",
            .usize_t => "usize",
        };
    }

    pub fn cName(self: SizedKind) []const u8 {
        return switch (self) {
            .void_t => "void",
            .bool_t => "bool",
            .u8_t => "uint8_t",
            .u16_t => "uint16_t",
            .u32_t => "uint32_t",
            .i32_t => "int32_t",
            .i64_t => "int64_t",
            .f32_t => "float",
            .f64_t => "double",
            .usize_t => "size_t",
        };
    }

    pub fn isInt(self: SizedKind) bool {
        return switch (self) {
            .u8_t, .u16_t, .u32_t, .i32_t, .i64_t, .usize_t => true,
            else => false,
        };
    }

    pub fn isFloat(self: SizedKind) bool {
        return self == .f32_t or self == .f64_t;
    }
};

pub const FixedArrayType = struct {
    elem: SizedKind,
    len: usize,
};

pub fn parseSizedType(name: []const u8) ?SizedKind {
    const t = std.mem.trim(u8, name, " \t");
    if (std.mem.eql(u8, t, "void") or std.mem.eql(u8, t, "none")) return .void_t;
    if (std.mem.eql(u8, t, "bool")) return .bool_t;
    if (std.mem.eql(u8, t, "u8")) return .u8_t;
    if (std.mem.eql(u8, t, "u16")) return .u16_t;
    if (std.mem.eql(u8, t, "u32")) return .u32_t;
    if (std.mem.eql(u8, t, "i32")) return .i32_t;
    if (std.mem.eql(u8, t, "i64") or std.mem.eql(u8, t, "int")) return .i64_t;
    if (std.mem.eql(u8, t, "f32")) return .f32_t;
    if (std.mem.eql(u8, t, "f64") or std.mem.eql(u8, t, "float")) return .f64_t;
    if (std.mem.eql(u8, t, "usize")) return .usize_t;
    return null;
}

pub fn parseFixedArrayType(name: []const u8) ?FixedArrayType {
    const t = std.mem.trim(u8, name, " \t");
    const open = std.mem.indexOfScalar(u8, t, '[') orelse return null;
    if (!std.mem.endsWith(u8, t, "]")) return null;
    const base = std.mem.trimEnd(u8, t[0..open], " \t");
    if (!std.mem.eql(u8, base, "array") and !std.mem.eql(u8, base, "buffer")) return null;
    const inner = std.mem.trim(u8, t[open + 1 .. t.len - 1], " \t");
    const comma = std.mem.indexOfScalar(u8, inner, ',') orelse return null;
    const elem_s = std.mem.trim(u8, inner[0..comma], " \t");
    const len_s = std.mem.trim(u8, inner[comma + 1 ..], " \t");
    const elem = parseSizedType(elem_s) orelse return null;
    if (elem == .void_t) return null;
    const len = std.fmt.parseInt(usize, len_s, 10) catch return null;
    if (len == 0) return null;
    return .{ .elem = elem, .len = len };
}

pub fn baseTypeName(name: []const u8) []const u8 {
    var trimmed = std.mem.trim(u8, name, " \t");
    if (std.mem.endsWith(u8, trimmed, "?")) trimmed = std.mem.trimEnd(u8, trimmed[0 .. trimmed.len - 1], " \t");
    if (std.mem.indexOfScalar(u8, trimmed, '[')) |bracket| trimmed = std.mem.trimEnd(u8, trimmed[0..bracket], " \t");
    return trimmed;
}

pub fn isBuiltinContainer(name: []const u8) bool {
    return std.mem.eql(u8, name, "list") or
        std.mem.eql(u8, name, "array") or
        std.mem.eql(u8, name, "dict") or
        std.mem.eql(u8, name, "set") or
        std.mem.eql(u8, name, "tuple") or
        std.mem.eql(u8, name, "bytes") or
        std.mem.eql(u8, name, "buffer") or
        std.mem.eql(u8, name, "any") or
        std.mem.eql(u8, name, "object") or
        std.mem.eql(u8, name, "Optional") or
        std.mem.eql(u8, name, "Result");
}

pub fn fromName(name: []const u8) Type {
    const trimmed = std.mem.trim(u8, name, " \t");
    if (std.mem.indexOfScalar(u8, trimmed, '|') != null) {
        var parts = std.mem.splitScalar(u8, trimmed, '|');
        while (parts.next()) |part| {
            const p = std.mem.trim(u8, part, " \t");
            if (p.len == 0) return .{ .kind = .unknown, .name = name };
            if (fromName(p).kind == .unknown) return .{ .kind = .unknown, .name = name };
        }
        return .{ .kind = .dynamic, .name = name };
    }
    if (std.mem.endsWith(u8, trimmed, "?")) {
        const inner = std.mem.trimEnd(u8, trimmed[0 .. trimmed.len - 1], " \t");
        if (inner.len == 0 or fromName(inner).kind == .unknown) return .{ .kind = .unknown, .name = name };
        return .{ .kind = .dynamic, .name = name };
    }
    if (std.mem.indexOfScalar(u8, trimmed, '[')) |bracket| {
        const base = std.mem.trimEnd(u8, trimmed[0..bracket], " \t");
        if (isBuiltinContainer(base)) return .{ .kind = .dynamic, .name = name };
        return .{ .kind = .unknown, .name = name };
    }
    if (isBuiltinContainer(trimmed)) return .{ .kind = .dynamic, .name = name };
    if (parseSizedType(trimmed)) |st| {
        const k: Kind = switch (st) {
            .void_t => .none,
            .bool_t => .boolean,
            .u8_t, .u16_t, .u32_t, .i32_t, .i64_t, .usize_t => .integer,
            .f32_t, .f64_t => .float,
        };
        return .{ .kind = k, .name = name };
    }
    const kind: Kind = if (config.resolveTypeTag(trimmed)) |tag| switch (tag) {
        .integer => .integer,
        .float => .float,
        .boolean => .boolean,
        .string => .string,
        .none => .none,
        .dynamic => .dynamic,
        .function => .function,
        .never => .never,
        .list, .tuple, .set => .dynamic,
    } else .unknown;
    return .{ .kind = kind, .name = name };
}

pub fn isValid(t: Type) bool {
    return t.kind != .unknown;
}
pub fn consistent(actual: Type, expected: Type) bool {
    return actual.kind == expected.kind or actual.kind == .dynamic or expected.kind == .dynamic;
}

pub fn assignable(actual: Type, expected: Type) bool {
    if (actual.kind == .never) return true;
    return consistent(actual, expected);
}

pub fn join(left: Type, right: Type) Type {
    if (left.kind == .never) return right;
    if (right.kind == .never) return left;
    if (left.kind == right.kind) return left;
    return .{ .kind = .dynamic, .name = "dinamika" };
}

pub fn guardFor(actual: Type, expected: Type) Guard {
    if (actual.kind == .dynamic and expected.kind != .dynamic) return switch (expected.kind) {
        .integer => .check_integer,
        .float => .check_float,
        .boolean => .check_boolean,
        .string => .check_string,
        else => .none,
    };
    if (expected.kind == .dynamic and actual.kind != .dynamic) return .box_dynamic;
    return .none;
}

test "type algebra handles assignability and joins" {
    const integer = fromName("int");
    const floating = fromName("float");
    const dynamic = fromName("dinamika");
    try std.testing.expect(assignable(.{ .kind = .never, .name = "never" }, integer));
    try std.testing.expect(assignable(integer, dynamic));
    try std.testing.expect(!assignable(integer, floating));
    try std.testing.expectEqual(Kind.integer, join(integer, .{ .kind = .never, .name = "never" }).kind);
    try std.testing.expectEqual(Kind.dynamic, join(integer, floating).kind);
    try std.testing.expectEqual(Kind.integer, fromName("u8").kind);
    try std.testing.expectEqual(Kind.integer, fromName("u16").kind);
    try std.testing.expectEqual(Kind.integer, fromName("u32").kind);
    try std.testing.expectEqual(Kind.integer, fromName("i32").kind);
    try std.testing.expectEqual(Kind.integer, fromName("usize").kind);
    try std.testing.expectEqual(Kind.float, fromName("f32").kind);
    try std.testing.expectEqual(SizedKind.u8_t, parseSizedType("u8").?);
    try std.testing.expectEqual(SizedKind.f32_t, parseSizedType("f32").?);
    const arr = parseFixedArrayType("array[u8, 64]").?;
    try std.testing.expectEqual(SizedKind.u8_t, arr.elem);
    try std.testing.expectEqual(@as(usize, 64), arr.len);
    const buf = parseFixedArrayType("buffer[u16, 16]").?;
    try std.testing.expectEqual(SizedKind.u16_t, buf.elem);
    try std.testing.expectEqual(@as(usize, 16), buf.len);
    try std.testing.expect(parseFixedArrayType("array[u8, 0]") == null);
}
