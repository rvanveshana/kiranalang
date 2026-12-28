const std = @import("std");
const heap = @import("heap.zig");
const errors = @import("errors.zig");

pub fn push(self: anytype, value: @import("kirana_vm_value").Value) !void {
    if (self.stack_top == self.stack.len) {
        const next = if (self.stack.len == 0) 256 else self.stack.len * 2;
        self.stack = try self.allocator.realloc(self.stack, next);
    }
    self.stack[self.stack_top] = value;
    self.stack_top += 1;
}

pub fn ensureCallCapacity(self: anytype) !void {
    if (self.frame_top + 1 >= self.frames.len) {
        const old_len = self.frames.len;
        self.frames = try self.allocator.realloc(self.frames, self.frames.len * 2);
        for (self.frames[old_len..]) |*frame| frame.* = .{};
    }
    if (self.trace_count >= self.trace.len) self.trace = try self.allocator.realloc(self.trace, self.trace.len * 2);
}

pub fn handleFault(self: anytype, ip: *usize) bool {
    return handleFaultWithError(self, ip, error.RaisedException);
}

pub fn handleFaultWithError(self: anytype, ip: *usize, err: anyerror) bool {
    const handler = self.handlers.pop() orelse return false;
    if (err != error.RaisedException) {
        const name = errors.publicExceptionName(err) orelse return false;
        const slot = @import("object_storage.zig").newException(self, name) catch return false;
        self.last_exception = @import("kirana_vm_value").Value.fromHandle(.exception, slot) catch return false;
    }
    self.stack_top = handler.stack_top;
    push(self, self.last_exception) catch return false;
    unwindFrames(self, handler.frame_top);
    self.trace_count = handler.trace_count;
    ip.* = if (handler.ip == 0) 0 else handler.ip - 1;
    return true;
}

pub fn internString(self: anytype, text: []const u8) errors.RuntimeError!@import("kirana_vm_value").Value {
    const Value = @import("kirana_vm_value").Value;
    if (self.string_map.get(text)) |slot| {
        if (slot < self.strings.items.len and self.collector.isManaged(@ptrCast(self.strings.items[slot]))) {
            return Value.fromHandle(.string, slot) catch unreachable;
        }
        _ = self.string_map.remove(text);
    }
    const reuse = self.free_strings.items.len != 0;
    if (!reuse) try self.strings.ensureUnusedCapacity(self.allocator, 1);
    try self.gc_roots.ensureUnusedCapacity(self.allocator, 1);
    try self.string_map.ensureUnusedCapacity(self.allocator, 1);
    const owned = try self.allocator.dupe(u8, text);
    const managed = self.collector.createManaged(heap.ManagedString, heap.destroyString) catch {
        self.allocator.free(owned);
        return error.OutOfMemory;
    };
    managed.* = .{ .bytes = owned };
    errdefer self.collector.discardUnpublished(@ptrCast(managed));
    self.collector.addRoot(@ptrCast(managed)) catch return error.OutOfMemory;
    self.gc_roots.appendAssumeCapacity(@ptrCast(managed));
    const slot = if (reuse) blk: {
        const reused = self.free_strings.pop().?;
        self.strings.items[reused] = managed;
        break :blk reused;
    } else blk: {
        const next = self.strings.items.len;
        self.strings.appendAssumeCapacity(managed);
        break :blk next;
    };
    self.string_map.putAssumeCapacity(managed.bytes, slot);
    return Value.fromHandle(.string, slot) catch unreachable;
}

pub fn clearContainers(self: anytype) void {
    for (self.arrays[0..self.array_count]) |array| self.collector.removeRoot(@ptrCast(array));
    for (self.dicts[0..self.dict_count]) |dict| self.collector.removeRoot(@ptrCast(dict));
    for (self.instances[0..self.instance_count]) |instance| self.collector.removeRoot(@ptrCast(instance));
    for (self.exceptions[0..self.exception_count]) |exception| self.collector.removeRoot(@ptrCast(exception));
    for (self.buffers[0..self.buffer_count]) |buffer| self.collector.removeRoot(@ptrCast(buffer));
    self.array_count = 0;
    self.dict_count = 0;
    self.instance_count = 0;
    self.exception_count = 0;
    self.buffer_count = 0;
    self.free_arrays.clearRetainingCapacity();
    self.free_dicts.clearRetainingCapacity();
    self.free_instances.clearRetainingCapacity();
    self.free_exceptions.clearRetainingCapacity();
    self.free_buffers.clearRetainingCapacity();
}

