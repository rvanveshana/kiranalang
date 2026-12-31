const std = @import("std");
const errors = @import("errors.zig");
const heap = @import("heap.zig");
const collections = @import("kirana_vm_collections");
const frames = @import("frames.zig");
const bytecode = @import("kirana_bytecode");
const Value = @import("kirana_vm_value").Value;

pub fn ensure(allocator: std.mem.Allocator, comptime T: type, storage: *[]T, required: usize) !void {
    if (required <= storage.len) return;
    var next = @max(storage.len, 8);
    while (next < required) next = std.math.mul(usize, next, 2) catch return error.OutOfMemory;
    const grown = try allocator.alloc(T, next);
    if (storage.len != 0) {
        @memcpy(grown[0..storage.len], storage.*);
        allocator.free(storage.*);
    }
    storage.* = grown;
}

pub fn deinit(allocator: std.mem.Allocator, storage: anytype) void {
    if (storage.len != 0) allocator.free(storage);
}

pub fn appendGcRoot(self: anytype, ptr: *anyopaque) errors.RuntimeError!void {
    if (self.gc_roots.items.len == self.gc_roots.capacity) {
        const next = if (self.gc_roots.capacity == 0) 16 else self.gc_roots.capacity * 2;
        const grown = self.allocator.alloc(*anyopaque, next) catch return error.OutOfMemory;
        if (self.gc_roots.capacity != 0) {
            @memcpy(grown[0..self.gc_roots.items.len], self.gc_roots.items);
            self.allocator.free(self.gc_roots.allocatedSlice());
        }
        self.gc_roots.items.ptr = grown.ptr;
        self.gc_roots.capacity = next;
    }
    self.gc_roots.appendAssumeCapacity(ptr);
}

pub fn newArray(self: anytype) errors.RuntimeError!usize {
    const reuse = self.free_arrays.items.len != 0;
    if (!reuse) try ensure(self.allocator, *heap.ManagedArray, &self.arrays, self.array_count + 1);
    const array = self.collector.createManaged(heap.ManagedArray, heap.destroyArray) catch return error.OutOfMemory;
    array.* = collections.Array.init(self.allocator);
    errdefer self.collector.discardUnpublished(@ptrCast(array));
    self.collector.addRoot(@ptrCast(array)) catch return error.OutOfMemory;
    try appendGcRoot(self, @ptrCast(array));
    const slot = if (reuse) self.free_arrays.pop().? else blk: {
        const next = self.array_count;
        self.array_count += 1;
        break :blk next;
    };
    self.arrays[slot] = array;
    return slot;
}

pub fn newDict(self: anytype) errors.RuntimeError!usize {
    const reuse = self.free_dicts.items.len != 0;
    if (!reuse) try ensure(self.allocator, *heap.ManagedDict, &self.dicts, self.dict_count + 1);
    const dict = self.collector.createManaged(heap.ManagedDict, heap.destroyDict) catch return error.OutOfMemory;
    dict.* = collections.Dict.init(self.allocator);
    errdefer self.collector.discardUnpublished(@ptrCast(dict));
    self.collector.addRoot(@ptrCast(dict)) catch return error.OutOfMemory;
    try appendGcRoot(self, @ptrCast(dict));
    const slot = if (reuse) self.free_dicts.pop().? else blk: {
        const next = self.dict_count;
        self.dict_count += 1;
        break :blk next;
    };
    self.dicts[slot] = dict;
    return slot;
}

pub fn newClosure(self: anytype, function_index: usize, capture_count: usize) errors.RuntimeError!usize {
    const reuse = self.free_closures.items.len != 0;
    if (!reuse) try ensure(self.allocator, *heap.ManagedClosure, &self.closures, self.closure_count + 1);
    const closure = self.collector.createManaged(heap.ManagedClosure, heap.destroyClosure) catch return error.OutOfMemory;
    closure.* = .{};
    errdefer self.collector.discardUnpublished(@ptrCast(closure));
    closure.* = frames.Closure.init(self.allocator, function_index, capture_count) catch return error.OutOfMemory;
    self.collector.addRoot(@ptrCast(closure)) catch return error.OutOfMemory;
    try appendGcRoot(self, @ptrCast(closure));
    const slot = if (reuse) self.free_closures.pop().? else blk: {
        const next = self.closure_count;
        self.closure_count += 1;
        break :blk next;
    };
    self.closures[slot] = closure;
    return slot;
}

