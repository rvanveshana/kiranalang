const bytecode = @import("kirana_bytecode");
const Value = @import("kirana_vm_value").Value;
const state_helpers = @import("state_helpers.zig");

pub fn initialize(self: anytype, chunk: *const bytecode.Chunk, function_index: usize, args: []const Value) !void {
    if (!self.cooperative) chunk.verifyWithAllocator(self.allocator) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.InvalidInstruction;
    if (function_index >= chunk.functions.items.len) return error.InvalidFunction;
    const function = chunk.functions.items[function_index];
    if (args.len > function.arity) return error.InvalidFunction;
    state_helpers.clearFrames(self);
    self.frames[0] = .{ .return_ip = 0, .base = 0 };
    self.frame_top = 1;
    self.frames[1] = .{ .return_ip = chunk.code.items.len - 1, .base = 0 };
    try self.frames[1].ensureLocals(self.allocator, function.arity);
    const locals = self.frames[1].localsSlice();
    self.stack_top = 0;
    for (args, 0..) |argument, index| {
        try state_helpers.push(self, argument);
        locals[index] = argument;
    }
    for (args.len..function.arity) |index| locals[index] = if (function.defaults[index]) |default| try Value.tryFromInt(default) else Value.nil();
    self.last_exception = Value.nil();
    self.trace_count = 0;
    self.handlers.clearRetainingCapacity();
    self.fault_ip = 0;
    self.task_ip = function.entry;
}
