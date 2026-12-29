const std = @import("std");
const ast = @import("kirana_ast");
const config = @import("kirana_config");

pub fn binaryInfo(parser: anytype) ?struct { op: ast.BinaryOp, left_bp: u8, right_bp: u8 } {
    const raw = parser.tokens[parser.index].lexeme;
    const text = if (parser.tokens[parser.index].kind == .keyword) config.keywordCanonicalFor(parser.language, raw) orelse raw else raw;
    const op: ast.BinaryOp = if (std.mem.eql(u8, text, "or")) .logic_or else if (std.mem.eql(u8, text, "and")) .logic_and else if (std.mem.eql(u8, text, "??")) .coalesce else if (std.mem.eql(u8, text, "==")) .equal else if (std.mem.eql(u8, text, "!=")) .not_equal else if (std.mem.eql(u8, text, "<")) .less else if (std.mem.eql(u8, text, "<=")) .less_equal else if (std.mem.eql(u8, text, ">")) .greater else if (std.mem.eql(u8, text, ">=")) .greater_equal else if (std.mem.eql(u8, text, "|")) .bit_or else if (std.mem.eql(u8, text, "^")) .bit_xor else if (std.mem.eql(u8, text, "&")) .bit_and else if (std.mem.eql(u8, text, "<<")) .shl else if (std.mem.eql(u8, text, ">>")) .shr else if (std.mem.eql(u8, text, "+")) .add else if (std.mem.eql(u8, text, "-")) .subtract else if (std.mem.eql(u8, text, "*")) .multiply else if (std.mem.eql(u8, text, "/")) .divide else if (std.mem.eql(u8, text, "//")) .floor_div else if (std.mem.eql(u8, text, "%")) .modulo else if (std.mem.eql(u8, text, "**")) .power else if (std.mem.eql(u8, text, "in")) .in_op else if (std.mem.eql(u8, text, "is")) .is else return null;
    const bp: u8 = switch (op) {
        .logic_or => 10,
        .coalesce => 15,
        .logic_and => 20,
        .equal, .not_equal, .less, .less_equal, .greater, .greater_equal, .in_op, .is => 30,
        .bit_or => 32,
        .bit_xor => 34,
        .bit_and => 36,
        .shl, .shr => 38,
        .add, .subtract => 40,
        .multiply, .divide, .floor_div, .modulo => 50,
        .power => 60,
    };
    const right_bp: u8 = if (op == .power) bp else bp + 1;
    return .{ .op = op, .left_bp = bp, .right_bp = right_bp };
}
