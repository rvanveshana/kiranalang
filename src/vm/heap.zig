const std = @import("std");
const collections = @import("kirana_vm_collections");
const frames = @import("frames.zig");

pub const BufferDType = enum(u8) {
    u8 = 0,
    i32 = 1,
    i64 = 2,
    f32 = 3,
    f64 = 4,

    pub fn elemSize(self: BufferDType) usize {
        return switch (self) {
            .u8 => 1,
            .i32, .f32 => 4,
            .i64, .f64 => 8,
        };
    }

    pub fn name(self: BufferDType) []const u8 {
        return @tagName(self);
    }

    pub fn parse(raw: []const u8) ?BufferDType {
        if (std.mem.eql(u8, raw, "u8") or std.mem.eql(u8, raw, "bytes")) return .u8;
        if (std.mem.eql(u8, raw, "i32")) return .i32;
        if (std.mem.eql(u8, raw, "i64")) return .i64;
        if (std.mem.eql(u8, raw, "f32")) return .f32;
        if (std.mem.eql(u8, raw, "f64")) return .f64;
        return null;
    }
};

pub const ManagedBuffer = struct {
    dtype: BufferDType,
    len: usize,
    data: []u8,
};

pub const ManagedString = struct { bytes: []u8 };
pub const ManagedArray = collections.Array;
pub const ManagedDict = collections.Dict;
pub const ManagedClosure = frames.Closure;
pub const ManagedCell = frames.Cell;
pub const ManagedInstance = struct { class_index: usize, fields: collections.Dict };
pub const ManagedException = struct { name: []u8 };

pub fn destroyBuffer(allocator: std.mem.Allocator, buffer: *ManagedBuffer) void {
    if (buffer.data.len != 0) allocator.free(buffer.data);
    allocator.destroy(buffer);
}

pub fn destroyString(allocator: std.mem.Allocator, string: *ManagedString) void {
    allocator.free(string.bytes);
    allocator.destroy(string);
}

pub fn destroyArray(allocator: std.mem.Allocator, array: *ManagedArray) void {
    array.deinit();
    allocator.destroy(array);
}

pub fn destroyDict(allocator: std.mem.Allocator, dict: *ManagedDict) void {
    dict.deinit();
    allocator.destroy(dict);
}

pub fn destroyClosure(allocator: std.mem.Allocator, closure: *ManagedClosure) void {
    closure.deinit(allocator);
    allocator.destroy(closure);
}

pub fn destroyCell(allocator: std.mem.Allocator, cell: *ManagedCell) void {
    allocator.destroy(cell);
}

pub fn destroyInstance(allocator: std.mem.Allocator, instance: *ManagedInstance) void {
    instance.fields.deinit();
    allocator.destroy(instance);
}

pub fn destroyException(allocator: std.mem.Allocator, exception: *ManagedException) void {
    allocator.free(exception.name);
    allocator.destroy(exception);
}
