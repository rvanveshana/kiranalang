const std = @import("std");

pub const Kind = enum { dynamic, none, boolean, integer, float, string, function, never, unknown };
pub const Type = struct { kind: Kind, name: []const u8 };
pub const TypeId = u32;
pub const Guard = enum { none, check_integer, check_float, check_boolean, check_string, box_dynamic };

pub fn fromName(name: []const u8) Type {
    const kind: Kind = if (std.mem.eql(u8, name, "int") or std.mem.eql(u8, name, "integer") or std.mem.eql(u8, name, "sankhye") or std.mem.eql(u8, name, "ಸಂಖ್ಯೆ")) .integer else if (std.mem.eql(u8, name, "float") or std.mem.eql(u8, name, "dashamsha") or std.mem.eql(u8, name, "ದಶಾಂಶ")) .float else if (std.mem.eql(u8, name, "bool") or std.mem.eql(u8, name, "boolean") or std.mem.eql(u8, name, "tarka") or std.mem.eql(u8, name, "ತರ್ಕ")) .boolean else if (std.mem.eql(u8, name, "str") or std.mem.eql(u8, name, "string") or std.mem.eql(u8, name, "padya") or std.mem.eql(u8, name, "ಪಠ್ಯ")) .string else if (std.mem.eql(u8, name, "none") or std.mem.eql(u8, name, "shunya") or std.mem.eql(u8, name, "ಶೂನ್ಯ")) .none else if (std.mem.eql(u8, name, "dinamika") or std.mem.eql(u8, name, "dynamic")) .dynamic else if (std.mem.eql(u8, name, "function") or std.mem.eql(u8, name, "kriya") or std.mem.eql(u8, name, "ಕ್ರಿಯೆ")) .function else if (std.mem.eql(u8, name, "never")) .never else .unknown;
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
