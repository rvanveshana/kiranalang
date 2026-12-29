//! Native file handle runtime and filesystem utilities for `kirana.files`.
//! Supports Python-style `open(path, mode)` handles (`r`, `w`, `a`, `x`, `r+`, `w+`, `a+`)
//! with positional reading, line reading, writing, seeking, flushing, and safe closing.

const std = @import("std");
const Value = @import("kirana_vm_value").Value;
const Error = @import("errors.zig").RuntimeError;
const collections = @import("kirana_vm_collections");
const state = @import("state_helpers.zig");
const storage = @import("object_storage.zig");
const io_runtime = @import("host_io.zig");

const max_file_bytes: usize = 16 * 1024 * 1024;
const max_open_files: usize = 256;

const OpenSlot = struct {
    in_use: bool = false,
    owner: usize = 0,
    file: std.Io.File = undefined,
    pos: u64 = 0,
    can_read: bool = false,
    can_write: bool = false,
    append: bool = false,
};

var slots: [max_open_files]OpenSlot = @splat(.{});
var lock: std.atomic.Value(bool) = .init(false);

fn acquire() void {
    while (lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) {
        std.atomic.spinLoopHint();
    }
}

fn release() void {
    lock.store(false, .release);
}

fn validPath(vm: anytype, val: Value) Error![]const u8 {
    const bytes = vm.stringSlice(val) orelse return error.TypeGuardFailed;
    if (bytes.len == 0 or bytes.len > 32768 or std.mem.indexOfScalar(u8, bytes, 0) != null) return error.IoError;
    return bytes;
}

pub fn open(vm: anytype, path_val: Value, mode_val: Value) Error!Value {
    const sub_path = try validPath(vm, path_val);
    const mode = vm.stringSlice(mode_val) orelse return error.TypeGuardFailed;
    const io = try io_runtime.runtime(vm);

    var can_read = false;
    var can_write = false;
    var append = false;
    var file: std.Io.File = undefined;

    if (std.mem.eql(u8, mode, "r") or std.mem.eql(u8, mode, "rt")) {
        can_read = true;
        file = std.Io.Dir.cwd().openFile(io, sub_path, .{ .mode = .read_only }) catch return error.IoError;
    } else if (std.mem.eql(u8, mode, "r+") or std.mem.eql(u8, mode, "rt+")) {
        can_read = true;
        can_write = true;
        file = std.Io.Dir.cwd().openFile(io, sub_path, .{ .mode = .read_write }) catch return error.IoError;
    } else if (std.mem.eql(u8, mode, "w") or std.mem.eql(u8, mode, "wt")) {
        can_write = true;
        file = std.Io.Dir.cwd().createFile(io, sub_path, .{ .read = false, .truncate = true }) catch return error.IoError;
    } else if (std.mem.eql(u8, mode, "w+") or std.mem.eql(u8, mode, "wt+")) {
        can_read = true;
        can_write = true;
        file = std.Io.Dir.cwd().createFile(io, sub_path, .{ .read = true, .truncate = true }) catch return error.IoError;
    } else if (std.mem.eql(u8, mode, "a") or std.mem.eql(u8, mode, "at")) {
        can_write = true;
        append = true;
        file = std.Io.Dir.cwd().createFile(io, sub_path, .{ .read = false, .truncate = false }) catch return error.IoError;
    } else if (std.mem.eql(u8, mode, "a+") or std.mem.eql(u8, mode, "at+")) {
        can_read = true;
        can_write = true;
        append = true;
        file = std.Io.Dir.cwd().createFile(io, sub_path, .{ .read = true, .truncate = false }) catch return error.IoError;
    } else if (std.mem.eql(u8, mode, "x") or std.mem.eql(u8, mode, "xt")) {
        can_write = true;
        file = std.Io.Dir.cwd().createFile(io, sub_path, .{ .read = false, .truncate = false, .exclusive = true }) catch return error.IoError;
    } else if (std.mem.eql(u8, mode, "x+")) {
        can_read = true;
        can_write = true;
        file = std.Io.Dir.cwd().createFile(io, sub_path, .{ .read = true, .truncate = false, .exclusive = true }) catch return error.IoError;
    } else {
        return error.TypeGuardFailed;
    }

    const existing_len: u64 = if (append) (if (std.Io.Dir.cwd().statFile(io, sub_path, .{})) |st| st.size else |_| 0) else 0;
    const start_pos: u64 = if (append) (file.length(io) catch existing_len) else 0;

    acquire();
    defer release();
    for (&slots, 0..) |*slot, i| {
        if (!slot.in_use) {
            slot.* = .{
                .in_use = true,
                .owner = vm.resourceOwnerId(),
                .file = file,
                .pos = start_pos,
                .can_read = can_read,
                .can_write = can_write,
                .append = append,
            };
            return Value.fromInt(@intCast(i + 1));
        }
    }
    file.close(io);
    return error.IoError;
}

