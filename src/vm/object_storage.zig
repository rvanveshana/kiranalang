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
    try ensure(self.allocator, *heap.ManagedArray, &self.arrays, self.array_count + 1);
    const slot = self.array_count;
    const array = self.collector.createManaged(heap.ManagedArray, heap.destroyArray) catch return error.OutOfMemory;
    array.* = collections.Array.init(self.allocator);
    errdefer self.collector.discardUnpublished(@ptrCast(array));
    self.collector.addRoot(@ptrCast(array)) catch return error.OutOfMemory;
    try appendGcRoot(self, @ptrCast(array));
    self.arrays[slot] = array;
    self.array_count += 1;
    return slot;
}

pub fn newDict(self: anytype) errors.RuntimeError!usize {
    try ensure(self.allocator, *heap.ManagedDict, &self.dicts, self.dict_count + 1);
    const slot = self.dict_count;
    const dict = self.collector.createManaged(heap.ManagedDict, heap.destroyDict) catch return error.OutOfMemory;
    dict.* = collections.Dict.init(self.allocator);
    errdefer self.collector.discardUnpublished(@ptrCast(dict));
    self.collector.addRoot(@ptrCast(dict)) catch return error.OutOfMemory;
    try appendGcRoot(self, @ptrCast(dict));
    self.dicts[slot] = dict;
    self.dict_count += 1;
    return slot;
}

pub fn newClosure(self: anytype, function_index: usize, capture_count: usize) errors.RuntimeError!usize {
    try ensure(self.allocator, *heap.ManagedClosure, &self.closures, self.closure_count + 1);
    const slot = self.closure_count;
    const closure = self.collector.createManaged(heap.ManagedClosure, heap.destroyClosure) catch return error.OutOfMemory;
    closure.* = .{};
    errdefer self.collector.discardUnpublished(@ptrCast(closure));
    closure.* = frames.Closure.init(self.allocator, function_index, capture_count) catch return error.OutOfMemory;
    self.collector.addRoot(@ptrCast(closure)) catch return error.OutOfMemory;
    try appendGcRoot(self, @ptrCast(closure));
    self.closures[slot] = closure;
    self.closure_count += 1;
    return slot;
}

pub fn newCell(self: anytype, value: @import("kirana_vm_value").Value) errors.RuntimeError!usize {
    try ensure(self.allocator, *heap.ManagedCell, &self.cells, self.cell_count + 1);
    const slot = self.cell_count;
    const cell = self.collector.createManaged(heap.ManagedCell, heap.destroyCell) catch return error.OutOfMemory;
    cell.* = .{ .value = value };
    errdefer self.collector.discardUnpublished(@ptrCast(cell));
    self.collector.addRoot(@ptrCast(cell)) catch return error.OutOfMemory;
    try appendGcRoot(self, @ptrCast(cell));
    self.cells[slot] = cell;
    self.cell_count += 1;
    return slot;
}

pub fn newInstance(self: anytype, class_index: usize) errors.RuntimeError!usize {
    try ensure(self.allocator, *heap.ManagedInstance, &self.instances, self.instance_count + 1);
    const slot = self.instance_count;
    const instance = self.collector.createManaged(heap.ManagedInstance, heap.destroyInstance) catch return error.OutOfMemory;
    instance.* = .{ .class_index = class_index, .fields = collections.Dict.init(self.allocator) };
    errdefer self.collector.discardUnpublished(@ptrCast(instance));
    self.collector.addRoot(@ptrCast(instance)) catch return error.OutOfMemory;
    try appendGcRoot(self, @ptrCast(instance));
    self.instances[slot] = instance;
    self.instance_count += 1;
    return slot;
}

pub fn newException(self: anytype, name: []const u8) errors.RuntimeError!usize {
    try ensure(self.allocator, *heap.ManagedException, &self.exceptions, self.exception_count + 1);
    const slot = self.exception_count;
    const exception = self.collector.createManaged(heap.ManagedException, heap.destroyException) catch return error.OutOfMemory;
    exception.* = .{ .name = &.{} };
    errdefer self.collector.discardUnpublished(@ptrCast(exception));
    exception.name = self.allocator.dupe(u8, name) catch return error.OutOfMemory;
    self.collector.addRoot(@ptrCast(exception)) catch return error.OutOfMemory;
    try appendGcRoot(self, @ptrCast(exception));
    self.exceptions[slot] = exception;
    self.exception_count += 1;
    return slot;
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
        else => null,
    };
}
