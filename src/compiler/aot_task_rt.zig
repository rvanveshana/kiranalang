//! Embedded AOT Concurrency Runtime (`kirana_aot_task_rt.zig`):
//! `async`/`await` (`spawn`/`wait`), bounded channels, `try_receive`, `shared_int`, `shared_dict`.

const std = @import("std");
const builtin = @import("builtin");
const is_wasm = builtin.os.tag == .freestanding;
const rt = @import("kirana_aot_rt.zig");
const RtVal = rt.RtVal;
const RtList = rt.RtList;
const RtDict = rt.RtDict;
const RtBuf = rt.RtBuf;
const RtClosure = rt.RtClosure;
const KiranaError = rt.KiranaError;

threadlocal var current_cancel_flag: ?*std.atomic.Value(bool) = null;

pub fn cpuCount() i64 {
    if (is_wasm) return 1;
    return @intCast(std.Thread.getCpuCount() catch 1);
}

pub fn isCancelled() bool {
    if (current_cancel_flag) |flag| return flag.load(.acquire);
    return false;
}

fn cloneVal(v: RtVal) RtVal {
    return cloneValDepth(v, 0);
}

fn cloneValDepth(v: RtVal, depth: usize) RtVal {
    if (depth > 16) return v;
    return switch (v) {
        .list_v => |l| blk: {
            const copy = RtList.create(&.{});
            for (l.items.items) |item| copy.append(cloneValDepth(item, depth + 1));
            break :blk .{ .list_v = copy };
        },
        .dict_v => |d| blk: {
            d.ensureDynamic();
            const copy = RtDict.create(&.{}, &.{});
            var it = d.map.iterator();
            while (it.next()) |e| copy.update(cloneValDepth(e.key_ptr.*, depth + 1), cloneValDepth(e.value_ptr.*, depth + 1));
            break :blk .{ .dict_v = copy };
        },
        .buf_v => |b| blk: {
            const copy = RtBuf.alloc(switch (b.dtype) {
                .u8 => "u8",
                .i32 => "i32",
                .i64 => "i64",
                .f32 => "f32",
                .f64 => "f64",
            }, @as(i64, @intCast(b.len)));
            @memcpy(copy.data, b.data);
            break :blk .{ .buf_v = copy };
        },
        else => v,
    };
}

pub const RtFuture = struct {
    mutex: std.Io.Mutex = .init,
    cond: std.Io.Condition = .init,
    done_flag: std.atomic.Value(bool) = .init(false),
    cancelled: std.atomic.Value(bool) = .init(false),
    consumed: bool = false,
    result: RtVal = .none,
    failed: bool = false,
    err_name: []const u8 = "Exception",
    err_msg: []const u8 = "",
    closure: *const RtClosure = undefined,
    args: []RtVal = &.{},

    fn execute(self: *RtFuture) void {
        current_cancel_flag = &self.cancelled;
        defer current_cancel_flag = null;
        if (self.closure.invoke(self.args)) |val| {
            var keep_val = val;
            defer std.mem.doNotOptimizeAway(&keep_val);
            rt.gcEnterNative();
            defer rt.gcLeaveNative();
            self.mutex.lockUncancelable(rt.kirana_io);
            self.result = keep_val;
            self.done_flag.store(true, .release);
            self.cond.broadcast(rt.kirana_io);
            self.mutex.unlock(rt.kirana_io);
        } else |_| {
            rt.gcEnterNative();
            defer rt.gcLeaveNative();
            self.mutex.lockUncancelable(rt.kirana_io);
            self.failed = true;
            self.err_name = rt.active_exception.name;
            self.err_msg = rt.active_exception.message;
            self.done_flag.store(true, .release);
            self.cond.broadcast(rt.kirana_io);
            self.mutex.unlock(rt.kirana_io);
        }
    }
};

// --- Reusable Multi-Core Worker Thread Pool ---
var pool_mutex: std.Io.Mutex = .init;
var pool_cond: std.Io.Condition = .init;
var pool_queue: std.ArrayListUnmanaged(*RtFuture) = .empty;
var pool_head: usize = 0;
var pool_workers: usize = 0;
var pool_idle: usize = 0;
var pool_shutdown: bool = false;