pub fn newCell(self: anytype, value: @import("kirana_vm_value").Value) errors.RuntimeError!usize {
    const reuse = self.free_cells.items.len != 0;
    if (!reuse) try ensure(self.allocator, *heap.ManagedCell, &self.cells, self.cell_count + 1);
    const cell = self.collector.createManaged(heap.ManagedCell, heap.destroyCell) catch return error.OutOfMemory;
    cell.* = .{ .value = value };
    errdefer self.collector.discardUnpublished(@ptrCast(cell));
    self.collector.addRoot(@ptrCast(cell)) catch return error.OutOfMemory;
    try appendGcRoot(self, @ptrCast(cell));
    const slot = if (reuse) self.free_cells.pop().? else blk: {
        const next = self.cell_count;
        self.cell_count += 1;
        break :blk next;
    };
    self.cells[slot] = cell;
    return slot;
}

pub fn newInstance(self: anytype, class_index: usize) errors.RuntimeError!usize {
    const reuse = self.free_instances.items.len != 0;
    if (!reuse) try ensure(self.allocator, *heap.ManagedInstance, &self.instances, self.instance_count + 1);
    const instance = self.collector.createManaged(heap.ManagedInstance, heap.destroyInstance) catch return error.OutOfMemory;
    instance.* = .{ .class_index = class_index, .fields = collections.Dict.init(self.allocator) };
    errdefer self.collector.discardUnpublished(@ptrCast(instance));
    self.collector.addRoot(@ptrCast(instance)) catch return error.OutOfMemory;
    try appendGcRoot(self, @ptrCast(instance));
    const slot = if (reuse) self.free_instances.pop().? else blk: {
        const next = self.instance_count;
        self.instance_count += 1;
        break :blk next;
    };
    self.instances[slot] = instance;
    return slot;
}

pub fn newException(self: anytype, name: []const u8) errors.RuntimeError!usize {
    const reuse = self.free_exceptions.items.len != 0;
    if (!reuse) try ensure(self.allocator, *heap.ManagedException, &self.exceptions, self.exception_count + 1);
    const exception = self.collector.createManaged(heap.ManagedException, heap.destroyException) catch return error.OutOfMemory;
    exception.* = .{ .name = &.{} };
    errdefer self.collector.discardUnpublished(@ptrCast(exception));
    exception.name = self.allocator.dupe(u8, name) catch return error.OutOfMemory;
    self.collector.addRoot(@ptrCast(exception)) catch return error.OutOfMemory;
    try appendGcRoot(self, @ptrCast(exception));
    const slot = if (reuse) self.free_exceptions.pop().? else blk: {
        const next = self.exception_count;
        self.exception_count += 1;
        break :blk next;
    };
    self.exceptions[slot] = exception;
    return slot;
}

pub fn newBuffer(self: anytype, dtype: heap.BufferDType, len: usize) errors.RuntimeError!usize {
    const byte_len = std.math.mul(usize, len, dtype.elemSize()) catch return error.OutOfMemory;
    if (byte_len > 64 * 1024 * 1024) return error.OutOfMemory;
    const reuse = self.free_buffers.items.len != 0;
    if (!reuse) try ensure(self.allocator, *heap.ManagedBuffer, &self.buffers, self.buffer_count + 1);
    const buffer = self.collector.createManaged(heap.ManagedBuffer, heap.destroyBuffer) catch return error.OutOfMemory;
    buffer.* = .{ .dtype = dtype, .len = len, .data = &.{} };
    errdefer self.collector.discardUnpublished(@ptrCast(buffer));
    if (byte_len != 0) {
        const raw = self.allocator.alloc(u8, byte_len) catch return error.OutOfMemory;
        @memset(raw, 0);
        buffer.data = raw;
        self.collector.recordBytes(byte_len);
    }
    self.collector.addRoot(@ptrCast(buffer)) catch return error.OutOfMemory;
    try appendGcRoot(self, @ptrCast(buffer));
    const slot = if (reuse) self.free_buffers.pop().? else blk: {
        const next = self.buffer_count;
        self.buffer_count += 1;
        break :blk next;
    };
    self.buffers[slot] = buffer;
    return slot;
}