pub fn clearFrames(self: anytype) void {
    var index: usize = 0;
    while (index <= self.frame_top and index < self.frames.len) : (index += 1) self.frames[index].deinit(self.allocator);
    self.frame_top = 0;
}

pub fn unwindFrames(self: anytype, target: usize) void {
    while (self.frame_top > target) {
        self.frames[self.frame_top].deinit(self.allocator);
        self.frame_top -= 1;
    }
}

pub fn clearClosures(self: anytype) void {
    for (self.closures[0..self.closure_count]) |closure| self.collector.removeRoot(@ptrCast(closure));
    for (self.cells[0..self.cell_count]) |cell| self.collector.removeRoot(@ptrCast(cell));
    self.closure_count = 0;
    self.free_closures.clearRetainingCapacity();
    self.free_cells.clearRetainingCapacity();
}

pub fn clearStrings(self: anytype) void {
    for (self.gc_roots.items) |root| self.collector.removeRoot(root);
    self.gc_roots.clearRetainingCapacity();
    self.strings.clearRetainingCapacity();
    self.free_strings.clearRetainingCapacity();
    self.string_map.clearRetainingCapacity();
}

pub fn clearHttpResponse(self: anytype) void {
    if (self.http_response) |response| {
        self.allocator.free(response);
        self.http_response = null;
    }
    if (self.http_response_content_type) |ct| {
        self.allocator.free(ct);
        self.http_response_content_type = null;
    }
    for (self.http_response_headers.items) |h| {
        self.allocator.free(h.name);
        self.allocator.free(h.value);
    }
    self.http_response_headers.clearRetainingCapacity();
    self.http_status = 200;
}

pub fn deinit(self: anytype) void {
    clearContainers(self);
    clearFrames(self);
    clearClosures(self);
    self.allocator.free(self.stack);
    self.allocator.free(self.frames);
    self.allocator.free(self.trace);
    if (self.arrays.len != 0) self.allocator.free(self.arrays);
    if (self.dicts.len != 0) self.allocator.free(self.dicts);
    if (self.closures.len != 0) self.allocator.free(self.closures);
    if (self.cells.len != 0) self.allocator.free(self.cells);
    if (self.instances.len != 0) self.allocator.free(self.instances);
    if (self.exceptions.len != 0) self.allocator.free(self.exceptions);
    if (self.buffers.len != 0) self.allocator.free(self.buffers);
    self.free_arrays.deinit(self.allocator);
    self.free_dicts.deinit(self.allocator);
    self.free_closures.deinit(self.allocator);
    self.free_cells.deinit(self.allocator);
    self.free_instances.deinit(self.allocator);
    self.free_exceptions.deinit(self.allocator);
    self.free_buffers.deinit(self.allocator);
    clearStrings(self);
    self.strings.deinit(self.allocator);
    self.free_strings.deinit(self.allocator);
    self.string_map.deinit(self.allocator);
    self.gc_roots.deinit(self.allocator);
    self.handlers.deinit(self.allocator);
    clearHttpResponse(self);
    self.http_response_headers.deinit(self.allocator);
}

pub fn runGcSafepoint(self: anytype) errors.RuntimeError!void {
    const object_storage = @import("object_storage.zig");
    const before_gc = self.collector.collections;
    try object_storage.refreshRoots(self);
    self.collector.safepoint() catch return error.OutOfMemory;
    if (self.collector.collections != before_gc) try object_storage.sweepDeadSlots(self);
}

pub fn rebuildTraceFromFrames(self: anytype, chunk: *const @import("kirana_bytecode").Chunk, fault_ip: usize) void {
    if (self.frame_top == 0) {
        self.trace_count = 0;
        return;
    }
    var count: usize = 0;
    if (count < self.trace.len) {
        self.trace[count] = .{ .function = "<module>", .instruction = self.frames[1].return_ip };
        count += 1;
    }
    var f: usize = 1;
    while (f <= self.frame_top and count < self.trace.len) : (f += 1) {
        const fn_idx = self.frames[f].function_index orelse 0;
        const name = if (fn_idx < chunk.functions.items.len) chunk.functions.items[fn_idx].name else "<fn>";
        const instr = if (f < self.frame_top) self.frames[f + 1].return_ip else fault_ip;
        self.trace[count] = .{ .function = name, .instruction = instr };
        count += 1;
    }
    self.trace_count = count;
}
