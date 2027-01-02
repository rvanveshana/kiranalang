//! Embedded AOT Adaptive Mark-and-Sweep Garbage Collector (`kirana_aot_gc_rt.zig`).
//! Reclaims unreachable `RtBuf`, `RtList`, `RtDict`, `RtObject`, `RtClosure`, `RtCell`,
//! and dynamically allocated strings with adaptive embedded-friendly thresholds
//! (`KIRANA_GC_MIN_KB`), exact heap tracing, cooperative multi-threaded safe-points,
//! and zero hard memory cap.

const std = @import("std");
const builtin = @import("builtin");
const rt = @import("kirana_aot_rt.zig");
const is_wasm = builtin.os.tag == .freestanding;

pub const GcKind = enum(u8) {
    list,
    dict,
    buf,
    cell,
    closure,
    object,
};

pub const GcHeader = struct {
    next: ?*GcHeader = null,
    obj_ptr: usize = 0,
    bytes: usize = 0,
    kind: GcKind = .object,
    marked: bool = false,
    on_heap: bool = false,
};

pub const ExtraRootTraceFn = *const fn () void;

const BytesMeta = struct {
    len: usize,
    marked: bool = false,
};

const ByteRange = struct {
    start: usize,
    end: usize,
};

const ThreadState = enum(u8) {
    running = 0,
    parked = 1,
    in_native = 2,
};

const ThreadGcState = struct {
    stack_base: usize,
    saved_sp: usize = 0,
    saved_regs: [12]usize = @splat(0),
    state: std.atomic.Value(u8) = .init(@backingInt(ThreadState.running)),
    active_exc: *rt.RtException,
    stack_objs: ?*GcHeader = null,
    next: ?*ThreadGcState = null,
};

const default_min_bytes: usize = if (is_wasm or @sizeOf(usize) < 8) 256 * 1024 else 2 * 1024 * 1024;
const default_max_step_bytes: usize = if (is_wasm or @sizeOf(usize) < 8) 4 * 1024 * 1024 else 16 * 1024 * 1024;

// Single-word combined safepoint flag: bit 0 = gc_requested, bit 1 = stop_world.
pub var gc_flag: std.atomic.Value(u8) = .init(0);
const flag_requested: u8 = 1;
const flag_stop_world: u8 = 2;

var gc_in_progress: std.atomic.Value(bool) = .init(false);
var heap_lock: std.atomic.Value(bool) = .init(false);
var threads_lock: std.atomic.Value(bool) = .init(false);

var gc_head: ?*GcHeader = null;
var gc_object_map: std.AutoHashMapUnmanaged(usize, *GcHeader) = .empty;
var tracked_bytes: std.AutoHashMapUnmanaged(usize, BytesMeta) = .empty;
var sorted_byte_ranges: std.ArrayListUnmanaged(ByteRange) = .empty;
var min_byte_ptr: usize = std.math.maxInt(usize);
var max_byte_end: usize = 0;

var mark_stack: std.ArrayListUnmanaged(*GcHeader) = .empty;
var global_vals: std.ArrayListUnmanaged(*rt.RtVal) = .empty;
var global_closures: std.ArrayListUnmanaged(**rt.RtClosure) = .empty;
var extra_tracers: [8]?ExtraRootTraceFn = @splat(null);

var all_threads: ?*ThreadGcState = null;
threadlocal var tls_thread: ?*ThreadGcState = null;
threadlocal var tls_no_gc_depth: u32 = 0;

var gc_min_bytes: usize = default_min_bytes;
var gc_max_step_bytes: usize = default_max_step_bytes;
var live_bytes: std.atomic.Value(usize) = .init(0);
var peak_live_bytes: usize = 0;
var next_gc_bytes: std.atomic.Value(usize) = .init(default_min_bytes);
var live_allocs: std.atomic.Value(usize) = .init(0);
var collections_count: usize = 0;
var stats_enabled: bool = false;

