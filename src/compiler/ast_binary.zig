const std = @import("std");
const ast = @import("kirana_ast");
const bytecode = @import("kirana_bytecode");
const config = @import("kirana_config");

fn comparison(op: ast.BinaryOp) bool {
    return switch (op) {
        .equal, .not_equal, .less, .less_equal, .greater, .greater_equal => true,
        else => false,
    };
}
fn opcode(op: ast.BinaryOp) !bytecode.OpCode {
    return switch (op) {
        .add => .add,
        .subtract => .subtract,
        .multiply => .multiply,
        .divide => .divide,
        .modulo => .modulo,
        .equal, .is => .equal,
        .not_equal => .not_equal,
        .less => .less,
        .less_equal => .less_equal,
        .greater => .greater,
        .greater_equal => .greater_equal,
        else => error.UnsupportedOperator,
    };
}
fn hostBinaryOp(op: ast.BinaryOp) ?config.HostBuiltin {
    return switch (op) {
        .floor_div => .op_floordiv,
        .power => .op_pow,
        .bit_and => .op_bit_and,
        .bit_or => .op_bit_or,
        .bit_xor => .op_bit_xor,
        .shl => .op_bit_shl,
        .shr => .op_bit_shr,
        else => null,
    };
}
pub fn lower(comptime Error: type, compiler: anytype, chunk: *bytecode.Chunk, module: *const ast.Module, binary: anytype, names: anytype, expression: anytype) Error!void {
    if (binary.op == .in_op) {
        try expression(Error, compiler, chunk, module, binary.right, names);
        try expression(Error, compiler, chunk, module, binary.left, names);
        try chunk.emit(.{ .op = .contains_collection });
        return;
    }
    if (binary.op == .coalesce) {
        try expression(Error, compiler, chunk, module, binary.left, names);
        try chunk.emit(.{ .op = .dup });
        try chunk.emit(.{ .op = .none_value });
        try chunk.emit(.{ .op = .equal });
        const finish = chunk.code.items.len;
        try chunk.emit(.{ .op = .jump_if_false, .operand = 0 });
        try chunk.emit(.{ .op = .pop });
        try expression(Error, compiler, chunk, module, binary.right, names);
        chunk.code.items[finish].operand = @intCast(chunk.code.items.len);
        return;
    }
    if (binary.op == .logic_and or binary.op == .logic_or) {
        try expression(Error, compiler, chunk, module, binary.left, names);
        try chunk.emit(.{ .op = .dup });
        if (binary.op == .logic_or) try chunk.emit(.{ .op = .not });
        const finish = chunk.code.items.len;
        try chunk.emit(.{ .op = .jump_if_false, .operand = 0 });
        try chunk.emit(.{ .op = .pop });
        try expression(Error, compiler, chunk, module, binary.right, names);
        chunk.code.items[finish].operand = @intCast(chunk.code.items.len);
        return;
    }
    if (comparison(binary.op)) {
        var operands: std.ArrayListUnmanaged(ast.ExprId) = .empty;
        var operators: std.ArrayListUnmanaged(ast.BinaryOp) = .empty;
        defer operands.deinit(compiler.allocator);
        defer operators.deinit(compiler.allocator);
        try flatten(compiler.allocator, module, binary.left, &operands, &operators);
        try operators.append(compiler.allocator, binary.op);
        try operands.append(compiler.allocator, binary.right);
        var exits: std.ArrayListUnmanaged(usize) = .empty;
        defer exits.deinit(compiler.allocator);
        try expression(Error, compiler, chunk, module, operands.items[0], names);
        for (operators.items, 0..) |operator, index| {
            try expression(Error, compiler, chunk, module, operands.items[index + 1], names);
            const more = index + 1 < operators.items.len;
            const slot = names.items.len;
            if (more) {
                try names.append(compiler.allocator, "");
                try chunk.emit(.{ .op = .store_local, .operand = @intCast(slot) });
            }
            try chunk.emit(.{ .op = try opcode(operator) });
            if (more) {
                try chunk.emit(.{ .op = .dup });
                try exits.append(compiler.allocator, chunk.code.items.len);
                try chunk.emit(.{ .op = .jump_if_false, .operand = 0 });
                try chunk.emit(.{ .op = .pop });
                try chunk.emit(.{ .op = .load_local, .operand = @intCast(slot) });
            }
        }
        for (exits.items) |jump| chunk.code.items[jump].operand = @intCast(chunk.code.items.len);
        return;
    }
    if (try foldConstantBinary(chunk, module, binary)) return;
    try expression(Error, compiler, chunk, module, binary.left, names);
    try expression(Error, compiler, chunk, module, binary.right, names);
    if (hostBinaryOp(binary.op)) |hid| {
        try chunk.emit(.{ .op = .host_call, .operand = @as(i64, @backingInt(hid)) * 256 + 2 });
        return;
    }
    try chunk.emit(.{ .op = try opcode(binary.op) });
}

fn foldConstantBinary(chunk: *bytecode.Chunk, module: *const ast.Module, binary: anytype) !bool {
    if (@as(usize, binary.left) >= module.expressions.items.len or @as(usize, binary.right) >= module.expressions.items.len) return false;
    const lhs = module.expressions.items[binary.left].kind;
    const rhs = module.expressions.items[binary.right].kind;
    const min_int: i64 = -(1 << 47);
    const max_int: i64 = (1 << 47) - 1;
    if (lhs == .integer and rhs == .integer) {
        const a = lhs.integer;
        const b = rhs.integer;
        if (a < min_int or a > max_int or b < min_int or b > max_int) return false;
        const out: i64 = switch (binary.op) {
            .add => blk: {
                const res = @addWithOverflow(a, b);
                if (res[1] != 0) return false;
                break :blk res[0];
            },
            .subtract => blk: {
                const res = @subWithOverflow(a, b);
                if (res[1] != 0) return false;
                break :blk res[0];
            },
            .multiply => blk: {
                const res = @mulWithOverflow(a, b);
                if (res[1] != 0) return false;
                break :blk res[0];
            },
            .divide => if (b == 0) return false else @divTrunc(a, b),
            .modulo => if (b == 0) return false else @rem(a, b),
            else => return false,
        };
        if (out < min_int or out > max_int) return false;
        try chunk.emit(.{ .op = .constant, .operand = out });
        return true;
    }
    if (lhs == .float and rhs == .float) {
        const a = lhs.float;
        const b = rhs.float;
        const out: f64 = switch (binary.op) {
            .add => a + b,
            .subtract => a - b,
            .multiply => a * b,
            .divide => if (b == 0.0) return false else a / b,
            else => return false,
        };
        const idx = try chunk.addFloat(out);
        try chunk.emit(.{ .op = .make_float, .operand = @intCast(idx) });
        return true;
    }
    return false;
}
fn flatten(allocator: std.mem.Allocator, module: *const ast.Module, id: ast.ExprId, operands: *std.ArrayListUnmanaged(ast.ExprId), operators: *std.ArrayListUnmanaged(ast.BinaryOp)) !void {
    const value = module.expressions.items[id];
    if (!value.parenthesized and value.kind == .binary and comparison(value.kind.binary.op)) {
        try flatten(allocator, module, value.kind.binary.left, operands, operators);
        try operators.append(allocator, value.kind.binary.op);
        try operands.append(allocator, value.kind.binary.right);
    } else try operands.append(allocator, id);
}
