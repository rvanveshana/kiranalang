//! Embedded AOT process & C-ABI string marshalling runtime (`kirana_aot_proc_rt.zig`).
//! Used by `kirana build` executables and `--shared` C-ABI libraries (.dll/.so/.dylib).
//! Refcounted `AotProc` handles prevent UAF across concurrent cancel/kill/read,
//! Windows Job Objects / POSIX process groups prevent orphaned grandchildren,
//! and length-prefixed C-ABI strings prevent embedded-NUL corruption and read leaks.

const std = @import("std");
const builtin = @import("builtin");
const is_wasm = builtin.os.tag == .freestanding;
const is_windows = builtin.os.tag == .windows;
const rt = @import("kirana_aot_rt.zig");

const max_buffer_bytes: usize = 4 * 1024 * 1024;
const compact_threshold: usize = 64 * 1024;

var shared_io_state: std.atomic.Value(u8) = .init(0); // 0=uninit, 1=initing, 2=ready
var shared_threaded: std.Io.Threaded = undefined;

fn hostEnviron() std.process.Environ {
    if (comptime is_windows) return .{ .block = .global };
    if (comptime !is_wasm and builtin.link_libc) {
        const c_envp: [*:null]?[*:0]u8 = if (comptime builtin.os.tag.isDarwin()) blk: {
            const mac = struct {
                extern "c" fn _NSGetEnviron() *[*:null]?[*:0]u8;
            };
            break :blk mac._NSGetEnviron().*;
        } else std.c.environ;
        var count: usize = 0;
        while (c_envp[count] != null) : (count += 1) {}
        return .{ .block = .{ .slice = @ptrCast(c_envp[0..count :null]) } };
    }
    return .empty;
}