fn slotIndex(handle_val: Value) Error!usize {
    if (!handle_val.isInt()) return error.TypeGuardFailed;
    const raw = handle_val.asInt();
    if (raw <= 0 or raw > @as(i64, @intCast(max_open_files))) return error.IoError;
    return @intCast(raw - 1);
}

pub fn read(vm: anytype, handle_val: Value, max_val: Value) Error!Value {
    if (!max_val.isInt()) return error.TypeGuardFailed;
    const idx = try slotIndex(handle_val);
    const io = try io_runtime.runtime(vm);
    const limit_req = max_val.asInt();

    acquire();
    if (!slots[idx].in_use or !slots[idx].can_read) {
        release();
        return error.IoError;
    }
    const file = slots[idx].file;
    var pos = slots[idx].pos;
    release();

    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(vm.allocator);
    var chunk: [4096]u8 = undefined;
    const target_max: usize = if (limit_req <= 0) max_file_bytes else @min(@as(usize, @intCast(limit_req)), max_file_bytes);

    while (out.items.len < target_max) {
        const want = @min(chunk.len, target_max - out.items.len);
        const n = file.readPositional(io, &.{chunk[0..want]}, pos) catch return error.IoError;
        if (n == 0) break;
        out.appendSlice(vm.allocator, chunk[0..n]) catch return error.OutOfMemory;
        pos += n;
    }

    acquire();
    if (slots[idx].in_use) slots[idx].pos = pos;
    release();

    if (!std.unicode.utf8ValidateSlice(out.items)) return error.InvalidUtf8;
    return state.internString(vm, out.items);
}

pub fn readline(vm: anytype, handle_val: Value) Error!Value {
    const idx = try slotIndex(handle_val);
    const io = try io_runtime.runtime(vm);

    acquire();
    if (!slots[idx].in_use or !slots[idx].can_read) {
        release();
        return error.IoError;
    }
    const file = slots[idx].file;
    var pos = slots[idx].pos;
    release();

    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(vm.allocator);
    var chunk: [1024]u8 = undefined;

    while (out.items.len < max_file_bytes) {
        const n = file.readPositional(io, &.{&chunk}, pos) catch return error.IoError;
        if (n == 0) break;
        if (std.mem.indexOfScalar(u8, chunk[0..n], '\n')) |nl| {
            const take = nl + 1;
            out.appendSlice(vm.allocator, chunk[0..take]) catch return error.OutOfMemory;
            pos += take;
            break;
        }
        out.appendSlice(vm.allocator, chunk[0..n]) catch return error.OutOfMemory;
        pos += n;
    }

    acquire();
    if (slots[idx].in_use) slots[idx].pos = pos;
    release();

    if (!std.unicode.utf8ValidateSlice(out.items)) return error.InvalidUtf8;
    return state.internString(vm, out.items);
}

pub fn write(vm: anytype, handle_val: Value, data_val: Value) Error!Value {
    const idx = try slotIndex(handle_val);
    const data = vm.stringSlice(data_val) orelse return error.TypeGuardFailed;
    if (data.len > max_file_bytes) return error.StringTooLong;
    const io = try io_runtime.runtime(vm);

    acquire();
    if (!slots[idx].in_use or !slots[idx].can_write) {
        release();
        return error.IoError;
    }
    const file = slots[idx].file;
    var pos = if (slots[idx].append) @max(slots[idx].pos, file.length(io) catch slots[idx].pos) else slots[idx].pos;
    release();

    var written: usize = 0;
    while (written < data.len) {
        const n = file.writePositional(io, &.{data[written..]}, pos) catch return error.IoError;
        if (n == 0) return error.IoError;
        written += n;
        pos += n;
    }

    acquire();
    if (slots[idx].in_use) slots[idx].pos = pos;
    release();

    return Value.tryFromInt(@intCast(written)) catch return error.IntegerOutOfRange;
}

