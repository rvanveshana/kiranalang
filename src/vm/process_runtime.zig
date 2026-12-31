//! Cross-platform OS process execution & interactive console streaming (`kirana.process`).
//! Uses dedicated stdout + stderr reader threads with head-cursor ring buffering and
//! condition variables for low-latency, reliable millisecond timeouts on Windows, Linux, and macOS.

const std = @import("std");
const builtin = @import("builtin");
const is_freestanding = builtin.os.tag == .freestanding;
const Value = @import("kirana_vm_value").Value;
const Error = @import("errors.zig").RuntimeError;
const collections = @import("kirana_vm_collections");
const state = @import("state_helpers.zig");
const storage = @import("object_storage.zig");
const io_runtime = @import("host_io.zig");

const max_buffer_bytes: usize = 4 * 1024 * 1024;
const compact_threshold: usize = 64 * 1024;

const StreamBuf = struct {
    data: std.ArrayListUnmanaged(u8) = .empty,
    head: usize = 0,
    eof: bool = false,

    fn slice(self: *const StreamBuf) []const u8 {
        return self.data.items[self.head..];
    }

    fn len(self: *const StreamBuf) usize {
        return self.data.items.len - self.head;
    }

    fn consume(self: *StreamBuf, n: usize) void {
        self.head += n;
        if (self.head >= self.data.items.len) {
            self.data.items.len = 0;
            self.head = 0;
        } else if (self.head >= compact_threshold) {
            const rem = self.data.items.len - self.head;
            std.mem.copyForwards(u8, self.data.items[0..rem], self.data.items[self.head..]);
            self.data.items.len = rem;
            self.head = 0;
        }
    }

    fn append(self: *StreamBuf, bytes: []const u8) void {
        const room = max_buffer_bytes -| self.len();
        const take = @min(bytes.len, room);
        if (take > 0) self.data.appendSlice(std.heap.smp_allocator, bytes[0..take]) catch {};
    }

    fn deinit(self: *StreamBuf) void {
        self.data.deinit(std.heap.smp_allocator);
        self.head = 0;
    }
};

pub const ProcessHandle = struct {
    io: std.Io,
    child: std.process.Child,
    mutex: std.Io.Mutex = .init,
    changed: std.Io.Condition = .init,
    out_buf: StreamBuf = .{},
    err_buf: StreamBuf = .{},
    out_thread: ?std.Thread = null,
    err_thread: ?std.Thread = null,
    exited: bool = false,
    exit_code: i64 = 0,

    fn drainPipe(self: *ProcessHandle, maybe_file: ?std.Io.File, target: *StreamBuf) void {
        var file = maybe_file orelse {
            self.markEof(target);
            return;
        };
        var rbuf: [4096]u8 = undefined;
        var reader = file.reader(self.io, &rbuf);
        while (true) {
            const chunk = reader.interface.peekGreedy(1) catch break;
            if (chunk.len == 0) break;
            self.mutex.lockUncancelable(self.io);
            target.append(chunk);
            self.changed.broadcast(self.io);
            self.mutex.unlock(self.io);
            reader.interface.toss(chunk.len);
        }
        self.markEof(target);
    }

    fn outReaderMain(self: *ProcessHandle) void {
        self.drainPipe(self.child.stdout, &self.out_buf);
    }

    fn errReaderMain(self: *ProcessHandle) void {
        self.drainPipe(self.child.stderr, &self.err_buf);
    }

    fn markEof(self: *ProcessHandle, target: *StreamBuf) void {
        self.mutex.lockUncancelable(self.io);
        target.eof = true;
        self.changed.broadcast(self.io);
        self.mutex.unlock(self.io);
    }

    pub fn closeAndDestroy(self: *ProcessHandle) void {
        if (!self.exited and self.child.id != null) {
            self.child.kill(self.io);
            self.exited = true;
        }
        if (self.child.stdin) |f| {
            f.close(self.io);
            self.child.stdin = null;
        }
        if (self.out_thread) |t| {
            t.join();
            self.out_thread = null;
        }
        if (self.err_thread) |t| {
            t.join();
            self.err_thread = null;
        }
        self.out_buf.deinit();
        self.err_buf.deinit();
        std.heap.smp_allocator.destroy(self);
    }
};