fn sweepTable(allocator: std.mem.Allocator, collector: anytype, items: anytype, count: *usize, free_list: *std.ArrayListUnmanaged(usize)) errors.RuntimeError!void {
    free_list.clearRetainingCapacity();
    while (count.* > 0 and !collector.isManaged(@ptrCast(items[count.* - 1]))) {
        count.* -= 1;
    }
    var i: usize = 0;
    while (i < count.*) : (i += 1) {
        if (!collector.isManaged(@ptrCast(items[i]))) {
            free_list.append(allocator, i) catch return error.OutOfMemory;
        }
    }
}

/// Reclaim handle-table slots whose managed objects were swept by the GC so
/// long-running programs (e.g. HTTP servers) run in bounded slot-table memory.
pub fn sweepDeadSlots(self: anytype) errors.RuntimeError!void {
    try sweepTable(self.allocator, &self.collector, self.arrays, &self.array_count, &self.free_arrays);
    try sweepTable(self.allocator, &self.collector, self.dicts, &self.dict_count, &self.free_dicts);
    try sweepTable(self.allocator, &self.collector, self.closures, &self.closure_count, &self.free_closures);
    try sweepTable(self.allocator, &self.collector, self.cells, &self.cell_count, &self.free_cells);
    try sweepTable(self.allocator, &self.collector, self.instances, &self.instance_count, &self.free_instances);
    try sweepTable(self.allocator, &self.collector, self.exceptions, &self.exception_count, &self.free_exceptions);
    try sweepTable(self.allocator, &self.collector, self.buffers, &self.buffer_count, &self.free_buffers);
    self.free_strings.clearRetainingCapacity();
    while (self.strings.items.len > 0 and !self.collector.isManaged(@ptrCast(self.strings.items[self.strings.items.len - 1]))) {
        _ = self.strings.pop();
    }
    for (self.strings.items, 0..) |str_ptr, idx| {
        if (!self.collector.isManaged(@ptrCast(str_ptr))) {
            self.free_strings.append(self.allocator, idx) catch return error.OutOfMemory;
        }
    }
}

/// Tests an instance against a class or any of its single-inheritance bases.
/// Keeping this beside instance allocation gives VM operators and debugger
/// inspectors one bounds-checked ancestry implementation.
pub fn instanceIsA(instance: *const heap.ManagedInstance, classes: []const bytecode.ClassInfo, target: usize) bool {
    return bytecode.ClassInfo.inheritsFrom(classes, instance.class_index, target);
}