pub fn flush(vm: anytype, handle_val: Value) Error!Value {
    const idx = try slotIndex(handle_val);
    const io = try io_runtime.runtime(vm);
    acquire();
    if (!slots[idx].in_use) {
        release();
        return error.IoError;
    }
    const file = slots[idx].file;
    release();
    file.sync(io) catch {};
    return Value.nil();
}

pub fn seek(vm: anytype, handle_val: Value, offset_val: Value) Error!Value {
    if (!offset_val.isInt() or offset_val.asInt() < 0) return error.TypeGuardFailed;
    const idx = try slotIndex(handle_val);
    _ = vm;
    const new_pos: u64 = @intCast(offset_val.asInt());
    acquire();
    defer release();
    if (!slots[idx].in_use) return error.IoError;
    slots[idx].pos = new_pos;
    return Value.tryFromInt(@intCast(new_pos)) catch return error.IntegerOutOfRange;
}

pub fn tell(handle_val: Value) Error!Value {
    const idx = try slotIndex(handle_val);
    acquire();
    defer release();
    if (!slots[idx].in_use) return error.IoError;
    return Value.tryFromInt(@intCast(slots[idx].pos)) catch return error.IntegerOutOfRange;
}

pub fn close(vm: anytype, handle_val: Value) Error!Value {
    const idx = try slotIndex(handle_val);
    const io = try io_runtime.runtime(vm);
    acquire();
    if (!slots[idx].in_use) {
        release();
        return Value.nil();
    }
    const file = slots[idx].file;
    slots[idx] = .{};
    release();
    file.close(io);
    return Value.nil();
}

pub fn closeOwned(vm: anytype) void {
    const owner = @intFromPtr(vm);
    const io = vm.host_io orelse (if (vm.host_backend) |b| b.io() else return);
    var to_close: [max_open_files]std.Io.File = undefined;
    var count: usize = 0;
    acquire();
    for (&slots) |*slot| {
        if (slot.in_use and slot.owner == owner) {
            to_close[count] = slot.file;
            count += 1;
            slot.* = .{};
        }
    }
    release();
    for (to_close[0..count]) |file| file.close(io);
}

pub fn exists(vm: anytype, path_val: Value) Error!Value {
    const sub_path = try validPath(vm, path_val);
    const io = try io_runtime.runtime(vm);
    if (std.Io.Dir.cwd().statFile(io, sub_path, .{})) |_| return Value.fromBool(true) else |_| {}
    if (std.Io.Dir.cwd().openDir(io, sub_path, .{})) |d| {
        d.close(io);
        return Value.fromBool(true);
    } else |_| {}
    return Value.fromBool(false);
}

pub fn isFile(vm: anytype, path_val: Value) Error!Value {
    const sub_path = try validPath(vm, path_val);
    const io = try io_runtime.runtime(vm);
    const st = std.Io.Dir.cwd().statFile(io, sub_path, .{}) catch return Value.fromBool(false);
    return Value.fromBool(st.kind == .file);
}

pub fn isDir(vm: anytype, path_val: Value) Error!Value {
    const sub_path = try validPath(vm, path_val);
    const io = try io_runtime.runtime(vm);
    if (std.Io.Dir.cwd().openDir(io, sub_path, .{})) |d| {
        d.close(io);
        return Value.fromBool(true);
    } else |_| return Value.fromBool(false);
}

pub fn fileSize(vm: anytype, path_val: Value) Error!Value {
    const sub_path = try validPath(vm, path_val);
    const io = try io_runtime.runtime(vm);
    const st = std.Io.Dir.cwd().statFile(io, sub_path, .{}) catch return error.IoError;
    return Value.tryFromInt(@intCast(st.size)) catch return error.IntegerOutOfRange;
}

pub fn remove(vm: anytype, path_val: Value) Error!Value {
    const sub_path = try validPath(vm, path_val);
    const io = try io_runtime.runtime(vm);
    std.Io.Dir.cwd().deleteFile(io, sub_path) catch return error.IoError;
    return Value.nil();
}

pub fn rename(vm: anytype, src_val: Value, dst_val: Value) Error!Value {
    const src = try validPath(vm, src_val);
    const dst = try validPath(vm, dst_val);
    const io = try io_runtime.runtime(vm);
    std.Io.Dir.cwd().rename(src, std.Io.Dir.cwd(), dst, io) catch return error.IoError;
    return Value.nil();
}