fn extractArgv(vm: anytype, list_val: Value) Error![][]const u8 {
    if (list_val.handleKind() != .array and list_val.handleKind() != .tuple) return error.TypeGuardFailed;
    const slot = list_val.handleIndex() orelse return error.InvalidInstruction;
    if (slot >= vm.array_count or !vm.collector.isManaged(@ptrCast(vm.arrays[slot]))) return error.InvalidInstruction;
    const arr = vm.arrays[slot];
    if (arr.len == 0 or arr.len > 256) return error.IoError;
    const argv = vm.allocator.alloc([]const u8, arr.len) catch return error.OutOfMemory;
    errdefer vm.allocator.free(argv);
    for (arr.items[0..arr.len], 0..) |item, i| {
        const s = vm.stringSlice(item) orelse return error.TypeGuardFailed;
        if (std.mem.indexOfScalar(u8, s, 0) != null) return error.IoError;
        argv[i] = s;
    }
    return argv;
}

fn resolveProc(vm: anytype, handle: Value) Error!*ProcessHandle {
    if (!handle.isInt()) return error.TypeGuardFailed;
    const raw = handle.asInt();
    if (raw < 0 or raw >= @as(i64, @intCast(vm.processes.items.len))) return error.InvalidIndex;
    const idx: usize = @intCast(raw);
    return vm.processes.items[idx] orelse error.IoError;
}

pub fn spawn(vm: anytype, argv_val: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    const argv = try extractArgv(vm, argv_val);
    defer vm.allocator.free(argv);
    const io = try io_runtime.runtime(vm);

    const child = std.process.spawn(io, .{
        .argv = argv,
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .pipe,
    }) catch return error.IoError;

    const proc = std.heap.smp_allocator.create(ProcessHandle) catch return error.OutOfMemory;
    proc.* = .{ .io = io, .child = child };
    errdefer proc.closeAndDestroy();

    proc.out_thread = std.Thread.spawn(.{}, ProcessHandle.outReaderMain, .{proc}) catch return error.IoError;
    proc.err_thread = std.Thread.spawn(.{}, ProcessHandle.errReaderMain, .{proc}) catch return error.IoError;

    for (vm.processes.items, 0..) |*slot, idx| {
        if (slot.* == null) {
            slot.* = proc;
            return Value.tryFromInt(@intCast(idx)) catch return error.IntegerOutOfRange;
        }
    }
    const idx = vm.processes.items.len;
    vm.processes.append(vm.allocator, proc) catch return error.OutOfMemory;
    return Value.tryFromInt(@intCast(idx)) catch return error.IntegerOutOfRange;
}

pub fn writeBytes(vm: anytype, handle: Value, data: []const u8, add_newline: bool) Error!Value {
    if (is_freestanding) return error.IoError;
    const proc = try resolveProc(vm, handle);
    var file = proc.child.stdin orelse return error.IoError;
    var wbuf: [4096]u8 = undefined;
    var w = file.writer(proc.io, &wbuf);
    w.interface.writeAll(data) catch return error.IoError;
    if (add_newline) w.interface.writeByte('\n') catch return error.IoError;
    w.interface.flush() catch return error.IoError;
    return Value.nil();
}

pub fn closeStdin(vm: anytype, handle: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    const proc = try resolveProc(vm, handle);
    if (proc.child.stdin) |f| {
        f.close(proc.io);
        proc.child.stdin = null;
    }
    return Value.nil();
}

pub fn isAlive(vm: anytype, handle: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    const proc = try resolveProc(vm, handle);
    proc.mutex.lockUncancelable(proc.io);
    defer proc.mutex.unlock(proc.io);
    return Value.fromBool(!proc.exited and !(proc.out_buf.eof and proc.err_buf.eof));
}

fn readLineFrom(vm: anytype, proc: *ProcessHandle, target: *StreamBuf, timeout_val: Value) Error!Value {
    if (!timeout_val.isInt() or timeout_val.asInt() < 0) return error.TypeGuardFailed;
    const timeout_ns: i96 = @as(i96, timeout_val.asInt()) * std.time.ns_per_ms;
    const deadline: i96 = std.Io.Clock.now(.awake, proc.io).nanoseconds + timeout_ns;

    proc.mutex.lockUncancelable(proc.io);
    defer proc.mutex.unlock(proc.io);

    while (true) {
        const cur = target.slice();
        if (std.mem.indexOfScalar(u8, cur, '\n')) |nl| {
            const line_end = if (nl > 0 and cur[nl - 1] == '\r') nl - 1 else nl;
            const res = try state.internString(vm, cur[0..line_end]);
            target.consume(nl + 1);
            return res;
        }
        if (target.eof) {
            if (cur.len == 0) return Value.nil();
            const res = try state.internString(vm, std.mem.trimEnd(u8, cur, "\r"));
            target.consume(cur.len);
            return res;
        }
        const now = std.Io.Clock.now(.awake, proc.io).nanoseconds;
        if (now >= deadline) return error.TimedOut;
        proc.changed.waitTimeout(proc.io, &proc.mutex, .{ .deadline = .{ .clock = .awake, .raw = .{ .nanoseconds = deadline } } }) catch |err| {
            if (err == error.Timeout) return error.TimedOut;
            return error.Cancelled;
        };
    }
}

