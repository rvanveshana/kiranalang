//! Embedded AOT process & C-ABI string marshalling runtime (`kirana_aot_proc_rt.zig`).
//! Used by `kirana build` executables and `--shared` C-ABI libraries (.dll/.so/.dylib).

const std = @import("std");
const builtin = @import("builtin");
const is_wasm = builtin.os.tag == .freestanding;
const rt = @import("kirana_aot_rt.zig");

const max_buffer_bytes: usize = 4 * 1024 * 1024;
const compact_threshold: usize = 64 * 1024;

var shared_io_state: std.atomic.Value(u8) = .init(0); // 0=uninit, 1=initing, 2=ready
var shared_threaded: std.Io.Threaded = undefined;

pub fn ensureIo() std.Io {
    if (shared_io_state.load(.acquire) == 2) return shared_threaded.io();
    if (shared_io_state.cmpxchgStrong(0, 1, .acq_rel, .acquire) == null) {
        shared_threaded = std.Io.Threaded.init(std.heap.smp_allocator, .{});
        shared_io_state.store(2, .release);
    } else {
        while (shared_io_state.load(.acquire) != 2) std.atomic.spinLoopHint();
    }
    return shared_threaded.io();
}

pub fn fromCString(ptr: ?[*:0]const u8) []const u8 {
    const p = ptr orelse return "";
    return std.mem.span(p);
}

pub fn toCString(s: []const u8) ?[*:0]u8 {
    const a = rt.allocator();
    const buf = a.allocSentinel(u8, s.len, 0) catch return null;
    @memcpy(buf[0..s.len], s);
    return buf.ptr;
}

pub fn freeCString(ptr: ?[*:0]u8) void {
    const p = ptr orelse return;
    const slice = std.mem.span(p);
    rt.allocator().free(slice);
}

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