fn poolMaxWorkers() usize {
    const cores: usize = @intCast(@max(1, cpuCount()));
    return @max(@as(usize, 16), @min(@as(usize, 64), cores * 4));
}

fn poolWorkerLoop() void {
    var _gc_anchor: usize = 0;
    std.mem.doNotOptimizeAway(&_gc_anchor);
    rt.gcRegisterThread(@intFromPtr(&_gc_anchor));
    defer rt.gcUnregisterThread();
    while (true) {
        var task: *RtFuture = undefined;
        {
            rt.gcEnterNative();
            defer rt.gcLeaveNative();
            pool_mutex.lockUncancelable(rt.kirana_io);
            pool_idle += 1;
            while (pool_head >= pool_queue.items.len and !pool_shutdown) {
                pool_cond.waitUncancelable(rt.kirana_io, &pool_mutex);
            }
            pool_idle -= 1;
            if (pool_head >= pool_queue.items.len and pool_shutdown) {
                pool_workers -= 1;
                pool_cond.broadcast(rt.kirana_io);
                pool_mutex.unlock(rt.kirana_io);
                return;
            }
            task = pool_queue.items[pool_head];
            pool_head += 1;
            if (pool_head == pool_queue.items.len) {
                pool_queue.clearRetainingCapacity();
                pool_head = 0;
            } else if (pool_head >= 64 and pool_head * 2 >= pool_queue.items.len) {
                const rem = pool_queue.items.len - pool_head;
                std.mem.copyForwards(*RtFuture, pool_queue.items[0..rem], pool_queue.items[pool_head..]);
                pool_queue.items.len = rem;
                pool_head = 0;
            }
            pool_mutex.unlock(rt.kirana_io);
        }
        task.execute();
    }
}

fn poolSubmit(fut: *RtFuture) KiranaError!void {
    var spawn_failed_empty = false;
    var oom = false;
    {
        rt.gcEnterNative();
        defer rt.gcLeaveNative();
        pool_mutex.lockUncancelable(rt.kirana_io);
        defer pool_mutex.unlock(rt.kirana_io);
        pool_queue.append(std.heap.smp_allocator, fut) catch {
            oom = true;
            return;
        };
        const pending = pool_queue.items.len - pool_head;
        if (pending > pool_idle and pool_workers < poolMaxWorkers()) {
            pool_workers += 1;
            if (std.Thread.spawn(.{}, poolWorkerLoop, .{})) |t| {
                t.detach();
            } else |_| {
                pool_workers -= 1;
                if (pool_workers == 0) spawn_failed_empty = true;
            }
        }
        pool_cond.signal(rt.kirana_io);
    }
    if (oom) return rt.throwBuiltin("MemoryError", "OOM");
    if (spawn_failed_empty) return rt.throwBuiltin("RuntimeError", "failed to spawn worker pool thread");
}

var all_futures_lock: std.atomic.Value(bool) = .init(false);
var all_futures: std.ArrayListUnmanaged(*RtFuture) = .empty;
var all_channels_lock: std.atomic.Value(bool) = .init(false);
var all_channels: std.ArrayListUnmanaged(*RtChannel) = .empty;
var all_shared_dicts_lock: std.atomic.Value(bool) = .init(false);
var all_shared_dicts: std.ArrayListUnmanaged(*RtSharedDict) = .empty;
var task_tracer_registered: std.atomic.Value(bool) = .init(false);

fn ensureTaskTracer() void {
    if (!task_tracer_registered.swap(true, .acq_rel)) {
        rt.gcRegisterExtraTracer(&traceTasks);
    }
}