fn readAvailableFrom(vm: anytype, proc: *ProcessHandle, target: *StreamBuf, timeout_val: Value) Error!Value {
    if (!timeout_val.isInt() or timeout_val.asInt() < 0) return error.TypeGuardFailed;
    const timeout_ns: i96 = @as(i96, timeout_val.asInt()) * std.time.ns_per_ms;
    const deadline: i96 = std.Io.Clock.now(.awake, proc.io).nanoseconds + timeout_ns;

    proc.mutex.lockUncancelable(proc.io);
    defer proc.mutex.unlock(proc.io);

    while (target.len() == 0 and !target.eof) {
        const now = std.Io.Clock.now(.awake, proc.io).nanoseconds;
        if (now >= deadline) return error.TimedOut;
        proc.changed.waitTimeout(proc.io, &proc.mutex, .{ .deadline = .{ .clock = .awake, .raw = .{ .nanoseconds = deadline } } }) catch |err| {
            if (err == error.Timeout) return error.TimedOut;
            return error.Cancelled;
        };
    }
    const cur = target.slice();
    if (cur.len == 0) return Value.nil();
    const res = try state.internString(vm, cur);
    target.consume(cur.len);
    return res;
}

pub fn readLine(vm: anytype, handle: Value, timeout_val: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    const proc = try resolveProc(vm, handle);
    return readLineFrom(vm, proc, &proc.out_buf, timeout_val);
}

pub fn readAvailable(vm: anytype, handle: Value, timeout_val: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    const proc = try resolveProc(vm, handle);
    return readAvailableFrom(vm, proc, &proc.out_buf, timeout_val);
}

pub fn readErrLine(vm: anytype, handle: Value, timeout_val: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    const proc = try resolveProc(vm, handle);
    return readLineFrom(vm, proc, &proc.err_buf, timeout_val);
}

pub fn readErrAvailable(vm: anytype, handle: Value, timeout_val: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    const proc = try resolveProc(vm, handle);
    return readAvailableFrom(vm, proc, &proc.err_buf, timeout_val);
}

pub fn readUntil(vm: anytype, handle: Value, marker: []const u8, timeout_val: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    if (marker.len == 0) return error.TypeGuardFailed;
    if (!timeout_val.isInt() or timeout_val.asInt() < 0) return error.TypeGuardFailed;
    const proc = try resolveProc(vm, handle);
    const timeout_ns: i96 = @as(i96, timeout_val.asInt()) * std.time.ns_per_ms;
    const deadline: i96 = std.Io.Clock.now(.awake, proc.io).nanoseconds + timeout_ns;

    proc.mutex.lockUncancelable(proc.io);
    defer proc.mutex.unlock(proc.io);

    while (true) {
        const cur = proc.out_buf.slice();
        if (std.mem.indexOf(u8, cur, marker)) |pos| {
            const take = pos + marker.len;
            const res = try state.internString(vm, cur[0..take]);
            proc.out_buf.consume(take);
            return res;
        }
        if (proc.out_buf.eof) {
            if (cur.len == 0) return Value.nil();
            const res = try state.internString(vm, cur);
            proc.out_buf.consume(cur.len);
            return res;
        }
        const now = std.Io.Clock.now(.awake, proc.io).nanoseconds;
        if (now >= deadline) return error.TimedOut;
        proc.changed.waitTimeout(proc.io, &proc.mutex, .{ .deadline = .{ .clock = .awake, .raw = .{ .nanoseconds = deadline } } }) catch |err| {
            if (err == error.Timeout) return error.TimedOut;
            return error.Cancelled;
        };
    }
}

pub fn kill(vm: anytype, handle: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    if (!handle.isInt()) return error.TypeGuardFailed;
    const raw = handle.asInt();
    if (raw < 0 or raw >= @as(i64, @intCast(vm.processes.items.len))) return error.InvalidIndex;
    const idx: usize = @intCast(raw);
    if (vm.processes.items[idx]) |proc| {
        proc.closeAndDestroy();
        vm.processes.items[idx] = null;
    }
    return Value.nil();
}