pub fn ensureIo() std.Io {
    if (shared_io_state.load(.acquire) == 2) return shared_threaded.io();
    if (shared_io_state.cmpxchgStrong(0, 1, .acq_rel, .acquire) == null) {
        shared_threaded = std.Io.Threaded.init(std.heap.smp_allocator, .{
            .environ = hostEnviron(),
        });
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

// Length-prefixed C-ABI buffer: [8-byte usize len][bytes...][0]
// Guarantees zero allocator size corruption even if payload contains embedded NUL bytes.
const cstr_hdr_size = @sizeOf(usize);

pub fn toCString(s: []const u8) ?[*:0]u8 {
    const total = cstr_hdr_size + s.len + 1;
    const raw = std.heap.smp_allocator.alloc(u8, total) catch return null;
    std.mem.writeInt(usize, raw[0..cstr_hdr_size], s.len, .little);
    if (s.len > 0) @memcpy(raw[cstr_hdr_size .. cstr_hdr_size + s.len], s);
    raw[cstr_hdr_size + s.len] = 0;
    return @ptrCast(raw.ptr + cstr_hdr_size);
}

pub fn freeCString(ptr: ?[*:0]u8) void {
    const p = ptr orelse return;
    const base: [*]u8 = @ptrCast(@as([*]u8, @ptrCast(p)) - cstr_hdr_size);
    const len = std.mem.readInt(usize, base[0..cstr_hdr_size], .little);
    std.heap.smp_allocator.free(base[0 .. cstr_hdr_size + len + 1]);
}

threadlocal var tls_read_buf: std.ArrayListUnmanaged(u8) = .empty;

fn copyToTls(src: []const u8) []const u8 {
    if (src.len == 0) return "";
    tls_read_buf.clearRetainingCapacity();
    tls_read_buf.appendSlice(std.heap.smp_allocator, src) catch return "";
    return tls_read_buf.items;
}

const WinJob = if (is_windows) struct {
    const HANDLE = std.os.windows.HANDLE;
    const BOOL = c_int;
    const DWORD = std.os.windows.DWORD;
    const JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE: DWORD = 0x00002000;
    const JobObjectExtendedLimitInformation: c_int = 9;
    const IO_COUNTERS = extern struct {
        ReadOperationCount: u64 = 0,
        WriteOperationCount: u64 = 0,
        OtherOperationCount: u64 = 0,
        ReadTransferCount: u64 = 0,
        WriteTransferCount: u64 = 0,
        OtherTransferCount: u64 = 0,
    };
    const BASIC_LIMIT_INFO = extern struct {
        PerProcessUserTimeLimit: i64 = 0,
        PerJobUserTimeLimit: i64 = 0,
        LimitFlags: DWORD = 0,
        MinimumWorkingSetSize: usize = 0,
        MaximumWorkingSetSize: usize = 0,
        ActiveProcessLimit: DWORD = 0,
        Affinity: usize = 0,
        PriorityClass: DWORD = 0,
        SchedulingClass: DWORD = 0,
    };
    const EXTENDED_LIMIT_INFO = extern struct {
        BasicLimitInformation: BASIC_LIMIT_INFO = .{},
        IoInfo: IO_COUNTERS = .{},
        ProcessMemoryLimit: usize = 0,
        JobMemoryLimit: usize = 0,
        PeakProcessMemoryUsed: usize = 0,
        PeakJobMemoryUsed: usize = 0,
    };
    extern "kernel32" fn CreateJobObjectW(lpJobAttributes: ?*anyopaque, lpName: ?[*:0]const u16) callconv(.winapi) ?HANDLE;
    extern "kernel32" fn SetInformationJobObject(hJob: HANDLE, infoClass: c_int, lpInfo: *const anyopaque, cbInfo: DWORD) callconv(.winapi) BOOL;
    extern "kernel32" fn AssignProcessToJobObject(hJob: HANDLE, hProcess: HANDLE) callconv(.winapi) BOOL;
    extern "kernel32" fn TerminateJobObject(hJob: HANDLE, uExitCode: u32) callconv(.winapi) BOOL;
    extern "kernel32" fn GetExitCodeProcess(hProcess: HANDLE, lpExitCode: *DWORD) callconv(.winapi) BOOL;
    extern "kernel32" fn CloseHandle(hObject: HANDLE) callconv(.winapi) BOOL;

    fn attach(proc_handle: HANDLE) ?HANDLE {
        const job = CreateJobObjectW(null, null) orelse return null;
        var info: EXTENDED_LIMIT_INFO = .{};
        info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        if (SetInformationJobObject(job, JobObjectExtendedLimitInformation, &info, @sizeOf(EXTENDED_LIMIT_INFO)) == 0) {
            _ = CloseHandle(job);
            return null;
        }
        if (AssignProcessToJobObject(job, proc_handle) == 0) {
            _ = CloseHandle(job);
            return null;
        }
        return job;
    }

    fn killAndClose(job: ?HANDLE) void {
        if (job) |j| {
            _ = TerminateJobObject(j, 1);
            _ = CloseHandle(j);
        }
    }

    fn isProcessAlive(proc_handle: HANDLE) bool {
        var code: DWORD = 0;
        if (GetExitCodeProcess(proc_handle, &code) == 0) return false;
        return code == 259; // STILL_ACTIVE
    }
} else struct {
    const HANDLE = *anyopaque;
    fn attach(_: anytype) ?HANDLE {
        return null;
    }
    fn killAndClose(_: ?HANDLE) void {}
};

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

// Last read status: 0=OK, 1=TIMEOUT, 2=EOF, -1=ERR
const AotProc = struct {
    io: std.Io,
    child: std.process.Child,
    win_job: ?WinJob.HANDLE = null,
    mutex: std.Io.Mutex = .init,
    changed: std.Io.Condition = .init,
    ref_count: std.atomic.Value(u32) = .init(1),
    closing: std.atomic.Value(bool) = .init(false),
    last_status: std.atomic.Value(i64) = .init(0),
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
        while (!self.closing.load(.acquire)) {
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

    fn terminateTree(self: *AotProc) void {
        self.closing.store(true, .release);
        if (comptime is_windows) {
            if (self.win_job) |j| {
                WinJob.killAndClose(j);
                self.win_job = null;
            }
        }
        if (!self.exited and self.child.id != null) {
            self.child.kill(self.io);
            self.exited = true;
        }
        self.mutex.lockUncancelable(self.io);
        self.changed.broadcast(self.io);
        self.mutex.unlock(self.io);
    }

    fn closeAndDestroy(self: *AotProc) void {
        self.terminateTree();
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

fn retainProc(handle: i64) ?*AotProc {
    if (is_wasm or handle < 0) return null;
    const io = ensureIo();
    table_mutex.lockUncancelable(io);
    defer table_mutex.unlock(io);
    const idx: usize = @intCast(handle);
    if (idx >= proc_table.items.len) return null;
    const proc = proc_table.items[idx] orelse return null;
    _ = proc.ref_count.fetchAdd(1, .acq_rel);
    return proc;
}

fn releaseProc(proc: *AotProc) void {
    if (proc.ref_count.fetchSub(1, .acq_rel) == 1) {
        proc.closeAndDestroy();
    }
}

pub fn procStart(argv_input: anytype) i64 {
    if (is_wasm) return -1;
    const io = ensureIo();
    var argv_list: std.ArrayListUnmanaged([]const u8) = .empty;
    defer argv_list.deinit(std.heap.smp_allocator);
    const T = @TypeOf(argv_input);
    if (T == rt.RtVal) {
        switch (argv_input) {
            .list_v => |lst| return procStart(lst),
            .str_v => |s| return procStart(s),
            else => return -1,
        }
    } else if (T == *rt.RtList) {
        for (argv_input.items.items) |item| {
            if (item == .str_v) argv_list.append(std.heap.smp_allocator, item.str_v) catch return -1;
        }
    } else if (T == []const u8) {
        if (argv_input.len > 0 and argv_input[0] == 0x1F) {
            // Explicit pre-split argv (preserves 1-arg commands with spaces & empty args)
            var it = std.mem.splitScalar(u8, argv_input[1..], 0x1F);
            while (it.next()) |part| argv_list.append(std.heap.smp_allocator, part) catch return -1;
        } else if (std.mem.indexOfScalar(u8, argv_input, 0x1F) != null) {
            var it = std.mem.splitScalar(u8, argv_input, 0x1F);
            while (it.next()) |part| argv_list.append(std.heap.smp_allocator, part) catch return -1;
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
    if (comptime is_windows) {
        if (proc.child.id) |pid_handle| proc.win_job = WinJob.attach(pid_handle);
    }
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

pub fn procWrite(handle_in: anytype, data_in: anytype, add_newline: bool) i64 {
    const handle = rt.RtVal.from(handle_in).asInt();
    const data = rt.kiranaToStr(data_in);
    const proc = retainProc(handle) orelse return -1;
    defer releaseProc(proc);
    var file = proc.child.stdin orelse return -1;
    var wbuf: [4096]u8 = undefined;
    var w = file.writer(proc.io, &wbuf);
    w.interface.writeAll(data) catch return -1;
    if (add_newline) w.interface.writeByte('\n') catch return -1;
    w.interface.flush() catch return -1;
    return 0;
}

pub fn procWriteRaw(handle_in: anytype, data_in: anytype) i64 {
    return procWrite(handle_in, data_in, false);
}

pub fn procWriteLine(handle_in: anytype, data_in: anytype) i64 {
    return procWrite(handle_in, data_in, true);
}

pub fn procCloseStdin(handle_in: anytype) i64 {
    const handle = rt.RtVal.from(handle_in).asInt();
    const proc = retainProc(handle) orelse return -1;
    defer releaseProc(proc);
    proc.mutex.lockUncancelable(proc.io);
    defer proc.mutex.unlock(proc.io);
    if (proc.child.stdin) |f| {
        f.close(proc.io);
        proc.child.stdin = null;
    }
    return 0;
}

pub fn procIsAlive(handle_in: anytype) bool {
    const handle = rt.RtVal.from(handle_in).asInt();
    const proc = retainProc(handle) orelse return false;
    defer releaseProc(proc);
    if (proc.closing.load(.acquire)) return false;
    proc.mutex.lockUncancelable(proc.io);
    defer proc.mutex.unlock(proc.io);
    if (proc.exited) return false;
    if (comptime is_windows) {
        if (proc.child.id) |h| return WinJob.isProcessAlive(h);
        return false;
    }
    return !(proc.out_buf.eof and proc.err_buf.eof);
}

pub fn procLastStatus(handle: i64) i64 {
    const proc = retainProc(handle) orelse return -1;
    defer releaseProc(proc);
    return proc.last_status.load(.acquire);
}

fn readLineFrom(proc: *AotProc, target: *StreamBuf, timeout_ms: i64) rt.KiranaError![]const u8 {
    const ms: i96 = @max(timeout_ms, 0);
    const deadline: i96 = std.Io.Clock.now(.awake, proc.io).nanoseconds + ms * std.time.ns_per_ms;
    proc.mutex.lockUncancelable(proc.io);
    defer proc.mutex.unlock(proc.io);
    while (true) {
        const cur = target.slice();
        if (std.mem.indexOfScalar(u8, cur, '\n')) |nl| {
            const line_end = if (nl > 0 and cur[nl - 1] == '\r') nl - 1 else nl;
            const copy = copyToTls(cur[0..line_end]);
            target.consume(nl + 1);
            proc.last_status.store(0, .release);
            return copy;
        }
        if (target.eof or proc.closing.load(.acquire)) {
            if (cur.len == 0) {
                proc.last_status.store(2, .release);
                return "";
            }
            const copy = copyToTls(std.mem.trimEnd(u8, cur, "\r"));
            target.consume(cur.len);
            proc.last_status.store(0, .release);
            return copy;
        }
        if (std.Io.Clock.now(.awake, proc.io).nanoseconds >= deadline) {
            proc.last_status.store(1, .release);
            return rt.throwBuiltin("TimeoutError", "process read timed out");
        }
        proc.changed.waitTimeout(proc.io, &proc.mutex, .{ .deadline = .{ .clock = .awake, .raw = .{ .nanoseconds = deadline } } }) catch {
            proc.last_status.store(1, .release);
            return rt.throwBuiltin("TimeoutError", "process read timed out");
        };
    }
}

fn readAvailFrom(proc: *AotProc, target: *StreamBuf, timeout_ms: i64) rt.KiranaError![]const u8 {
    const ms: i96 = @max(timeout_ms, 0);
    const deadline: i96 = std.Io.Clock.now(.awake, proc.io).nanoseconds + ms * std.time.ns_per_ms;
    proc.mutex.lockUncancelable(proc.io);
    defer proc.mutex.unlock(proc.io);
    while (target.len() == 0 and !target.eof and !proc.closing.load(.acquire)) {
        if (std.Io.Clock.now(.awake, proc.io).nanoseconds >= deadline) {
            proc.last_status.store(1, .release);
            return rt.throwBuiltin("TimeoutError", "process read timed out");
        }
        proc.changed.waitTimeout(proc.io, &proc.mutex, .{ .deadline = .{ .clock = .awake, .raw = .{ .nanoseconds = deadline } } }) catch {
            proc.last_status.store(1, .release);
            return rt.throwBuiltin("TimeoutError", "process read timed out");
        };
    }
    const cur = target.slice();
    if (cur.len == 0) {
        proc.last_status.store(2, .release);
        return "";
    }
    const copy = copyToTls(cur);
    target.consume(cur.len);
    proc.last_status.store(0, .release);
    return copy;
}

pub fn procReadLine(handle_in: anytype, timeout_in: anytype) rt.KiranaError![]const u8 {
    const proc = retainProc(rt.RtVal.from(handle_in).asInt()) orelse return "";
    defer releaseProc(proc);
    return readLineFrom(proc, &proc.out_buf, rt.RtVal.from(timeout_in).asInt());
}

pub fn procReadAvailable(handle_in: anytype, timeout_in: anytype) rt.KiranaError![]const u8 {
    const proc = retainProc(rt.RtVal.from(handle_in).asInt()) orelse return "";
    defer releaseProc(proc);
    return readAvailFrom(proc, &proc.out_buf, rt.RtVal.from(timeout_in).asInt());
}

pub fn procReadErrLine(handle_in: anytype, timeout_in: anytype) rt.KiranaError![]const u8 {
    const proc = retainProc(rt.RtVal.from(handle_in).asInt()) orelse return "";
    defer releaseProc(proc);
    return readLineFrom(proc, &proc.err_buf, rt.RtVal.from(timeout_in).asInt());
}

pub fn procReadErrAvailable(handle_in: anytype, timeout_in: anytype) rt.KiranaError![]const u8 {
    const proc = retainProc(rt.RtVal.from(handle_in).asInt()) orelse return "";
    defer releaseProc(proc);
    return readAvailFrom(proc, &proc.err_buf, rt.RtVal.from(timeout_in).asInt());
}

pub fn procReadUntil(handle_in: anytype, marker_in: anytype, timeout_in: anytype) rt.KiranaError![]const u8 {
    const proc = retainProc(rt.RtVal.from(handle_in).asInt()) orelse return "";
    defer releaseProc(proc);
    const marker = rt.kiranaToStr(marker_in);
    const timeout_ms = rt.RtVal.from(timeout_in).asInt();
    if (marker.len == 0) return "";
    const ms: i96 = @max(timeout_ms, 0);
    const deadline: i96 = std.Io.Clock.now(.awake, proc.io).nanoseconds + ms * std.time.ns_per_ms;
    proc.mutex.lockUncancelable(proc.io);
    defer proc.mutex.unlock(proc.io);
    while (true) {
        const cur = proc.out_buf.slice();
        if (std.mem.indexOf(u8, cur, marker)) |pos| {
            const take = pos + marker.len;
            const copy = copyToTls(cur[0..take]);
            proc.out_buf.consume(take);
            proc.last_status.store(0, .release);
            return copy;
        }
        if (proc.out_buf.eof or proc.closing.load(.acquire)) {
            if (cur.len == 0) {
                proc.last_status.store(2, .release);
                return "";
            }
            const copy = copyToTls(cur);
            proc.out_buf.consume(cur.len);
            proc.last_status.store(2, .release);
            return copy;
        }
        if (std.Io.Clock.now(.awake, proc.io).nanoseconds >= deadline) {
            proc.last_status.store(1, .release);
            return rt.throwBuiltin("TimeoutError", "process read timed out");
        }
        proc.changed.waitTimeout(proc.io, &proc.mutex, .{ .deadline = .{ .clock = .awake, .raw = .{ .nanoseconds = deadline } } }) catch {
            proc.last_status.store(1, .release);
            return rt.throwBuiltin("TimeoutError", "process read timed out");
        };
    }
}

pub fn procKill(handle_in: anytype) i64 {
    const handle = rt.RtVal.from(handle_in).asInt();
    if (is_wasm or handle < 0) return -1;
    const io = ensureIo();
    table_mutex.lockUncancelable(io);
    const idx: usize = @intCast(handle);
    const maybe = if (idx < proc_table.items.len) proc_table.items[idx] else null;
    if (maybe != null) proc_table.items[idx] = null;
    table_mutex.unlock(io);
    if (maybe) |proc| {
        proc.terminateTree();
        releaseProc(proc);
    }
    return 0;
}

pub fn procJoin(handle_in: anytype) i64 {
    const handle = rt.RtVal.from(handle_in).asInt();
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
            releaseProc(proc);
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
    releaseProc(proc);
    return code;
}

pub fn procExec(argv_in: anytype, stdin_in: anytype, timeout_in: anytype) rt.KiranaError!*rt.RtDict {
    if (is_wasm) return rt.throwBuiltin("IoError", "process execution unsupported on WASM");
    const timeout_ms = rt.RtVal.from(timeout_in).asInt();
    if (timeout_ms <= 0) return rt.throwBuiltin("TypeError", "timeout_ms must be positive");
    const h = procStart(argv_in);
    if (h < 0) return rt.throwBuiltin("IoError", "failed to spawn process");
    const stdin_text = rt.kiranaToStr(stdin_in);
    if (stdin_text.len > 0) _ = procWrite(h, stdin_text, false);
    _ = procCloseStdin(h);
    const io = ensureIo();
    const deadline: i96 = std.Io.Clock.now(.awake, io).nanoseconds + @as(i96, timeout_ms) * std.time.ns_per_ms;
    var out_all: std.ArrayListUnmanaged(u8) = .empty;
    var err_all: std.ArrayListUnmanaged(u8) = .empty;
    while (true) {
        const now = std.Io.Clock.now(.awake, io).nanoseconds;
        if (now >= deadline) {
            out_all.deinit(rt.allocator());
            err_all.deinit(rt.allocator());
            _ = procKill(h);
            return rt.throwBuiltin("TimeoutError", "process timed out");
        }
        const rem_ms: i64 = @intCast(@max(@as(i96, 1), @divTrunc(deadline - now, std.time.ns_per_ms)));
        const step_ms: i64 = @min(rem_ms, 25);
        const chunk_out = procReadAvailable(h, step_ms) catch "";
        if (chunk_out.len > 0) out_all.appendSlice(rt.allocator(), chunk_out) catch {};
        const chunk_err = procReadErrAvailable(h, 0) catch "";
        if (chunk_err.len > 0) err_all.appendSlice(rt.allocator(), chunk_err) catch {};
        const proc = retainProc(h) orelse break;
        const done = blk: {
            proc.mutex.lockUncancelable(proc.io);
            defer proc.mutex.unlock(proc.io);
            break :blk proc.out_buf.eof and proc.err_buf.eof and proc.out_buf.len() == 0 and proc.err_buf.len() == 0;
        };
        releaseProc(proc);
        if (done) break;
    }
    const code = procJoin(h);
    const out_s: []u8 = out_all.toOwnedSlice(rt.allocator()) catch &.{};
    const err_s: []u8 = err_all.toOwnedSlice(rt.allocator()) catch &.{};
    if (out_s.len > 0) rt.trackBytes(out_s);
    if (err_s.len > 0) rt.trackBytes(err_s);
    const res = rt.RtDict.create(&.{}, &.{});
    res.update("exit_code", code);
    res.update("ok", code == 0);
    res.update("stdout", @as([]const u8, out_s));
    res.update("stderr", @as([]const u8, err_s));
    return res;
}

pub fn deinitAll() void {
    if (is_wasm) return;
    const io = ensureIo();
    table_mutex.lockUncancelable(io);
    for (proc_table.items) |*slot| {
        if (slot.*) |proc| {
            slot.* = null;
            proc.terminateTree();
            releaseProc(proc);
        }
    }
    proc_table.deinit(std.heap.smp_allocator);
    proc_table = .empty;
    table_mutex.unlock(io);
}