/// Rebuild collector roots from live VM values before a collection using an
/// iterative worklist to prevent stack overflow on deeply nested object graphs.
pub fn refreshRoots(self: anytype) errors.RuntimeError!void {
    self.collector.clearRoots();
    self.gc_roots.clearRetainingCapacity();
    self.string_map.clearRetainingCapacity();
    var seen = std.AutoHashMap(u64, void).init(self.allocator);
    defer seen.deinit();
    var worklist: std.ArrayListUnmanaged(Value) = .empty;
    defer worklist.deinit(self.allocator);
    for (self.stack[0..self.stack_top]) |value| if (value.isHandle()) try worklist.append(self.allocator, value);
    for (self.frames[0..@min(self.frame_top + 1, self.frames.len)]) |*frame| {
        for (frame.localsConstSlice()) |value| if (value.isHandle()) try worklist.append(self.allocator, value);
        for (frame.captures) |value| if (value.isHandle()) try worklist.append(self.allocator, value);
        if (frame.closure_handle.isHandle()) try worklist.append(self.allocator, frame.closure_handle);
    }
    if (self.last_exception.isHandle()) try worklist.append(self.allocator, self.last_exception);
    for (self.futures.items) |entry| if (entry.future) |future| {
        if (future.cached) |value| if (value.isHandle()) try worklist.append(self.allocator, value);
    };
    while (worklist.pop()) |value| {
        const kind = value.handleKind() orelse continue;
        const index = value.handleIndex().?;
        const key = (@as(u64, @backingInt(kind)) << 40) | @as(u64, @intCast(index));
        if (seen.contains(key)) continue;
        try seen.put(key, {});
        switch (kind) {
            .string => if (index < self.strings.items.len and self.collector.isManaged(@ptrCast(self.strings.items[index]))) {
                try addRoot(self, @ptrCast(self.strings.items[index]));
                self.string_map.put(self.allocator, self.strings.items[index].bytes, index) catch return error.OutOfMemory;
            } else return error.InvalidInstruction,
            .array, .tuple, .set => {
                if (index >= self.array_count or !self.collector.isManaged(@ptrCast(self.arrays[index]))) return error.InvalidInstruction;
                try addRoot(self, @ptrCast(self.arrays[index]));
                for (self.arrays[index].items[0..self.arrays[index].len]) |child| try worklist.append(self.allocator, child);
            },
            .dictionary => {
                if (index >= self.dict_count or !self.collector.isManaged(@ptrCast(self.dicts[index]))) return error.InvalidInstruction;
                try addRoot(self, @ptrCast(self.dicts[index]));
                for (self.dicts[index].occupied, 0..) |occupied, slot| if (occupied) {
                    try worklist.append(self.allocator, self.dicts[index].keys[slot]);
                    try worklist.append(self.allocator, self.dicts[index].values[slot]);
                };
            },
            .closure => {
                if (index >= self.closure_count or !self.collector.isManaged(@ptrCast(self.closures[index]))) return error.InvalidInstruction;
                try addRoot(self, @ptrCast(self.closures[index]));
                for (self.closures[index].captures) |child| try worklist.append(self.allocator, child);
            },
            .cell => {
                if (index >= self.cell_count or !self.collector.isManaged(@ptrCast(self.cells[index]))) return error.InvalidInstruction;
                try addRoot(self, @ptrCast(self.cells[index]));
                try worklist.append(self.allocator, self.cells[index].value);
            },
            .instance => {
                if (index >= self.instance_count or !self.collector.isManaged(@ptrCast(self.instances[index]))) return error.InvalidInstruction;
                try addRoot(self, @ptrCast(self.instances[index]));
                for (self.instances[index].fields.occupied, 0..) |occupied, slot| if (occupied) {
                    try worklist.append(self.allocator, self.instances[index].fields.keys[slot]);
                    try worklist.append(self.allocator, self.instances[index].fields.values[slot]);
                };
            },
            .exception => {
                if (index >= self.exception_count or !self.collector.isManaged(@ptrCast(self.exceptions[index]))) return error.InvalidInstruction;
                try addRoot(self, @ptrCast(self.exceptions[index]));
            },
            .buffer => {
                if (index >= self.buffer_count or !self.collector.isManaged(@ptrCast(self.buffers[index]))) return error.InvalidInstruction;
                try addRoot(self, @ptrCast(self.buffers[index]));
            },
            else => {},
        }
    }
}

fn addRoot(self: anytype, pointer: *anyopaque) errors.RuntimeError!void {
    self.collector.addRoot(pointer) catch return error.OutOfMemory;
    try appendGcRoot(self, pointer);
}

pub fn writeBarrierValue(self: anytype, parent: Value, child: Value) errors.RuntimeError!void {
    const parent_pointer = objectPointer(self, parent) orelse return;
    const child_pointer = objectPointer(self, child) orelse return;
    self.collector.writeBarrier(parent_pointer, child_pointer) catch return error.OutOfMemory;
}

pub fn objectPointer(self: anytype, value: Value) ?*anyopaque {
    const kind = value.handleKind() orelse return null;
    const index = value.handleIndex().?;
    return switch (kind) {
        .string => if (index < self.strings.items.len and self.collector.isManaged(@ptrCast(self.strings.items[index]))) @ptrCast(self.strings.items[index]) else null,
        .array, .tuple, .set => if (index < self.array_count and self.collector.isManaged(@ptrCast(self.arrays[index]))) @ptrCast(self.arrays[index]) else null,
        .dictionary => if (index < self.dict_count and self.collector.isManaged(@ptrCast(self.dicts[index]))) @ptrCast(self.dicts[index]) else null,
        .closure => if (index < self.closure_count and self.collector.isManaged(@ptrCast(self.closures[index]))) @ptrCast(self.closures[index]) else null,
        .cell => if (index < self.cell_count and self.collector.isManaged(@ptrCast(self.cells[index]))) @ptrCast(self.cells[index]) else null,
        .instance => if (index < self.instance_count and self.collector.isManaged(@ptrCast(self.instances[index]))) @ptrCast(self.instances[index]) else null,
        .exception => if (index < self.exception_count and self.collector.isManaged(@ptrCast(self.exceptions[index]))) @ptrCast(self.exceptions[index]) else null,
        .buffer => if (index < self.buffer_count and self.collector.isManaged(@ptrCast(self.buffers[index]))) @ptrCast(self.buffers[index]) else null,
        else => null,
    };
}
