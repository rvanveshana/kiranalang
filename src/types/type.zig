const std = @import("std");

pub const Kind = enum { dynamic, none, boolean, integer, float, string, function, never, unknown };
pub const Type = struct { kind: Kind, name: []const u8 };
pub const TypeId = u32;
pub const Guard = enum { none, check_integer, check_float, check_boolean, check_string, box_dynamic };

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
    const kind: Kind = if (std.mem.eql(u8, trimmed, "int") or std.mem.eql(u8, trimmed, "integer") or std.mem.eql(u8, trimmed, "sankhye") or std.mem.eql(u8, trimmed, "ಸಂಖ್ಯೆ")) .integer else if (std.mem.eql(u8, trimmed, "float") or std.mem.eql(u8, trimmed, "dashamsha") or std.mem.eql(u8, trimmed, "ದಶಾಂಶ")) .float else if (std.mem.eql(u8, trimmed, "bool") or std.mem.eql(u8, trimmed, "boolean") or std.mem.eql(u8, trimmed, "tarka") or std.mem.eql(u8, trimmed, "ತರ್ಕ")) .boolean else if (std.mem.eql(u8, trimmed, "str") or std.mem.eql(u8, trimmed, "string") or std.mem.eql(u8, trimmed, "padya") or std.mem.eql(u8, trimmed, "ಪಠ್ಯ")) .string else if (std.mem.eql(u8, trimmed, "none") or std.mem.eql(u8, trimmed, "shunya") or std.mem.eql(u8, trimmed, "ಶೂನ್ಯ")) .none else if (std.mem.eql(u8, trimmed, "dinamika") or std.mem.eql(u8, trimmed, "dynamic")) .dynamic else if (std.mem.eql(u8, trimmed, "function") or std.mem.eql(u8, trimmed, "kriya") or std.mem.eql(u8, trimmed, "ಕ್ರಿಯೆ")) .function else if (std.mem.eql(u8, trimmed, "never")) .never else .unknown;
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
}