inline fn lockSpin(l: *std.atomic.Value(bool)) void {
    if (!is_wasm) {
        while (l.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    }
}

inline fn unlockSpin(l: *std.atomic.Value(bool)) void {
    if (!is_wasm) l.store(false, .release);
}

inline fn lockHeap() void {
    if (!is_wasm and rt.is_multithreaded) lockSpin(&heap_lock);
}

inline fn unlockHeap() void {
    if (!is_wasm and rt.is_multithreaded) unlockSpin(&heap_lock);
}

pub fn gcInitMain(stack_base: usize, environ: anytype) void {
    if (comptime is_wasm) return;
    if (environ.getAlloc(std.heap.smp_allocator, "KIRANA_GC_MIN_KB")) |val| {
        defer std.heap.smp_allocator.free(val);
        if (std.fmt.parseInt(usize, std.mem.trim(u8, val, " \t\r\n"), 10)) |kb| {
            gc_min_bytes = @max(@as(usize, 64 * 1024), kb * 1024);
            gc_max_step_bytes = @max(gc_min_bytes * 4, @min(default_max_step_bytes, gc_min_bytes * 8));
            next_gc_bytes.store(gc_min_bytes, .release);
        } else |_| {}
    } else |_| {}
    if (environ.getAlloc(std.heap.smp_allocator, "KIRANA_GC_STATS")) |val| {
        defer std.heap.smp_allocator.free(val);
        if (val.len > 0 and !std.mem.eql(u8, val, "0")) stats_enabled = true;
    } else |_| {}
    gcRegisterThread(stack_base);
}

pub fn gcRegisterThread(stack_base: usize) void {
    if (comptime is_wasm) return;
    if (tls_thread != null) return;
    const ts = std.heap.smp_allocator.create(ThreadGcState) catch @panic("OOM");
    ts.* = .{
        .stack_base = stack_base,
        .active_exc = &rt.active_exception,
    };
    lockSpin(&threads_lock);
    ts.next = all_threads;
    all_threads = ts;
    unlockSpin(&threads_lock);
    tls_thread = ts;
}

pub fn gcUnregisterThread() void {
    if (comptime is_wasm) return;
    const ts = tls_thread orelse return;
    while (true) {
        lockSpin(&threads_lock);
        if ((gc_flag.load(.seq_cst) & flag_stop_world) == 0) {
            var prev: ?*ThreadGcState = null;
            var cur = all_threads;
            while (cur) |node| {
                if (node == ts) {
                    if (prev) |p| p.next = node.next else all_threads = node.next;
                    break;
                }
                prev = node;
                cur = node.next;
            }
            unlockSpin(&threads_lock);
            break;
        }
        unlockSpin(&threads_lock);
        parkSelf(ts);
    }
    tls_thread = null;
    std.heap.smp_allocator.destroy(ts);
}

pub fn gcRegisterGlobalVal(slot: *rt.RtVal) void {
    if (comptime is_wasm) return;
    lockHeap();
    defer unlockHeap();
    global_vals.append(std.heap.smp_allocator, slot) catch {};
}

pub fn gcRegisterGlobalClosure(slot: **rt.RtClosure) void {
    if (comptime is_wasm) return;
    lockHeap();
    defer unlockHeap();
    global_closures.append(std.heap.smp_allocator, slot) catch {};
}

pub fn gcRegisterExtraTracer(tracer: ExtraRootTraceFn) void {
    if (comptime is_wasm) return;
    lockHeap();
    defer unlockHeap();
    for (&extra_tracers) |*slot| {
        if (slot.* == tracer) return;
        if (slot.* == null) {
            slot.* = tracer;
            return;
        }
    }
}

pub inline fn gcPause() void {
    tls_no_gc_depth += 1;
}

pub inline fn gcResume() void {
    if (tls_no_gc_depth > 0) tls_no_gc_depth -= 1;
}

pub inline fn gcPinStackObject(hdr: *GcHeader, obj_ptr: usize) void {
    if (comptime is_wasm) return;
    hdr.kind = .object;
    hdr.obj_ptr = obj_ptr;
    hdr.on_heap = false;
    if (tls_thread) |ts| {
        hdr.next = ts.stack_objs;
        ts.stack_objs = hdr;
    }
}

pub inline fn gcUnpinStackObject(hdr: *GcHeader) void {
    if (comptime is_wasm) return;
    if (tls_thread) |ts| {
        var prev: ?*GcHeader = null;
        var cur = ts.stack_objs;
        while (cur) |node| {
            if (node == hdr) {
                if (prev) |p| p.next = node.next else ts.stack_objs = node.next;
                node.next = null;
                return;
            }
            prev = node;
            cur = node.next;
        }
    }
}

inline fn captureRegs(out: *[12]usize) void {
    out.* = @splat(0);
    if (comptime builtin.cpu.arch == .x86_64) {
        inline for (.{ "rbx", "rbp", "r12", "r13", "r14", "r15" }, 0..) |reg, i| {
            out[i] = asm volatile ("mov %%" ++ reg ++ ", %[v]"
                : [v] "=r" (-> usize),
            );
        }
        if (comptime builtin.os.tag == .windows) {
            inline for (.{ "rsi", "rdi" }, 6..) |reg, i| {
                out[i] = asm volatile ("mov %%" ++ reg ++ ", %[v]"
                    : [v] "=r" (-> usize),
                );
            }
        }
    } else if (comptime builtin.cpu.arch == .aarch64) {
        inline for (.{ "x19", "x20", "x21", "x22", "x23", "x24", "x25", "x26", "x27", "x28", "x29" }, 0..) |reg, i| {
            out[i] = asm volatile ("mov %[v], " ++ reg
                : [v] "=r" (-> usize),
            );
        }
    }
}

pub inline fn gcEnterNative() void {
    if (comptime is_wasm) return;
    if (!rt.is_multithreaded) return;
    gcEnterNativeSlow();
}

noinline fn gcEnterNativeSlow() void {
    const ts = tls_thread orelse return;
    captureRegs(&ts.saved_regs);
    const fp = @frameAddress();
    if (fp != 0) {
        ts.saved_regs[11] = @as(*const usize, @ptrFromInt(fp)).*;
        ts.saved_sp = fp + 2 * @sizeOf(usize);
    } else {
        var anchor: usize = 0;
        ts.saved_sp = @intFromPtr(&anchor);
    }
    ts.state.store(@backingInt(ThreadState.in_native), .seq_cst);
}

pub inline fn gcLeaveNative() void {
    if (comptime is_wasm) return;
    if (!rt.is_multithreaded) return;
    gcLeaveNativeSlow();
}

noinline fn gcLeaveNativeSlow() void {
    const ts = tls_thread orelse return;
    while (true) {
        if ((gc_flag.load(.seq_cst) & flag_stop_world) == 0) {
            ts.state.store(@backingInt(ThreadState.running), .seq_cst);
            if ((gc_flag.load(.seq_cst) & flag_stop_world) == 0) return;
            ts.state.store(@backingInt(ThreadState.parked), .seq_cst);
        } else {
            ts.state.store(@backingInt(ThreadState.parked), .seq_cst);
        }
        std.atomic.spinLoopHint();
    }
}

pub inline fn gcSafepoint() void {
    if (comptime is_wasm) return;
    if (gc_flag.load(.monotonic) != 0) gcSafepointSlow();
}

noinline fn gcSafepointSlow() void {
    const ts = tls_thread orelse return;
    if (tls_no_gc_depth > 0) {
        // Still yield to stop-the-world if another thread requested it.
        if ((gc_flag.load(.acquire) & flag_stop_world) != 0) parkSelf(ts);
        return;
    }
    const f = gc_flag.load(.acquire);
    if ((f & flag_stop_world) != 0) {
        parkSelf(ts);
        return;
    }
    if ((f & flag_requested) != 0) {
        gcCollectInternal(ts);
    }
}

noinline fn parkSelf(ts: *ThreadGcState) void {
    var regs: [12]usize = undefined;
    captureRegs(&regs);
    ts.saved_regs = regs;
    ts.saved_sp = @intFromPtr(&regs);
    ts.state.store(@backingInt(ThreadState.parked), .release);
    while ((gc_flag.load(.acquire) & flag_stop_world) != 0) {
        std.atomic.spinLoopHint();
    }
    ts.state.store(@backingInt(ThreadState.running), .release);
}

pub fn gcMaybeCollect(incoming_bytes: usize) void {
    if (comptime is_wasm) return;
    if (tls_no_gc_depth > 0) return;
    const ts = tls_thread orelse return;
    if ((gc_flag.load(.monotonic) & flag_stop_world) != 0) {
        parkSelf(ts);
        return;
    }
    const cur = live_bytes.load(.monotonic);
    const limit = next_gc_bytes.load(.monotonic);
    if (cur > 0 and cur + incoming_bytes >= limit) {
        gcCollectInternal(ts);
    }
}

pub fn gcCollectNow() void {
    if (comptime is_wasm) return;
    if (tls_no_gc_depth > 0) return;
    const ts = tls_thread orelse return;
    gcCollectInternal(ts);
}

pub fn addAllocBytes(delta: usize) void {
    if (comptime is_wasm) return;
    if (delta == 0) return;
    const next_total = live_bytes.fetchAdd(delta, .monotonic) + delta;
    if (next_total >= next_gc_bytes.load(.monotonic)) {
        _ = gc_flag.fetchOr(flag_requested, .release);
    }
}

pub fn gcRegisterObj(obj_ptr: usize, hdr: *GcHeader, kind: GcKind, bytes: usize) void {
    hdr.* = .{ .obj_ptr = obj_ptr, .bytes = bytes, .kind = kind, .on_heap = true };
    if (comptime is_wasm) return;
    lockHeap();
    hdr.next = gc_head;
    gc_head = hdr;
    gc_object_map.put(std.heap.smp_allocator, obj_ptr, hdr) catch {};
    unlockHeap();
    _ = live_allocs.fetchAdd(1, .monotonic);
    _ = live_bytes.fetchAdd(bytes, .monotonic);
}

pub fn allocInit(comptime T: type, kind: GcKind, init_val: T, extra_bytes: usize) *T {
    const total = @sizeOf(T) + extra_bytes;
    gcMaybeCollect(total);
    const p = rt.allocator().create(T) catch @panic("OOM");
    p.* = init_val;
    gcRegisterObj(@intFromPtr(p), &p.gc, kind, total);
    return p;
}

pub fn gcNoteBufFreed(hdr: *GcHeader, freed_len: usize) void {
    if (comptime is_wasm) return;
    if (freed_len == 0) return;
    if (hdr.bytes >= freed_len) hdr.bytes -= freed_len;
    var cur = live_bytes.load(.monotonic);
    while (cur > 0) {
        const next_v = if (cur >= freed_len) cur - freed_len else 0;
        if (live_bytes.cmpxchgWeak(cur, next_v, .monotonic, .monotonic)) |actual| {
            cur = actual;
        } else break;
    }
}

pub fn trackBytes(slice: []u8) void {
    if (comptime is_wasm) return;
    if (slice.len == 0) return;
    const addr = @intFromPtr(slice.ptr);
    lockHeap();
    tracked_bytes.put(std.heap.smp_allocator, addr, .{ .len = slice.len, .marked = false }) catch {};
    unlockHeap();
    _ = live_allocs.fetchAdd(1, .monotonic);
    const after = live_bytes.fetchAdd(slice.len, .monotonic) + slice.len;
    if (after >= next_gc_bytes.load(.monotonic)) {
        _ = gc_flag.fetchOr(flag_requested, .release);
    }
}

pub fn dupeTracked(s: []const u8) []const u8 {
    if (s.len == 0) return "";
    const out = rt.allocator().dupe(u8, s) catch @panic("OOM");
    trackBytes(out);
    return out;
}

pub fn heapLiveCount() i64 {
    return @intCast(live_allocs.load(.acquire));
}

pub fn gcLiveBytes() i64 {
    return @intCast(live_bytes.load(.acquire));
}

pub fn gcCollections() i64 {
    return @intCast(collections_count);
}

// --- Marking Primitives ---

pub fn gcMarkHeader(hdr: *GcHeader) void {
    if (hdr.marked) return;
    hdr.marked = true;
    mark_stack.append(std.heap.smp_allocator, hdr) catch {};
}

pub fn gcMarkCell(cell: *rt.RtCell) void {
    gcMarkHeader(&cell.gc);
}

pub fn gcMarkBytes(s: []const u8) void {
    if (s.len == 0) return;
    markBytesPtr(@intFromPtr(s.ptr));
}

fn markBytesPtr(addr: usize) void {
    if (tracked_bytes.getPtr(addr)) |meta| {
        meta.marked = true;
        return;
    }
    if (addr < min_byte_ptr or addr >= max_byte_end) return;
    const ranges = sorted_byte_ranges.items;
    var lo: usize = 0;
    var hi: usize = ranges.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (ranges[mid].start <= addr) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    if (lo > 0) {
        const cand = ranges[lo - 1];
        if (addr >= cand.start and addr < cand.end) {
            if (tracked_bytes.getPtr(cand.start)) |meta| meta.marked = true;
        }
    }
}

pub fn gcMarkVal(v: rt.RtVal) void {
    switch (v) {
        .str_v => |s| gcMarkBytes(s),
        .list_v => |l| gcMarkHeader(&l.gc),
        .dict_v => |d| gcMarkHeader(&d.gc),
        .buf_v => |b| gcMarkHeader(&b.gc),
        .closure_v => |c| gcMarkHeader(&c.gc),
        .object_v => |o| gcMarkHeader(&o.gc),
        else => {},
    }
}

fn markWord(w: usize) void {
    if (w < 4096) return;
    if (gc_object_map.get(w)) |hdr| {
        gcMarkHeader(hdr);
        return;
    }
    markBytesPtr(w);
}

fn scanWordRange(lo_raw: usize, hi_raw: usize) void {
    if (lo_raw == 0 or hi_raw == 0) return;
    const step = @sizeOf(usize);
    const lo = std.mem.alignForward(usize, @min(lo_raw, hi_raw), step);
    const hi = std.mem.alignBackward(usize, @max(lo_raw, hi_raw), step);
    if (lo >= hi) return;
    var p = lo;
    while (p < hi) : (p += step) {
        const w = @as(*const usize, @ptrFromInt(p)).*;
        markWord(w);
    }
}

fn prepareByteRanges() void {
    sorted_byte_ranges.clearRetainingCapacity();
    min_byte_ptr = std.math.maxInt(usize);
    max_byte_end = 0;
    if (tracked_bytes.count() == 0) return;
    sorted_byte_ranges.ensureTotalCapacity(std.heap.smp_allocator, tracked_bytes.count()) catch return;
    var it = tracked_bytes.iterator();
    while (it.next()) |e| {
        const start = e.key_ptr.*;
        const end = start + e.value_ptr.len;
        if (start < min_byte_ptr) min_byte_ptr = start;
        if (end > max_byte_end) max_byte_end = end;
        sorted_byte_ranges.appendAssumeCapacity(.{ .start = start, .end = end });
    }
    std.mem.sort(ByteRange, sorted_byte_ranges.items, {}, struct {
        fn lessThan(_: void, a: ByteRange, b: ByteRange) bool {
            return a.start < b.start;
        }
    }.lessThan);
}

fn traceObject(hdr: *GcHeader) void {
    switch (hdr.kind) {
        .buf => {},
        .cell => {
            const c: *rt.RtCell = @ptrFromInt(hdr.obj_ptr);
            gcMarkVal(c.value);
        },
        .closure => {
            const cl: *rt.RtClosure = @ptrFromInt(hdr.obj_ptr);
            if (cl.env) |env| {
                if (cl.env_trace) |trace_fn| trace_fn(env, &gcMarkCell);
            }
        },
        .list => {
            const l: *rt.RtList = @ptrFromInt(hdr.obj_ptr);
            for (l.items.items) |it| gcMarkVal(it);
        },
        .dict => {
            const d: *rt.RtDict = @ptrFromInt(hdr.obj_ptr);
            if (!d.int_only) {
                var it = d.map.iterator();
                while (it.next()) |e| {
                    gcMarkVal(e.key_ptr.*);
                    gcMarkVal(e.value_ptr.*);
                }
            }
        },
        .object => {
            const o: *rt.RtObject = @ptrFromInt(hdr.obj_ptr);
            gcMarkBytes(o.class_name);
            for (o.inline_keys[0..o.inline_len], o.inline_vals[0..o.inline_len]) |k, v| {
                gcMarkBytes(k);
                gcMarkVal(v);
            }
            if (o.fields.size > 0) {
                var it = o.fields.iterator();
                while (it.next()) |e| {
                    gcMarkBytes(e.key_ptr.*);
                    gcMarkVal(e.value_ptr.*);
                }
            }
        },
    }
}

fn drainMarkStack() void {
    while (mark_stack.items.len > 0) {
        const hdr = mark_stack.pop().?;
        traceObject(hdr);
    }
}

fn exactObjectBytes(hdr: *const GcHeader) usize {
    return switch (hdr.kind) {
        .buf => @sizeOf(rt.RtBuf) + @as(*const rt.RtBuf, @ptrFromInt(hdr.obj_ptr)).data.len,
        .list => @sizeOf(rt.RtList) + @as(*const rt.RtList, @ptrFromInt(hdr.obj_ptr)).items.capacity * @sizeOf(rt.RtVal),
        .dict => blk: {
            const d: *const rt.RtDict = @ptrFromInt(hdr.obj_ptr);
            const entries: usize = if (d.int_only) d.int_map.capacity() * 16 else d.map.capacity() * (@sizeOf(rt.RtVal) * 2);
            break :blk @sizeOf(rt.RtDict) + entries;
        },
        .object => @sizeOf(rt.RtObject) + @as(*const rt.RtObject, @ptrFromInt(hdr.obj_ptr)).fields.capacity() * (@sizeOf([]const u8) + @sizeOf(rt.RtVal)),
        .closure => @sizeOf(rt.RtClosure),
        .cell => @sizeOf(rt.RtCell),
    };
}

fn destroyObject(hdr: *GcHeader) void {
    const a = std.heap.smp_allocator;
    switch (hdr.kind) {
        .buf => {
            const b: *rt.RtBuf = @ptrFromInt(hdr.obj_ptr);
            if (b.data.len > 0) a.free(b.data);
            a.destroy(b);
        },
        .list => {
            const l: *rt.RtList = @ptrFromInt(hdr.obj_ptr);
            l.items.deinit(a);
            a.destroy(l);
        },
        .dict => {
            const d: *rt.RtDict = @ptrFromInt(hdr.obj_ptr);
            d.int_map.deinit(a);
            d.map.deinit(a);
            a.destroy(d);
        },
        .object => {
            const o: *rt.RtObject = @ptrFromInt(hdr.obj_ptr);
            if (o.fields.size > 0) o.fields.deinit(a);
            a.destroy(o);
        },
        .closure => {
            const cl: *rt.RtClosure = @ptrFromInt(hdr.obj_ptr);
            if (cl.env_free) |free_fn| if (cl.env) |env| free_fn(env);
            a.destroy(cl);
        },
        .cell => {
            const c: *rt.RtCell = @ptrFromInt(hdr.obj_ptr);
            a.destroy(c);
        },
    }
}

noinline fn gcCollectInternal(self_ts: *ThreadGcState) void {
    var regs: [12]usize = undefined;
    captureRegs(&regs);
    self_ts.saved_regs = regs;
    self_ts.saved_sp = @intFromPtr(&regs);

    if (gc_in_progress.cmpxchgStrong(false, true, .acq_rel, .acquire) != null) {
        // Another thread is already running GC; park if stop-the-world is active.
        if ((gc_flag.load(.acquire) & flag_stop_world) != 0) parkSelf(self_ts);
        return;
    }

    const mt = rt.is_multithreaded;
    if (mt) {
        _ = gc_flag.fetchOr(flag_stop_world, .seq_cst);
        // Wait until all other threads are parked or in_native.
        while (true) {
            var all_stopped = true;
            lockSpin(&threads_lock);
            var cur = all_threads;
            while (cur) |t| : (cur = t.next) {
                if (t == self_ts) continue;
                if (t.state.load(.seq_cst) == @backingInt(ThreadState.running)) {
                    all_stopped = false;
                    break;
                }
            }
            unlockSpin(&threads_lock);
            if (all_stopped) break;
            std.Thread.yield() catch std.atomic.spinLoopHint();
        }
    }

    lockHeap();
    prepareByteRanges();

    // 1. Mark roots: module globals, decorated functions, task runtime roots.
    for (global_vals.items) |slot| gcMarkVal(slot.*);
    for (global_closures.items) |slot| gcMarkHeader(&slot.*.gc);
    for (extra_tracers) |opt_t| if (opt_t) |t| t();

    // 2. Mark all registered threads: exceptions, stack objects, registers, stacks.
    lockSpin(&threads_lock);
    var cur_t = all_threads;
    while (cur_t) |t| : (cur_t = t.next) {
        gcMarkBytes(t.active_exc.name);
        gcMarkBytes(t.active_exc.message);
        gcMarkVal(t.active_exc.payload);
        var stk = t.stack_objs;
        while (stk) |sh| : (stk = sh.next) traceObject(sh);
        for (t.saved_regs) |w| markWord(w);
        scanWordRange(t.saved_sp, t.stack_base);
    }
    unlockSpin(&threads_lock);

    drainMarkStack();

    // 3. Sweep GC objects.
    var surviving_bytes: usize = 0;
    var surviving_count: usize = 0;
    var prev: ?*GcHeader = null;
    var node = gc_head;
    while (node) |hdr| {
        const next_hdr = hdr.next;
        if (hdr.marked) {
            hdr.marked = false;
            const exact = exactObjectBytes(hdr);
            hdr.bytes = exact;
            surviving_bytes += exact;
            surviving_count += 1;
            prev = hdr;
        } else {
            if (prev) |p| p.next = next_hdr else gc_head = next_hdr;
            _ = gc_object_map.remove(hdr.obj_ptr);
            destroyObject(hdr);
        }
        node = next_hdr;
    }

    // 4. Sweep dynamically tracked byte slices.
    var dead_bytes: std.ArrayListUnmanaged(usize) = .empty;
    defer dead_bytes.deinit(std.heap.smp_allocator);
    var bit = tracked_bytes.iterator();
    while (bit.next()) |e| {
        if (e.value_ptr.marked) {
            e.value_ptr.marked = false;
            surviving_bytes += e.value_ptr.len;
            surviving_count += 1;
        } else {
            std.heap.smp_allocator.free(@as([*]u8, @ptrFromInt(e.key_ptr.*))[0..e.value_ptr.len]);
            dead_bytes.append(std.heap.smp_allocator, e.key_ptr.*) catch {};
        }
    }
    for (dead_bytes.items) |addr| _ = tracked_bytes.remove(addr);

    if (surviving_bytes > peak_live_bytes) peak_live_bytes = surviving_bytes;
    live_bytes.store(surviving_bytes, .release);
    live_allocs.store(surviving_count, .release);
    const step = @min(surviving_bytes, gc_max_step_bytes);
    next_gc_bytes.store(@max(gc_min_bytes, surviving_bytes + step), .release);
    collections_count += 1;

    unlockHeap();

    gc_flag.store(0, .release);
    gc_in_progress.store(false, .release);
}

pub fn deinitRuntime() void {
    if (comptime is_wasm) return;
    if (stats_enabled) {
        std.debug.print("[kirana-gc] collections={d} live_bytes={d} peak_live_bytes={d} live_objs={d}\n", .{
            collections_count,
            live_bytes.load(.acquire),
            peak_live_bytes,
            live_allocs.load(.acquire),
        });
    }
    lockHeap();
    var node = gc_head;
    while (node) |hdr| {
        const next_hdr = hdr.next;
        destroyObject(hdr);
        node = next_hdr;
    }
    gc_head = null;
    gc_object_map.deinit(std.heap.smp_allocator);
    gc_object_map = .empty;
    var bit = tracked_bytes.iterator();
    while (bit.next()) |e| {
        std.heap.smp_allocator.free(@as([*]u8, @ptrFromInt(e.key_ptr.*))[0..e.value_ptr.len]);
    }
    tracked_bytes.deinit(std.heap.smp_allocator);
    tracked_bytes = .empty;
    sorted_byte_ranges.deinit(std.heap.smp_allocator);
    sorted_byte_ranges = .empty;
    mark_stack.deinit(std.heap.smp_allocator);
    mark_stack = .empty;
    global_vals.deinit(std.heap.smp_allocator);
    global_vals = .empty;
    global_closures.deinit(std.heap.smp_allocator);
    global_closures = .empty;
    extra_tracers = @splat(null);
    live_bytes.store(0, .release);
    live_allocs.store(0, .release);
    unlockHeap();
    gcUnregisterThread();
}
