const std = @import("std");
const builtin = @import("builtin");
const is_freestanding = builtin.os.tag == .freestanding;
const bytecode = @import("kirana_bytecode");
const debug = @import("kirana_debug");
const gc = @import("kirana_gc");
const collections = @import("kirana_vm_collections");
const trace_runtime = @import("trace.zig");
const errors = @import("errors.zig");
const frames = @import("frames.zig");
const state_helpers = @import("state_helpers.zig");
const call_runtime = @import("call_runtime.zig");
const heap = @import("heap.zig");
const Value = @import("kirana_vm_value").Value;
const value_runtime = @import("value_runtime.zig");
const execution = @import("execution.zig");
const ffi_runtime = @import("ffi_runtime.zig");
const async_state = @import("kirana_async_state");
const scheduler = if (is_freestanding) struct {
    pub const Scheduler = struct {};
} else @import("kirana_scheduler");
pub const RuntimeValue = Value;
pub const collection_primitives = collections;
pub const http = if (is_freestanding) struct {} else @import("http_runtime.zig");

pub const RuntimeError = errors.RuntimeError;
pub const RuntimeType = errors.TypeId;
pub const ResumableResult = execution.ResumableResult;
const Frame = frames.Frame;

const tasks = if (is_freestanding) struct {
    pub const Future = struct { cached: ?Value = null };
    pub const Entry = struct { future: ?*Future = null, generation: u32 = 0 };
    pub fn spawn(_: anytype, _: anytype, _: usize, _: []const Value) RuntimeError!Value {
        return error.InvalidInstruction;
    }
    pub fn wait(_: anytype, _: Value) RuntimeError!Value {
        return error.InvalidInstruction;
    }
    pub fn cancel(_: anytype, _: Value) RuntimeError!void {
        return error.InvalidInstruction;
    }
    pub fn release(_: anytype, _: Value) RuntimeError!void {
        return error.InvalidInstruction;
    }
    pub fn closeScope(_: anytype) void {}
} else @import("tasks.zig");
const TaskFuture = tasks.Future;
const SharedChannel = if (is_freestanding) struct {
    pub fn release(_: *@This()) void {}
} else @import("shared_channel.zig").Shared;
const TaskProgram = if (is_freestanding) struct { chunk: bytecode.Chunk } else @import("task_program.zig").Program;
const HostBackend = if (is_freestanding) struct {} else std.Io.Threaded;