pub fn wait(vm: anytype, handle: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    if (!handle.isInt()) return error.TypeGuardFailed;
    const raw = handle.asInt();
    if (raw < 0 or raw >= @as(i64, @intCast(vm.processes.items.len))) return error.InvalidIndex;
    const idx: usize = @intCast(raw);
    const proc = vm.processes.items[idx] orelse return error.IoError;
    if (proc.child.stdin) |f| {
        f.close(proc.io);
        proc.child.stdin = null;
    }
    if (proc.out_thread) |t| {
        t.join();
        proc.out_thread = null;
    }
    if (proc.err_thread) |t| {
        t.join();
        proc.err_thread = null;
    }
    var exit_code: i64 = 0;
    if (!proc.exited and proc.child.id != null) {
        const term = proc.child.wait(proc.io) catch return error.IoError;
        proc.exited = true;
        exit_code = switch (term) {
            .exited => |c| @intCast(c),
            .signal => |s| -@as(i64, @intCast(@backingInt(s))),
            else => -1,
        };
    } else {
        exit_code = proc.exit_code;
    }
    proc.closeAndDestroy();
    vm.processes.items[idx] = null;
    return Value.tryFromInt(exit_code) catch return error.IntegerOutOfRange;
}

pub fn exec(vm: anytype, argv_val: Value, stdin_text: []const u8, timeout_val: Value) Error!Value {
    if (is_freestanding) return error.IoError;
    if (!timeout_val.isInt() or timeout_val.asInt() <= 0) return error.TypeGuardFailed;
    const argv = try extractArgv(vm, argv_val);
    defer vm.allocator.free(argv);
    const io = try io_runtime.runtime(vm);

    var child = std.process.spawn(io, .{
        .argv = argv,
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .pipe,
    }) catch return error.IoError;

    const PipeDrain = struct {
        io: std.Io,
        file: ?std.Io.File,
        buf: std.ArrayListUnmanaged(u8) = .empty,
        done: std.atomic.Value(bool) = .init(false),

        fn run(self: *@This()) void {
            defer self.done.store(true, .release);
            var f = self.file orelse return;
            var rbuf: [4096]u8 = undefined;
            var r = f.reader(self.io, &rbuf);
            while (true) {
                const chunk = r.interface.peekGreedy(1) catch break;
                if (chunk.len == 0) break;
                const take = @min(chunk.len, max_buffer_bytes -| self.buf.items.len);
                if (take > 0) self.buf.appendSlice(std.heap.smp_allocator, chunk[0..take]) catch {};
                r.interface.toss(chunk.len);
            }
        }
    };

    var out_drain = PipeDrain{ .io = io, .file = child.stdout };
    var err_drain = PipeDrain{ .io = io, .file = child.stderr };
    defer out_drain.buf.deinit(std.heap.smp_allocator);
    defer err_drain.buf.deinit(std.heap.smp_allocator);

    const t_out = std.Thread.spawn(.{}, PipeDrain.run, .{&out_drain}) catch {
        child.kill(io);
        return error.IoError;
    };
    const t_err = std.Thread.spawn(.{}, PipeDrain.run, .{&err_drain}) catch {
        child.kill(io);
        t_out.join();
        return error.IoError;
    };

    // Write stdin AFTER drain threads are running so stdout/stderr pipes never deadlock.
    if (child.stdin) |f| {
        if (stdin_text.len > 0) {
            var wbuf: [4096]u8 = undefined;
            var w = f.writer(io, &wbuf);
            w.interface.writeAll(stdin_text) catch {};
            w.interface.flush() catch {};
        }
        f.close(io);
        child.stdin = null;
    }

    const deadline: i96 = std.Io.Clock.now(.awake, io).nanoseconds + @as(i96, timeout_val.asInt()) * std.time.ns_per_ms;
    var timed_out = false;
    while (!out_drain.done.load(.acquire) or !err_drain.done.load(.acquire)) {
        if (std.Io.Clock.now(.awake, io).nanoseconds >= deadline) {
            timed_out = true;
            child.kill(io);
            break;
        }
        io.sleep(std.Io.Duration.fromMilliseconds(2), .awake) catch {};
    }
    t_out.join();
    t_err.join();
    if (timed_out) return error.TimedOut;

    const term = child.wait(io) catch return error.IoError;
    const code: i64 = switch (term) {
        .exited => |c| @intCast(c),
        .signal => |s| -@as(i64, @intCast(@backingInt(s))),
        else => -1,
    };

    const transaction = @import("allocation_transaction.zig").Snapshot.begin(vm);
    errdefer transaction.rollback(vm);
    const slot = try storage.newDict(vm);
    try collections.put(vm.dicts[slot], try state.internString(vm, "exit_code"), Value.tryFromInt(code) catch return error.IntegerOutOfRange);
    try collections.put(vm.dicts[slot], try state.internString(vm, "ok"), Value.fromBool(code == 0));
    try collections.put(vm.dicts[slot], try state.internString(vm, "stdout"), try state.internString(vm, out_drain.buf.items));
    try collections.put(vm.dicts[slot], try state.internString(vm, "stderr"), try state.internString(vm, err_drain.buf.items));
    return Value.fromHandle(.dictionary, slot) catch return error.InvalidInstruction;
}