fn traceTasks() void {
    while (all_futures_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    for (all_futures.items) |fut| {
        fut.mutex.lockUncancelable(rt.kirana_io);
        if (!fut.consumed) {
            rt.gcMarkHeader(&@constCast(fut.closure).gc);
            for (fut.args) |arg| rt.gcMarkVal(arg);
            rt.gcMarkVal(fut.result);
            rt.gcMarkBytes(fut.err_name);
            rt.gcMarkBytes(fut.err_msg);
        }
        fut.mutex.unlock(rt.kirana_io);
    }
    all_futures_lock.store(false, .release);

    while (all_channels_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    for (all_channels.items) |ch| {
        ch.mutex.lockUncancelable(rt.kirana_io);
        var i: usize = 0;
        while (i < ch.count) : (i += 1) {
            rt.gcMarkVal(ch.buf[(ch.head + i) % ch.buf.len]);
        }
        ch.mutex.unlock(rt.kirana_io);
    }
    all_channels_lock.store(false, .release);

    while (all_shared_dicts_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    for (all_shared_dicts.items) |sd| {
        sd.mutex.lockUncancelable(rt.kirana_io);
        rt.gcMarkHeader(&sd.dict.gc);
        sd.mutex.unlock(rt.kirana_io);
    }
    all_shared_dicts_lock.store(false, .release);
}

pub fn spawnClosure(closure: *const RtClosure, args: []const RtVal) KiranaError!*RtFuture {
    if (is_wasm) return rt.throwBuiltin("RuntimeError", "async tasks unsupported on WASM");
    ensureTaskTracer();
    const a = std.heap.smp_allocator;
    var fut: *RtFuture = undefined;
    {
        rt.gcPause();
        defer rt.gcResume();
        fut = a.create(RtFuture) catch return rt.throwBuiltin("MemoryError", "OOM");
        const cloned = a.alloc(RtVal, args.len) catch {
            a.destroy(fut);
            return rt.throwBuiltin("MemoryError", "OOM");
        };
        for (args, 0..) |arg, i| cloned[i] = cloneVal(arg);
        fut.* = .{ .closure = closure, .args = cloned };
        rt.is_multithreaded = true;
        while (all_futures_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
        all_futures.append(a, fut) catch {};
        all_futures_lock.store(false, .release);
    }
    try poolSubmit(fut);
    return fut;
}

fn asFuture(v: anytype) KiranaError!*RtFuture {
    const T = @TypeOf(v);
    if (T == *RtFuture) return v;
    const p = rt.RtVal.from(v).asPtr() orelse return rt.throwBuiltin("TypeError", "expected async future");
    return @ptrCast(@alignCast(p));
}

pub fn waitFuture(fut_in: anytype) KiranaError!RtVal {
    const fut = try asFuture(fut_in);
    var res: RtVal = .none;
    var failed = false;
    var ename: []const u8 = "Exception";
    var emsg: []const u8 = "";
    defer std.mem.doNotOptimizeAway(&res);
    defer std.mem.doNotOptimizeAway(&ename);
    defer std.mem.doNotOptimizeAway(&emsg);
    {
        rt.gcEnterNative();
        defer rt.gcLeaveNative();
        fut.mutex.lockUncancelable(rt.kirana_io);
        while (!fut.done_flag.load(.acquire)) {
            fut.cond.waitUncancelable(rt.kirana_io, &fut.mutex);
        }
        failed = fut.failed;
        res = fut.result;
        ename = fut.err_name;
        emsg = fut.err_msg;
        // Release GC roots held by completed future once caller takes ownership of `res`.
        fut.result = .none;
        fut.err_name = "";
        fut.err_msg = "";
        fut.consumed = true;
        const old_args = fut.args;
        fut.args = &.{};
        fut.mutex.unlock(rt.kirana_io);
        if (old_args.len > 0) std.heap.smp_allocator.free(old_args);
    }
    if (failed) return rt.throwBuiltin(ename, emsg);
    return res;
}

pub fn waitFor(fut_in: anytype, timeout_ms_in: anytype) KiranaError!RtVal {
    const fut = try asFuture(fut_in);
    const timeout_ms = rt.RtVal.from(timeout_ms_in).asInt();
    const start_ns = std.Io.Clock.now(.awake, rt.kirana_io).nanoseconds;
    const deadline_ns = start_ns + @as(i96, @max(0, timeout_ms)) * std.time.ns_per_ms;
    var timed_out = false;
    {
        rt.gcEnterNative();
        defer rt.gcLeaveNative();
        fut.mutex.lockUncancelable(rt.kirana_io);
        while (!fut.done_flag.load(.acquire)) {
            if (std.Io.Clock.now(.awake, rt.kirana_io).nanoseconds >= deadline_ns) {
                timed_out = true;
                break;
            }
            fut.cond.waitTimeout(rt.kirana_io, &fut.mutex, .{ .deadline = .{ .clock = .awake, .raw = .{ .nanoseconds = deadline_ns } } }) catch {
                timed_out = true;
                break;
            };
        }
        fut.mutex.unlock(rt.kirana_io);
    }
    if (timed_out) return rt.throwBuiltin("TimeoutError", "task wait timed out");
    return waitFuture(fut);
}

pub fn taskDone(fut_in: anytype) bool {
    const fut = asFuture(fut_in) catch return true;
    return fut.done_flag.load(.acquire);
}
pub fn taskCancel(fut_in: anytype) void {
    if (asFuture(fut_in)) |fut| fut.cancelled.store(true, .release) else |_| {}
}
pub fn taskRelease(fut_in: anytype) void {
    _ = fut_in;
}

// --- Bounded Thread-Safe Channel ---

pub const RtChannel = struct {
    mutex: std.Io.Mutex = .init,
    cond: std.Io.Condition = .init,
    buf: []RtVal,
    head: usize = 0,
    count: usize = 0,
    closed: bool = false,

    pub fn create(capacity_in: anytype) KiranaError!*RtChannel {
        ensureTaskTracer();
        const capacity = RtVal.from(capacity_in).asInt();
        const cap: usize = @intCast(@max(1, @min(capacity, 4096)));
        const a = std.heap.smp_allocator;
        const ch = a.create(RtChannel) catch return rt.throwBuiltin("MemoryError", "OOM");
        const buf = a.alloc(RtVal, cap) catch {
            a.destroy(ch);
            return rt.throwBuiltin("MemoryError", "OOM");
        };
        ch.* = .{ .buf = buf };
        while (all_channels_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
        all_channels.append(a, ch) catch {};
        all_channels_lock.store(false, .release);
        return ch;
    }

    pub fn send(self: *RtChannel, val: anytype) KiranaError!void {
        var cloned = cloneVal(RtVal.from(val));
        defer std.mem.doNotOptimizeAway(&cloned);
        var was_closed = false;
        {
            rt.gcEnterNative();
            defer rt.gcLeaveNative();
            self.mutex.lockUncancelable(rt.kirana_io);
            defer self.mutex.unlock(rt.kirana_io);
            while (!self.closed and self.count >= self.buf.len) self.cond.waitUncancelable(rt.kirana_io, &self.mutex);
            if (self.closed) {
                was_closed = true;
            } else {
                const tail = (self.head + self.count) % self.buf.len;
                self.buf[tail] = cloned;
                self.count += 1;
                self.cond.broadcast(rt.kirana_io);
            }
        }
        if (was_closed) return rt.throwBuiltin("ChannelClosedError", "send on closed channel");
    }

    pub fn receive(self: *RtChannel) KiranaError!RtVal {
        var out_val: RtVal = .none;
        defer std.mem.doNotOptimizeAway(&out_val);
        var empty_closed = false;
        {
            rt.gcEnterNative();
            defer rt.gcLeaveNative();
            self.mutex.lockUncancelable(rt.kirana_io);
            defer self.mutex.unlock(rt.kirana_io);
            while (!self.closed and self.count == 0) self.cond.waitUncancelable(rt.kirana_io, &self.mutex);
            if (self.count == 0) {
                empty_closed = true;
            } else {
                out_val = self.buf[self.head];
                self.head = (self.head + 1) % self.buf.len;
                self.count -= 1;
                self.cond.broadcast(rt.kirana_io);
            }
        }
        if (empty_closed) return rt.throwBuiltin("ChannelClosedError", "channel closed");
        return out_val;
    }

    pub fn tryReceive(self: *RtChannel) RtVal {
        var out_val: RtVal = .none;
        defer std.mem.doNotOptimizeAway(&out_val);
        {
            rt.gcEnterNative();
            defer rt.gcLeaveNative();
            self.mutex.lockUncancelable(rt.kirana_io);
            defer self.mutex.unlock(rt.kirana_io);
            if (self.count == 0) return .none;
            out_val = self.buf[self.head];
            self.head = (self.head + 1) % self.buf.len;
            self.count -= 1;
            self.cond.broadcast(rt.kirana_io);
        }
        return out_val;
    }

    pub fn sendFor(self: *RtChannel, val: anytype, timeout_ms_in: anytype) KiranaError!void {
        var cloned = cloneVal(RtVal.from(val));
        defer std.mem.doNotOptimizeAway(&cloned);
        const timeout_ms = rt.RtVal.from(timeout_ms_in).asInt();
        const start_ns = std.Io.Clock.now(.awake, rt.kirana_io).nanoseconds;
        const deadline_ns = start_ns + @as(i96, @max(0, timeout_ms)) * std.time.ns_per_ms;
        var status: u8 = 0; // 0 = ok, 1 = timeout, 2 = closed
        {
            rt.gcEnterNative();
            defer rt.gcLeaveNative();
            self.mutex.lockUncancelable(rt.kirana_io);
            defer self.mutex.unlock(rt.kirana_io);
            while (!self.closed and self.count >= self.buf.len) {
                if (std.Io.Clock.now(.awake, rt.kirana_io).nanoseconds >= deadline_ns) {
                    status = 1;
                    break;
                }
                self.cond.waitTimeout(rt.kirana_io, &self.mutex, .{ .deadline = .{ .clock = .awake, .raw = .{ .nanoseconds = deadline_ns } } }) catch {
                    status = 1;
                    break;
                };
            }
            if (status == 0) {
                if (self.closed) {
                    status = 2;
                } else {
                    const tail = (self.head + self.count) % self.buf.len;
                    self.buf[tail] = cloned;
                    self.count += 1;
                    self.cond.broadcast(rt.kirana_io);
                }
            }
        }
        if (status == 1) return rt.throwBuiltin("TimeoutError", "channel send timed out");
        if (status == 2) return rt.throwBuiltin("ChannelClosedError", "send on closed channel");
    }

    pub fn receiveFor(self: *RtChannel, timeout_ms_in: anytype) KiranaError!RtVal {
        var out_val: RtVal = .none;
        defer std.mem.doNotOptimizeAway(&out_val);
        const timeout_ms = rt.RtVal.from(timeout_ms_in).asInt();
        const start_ns = std.Io.Clock.now(.awake, rt.kirana_io).nanoseconds;
        const deadline_ns = start_ns + @as(i96, @max(0, timeout_ms)) * std.time.ns_per_ms;
        var status: u8 = 0; // 0 = ok, 1 = timeout, 2 = closed
        {
            rt.gcEnterNative();
            defer rt.gcLeaveNative();
            self.mutex.lockUncancelable(rt.kirana_io);
            defer self.mutex.unlock(rt.kirana_io);
            while (!self.closed and self.count == 0) {
                if (std.Io.Clock.now(.awake, rt.kirana_io).nanoseconds >= deadline_ns) {
                    status = 1;
                    break;
                }
                self.cond.waitTimeout(rt.kirana_io, &self.mutex, .{ .deadline = .{ .clock = .awake, .raw = .{ .nanoseconds = deadline_ns } } }) catch {
                    status = 1;
                    break;
                };
            }
            if (status == 0) {
                if (self.count == 0) {
                    status = 2;
                } else {
                    out_val = self.buf[self.head];
                    self.head = (self.head + 1) % self.buf.len;
                    self.count -= 1;
                    self.cond.broadcast(rt.kirana_io);
                }
            }
        }
        if (status == 1) return rt.throwBuiltin("TimeoutError", "channel receive timed out");
        if (status == 2) return rt.throwBuiltin("ChannelClosedError", "channel closed");
        return out_val;
    }

    pub fn close(self: *RtChannel) void {
        rt.gcEnterNative();
        defer rt.gcLeaveNative();
        self.mutex.lockUncancelable(rt.kirana_io);
        self.closed = true;
        self.cond.broadcast(rt.kirana_io);
        self.mutex.unlock(rt.kirana_io);
    }
};

fn asChannel(ch_in: anytype) *RtChannel {
    if (@TypeOf(ch_in) == *RtChannel) return ch_in;
    const v = RtVal.from(ch_in);
    return @ptrCast(@alignCast(v.ptr_v));
}

pub fn chanSend(ch_in: anytype, val: anytype) KiranaError!void {
    return asChannel(ch_in).send(val);
}

pub fn chanRecv(ch_in: anytype) KiranaError!RtVal {
    return asChannel(ch_in).receive();
}

pub fn chanSendFor(ch_in: anytype, val: anytype, timeout_ms_in: anytype) KiranaError!void {
    return asChannel(ch_in).sendFor(val, timeout_ms_in);
}

pub fn chanRecvFor(ch_in: anytype, timeout_ms_in: anytype) KiranaError!RtVal {
    return asChannel(ch_in).receiveFor(timeout_ms_in);
}

pub fn chanTryRecv(ch_in: anytype) RtVal {
    return asChannel(ch_in).tryReceive();
}

pub fn chanClose(ch_in: anytype) void {
    asChannel(ch_in).close();
}

// --- Thread-Safe Shared Memory Primitives ---

pub const RtSharedInt = struct {
    val: std.atomic.Value(i64),
    pub fn create(initial_in: anytype) *RtSharedInt {
        const s = std.heap.smp_allocator.create(RtSharedInt) catch @panic("OOM");
        s.* = .{ .val = .init(RtVal.from(initial_in).asInt()) };
        return s;
    }
    pub fn get(self: *RtSharedInt) i64 {
        return self.val.load(.acquire);
    }
    pub fn set(self: *RtSharedInt, v: i64) i64 {
        self.val.store(v, .release);
        return v;
    }
    pub fn add(self: *RtSharedInt, d: i64) i64 {
        return self.val.fetchAdd(d, .acq_rel) + d;
    }
    pub fn cas(self: *RtSharedInt, expected: i64, new_val: i64) bool {
        return self.val.cmpxchgStrong(expected, new_val, .acq_rel, .acquire) == null;
    }
};

fn asSharedInt(s_in: anytype) *RtSharedInt {
    if (@TypeOf(s_in) == *RtSharedInt) return s_in;
    const v = RtVal.from(s_in);
    return @ptrCast(@alignCast(v.ptr_v));
}

pub fn sharedGet(s_in: anytype) i64 {
    return asSharedInt(s_in).get();
}

pub fn sharedSet(s_in: anytype, v: anytype) i64 {
    return asSharedInt(s_in).set(RtVal.from(v).asInt());
}

pub fn sharedAdd(s_in: anytype, d: anytype) i64 {
    return asSharedInt(s_in).add(RtVal.from(d).asInt());
}

pub fn sharedCas(s_in: anytype, expected: anytype, new_val: anytype) bool {
    return asSharedInt(s_in).cas(RtVal.from(expected).asInt(), RtVal.from(new_val).asInt());
}

pub const RtSharedDict = struct {
    mutex: std.Io.Mutex = .init,
    dict: *RtDict,
    pub fn create() *RtSharedDict {
        ensureTaskTracer();
        const s = std.heap.smp_allocator.create(RtSharedDict) catch @panic("OOM");
        s.* = .{ .dict = RtDict.create(&.{}, &.{}) };
        while (all_shared_dicts_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
        all_shared_dicts.append(std.heap.smp_allocator, s) catch {};
        all_shared_dicts_lock.store(false, .release);
        return s;
    }
    pub fn put(self: *RtSharedDict, k: []const u8, v: anytype) void {
        var cloned = cloneVal(RtVal.from(v));
        var k_keep = k;
        defer std.mem.doNotOptimizeAway(&cloned);
        defer std.mem.doNotOptimizeAway(&k_keep);
        rt.gcEnterNative();
        defer rt.gcLeaveNative();
        self.mutex.lockUncancelable(rt.kirana_io);
        defer self.mutex.unlock(rt.kirana_io);
        self.dict.update(k_keep, cloned);
    }
    pub fn getKey(self: *RtSharedDict, k: []const u8) RtVal {
        var raw: RtVal = .none;
        defer std.mem.doNotOptimizeAway(&raw);
        {
            rt.gcEnterNative();
            defer rt.gcLeaveNative();
            self.mutex.lockUncancelable(rt.kirana_io);
            defer self.mutex.unlock(rt.kirana_io);
            raw = self.dict.get(k);
        }
        return cloneVal(raw);
    }
    pub fn has(self: *RtSharedDict, k: []const u8) bool {
        rt.gcEnterNative();
        defer rt.gcLeaveNative();
        self.mutex.lockUncancelable(rt.kirana_io);
        defer self.mutex.unlock(rt.kirana_io);
        return self.dict.contains(k);
    }
    pub fn del(self: *RtSharedDict, k: []const u8) bool {
        rt.gcEnterNative();
        defer rt.gcLeaveNative();
        self.mutex.lockUncancelable(rt.kirana_io);
        defer self.mutex.unlock(rt.kirana_io);
        self.dict.ensureDynamic();
        return self.dict.map.remove(RtVal.from(k));
    }
    pub fn len(self: *RtSharedDict) i64 {
        rt.gcEnterNative();
        defer rt.gcLeaveNative();
        self.mutex.lockUncancelable(rt.kirana_io);
        defer self.mutex.unlock(rt.kirana_io);
        return self.dict.length();
    }
};

fn asSharedDict(s_in: anytype) *RtSharedDict {
    if (@TypeOf(s_in) == *RtSharedDict) return s_in;
    const v = RtVal.from(s_in);
    return @ptrCast(@alignCast(v.ptr_v));
}

pub fn sharedDictPut(s_in: anytype, k_in: anytype, v_in: anytype) void {
    asSharedDict(s_in).put(rt.kiranaToStr(k_in), v_in);
}
pub fn sharedDictGet(s_in: anytype, k_in: anytype) RtVal {
    return asSharedDict(s_in).getKey(rt.kiranaToStr(k_in));
}
pub fn sharedDictHas(s_in: anytype, k_in: anytype) bool {
    return asSharedDict(s_in).has(rt.kiranaToStr(k_in));
}
pub fn sharedDictDel(s_in: anytype, k_in: anytype) bool {
    return asSharedDict(s_in).del(rt.kiranaToStr(k_in));
}
pub fn sharedDictLen(s_in: anytype) i64 {
    return asSharedDict(s_in).len();
}

pub fn deinitTasks() void {
    if (is_wasm) return;
    const a = std.heap.smp_allocator;
    while (all_futures_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    for (all_futures.items) |fut| {
        fut.cancelled.store(true, .release);
    }
    all_futures_lock.store(false, .release);

    {
        rt.gcEnterNative();
        defer rt.gcLeaveNative();
        pool_mutex.lockUncancelable(rt.kirana_io);
        pool_shutdown = true;
        pool_queue.clearRetainingCapacity();
        pool_head = 0;
        pool_cond.broadcast(rt.kirana_io);
        while (pool_workers > 0) {
            pool_cond.waitUncancelable(rt.kirana_io, &pool_mutex);
        }
        pool_queue.deinit(a);
        pool_queue = .empty;
        pool_mutex.unlock(rt.kirana_io);
    }

    while (all_futures_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    for (all_futures.items) |fut| {
        if (fut.args.len > 0) a.free(fut.args);
        a.destroy(fut);
    }
    all_futures.deinit(a);
    all_futures = .empty;
    all_futures_lock.store(false, .release);

    while (all_channels_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    for (all_channels.items) |ch| {
        a.free(ch.buf);
        a.destroy(ch);
    }
    all_channels.deinit(a);
    all_channels = .empty;
    all_channels_lock.store(false, .release);

    while (all_shared_dicts_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    for (all_shared_dicts.items) |sd| a.destroy(sd);
    all_shared_dicts.deinit(a);
    all_shared_dicts = .empty;
    all_shared_dicts_lock.store(false, .release);
}