pub fn mkdir(vm: anytype, path_val: Value) Error!Value {
    const sub_path = try validPath(vm, path_val);
    const io = try io_runtime.runtime(vm);
    std.Io.Dir.cwd().createDirPath(io, sub_path) catch return error.IoError;
    return Value.nil();
}

pub fn listDir(vm: anytype, path_val: Value) Error!Value {
    const sub_path = try validPath(vm, path_val);
    const io = try io_runtime.runtime(vm);
    var dir = std.Io.Dir.cwd().openDir(io, sub_path, .{ .iterate = true }) catch return error.IoError;
    defer dir.close(io);
    const slot = try storage.newArray(vm);
    var it = dir.iterate();
    while (it.next(io) catch return error.IoError) |entry| {
        const name_val = try state.internString(vm, entry.name);
        try collections.append(vm.arrays[slot], name_val);
    }
    return Value.fromHandle(.array, slot) catch return error.InvalidInstruction;
}

pub fn cwd(vm: anytype) Error!Value {
    const io = try io_runtime.runtime(vm);
    const resolved = std.Io.Dir.cwd().realPathFileAlloc(io, ".", vm.allocator) catch return error.IoError;
    defer vm.allocator.free(resolved);
    return state.internString(vm, resolved);
}

pub fn absPath(vm: anytype, path_val: Value) Error!Value {
    const sub_path = try validPath(vm, path_val);
    const io = try io_runtime.runtime(vm);
    const resolved = std.Io.Dir.cwd().realPathFileAlloc(io, sub_path, vm.allocator) catch return error.IoError;
    defer vm.allocator.free(resolved);
    return state.internString(vm, resolved);
}

pub fn readBytes(vm: anytype, path_val: Value) Error!Value {
    const sub_path = try validPath(vm, path_val);
    const io = try io_runtime.runtime(vm);
    const raw = std.Io.Dir.cwd().readFileAlloc(io, sub_path, vm.allocator, .limited(64 * 1024 * 1024)) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.IoError;
    defer vm.allocator.free(raw);
    const slot = try storage.newBuffer(vm, .u8, raw.len);
    if (raw.len != 0) @memcpy(vm.buffers[slot].data, raw);
    return Value.fromHandle(.buffer, slot) catch return error.InvalidInstruction;
}

pub fn writeBytes(vm: anytype, path_val: Value, buf_val: Value) Error!Value {
    const sub_path = try validPath(vm, path_val);
    const buf = try @import("buffer_runtime.zig").resolve(vm, buf_val);
    const io = try io_runtime.runtime(vm);
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = sub_path, .data = buf.data }) catch return error.IoError;
    return Value.tryFromInt(@intCast(buf.data.len)) catch return error.IntegerOutOfRange;
}

pub fn rmdir(vm: anytype, path_val: Value) Error!Value {
    const sub_path = try validPath(vm, path_val);
    const io = try io_runtime.runtime(vm);
    std.Io.Dir.cwd().deleteDir(io, sub_path) catch return error.IoError;
    return Value.nil();
}

pub fn stat(vm: anytype, path_val: Value) Error!Value {
    const sub_path = try validPath(vm, path_val);
    const io = try io_runtime.runtime(vm);
    var is_f = false;
    var is_d = false;
    var sz: i64 = 0;
    if (std.Io.Dir.cwd().statFile(io, sub_path, .{})) |st| {
        is_f = st.kind == .file;
        is_d = st.kind == .directory;
        sz = @intCast(st.size);
    } else |_| {
        if (std.Io.Dir.cwd().openDir(io, sub_path, .{})) |d| {
            d.close(io);
            is_d = true;
        } else |_| return error.IoError;
    }
    const dslot = try storage.newDict(vm);
    try collections.put(vm.dicts[dslot], try state.internString(vm, "size"), Value.tryFromInt(sz) catch return error.IntegerOutOfRange);
    try collections.put(vm.dicts[dslot], try state.internString(vm, "is_file"), Value.fromBool(is_f));
    try collections.put(vm.dicts[dslot], try state.internString(vm, "is_dir"), Value.fromBool(is_d));
    return Value.fromHandle(.dictionary, dslot) catch return error.InvalidInstruction;
}