pub const TraceFrame = trace_runtime.Frame;
test {
    _ = @import("task_tests.zig");
    _ = @import("task_runtime_tests.zig");
    _ = @import("host_runtime_tests.zig");
    _ = @import("vm_tests.zig");
    _ = @import("allocation_tests.zig");
}
pub const ExceptionHandler = struct {
    ip: usize,
    stack_top: usize,
    frame_top: usize,
    trace_count: usize,
};
pub const Vm = struct {
    allocator: std.mem.Allocator,
    metrics: @import("metrics.zig").Metrics = .{},
    stack: []Value,
    stack_top: usize = 0,
    frames: []Frame,
    frame_top: usize = 0,
    pub_printed: bool = false,
    output_buffer: ?*std.ArrayListUnmanaged(u8) = null,
    output_hook: ?*const fn ([]const u8) void = null,
    sleep_hook: ?*const fn (u64) void = null,
    mono_ms_hook: ?*const fn () i64 = null,
    wall_ms_hook: ?*const fn () i64 = null,
    arrays: []*heap.ManagedArray = &.{},
    array_count: usize = 0,
    free_arrays: std.ArrayListUnmanaged(usize) = .empty,
    dicts: []*heap.ManagedDict = &.{},
    dict_count: usize = 0,
    free_dicts: std.ArrayListUnmanaged(usize) = .empty,
    strings: std.ArrayListUnmanaged(*heap.ManagedString) = .empty,
    free_strings: std.ArrayListUnmanaged(usize) = .empty,
    string_map: std.StringHashMapUnmanaged(usize) = .empty,
    gc_roots: std.ArrayListUnmanaged(*anyopaque) = .empty,
    closures: []*heap.ManagedClosure = &.{},
    closure_count: usize = 0,
    free_closures: std.ArrayListUnmanaged(usize) = .empty,
    cells: []*heap.ManagedCell = &.{},
    cell_count: usize = 0,
    free_cells: std.ArrayListUnmanaged(usize) = .empty,
    instances: []*heap.ManagedInstance = &.{},
    instance_count: usize = 0,
    free_instances: std.ArrayListUnmanaged(usize) = .empty,
    exceptions: []*heap.ManagedException = &.{},
    exception_count: usize = 0,
    free_exceptions: std.ArrayListUnmanaged(usize) = .empty,
    buffers: []*heap.ManagedBuffer = &.{},
    buffer_count: usize = 0,
    free_buffers: std.ArrayListUnmanaged(usize) = .empty,
    ffi_libs: std.ArrayListUnmanaged(?ffi_runtime.NativeLib) = .empty,
    processes: std.ArrayListUnmanaged(?if (is_freestanding) *anyopaque else *@import("process_runtime.zig").ProcessHandle) = .empty,
    last_exception: Value = Value.nil(),
    trace: []TraceFrame,
    trace_count: usize = 0,
    handlers: std.ArrayListUnmanaged(ExceptionHandler) = .empty,
    fault_ip: usize = 0,
    last_error_detail: [192]u8 = undefined,
    last_error_detail_len: usize = 0,
    debugger: ?*debug.Debugger = null,
    active_chunk: ?*const bytecode.Chunk = null,
    collector: gc.Collector,
    resumable_machine: ?async_state.Machine = null,
    resumable_chunk: ?*const bytecode.Chunk = null,
    resumable_ip: usize = 0,
    resumable_started: bool = false,
    task_scheduler: ?*scheduler.Scheduler = null,
    owns_task_scheduler: bool = true,
    task_program: ?*TaskProgram = null,
    cooperative: bool = false,
    task_ip: usize = 0,
    task_deadline: ?i96 = null,
    task_waiting: ?*TaskFuture = null,
    task_cancelled: ?*std.atomic.Value(bool) = null,
    task_cancel_injected: bool = false,
    task_channel: ?*SharedChannel = null,
    task_channel_send: bool = false,
    task_timeout_deadline: ?i96 = null,
    task_timeout_ip: ?usize = null,
    channels: std.ArrayListUnmanaged(*SharedChannel) = .empty,
    shared_ints: std.ArrayListUnmanaged(*@import("shared_memory.zig").SharedInt) = .empty,
    shared_dicts: std.ArrayListUnmanaged(*@import("shared_memory.zig").SharedDict) = .empty,
    host_io: ?std.Io = null,
    host_backend: ?*HostBackend = null,
    resource_owner_id: usize = 0,
    pending_io: ?*TaskFuture = null,
    pending_io_ip: usize = 0,
    environ: std.process.Environ = .empty,
    script_args: []const []const u8 = &.{},
    http_method: []const u8 = "GET",
    http_path: []const u8 = "/",
    http_body: []const u8 = "",
    http_headers_raw: []const u8 = "",
    http_status: u16 = 200,
    http_response: ?[]u8 = null,
    http_response_content_type: ?[]u8 = null,
    http_response_headers: std.ArrayListUnmanaged(struct { name: []u8, value: []u8 }) = .empty,
    task_generation: u32 = 0,
    worker_count: usize = 0,
    futures: std.ArrayListUnmanaged(tasks.Entry) = .empty,
    pub fn init(allocator: std.mem.Allocator) !Vm {
        return initWithCollectorOptions(allocator, .{});
    }
    pub fn initWithCollectorOptions(allocator: std.mem.Allocator, options: gc.Collector.Options) !Vm {
        const stack = try allocator.alloc(Value, 256);
        errdefer allocator.free(stack);
        const call_frames = try allocator.alloc(Frame, 64);
        errdefer allocator.free(call_frames);
        for (call_frames) |*frame| frame.* = .{};
        const trace_frames = try allocator.alloc(TraceFrame, 64);
        return .{ .allocator = allocator, .stack = stack, .frames = call_frames, .trace = trace_frames, .collector = gc.Collector.initWithOptions(allocator, options) };
    }
    pub fn deinit(self: *Vm) void {
        if (self.resumable_machine) |*machine| machine.deinit();
        if (!is_freestanding) {
            if (self.pending_io) |future| {
                future.awaitReady(self.task_scheduler.?);
                future.destroy();
            }
            tasks.closeScope(self);
            for (self.channels.items) |channel| channel.release();
            self.channels.deinit(self.allocator);
            for (self.shared_ints.items) |si| si.release(std.heap.smp_allocator);
            for (self.shared_dicts.items) |sd| sd.release();
            for (self.ffi_libs.items) |*slot| {
                if (slot.*) |*lib| lib.close();
                slot.* = null;
            }
            for (self.processes.items) |*slot| {
                if (slot.*) |proc| proc.closeAndDestroy();
                slot.* = null;
            }
            if (self.resource_owner_id == 0) {
                @import("file_runtime.zig").closeOwned(self);
                @import("net_runtime.zig").closeOwned(self);
                @import("http_runtime.zig").closeOwned(self);
            }
            if (self.host_backend) |backend| {
                backend.deinit();
                self.allocator.destroy(backend);
            }
        }
        if (is_freestanding) {
            for (self.shared_ints.items) |si| si.release(self.allocator);
            for (self.shared_dicts.items) |sd| sd.release();
        }
        self.shared_ints.deinit(self.allocator);
        self.shared_dicts.deinit(self.allocator);
        self.ffi_libs.deinit(self.allocator);
        self.processes.deinit(self.allocator);
        self.futures.deinit(self.allocator);
        state_helpers.deinit(self);
        self.collector.deinit();
    }
    pub fn run(self: *Vm, chunk: *const bytecode.Chunk) RuntimeError!i64 {
        return value_runtime.toLegacy(try self.execute(chunk));
    }
    pub fn runValue(self: *Vm, chunk: *const bytecode.Chunk) RuntimeError!Value {
        return self.execute(chunk);
    }
    pub fn runResumable(self: *Vm, chunk: *const bytecode.Chunk) RuntimeError!ResumableResult {
        if (self.resumable_machine != null) return error.InvalidInstruction;
        var machine = async_state.Machine.init(self.allocator);
        machine.start() catch return error.OutOfMemory;
        self.resumable_machine = machine;
        self.resumable_chunk = chunk;
        self.resumable_ip = 0;
        self.resumable_started = false;
        return self.resumeResumable();
    }
    pub fn resumeResumable(self: *Vm) RuntimeError!ResumableResult {
        const chunk = self.resumable_chunk orelse return error.InvalidInstruction;
        const machine = &(self.resumable_machine orelse return error.InvalidInstruction);
        if (machine.status == .suspended) machine.resumeExecution() catch return error.InvalidInstruction;
        if (machine.status == .completed) return .{ .completed = machine.result };
        if (machine.status != .running) return error.InvalidInstruction;
        const reset = !self.resumable_started;
        self.resumable_started = true;
        return execution.executeResumable(self, chunk, machine, &self.resumable_ip, reset);
    }
    pub fn resumableStatus(self: *const Vm) ?async_state.Status {
        return if (self.resumable_machine) |machine| machine.status else null;
    }

    /// Execute a compact release artifact using the normal VM semantics.
    /// Metadata is copied from the compiled template so calls, classes, and
    /// source-independent operands retain their original meaning. Debugger
    /// attachment is deliberately rejected: packed artifacts have no packed
    /// source-location stream and must use `runValue` with the source chunk.
    pub fn runPackedValue(self: *Vm, template: *const bytecode.Chunk, bytes: []const u8) RuntimeError!Value {
        if (self.debugger != null) return error.InvalidInstruction;
        var chunk = bytecode.Chunk.init(self.allocator);
        defer chunk.deinit();
        const decoded = bytecode.decodePackedCode(self.allocator, bytes) catch return error.InvalidInstruction;
        defer self.allocator.free(decoded);
        chunk.code.appendSlice(self.allocator, decoded) catch return error.OutOfMemory;
        // A release chunk still needs a structurally valid source map for the
        // verifier; locations are intentionally zeroed rather than guessed.
        for (chunk.code.items) |_| chunk.source_map.append(self.allocator, .{ .start_offset = 0, .end_offset = 0, .line = 0, .column = 0 }) catch return error.OutOfMemory;
        for (chunk.code.items) |_| chunk.root_map.append(self.allocator, .{}) catch return error.OutOfMemory;
        for (template.strings.items) |text| _ = chunk.addString(text) catch return error.OutOfMemory;
        chunk.formats.appendSlice(self.allocator, template.formats.items) catch return error.OutOfMemory;
        chunk.floats.appendSlice(self.allocator, template.floats.items) catch return error.OutOfMemory;
        chunk.functions.appendSlice(self.allocator, template.functions.items) catch return error.OutOfMemory;
        chunk.classes.appendSlice(self.allocator, template.classes.items) catch return error.OutOfMemory;
        chunk.methods.appendSlice(self.allocator, template.methods.items) catch return error.OutOfMemory;
        chunk.captures.appendSlice(self.allocator, template.captures.items) catch return error.OutOfMemory;
        return self.runValue(&chunk);
    }
    pub fn attachDebugger(self: *Vm, debugger: *debug.Debugger) void {
        self.debugger = debugger;
    }
    pub fn detachDebugger(self: *Vm) void {
        self.debugger = null;
    }
    pub fn collectGarbage(self: *Vm) RuntimeError!void {
        self.collector.collect() catch return error.OutOfMemory;
        try @import("object_storage.zig").sweepDeadSlots(self);
    }
    pub fn collectorStatistics(self: *const Vm) gc.Collector.Statistics {
        return self.collector.statistics();
    }
    pub fn spawnTask(self: *Vm, chunk: *const bytecode.Chunk, function_index: usize, args: []const Value) RuntimeError!Value {
        return tasks.spawn(self, chunk, function_index, args);
    }
    pub fn waitTask(self: *Vm, handle: Value) RuntimeError!Value {
        return tasks.wait(self, handle);
    }
    pub fn cancelTask(self: *Vm, handle: Value) RuntimeError!void {
        return tasks.cancel(self, handle);
    }
    pub fn releaseTask(self: *Vm, handle: Value) RuntimeError!void {
        return tasks.release(self, handle);
    }
    fn execute(self: *Vm, chunk: *const bytecode.Chunk) RuntimeError!Value {
        return execution.execute(self, chunk);
    }
    fn push(self: *Vm, value: Value) RuntimeError!void {
        return state_helpers.push(self, value);
    }
    fn handleFault(self: *Vm, ip: *usize) bool {
        return state_helpers.handleFault(self, ip);
    }
    fn callMethod(self: *Vm, chunk: *const bytecode.Chunk, operand: i64, ip: *usize) RuntimeError!void {
        try state_helpers.ensureCallCapacity(self);
        return call_runtime.callMethod(self, chunk, operand, ip);
    }
    fn callSuper(self: *Vm, chunk: *const bytecode.Chunk, operand: i64, ip: *usize) RuntimeError!void {
        try state_helpers.ensureCallCapacity(self);
        return call_runtime.callSuper(self, chunk, operand, ip);
    }
    pub fn resourceOwnerId(self: *const Vm) usize {
        return if (self.resource_owner_id != 0) self.resource_owner_id else @intFromPtr(self);
    }
    pub fn stringSlice(self: *const Vm, handle: Value) ?[]const u8 {
        if (handle.handleKind() != .string) return null;
        const slot = handle.handleIndex().?;
        if (slot >= self.strings.items.len) return null;
        if (!self.collector.isManaged(@ptrCast(self.strings.items[slot]))) return null;
        return self.strings.items[slot].bytes;
    }
    pub fn setErrorDetailFmt(self: *Vm, comptime fmt: []const u8, args: anytype) void {
        const rendered = std.fmt.bufPrint(&self.last_error_detail, fmt, args) catch {
            self.last_error_detail_len = 0;
            return;
        };
        self.last_error_detail_len = rendered.len;
    }
    pub fn errorDetail(self: *const Vm) ?[]const u8 {
        if (self.last_error_detail_len == 0) return null;
        return self.last_error_detail[0..self.last_error_detail_len];
    }
    pub fn clearErrorDetail(self: *Vm) void {
        self.last_error_detail_len = 0;
    }
    pub fn internString(self: *Vm, text: []const u8) RuntimeError!Value {
        return state_helpers.internString(self, text);
    }
    fn call(self: *Vm, chunk: *const bytecode.Chunk, operand: i64, ip: *usize) RuntimeError!void {
        try state_helpers.ensureCallCapacity(self);
        return call_runtime.call(self, chunk, operand, ip);
    }
    fn callValue(self: *Vm, chunk: *const bytecode.Chunk, arity_operand: i64, ip: *usize) RuntimeError!void {
        try state_helpers.ensureCallCapacity(self);
        return call_runtime.callValue(self, chunk, arity_operand, ip);
    }
};
