const bytecode = @import("kirana_bytecode");
const types = @import("kirana_types");

pub fn emit(chunk: *bytecode.Chunk, annotation: ?[]const u8) !void {
    const name = annotation orelse return;
    const opcode: ?bytecode.OpCode = switch (types.fromName(name).kind) {
        .integer => .guard_integer,
        .float => .guard_float,
        .boolean => .guard_boolean,
        .string => .guard_string,
        else => null,
    };
    if (opcode) |op| try chunk.emit(.{ .op = op });
}