const AotProc = struct {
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

    fn drainPipe(self: *AotProc, maybe_file: ?std.Io.File, target: *StreamBuf) void {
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

    fn outReaderMain(self: *AotProc) void {
        self.drainPipe(self.child.stdout, &self.out_buf);
    }

    fn errReaderMain(self: *AotProc) void {
        self.drainPipe(self.child.stderr, &self.err_buf);
    }

    fn markEof(self: *AotProc, target: *StreamBuf) void {
        self.mutex.lockUncancelable(self.io);
        target.eof = true;
        self.changed.broadcast(self.io);
        self.mutex.unlock(self.io);
    }

    fn closeAndDestroy(self: *AotProc) void {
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

var proc_table: std.ArrayListUnmanaged(?*AotProc) = .empty;
var table_mutex: std.Io.Mutex = .init;

fn lookupProc(handle: i64) ?*AotProc {
    if (is_wasm or handle < 0) return null;
    const io = ensureIo();
    table_mutex.lockUncancelable(io);
    defer table_mutex.unlock(io);
    const idx: usize = @intCast(handle);
    if (idx >= proc_table.items.len) return null;
    return proc_table.items[idx];
}

pub fn procStart(argv_input: anytype) i64 {
    if (is_wasm) return -1;
    const io = ensureIo();
    var argv_list: std.ArrayListUnmanaged([]const u8) = .empty;
    defer argv_list.deinit(std.heap.smp_allocator);
    const T = @TypeOf(argv_input);
    if (T == *rt.RtList) {
        for (argv_input.items.items) |item| {
            if (item == .str_v) argv_list.append(std.heap.smp_allocator, item.str_v) catch return -1;
        }
    } else if (T == []const u8) {
        if (std.mem.indexOfScalar(u8, argv_input, 0x1F) != null) {
            var it = std.mem.splitScalar(u8, argv_input, 0x1F);
            while (it.next()) |part| {
                if (part.len > 0) argv_list.append(std.heap.smp_allocator, part) catch return -1;
            }
        } else {
            var tok = std.mem.tokenizeScalar(u8, argv_input, ' ');
            while (tok.next()) |part| argv_list.append(std.heap.smp_allocator, part) catch return -1;
        }
    } else {
        return -1;
    }
    if (argv_list.items.len == 0) return -1;

    const child = std.process.spawn(io, .{
        .argv = argv_list.items,
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .pipe,
    }) catch return -1;

    const proc = std.heap.smp_allocator.create(AotProc) catch return -1;
    proc.* = .{ .io = io, .child = child };
    proc.out_thread = std.Thread.spawn(.{}, AotProc.outReaderMain, .{proc}) catch {
        proc.closeAndDestroy();
        return -1;
    };
    proc.err_thread = std.Thread.spawn(.{}, AotProc.errReaderMain, .{proc}) catch {
        proc.closeAndDestroy();
        return -1;
    };

    table_mutex.lockUncancelable(io);
    defer table_mutex.unlock(io);
    for (proc_table.items, 0..) |*slot, idx| {
        if (slot.* == null) {
            slot.* = proc;
            return @intCast(idx);
        }
    }
    const idx = proc_table.items.len;
    proc_table.append(std.heap.smp_allocator, proc) catch {
        proc.closeAndDestroy();
        return -1;
    };
    return @intCast(idx);
}

pub fn procWrite(handle: i64, data: []const u8, add_newline: bool) i64 {
    const proc = lookupProc(handle) orelse return -1;
    var file = proc.child.stdin orelse return -1;
    var wbuf: [4096]u8 = undefined;
    var w = file.writer(proc.io, &wbuf);
    w.interface.writeAll(data) catch return -1;
    if (add_newline) w.interface.writeByte('\n') catch return -1;
    w.interface.flush() catch return -1;
    return 0;
}

pub fn procCloseStdin(handle: i64) i64 {
    const proc = lookupProc(handle) orelse return -1;
    if (proc.child.stdin) |f| {
        f.close(proc.io);
        proc.child.stdin = null;
    }
    return 0;
}

pub fn procIsAlive(handle: i64) bool {
    const proc = lookupProc(handle) orelse return false;
    proc.mutex.lockUncancelable(proc.io);
    defer proc.mutex.unlock(proc.io);
    return !proc.exited and !(proc.out_buf.eof and proc.err_buf.eof);
}

fn readLineFrom(proc: *AotProc, target: *StreamBuf, timeout_ms: i64) []const u8 {
    const ms: i96 = @max(timeout_ms, 0);
    const deadline: i96 = std.Io.Clock.now(.awake, proc.io).nanoseconds + ms * std.time.ns_per_ms;
    proc.mutex.lockUncancelable(proc.io);
    defer proc.mutex.unlock(proc.io);
    while (true) {
        const cur = target.slice();
        if (std.mem.indexOfScalar(u8, cur, '\n')) |nl| {
            const line_end = if (nl > 0 and cur[nl - 1] == '\r') nl - 1 else nl;
            const copy = rt.allocator().dupe(u8, cur[0..line_end]) catch return "";
            target.consume(nl + 1);
            return copy;
        }
        if (target.eof) {
            if (cur.len == 0) return "";
            const copy = rt.allocator().dupe(u8, std.mem.trimEnd(u8, cur, "\r")) catch return "";
            target.consume(cur.len);
            return copy;
        }
        if (std.Io.Clock.now(.awake, proc.io).nanoseconds >= deadline) return "";
        proc.changed.waitTimeout(proc.io, &proc.mutex, .{ .deadline = .{ .clock = .awake, .raw = .{ .nanoseconds = deadline } } }) catch return "";
    }
}

fn readAvailFrom(proc: *AotProc, target: *StreamBuf, timeout_ms: i64) []const u8 {
    const ms: i96 = @max(timeout_ms, 0);
    const deadline: i96 = std.Io.Clock.now(.awake, proc.io).nanoseconds + ms * std.time.ns_per_ms;
    proc.mutex.lockUncancelable(proc.io);
    defer proc.mutex.unlock(proc.io);
    while (target.len() == 0 and !target.eof) {
        if (std.Io.Clock.now(.awake, proc.io).nanoseconds >= deadline) return "";
        proc.changed.waitTimeout(proc.io, &proc.mutex, .{ .deadline = .{ .clock = .awake, .raw = .{ .nanoseconds = deadline } } }) catch return "";
    }
    const cur = target.slice();
    if (cur.len == 0) return "";
    const copy = rt.allocator().dupe(u8, cur) catch return "";
    target.consume(cur.len);
    return copy;
}

pub fn procReadLine(handle: i64, timeout_ms: i64) []const u8 {
    const proc = lookupProc(handle) orelse return "";
    return readLineFrom(proc, &proc.out_buf, timeout_ms);
}

pub fn procReadAvailable(handle: i64, timeout_ms: i64) []const u8 {
    const proc = lookupProc(handle) orelse return "";
    return readAvailFrom(proc, &proc.out_buf, timeout_ms);
}

pub fn procReadErrLine(handle: i64, timeout_ms: i64) []const u8 {
    const proc = lookupProc(handle) orelse return "";
    return readLineFrom(proc, &proc.err_buf, timeout_ms);
}

pub fn procReadErrAvailable(handle: i64, timeout_ms: i64) []const u8 {
    const proc = lookupProc(handle) orelse return "";
    return readAvailFrom(proc, &proc.err_buf, timeout_ms);
}

pub fn procReadUntil(handle: i64, marker: []const u8, timeout_ms: i64) []const u8 {
    const proc = lookupProc(handle) orelse return "";
    if (marker.len == 0) return "";
    const ms: i96 = @max(timeout_ms, 0);
    const deadline: i96 = std.Io.Clock.now(.awake, proc.io).nanoseconds + ms * std.time.ns_per_ms;
    proc.mutex.lockUncancelable(proc.io);
    defer proc.mutex.unlock(proc.io);
    while (true) {
        const cur = proc.out_buf.slice();
        if (std.mem.indexOf(u8, cur, marker)) |pos| {
            const take = pos + marker.len;
            const copy = rt.allocator().dupe(u8, cur[0..take]) catch return "";
            proc.out_buf.consume(take);
            return copy;
        }
        if (proc.out_buf.eof) {
            if (cur.len == 0) return "";
            const copy = rt.allocator().dupe(u8, cur) catch return "";
            proc.out_buf.consume(cur.len);
            return copy;
        }
        if (std.Io.Clock.now(.awake, proc.io).nanoseconds >= deadline) return "";
        proc.changed.waitTimeout(proc.io, &proc.mutex, .{ .deadline = .{ .clock = .awake, .raw = .{ .nanoseconds = deadline } } }) catch return "";
    }
}

pub fn procKill(handle: i64) i64 {
    if (is_wasm or handle < 0) return -1;
    const io = ensureIo();
    table_mutex.lockUncancelable(io);
    const idx: usize = @intCast(handle);
    const maybe = if (idx < proc_table.items.len) proc_table.items[idx] else null;
    if (maybe != null) proc_table.items[idx] = null;
    table_mutex.unlock(io);
    if (maybe) |proc| proc.closeAndDestroy();
    return 0;
}

pub fn procJoin(handle: i64) i64 {
    if (is_wasm or handle < 0) return -1;
    const io = ensureIo();
    table_mutex.lockUncancelable(io);
    const idx: usize = @intCast(handle);
    const maybe = if (idx < proc_table.items.len) proc_table.items[idx] else null;
    if (maybe != null) proc_table.items[idx] = null;
    table_mutex.unlock(io);
    const proc = maybe orelse return -1;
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
    var code: i64 = 0;
    if (!proc.exited and proc.child.id != null) {
        const term = proc.child.wait(proc.io) catch {
            proc.closeAndDestroy();
            return -1;
        };
        proc.exited = true;
        code = switch (term) {
            .exited => |c| @intCast(c),
            .signal => |s| -@as(i64, @intCast(@backingInt(s))),
            else => -1,
        };
    } else {
        code = proc.exit_code;
    }
    proc.closeAndDestroy();
    return code;
}
