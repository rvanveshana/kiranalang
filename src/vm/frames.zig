const std = @import("std");
const Value = @import("kirana_vm_value").Value;

pub const inline_local_capacity = 8;

pub const Frame = struct {
    return_ip: usize = 0,
    base: usize = 0,
    local_count: usize = 0,
    inline_locals: [inline_local_capacity]Value = @splat(Value.nil()),
    heap_locals: []Value = &.{},
    captures: []const Value = &.{},
    /// Rooted handle to the ManagedClosure backing `captures` (prevents GC UAF).
    closure_handle: Value = Value.nil(),
    /// Owning receiver class for method frames; null for free functions.
    owner_class: ?usize = null,
    /// Bytecode function index for debug/traceback local name resolution.
    function_index: ?usize = null,

    pub inline fn localsSlice(self: *Frame) []Value {
        return if (self.heap_locals.len != 0) self.heap_locals[0..self.local_count] else self.inline_locals[0..self.local_count];
    }

    pub inline fn localsConstSlice(self: *const Frame) []const Value {
        return if (self.heap_locals.len != 0) self.heap_locals[0..self.local_count] else self.inline_locals[0..self.local_count];
    }

    pub fn deinit(self: *Frame, allocator: std.mem.Allocator) void {
        if (self.heap_locals.len != 0) allocator.free(self.heap_locals);
        self.heap_locals = &.{};
        self.local_count = 0;
        self.captures = &.{};
        self.closure_handle = Value.nil();
        self.owner_class = null;
        self.function_index = null;
        self.return_ip = 0;
        self.base = 0;
    }

    pub inline fn ensureLocals(self: *Frame, allocator: std.mem.Allocator, required: usize) !void {
        if (required <= self.local_count) return;
        if (self.heap_locals.len == 0 and required <= inline_local_capacity) {
            @memset(self.inline_locals[self.local_count..required], Value.nil());
            self.local_count = required;
            return;
        }
        return self.growHeapLocals(allocator, required);
    }

    fn growHeapLocals(self: *Frame, allocator: std.mem.Allocator, required: usize) !void {
        if (required <= self.heap_locals.len) {
            @memset(self.heap_locals[self.local_count..required], Value.nil());
            self.local_count = required;
            return;
        }
        var next = @max(self.heap_locals.len, 32);
        while (next < required) next = std.math.mul(usize, next, 2) catch return error.OutOfMemory;
        const grown = try allocator.alloc(Value, next);
        if (self.heap_locals.len != 0) {
            @memcpy(grown[0..self.local_count], self.heap_locals[0..self.local_count]);
            allocator.free(self.heap_locals);
        } else if (self.local_count != 0) {
            @memcpy(grown[0..self.local_count], self.inline_locals[0..self.local_count]);
        }
        @memset(grown[self.local_count..], Value.nil());
        self.heap_locals = grown;
        self.local_count = required;
    }
};

pub const Closure = struct {
    function_index: usize = 0,
    captures: []Value = &.{},

    pub fn deinit(self: *Closure, allocator: std.mem.Allocator) void {
        if (self.captures.len != 0) allocator.free(self.captures);
        self.* = .{};
    }

    pub fn init(allocator: std.mem.Allocator, function_index: usize, capture_count: usize) !Closure {
        const captures = try allocator.alloc(Value, capture_count);
        return .{ .function_index = function_index, .captures = captures };
    }
};

pub const Cell = struct { value: Value };
