const std = @import("std");
const is_freestanding = @import("builtin").os.tag == .freestanding;
const bytecode = @import("kirana_bytecode");
const collections = @import("kirana_vm_collections");
const RuntimeError = @import("errors.zig").RuntimeError;
const Value = @import("kirana_vm_value").Value;
const state_helpers = @import("state_helpers.zig");
const call_runtime = @import("call_runtime.zig");
const object_storage = @import("object_storage.zig");
const value_runtime = @import("value_runtime.zig");
const collection_views = @import("collection_views.zig");
const collection_access = @import("collection_access.zig");
const slicing = @import("slicing.zig");
const collection_mutation = @import("collection_mutation.zig");
const value_operations = @import("value_operations.zig");
const string_operations = @import("string_operations.zig");
const construction = @import("construction.zig");
const exceptions = @import("exceptions.zig");
const frame_access = @import("frame_access.zig");
const string_construction = @import("string_construction.zig");
const range_operations = @import("range_operations.zig");
const stack_operations = @import("stack_operations.zig");
const arithmetic_operations = @import("arithmetic_operations.zig");
const control_flow = @import("control_flow.zig");
const async_state = @import("kirana_async_state");
const task_suspension = if (is_freestanding) struct {} else @import("task_suspension.zig");
const integer = value_runtime.integer;
const makeHandle = value_runtime.makeHandle;
const dictSlot = value_runtime.dictSlot;

pub const ResumableResult = union(enum) { suspended: Value, completed: Value };
pub fn execute(self: anytype, chunk: *const bytecode.Chunk) RuntimeError!Value {
    errdefer if (!is_freestanding) @import("tasks.zig").cancelScope(self);
    const result = try executeInternal(self, chunk, null, 0, null, true);
    if (!is_freestanding) try @import("tasks.zig").joinScope(self);
    try object_storage.refreshRoots(self);
    self.collector.collect() catch return error.OutOfMemory;
    try object_storage.sweepDeadSlots(self);
    return switch (result) {
        .completed => |value| value,
        .suspended => unreachable,
    };
}

pub fn executeResumable(self: anytype, chunk: *const bytecode.Chunk, machine: *async_state.Machine, next_ip: *usize, reset: bool) RuntimeError!ResumableResult {
    return executeInternal(self, chunk, machine, next_ip.*, next_ip, reset);
}

pub fn executeInternal(self: anytype, chunk: *const bytecode.Chunk, machine: ?*async_state.Machine, ip_start: usize, next_ip: ?*usize, reset: bool) RuntimeError!ResumableResult {
    const prev_chunk = self.active_chunk;
    self.active_chunk = chunk;
    defer self.active_chunk = prev_chunk;
    const verified = self.cooperative and self.task_program != null and chunk == &self.task_program.?.chunk;
    const verification_started = self.metrics.now(self.host_io);
    if (!verified) chunk.verifyWithAllocator(self.allocator) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.InvalidInstruction;
    self.metrics.verification_ns += self.metrics.now(self.host_io) - verification_started;
    if (reset) {
        if (!is_freestanding) @import("tasks.zig").closeScope(self);
        for (self.gc_roots.items) |root| self.collector.removeRoot(root);
        self.gc_roots.clearRetainingCapacity();
        state_helpers.clearFrames(self);
        state_helpers.clearClosures(self);
        self.frames[0] = .{ .return_ip = 0, .base = 0 };
        self.frame_top = 0;
        self.pub_printed = false;
        self.stack_top = 0;
        state_helpers.clearContainers(self);
        state_helpers.clearStrings(self);
        self.collector.collect() catch return error.OutOfMemory;
        try object_storage.sweepDeadSlots(self);
        self.cell_count = 0;
        self.last_exception = Value.nil();
        self.trace_count = 0;
        self.handlers.clearRetainingCapacity();
        self.fault_ip = 0;
    }
    var ip: usize = ip_start;
    const code = chunk.code.items;
    const code_len = code.len;
    const floats = chunk.floats.items;
    const has_hooks = self.cooperative or self.debugger != null or self.metrics.enabled;
    var safepoint_ticks: u16 = 1023;
    var quantum: usize = 0;
    while (ip < code_len) : (ip += 1) {
        errdefer {
            self.fault_ip = ip;
            if (self.trace_count > 0) self.trace[self.trace_count - 1].instruction = ip;
        }
        if (has_hooks) {
            if (!is_freestanding) {
                if (self.cooperative and try task_suspension.poll(self, &ip, next_ip, &quantum)) return .{ .suspended = Value.nil() };
            }
            if (self.debugger) |debugger| {
                const before_gc = self.collector.collections;
                try object_storage.refreshRoots(self);
                self.collector.safepoint() catch return error.OutOfMemory;
                if (self.collector.collections != before_gc) try object_storage.sweepDeadSlots(self);
                const dbg_loc = if (ip < chunk.source_map.items.len) chunk.source_map.items[ip] else bytecode.SourceLocation{ .start_offset = 0, .end_offset = 0, .line = 0, .column = 0 };
                if (debugger.onInstructionAt(ip, self.frame_top, dbg_loc.line, dbg_loc.source_id)) return error.DebuggerPaused;
            }
            self.fault_ip = ip;
            if (self.trace_count > 0) self.trace[self.trace_count - 1].instruction = ip;
            self.metrics.record();
        } else if (safepoint_ticks == 0) {
            if (self.collector.shouldCollect()) {
                const before_gc = self.collector.collections;
                try object_storage.refreshRoots(self);
                self.collector.safepoint() catch return error.OutOfMemory;
                if (self.collector.collections != before_gc) try object_storage.sweepDeadSlots(self);
            }
            safepoint_ticks = 1023;
        } else {
            safepoint_ticks -= 1;
        }

        const instruction = code[ip];
        const instruction_result: RuntimeError!void = blk: {
            switch (instruction.op) {
                .constant => {
                    if (self.stack_top < self.stack.len and instruction.operand >= Value.min_int and instruction.operand <= Value.max_int) {
                        self.stack[self.stack_top] = Value.fromInt(instruction.operand);
                        self.stack_top += 1;
                        continue;
                    }
                    try state_helpers.push(self, try integer(instruction.operand));
                },
                .load_local => {
                    const locals = self.frames[self.frame_top].localsSlice();
                    if (instruction.operand >= 0) {
                        const slot: usize = @intCast(instruction.operand);
                        if (slot < locals.len) {
                            const val = locals[slot];
                            if (val.handleKind() != .cell and self.stack_top < self.stack.len) {
                                self.stack[self.stack_top] = val;
                                self.stack_top += 1;
                                continue;
                            }
                        }
                    }
                    try frame_access.loadLocal(RuntimeError, self, instruction.operand);
                },
                .store_local => {
                    if (instruction.operand >= 0 and self.stack_top > 0) {
                        const slot: usize = @intCast(instruction.operand);
                        const locals = self.frames[self.frame_top].localsSlice();
                        if (slot < locals.len and locals[slot].handleKind() != .cell) {
                            locals[slot] = self.stack[self.stack_top - 1];
                            continue;
                        }
                    }
                    try frame_access.storeLocal(RuntimeError, self, instruction.operand);
                },
                .pop => {
                    if (self.stack_top > 0) {
                        self.stack_top -= 1;
                        continue;
                    }
                    try stack_operations.discard(RuntimeError, self);
                },
                .add => {
                    if (self.stack_top >= 2) {
                        const lhs = self.stack[self.stack_top - 2];
                        const rhs = self.stack[self.stack_top - 1];
                        if (lhs.isInt() and rhs.isInt()) {
                            const sum = lhs.asInt() + rhs.asInt();
                            if (sum >= Value.min_int and sum <= Value.max_int) {
                                self.stack[self.stack_top - 2] = Value.fromInt(sum);
                                self.stack_top -= 1;
                                continue;
                            }
                        } else if (lhs.isFloat() and rhs.isFloat()) {
                            self.stack[self.stack_top - 2] = Value.fromFloat(lhs.asFloat() + rhs.asFloat());
                            self.stack_top -= 1;
                            continue;
                        }
                    }
                    try arithmetic_operations.binary(RuntimeError, self, .add, &ip);
                },
                .subtract => {
                    if (self.stack_top >= 2) {
                        const lhs = self.stack[self.stack_top - 2];
                        const rhs = self.stack[self.stack_top - 1];
                        if (lhs.isInt() and rhs.isInt()) {
                            const diff = lhs.asInt() - rhs.asInt();
                            if (diff >= Value.min_int and diff <= Value.max_int) {
                                self.stack[self.stack_top - 2] = Value.fromInt(diff);
                                self.stack_top -= 1;
                                continue;
                            }
                        } else if (lhs.isFloat() and rhs.isFloat()) {
                            self.stack[self.stack_top - 2] = Value.fromFloat(lhs.asFloat() - rhs.asFloat());
                            self.stack_top -= 1;
                            continue;
                        }
                    }
                    try arithmetic_operations.binary(RuntimeError, self, .subtract, &ip);
                },
                .multiply => {
                    if (self.stack_top >= 2) {
                        const lhs = self.stack[self.stack_top - 2];
                        const rhs = self.stack[self.stack_top - 1];
                        if (lhs.isInt() and rhs.isInt()) {
                            const mul = @mulWithOverflow(lhs.asInt(), rhs.asInt());
                            if (mul[1] == 0 and mul[0] >= Value.min_int and mul[0] <= Value.max_int) {
                                self.stack[self.stack_top - 2] = Value.fromInt(mul[0]);
                                self.stack_top -= 1;
                                continue;
                            }
                        } else if (lhs.isFloat() and rhs.isFloat()) {
                            self.stack[self.stack_top - 2] = Value.fromFloat(lhs.asFloat() * rhs.asFloat());
                            self.stack_top -= 1;
                            continue;
                        }
                    }
                    try arithmetic_operations.binary(RuntimeError, self, .multiply, &ip);
                },
                .modulo => {
                    if (self.stack_top >= 2) {
                        const lhs = self.stack[self.stack_top - 2];
                        const rhs = self.stack[self.stack_top - 1];
                        if (lhs.isInt() and rhs.isInt()) {
                            const r = rhs.asInt();
                            if (r != 0) {
                                const rem = @rem(lhs.asInt(), r);
                                self.stack[self.stack_top - 2] = Value.fromInt(rem);
                                self.stack_top -= 1;
                                continue;
                            }
                        }
                    }
                    if (try arithmetic_operations.modulo(RuntimeError, self, &ip)) continue;
                },
                .less => {
                    if (self.stack_top >= 2) {
                        const lhs = self.stack[self.stack_top - 2];
                        const rhs = self.stack[self.stack_top - 1];
                        if (lhs.isInt() and rhs.isInt()) {
                            self.stack[self.stack_top - 2] = Value.fromBool(lhs.asInt() < rhs.asInt());
                            self.stack_top -= 1;
                            continue;
                        } else if (lhs.isFloat() and rhs.isFloat()) {
                            self.stack[self.stack_top - 2] = Value.fromBool(lhs.asFloat() < rhs.asFloat());
                            self.stack_top -= 1;
                            continue;
                        }
                    }
                    try arithmetic_operations.compare(RuntimeError, self, .less, &ip);
                },
                .less_equal => {
                    if (self.stack_top >= 2) {
                        const lhs = self.stack[self.stack_top - 2];
                        const rhs = self.stack[self.stack_top - 1];
                        if (lhs.isInt() and rhs.isInt()) {
                            self.stack[self.stack_top - 2] = Value.fromBool(lhs.asInt() <= rhs.asInt());
                            self.stack_top -= 1;
                            continue;
                        } else if (lhs.isFloat() and rhs.isFloat()) {
                            self.stack[self.stack_top - 2] = Value.fromBool(lhs.asFloat() <= rhs.asFloat());
                            self.stack_top -= 1;
                            continue;
                        }
                    }
                    try arithmetic_operations.compare(RuntimeError, self, .less_equal, &ip);
                },
                .greater => {
                    if (self.stack_top >= 2) {
                        const lhs = self.stack[self.stack_top - 2];
                        const rhs = self.stack[self.stack_top - 1];
                        if (lhs.isInt() and rhs.isInt()) {
                            self.stack[self.stack_top - 2] = Value.fromBool(lhs.asInt() > rhs.asInt());
                            self.stack_top -= 1;
                            continue;
                        } else if (lhs.isFloat() and rhs.isFloat()) {
                            self.stack[self.stack_top - 2] = Value.fromBool(lhs.asFloat() > rhs.asFloat());
                            self.stack_top -= 1;
                            continue;
                        }
                    }
                    try arithmetic_operations.compare(RuntimeError, self, .greater, &ip);
                },
                .greater_equal => {
                    if (self.stack_top >= 2) {
                        const lhs = self.stack[self.stack_top - 2];
                        const rhs = self.stack[self.stack_top - 1];
                        if (lhs.isInt() and rhs.isInt()) {
                            self.stack[self.stack_top - 2] = Value.fromBool(lhs.asInt() >= rhs.asInt());
                            self.stack_top -= 1;
                            continue;
                        } else if (lhs.isFloat() and rhs.isFloat()) {
                            self.stack[self.stack_top - 2] = Value.fromBool(lhs.asFloat() >= rhs.asFloat());
                            self.stack_top -= 1;
                            continue;
                        }
                    }
                    try arithmetic_operations.compare(RuntimeError, self, .greater_equal, &ip);
                },
                .jump => {
                    if (instruction.operand > 0 and instruction.operand < @as(i64, @intCast(code_len))) {
                        ip = @as(usize, @intCast(instruction.operand)) - 1;
                        continue;
                    }
                    try control_flow.jump(RuntimeError, instruction.operand, &ip, code_len);
                },
                .jump_if_false => {
                    if (self.stack_top > 0 and instruction.operand > 0 and instruction.operand < @as(i64, @intCast(code_len))) {
                        const cond = self.stack[self.stack_top - 1];
                        self.stack_top -= 1;
                        if (!cond.truthy()) ip = @as(usize, @intCast(instruction.operand)) - 1;
                        continue;
                    }
                    try control_flow.jumpIfFalse(RuntimeError, self, instruction.operand, &ip, code_len);
                },
                .host_call => {
                    if (is_freestanding) {
                        @import("wasm_host_calls.zig").invoke(self, instruction.operand) catch |err| break :blk err;
                    } else if (@import("host_calls.zig").invoke(self, instruction.operand, ip, next_ip) catch |err| break :blk err) {
                        return .{ .suspended = Value.nil() };
                    }
                    if (self.collector.external_bytes >= self.collector.byte_threshold) {
                        const before_gc = self.collector.collections;
                        try object_storage.refreshRoots(self);
                        self.collector.safepoint() catch return error.OutOfMemory;
                        if (self.collector.collections != before_gc) try object_storage.sweepDeadSlots(self);
                    }
                },
                .halt => {
                    const value = if (self.stack_top == 0) Value.nil() else self.stack[self.stack_top - 1];
                    if (machine) |state| state.complete(value) catch |err| return machineError(err);
                    return .{ .completed = value };
                },
                .suspend_point => {
                    if (machine) |state| {
                        const value = if (self.stack_top == 0) Value.nil() else self.stack[self.stack_top - 1];
                        state.yieldValue(ip, @intCast(@max(instruction.operand, 0)), value) catch |err| return machineError(err);
                        if (next_ip) |resume_ip| resume_ip.* = ip + 1;
                        return .{ .suspended = value };
                    }
                },
                .make_float => {
                    if (instruction.operand >= 0 and instruction.operand < @as(i64, @intCast(floats.len)) and self.stack_top < self.stack.len) {
                        self.stack[self.stack_top] = Value.fromFloat(floats[@intCast(instruction.operand)]);
                        self.stack_top += 1;
                        continue;
                    }
                    if (instruction.operand < 0 or instruction.operand >= @as(i64, @intCast(floats.len))) return error.InvalidInstruction;
                    try state_helpers.push(self, Value.fromFloat(floats[@intCast(instruction.operand)]));
                },
                .true_value => try state_helpers.push(self, Value.fromBool(true)),
                .false_value => try state_helpers.push(self, Value.fromBool(false)),
                .none_value => try state_helpers.push(self, Value.nil()),
                .make_string => try string_construction.string(RuntimeError, self, instruction.operand, chunk.strings.items),
                .make_exception => {
                    if (self.stack_top == 0) return error.StackUnderflow;
                    const name_value = self.stack[self.stack_top - 1];
                    const name = self.stringSlice(name_value) orelse return error.TypeGuardFailed;
                    const slot = object_storage.newException(self, name) catch return error.OutOfMemory;
                    self.stack_top -= 1;
                    try state_helpers.push(self, Value.fromHandle(.exception, slot) catch return error.InvalidInstruction);
                },
                .make_format => try string_construction.format(RuntimeError, self, instruction.operand, chunk.formats.items),
                .make_function => {
                    if (instruction.operand < 0 or instruction.operand >= @as(i64, @intCast(chunk.functions.items.len))) return error.InvalidFunction;
                    try state_helpers.push(self, try makeHandle(.function, @intCast(instruction.operand)));
                },
                .make_instance => try construction.instance(RuntimeError, self, instruction.operand, chunk.classes.items.len),
                .get_property => try collection_access.getProperty(RuntimeError, self, instruction.operand),
                .set_property => try collection_access.setProperty(RuntimeError, self, instruction.operand),
                .load_local_ref => try frame_access.loadLocalRef(RuntimeError, self, instruction.operand),
                .load_capture => try frame_access.loadCapture(RuntimeError, self, instruction.operand),
                .load_capture_ref => try frame_access.loadCaptureRef(RuntimeError, self, instruction.operand),
                .store_capture => try frame_access.storeCapture(RuntimeError, self, instruction.operand),
                .make_closure => {
                    if (instruction.operand < 0 or instruction.operand >= @as(i64, @intCast(chunk.functions.items.len))) return error.InvalidFunction;
                    const function_index: usize = @intCast(instruction.operand);
                    const count = chunk.functions.items[function_index].capture_count;
                    if (self.stack_top < count) return error.StackUnderflow;
                    const slot = try object_storage.newClosure(self, function_index, count);
                    for (0..count) |capture| {
                        const value = self.stack[self.stack_top - count + capture];
                        if (value.handleKind() == .cell) {
                            self.closures[slot].captures[capture] = value;
                        } else {
                            const cell = try object_storage.newCell(self, value);
                            self.closures[slot].captures[capture] = try makeHandle(.cell, cell);
                        }
                    }
                    self.stack_top -= count;
                    try state_helpers.push(self, try makeHandle(.closure, slot));
                },
                .box_dynamic => {},
                .unbox_integer, .guard_integer => try stack_operations.guardInteger(RuntimeError, self),
                .sleep => {
                    if (is_freestanding) {
                        if (self.stack_top == 0) return error.StackUnderflow;
                        const duration = self.stack[self.stack_top - 1];
                        if (!duration.isInt() or duration.asInt() < 0) return error.TypeGuardFailed;
                        if (self.sleep_hook) |hook| hook(@intCast(duration.asInt()));
                        self.stack[self.stack_top - 1] = Value.nil();
                    } else if (task_suspension.sleep(self, ip, next_ip) catch |err| break :blk err) return .{ .suspended = Value.nil() };
                },
                .spawn => {
                    if (is_freestanding) return error.InvalidInstruction;
                    if (instruction.operand < 0) return error.InvalidInstruction;
                    const arity: usize = @intCast(instruction.operand);
                    if (self.stack_top < arity + 1) return error.StackUnderflow;
                    const callee = self.stack[self.stack_top - arity - 1];
                    const future = @import("tasks.zig").spawnCallable(self, chunk, callee, self.stack[self.stack_top - arity .. self.stack_top]) catch |err| break :blk err;
                    self.stack_top -= arity + 1;
                    try state_helpers.push(self, future);
                },
                .wait => {
                    if (is_freestanding) return error.InvalidInstruction;
                    if (task_suspension.wait(self, ip, next_ip) catch |err| break :blk err) return .{ .suspended = Value.nil() };
                },
                .make_array, .make_tuple, .make_set => {
                    try construction.collection(RuntimeError, self, instruction.operand, instruction.op == .make_tuple, instruction.op == .make_set);
                },
                .make_dict => try construction.dictionary(RuntimeError, self, instruction.operand),
                .index => try collection_access.index(RuntimeError, self),
                .slice => try slicing.slice(RuntimeError, self),
                .store_index => try collection_mutation.storeIndex(RuntimeError, self),
                .length => try value_operations.length(RuntimeError, self),
                .iterable => try value_operations.iterable(RuntimeError, self),
                .type_query => try value_operations.typeQuery(RuntimeError, self),
                .string_lower, .string_upper, .string_strip => {
                    const operation: string_operations.Transform = if (instruction.op == .string_lower) .lower else if (instruction.op == .string_upper) .upper else .strip;
                    try string_operations.transform(RuntimeError, self, operation);
                },
                .string_find => try string_operations.find(RuntimeError, self),
                .string_replace => try string_operations.replace(RuntimeError, self),
                .string_split => try string_operations.split(RuntimeError, self),
                .string_join => try string_operations.join(RuntimeError, self),
                .append_collection => try collection_mutation.append(RuntimeError, self),
                .insert_collection => try collection_mutation.insert(RuntimeError, self),
                .remove_collection => try collection_mutation.remove(RuntimeError, self),
                .contains_collection => try collection_mutation.contains(RuntimeError, self),
                .clear_collection => try collection_mutation.clear(RuntimeError, self),
                .pop_collection => try collection_mutation.pop(RuntimeError, self, instruction.operand),
                .count_collection => try collection_mutation.count(RuntimeError, self),
                .reverse_collection, .sort_collection => {
                    try collection_mutation.reverseOrSort(RuntimeError, self, instruction.op == .reverse_collection);
                },
                .dict_get, .dict_contains => {
                    if (self.stack_top < 2) return error.StackUnderflow;
                    const key = self.stack[self.stack_top - 1];
                    const handle = self.stack[self.stack_top - 2];
                    if (instruction.op == .dict_get and handle.handleKind() == .instance) {
                        const inst_slot = handle.handleIndex() orelse return error.InvalidInstruction;
                        if (inst_slot < self.instance_count) {
                            if (bytecode.lookupMethod(chunk.classes.items, chunk.methods.items, self.instances[inst_slot].class_index, "get")) |m_fn| {
                                const fn_info = chunk.functions.items[m_fn];
                                if (fn_info.kwargs_index != null and fn_info.fixed_count == 1) {
                                    const empty_kw = try object_storage.newDict(self);
                                    try state_helpers.push(self, Value.fromHandle(.dictionary, empty_kw) catch return error.InvalidInstruction);
                                }
                                try doCall(self, .call_method, chunk, @intCast(m_fn), &ip);
                                continue;
                            }
                        }
                    }
                    const slot = dictSlot(handle) orelse return error.InvalidInstruction;
                    if (slot >= self.dict_count) return error.InvalidInstruction;
                    const result = collections.get(self.dicts[slot], key);
                    self.stack[self.stack_top - 2] = if (instruction.op == .dict_contains) Value.fromBool(result != null) else result orelse Value.nil();
                    self.stack_top -= 1;
                },
                .dict_put => try collection_mutation.dictPut(RuntimeError, self),
                .dict_remove => try collection_mutation.dictRemove(RuntimeError, self),
                .dict_keys, .dict_values, .dict_items => try collection_views.dictView(RuntimeError, self, instruction.op),
                .set_union, .set_intersection, .set_difference => {
                    try collection_mutation.setOperation(RuntimeError, self, instruction.op == .set_union, instruction.op == .set_intersection);
                },
                .range_condition => {
                    if (self.stack_top >= 3) {
                        const step_v = self.stack[self.stack_top - 1];
                        const lim_v = self.stack[self.stack_top - 2];
                        const cur_v = self.stack[self.stack_top - 3];
                        if (step_v.isInt() and lim_v.isInt() and cur_v.isInt()) {
                            const sv = step_v.asInt();
                            self.stack[self.stack_top - 3] = Value.fromBool(if (sv < 0) cur_v.asInt() > lim_v.asInt() else cur_v.asInt() < lim_v.asInt());
                            self.stack_top -= 2;
                            continue;
                        }
                    }
                    try range_operations.condition(RuntimeError, self);
                },
                .range_step => {
                    if (instruction.operand >= 0) {
                        const enc: u64 = @intCast(instruction.operand);
                        const cur_slot: usize = @intCast(enc >> 32);
                        const step_slot: usize = @intCast(enc & 0xffffffff);
                        const locals = self.frames[self.frame_top].localsSlice();
                        if (cur_slot < locals.len and step_slot < locals.len) {
                            const cur_v = locals[cur_slot];
                            const step_v = locals[step_slot];
                            if (cur_v.isInt() and step_v.isInt()) {
                                const next_v = cur_v.asInt() + step_v.asInt();
                                if (next_v >= Value.min_int and next_v <= Value.max_int) {
                                    locals[cur_slot] = Value.fromInt(next_v);
                                    continue;
                                }
                            }
                        }
                    }
                    try range_operations.step(RuntimeError, self, instruction.operand);
                },
                .dup => try stack_operations.duplicate(RuntimeError, self),
                .guard_float => try stack_operations.guardFloat(RuntimeError, self),
                .guard_boolean => try stack_operations.guardBoolean(RuntimeError, self),
                .guard_string => try stack_operations.guardString(RuntimeError, self),
                .raise_value => try exceptions.raiseValue(RuntimeError, self, &ip, chunk.code.items.len),
                .exception_match => try exceptions.matchType(self, chunk),
                .print => {
                    if (self.stack_top == 0) return error.StackUnderflow;
                    const value = self.stack[self.stack_top - 1];
                    self.stack_top -= 1;
                    if (self.output_buffer != null or self.output_hook != null) {
                        var tmp: [64]u8 = undefined;
                        const slice: []const u8 = if (value.handleKind() == .string) blk_s: {
                            const slot = value.handleIndex().?;
                            if (slot >= self.strings.items.len) return error.InvalidInstruction;
                            break :blk_s self.strings.items[slot].bytes;
                        } else if (value.isInt())
                            std.fmt.bufPrint(&tmp, "{d}", .{value.asInt()}) catch ""
                        else if (value.isBool())
                            (if (value.asBool()) "true" else "false")
                        else if (value.isFloat())
                            std.fmt.bufPrint(&tmp, "{d}", .{value.asFloat()}) catch ""
                        else
                            (if (value.handleKind()) |kind| @tagName(kind) else "none");
                        if (self.output_hook) |hook| {
                            hook(slice);
                            hook("\n");
                        }
                        if (self.output_buffer) |buf| {
                            buf.appendSlice(self.allocator, slice) catch return error.OutOfMemory;
                            buf.append(self.allocator, '\n') catch return error.OutOfMemory;
                        }
                    } else if (!is_freestanding) {
                        var tmp: [64]u8 = undefined;
                        const slice: []const u8 = if (value.handleKind() == .string) blk_s: {
                            const slot = value.handleIndex().?;
                            if (slot >= self.strings.items.len) return error.InvalidInstruction;
                            break :blk_s self.strings.items[slot].bytes;
                        } else if (value.isInt())
                            std.fmt.bufPrint(&tmp, "{d}", .{value.asInt()}) catch ""
                        else if (value.isBool())
                            (if (value.asBool()) "true" else "false")
                        else if (value.isFloat())
                            std.fmt.bufPrint(&tmp, "{d}", .{value.asFloat()}) catch ""
                        else
                            std.fmt.bufPrint(&tmp, "<{s}>", .{if (value.handleKind()) |kind| @tagName(kind) else "none"}) catch "<none>";
                        if (self.host_io) |io| {
                            var stdout_file = std.Io.File.stdout();
                            var out_buf: [512]u8 = undefined;
                            var w = stdout_file.writer(io, &out_buf);
                            w.interface.writeAll(slice) catch {};
                            w.interface.writeByte('\n') catch {};
                            w.interface.flush() catch {};
                        } else {
                            std.debug.print("{s}\n", .{slice});
                        }
                    }
                    self.pub_printed = true;
                },
                .divide => {
                    if (self.stack_top >= 2) {
                        const lhs = self.stack[self.stack_top - 2];
                        const rhs = self.stack[self.stack_top - 1];
                        if (lhs.isInt() and rhs.isInt()) {
                            const r = rhs.asInt();
                            if (r != 0) {
                                const q = @divTrunc(lhs.asInt(), r);
                                if (q >= Value.min_int and q <= Value.max_int) {
                                    self.stack[self.stack_top - 2] = Value.fromInt(q);
                                    self.stack_top -= 1;
                                    continue;
                                }
                            }
                        } else if (lhs.isFloat() and rhs.isFloat()) {
                            const r = rhs.asFloat();
                            if (r != 0.0) {
                                self.stack[self.stack_top - 2] = Value.fromFloat(lhs.asFloat() / r);
                                self.stack_top -= 1;
                                continue;
                            }
                        }
                    }
                    try arithmetic_operations.binary(RuntimeError, self, .divide, &ip);
                },
                .negate => try stack_operations.negate(RuntimeError, self),
                .not => try stack_operations.logicalNot(RuntimeError, self),
                .equal => {
                    if (self.stack_top >= 2) {
                        const lhs = self.stack[self.stack_top - 2];
                        const rhs = self.stack[self.stack_top - 1];
                        if (lhs.isInt() and rhs.isInt()) {
                            self.stack[self.stack_top - 2] = Value.fromBool(lhs.asInt() == rhs.asInt());
                            self.stack_top -= 1;
                            continue;
                        }
                    }
                    try arithmetic_operations.compare(RuntimeError, self, .equal, &ip);
                },
                .not_equal => {
                    if (self.stack_top >= 2) {
                        const lhs = self.stack[self.stack_top - 2];
                        const rhs = self.stack[self.stack_top - 1];
                        if (lhs.isInt() and rhs.isInt()) {
                            self.stack[self.stack_top - 2] = Value.fromBool(lhs.asInt() != rhs.asInt());
                            self.stack_top -= 1;
                            continue;
                        }
                    }
                    try arithmetic_operations.compare(RuntimeError, self, .not_equal, &ip);
                },
                .call => {
                    if (!has_hooks and instruction.operand >= 0) {
                        const fn_idx: usize = @intCast(instruction.operand);
                        if (fn_idx < chunk.functions.items.len and self.frame_top + 1 < self.frames.len) {
                            const function = chunk.functions.items[fn_idx];
                            if (self.stack_top >= function.arity and function.arity <= @import("frames.zig").inline_local_capacity and function.entry > 0) {
                                const base = self.stack_top - function.arity;
                                self.frame_top += 1;
                                const frame = &self.frames[self.frame_top];
                                frame.return_ip = ip;
                                frame.base = base;
                                frame.local_count = function.arity;
                                frame.captures = &.{};
                                frame.owner_class = null;
                                frame.function_index = fn_idx;
                                for (0..function.arity) |i| frame.inline_locals[i] = self.stack[base + i];
                                if (self.trace_count == 0) {
                                    if (self.trace_count < self.trace.len) {
                                        self.trace[0] = .{ .function = "<module>", .instruction = ip };
                                        self.trace_count = 1;
                                    }
                                } else {
                                    self.trace[self.trace_count - 1].instruction = ip;
                                }
                                if (self.trace_count < self.trace.len) {
                                    self.trace[self.trace_count] = .{ .function = function.name, .instruction = function.entry };
                                    self.trace_count += 1;
                                }
                                ip = function.entry - 1;
                                continue;
                            }
                        }
                    }
                    try doCall(self, .call, chunk, instruction.operand, &ip);
                },
                .return_value => {
                    if (!has_hooks and self.frame_top > 0 and self.stack_top > 0) {
                        const frame = &self.frames[self.frame_top];
                        if (frame.heap_locals.len == 0) {
                            const ret_val = self.stack[self.stack_top - 1];
                            const old_base = frame.base;
                            const return_ip = frame.return_ip;
                            frame.local_count = 0;
                            self.frame_top -= 1;
                            if (self.frame_top == 0) {
                                self.trace_count = 0;
                            } else if (self.trace_count > 0) {
                                self.trace_count -= 1;
                            }
                            self.stack_top = old_base + 1;
                            self.stack[old_base] = ret_val;
                            ip = return_ip;
                            continue;
                        }
                    }
                    if (try control_flow.returnValue(RuntimeError, self, &ip)) |value| {
                        if (machine) |state| state.complete(value) catch |err| return machineError(err);
                        return .{ .completed = value };
                    }
                },
                .logic_and, .logic_or => try arithmetic_operations.compare(RuntimeError, self, instruction.op, &ip),
                .try_begin => try exceptions.begin(RuntimeError, self, instruction.operand, code_len),
                .try_end => exceptions.end(self),
                .call_method => try doCall(self, .call_method, chunk, instruction.operand, &ip),
                .call_super => try doCall(self, .call_super, chunk, instruction.operand, &ip),
                .call_value => try doCall(self, .call_value, chunk, instruction.operand, &ip),
            }
            break :blk {};
        };
        instruction_result catch |err| {
            self.fault_ip = ip;
            if (self.trace_count > 0) self.trace[self.trace_count - 1].instruction = ip;
            if (!state_helpers.handleFaultWithError(self, &ip, err)) return err;
        };
    }

    const value = if (self.stack_top == 0) Value.nil() else self.stack[self.stack_top - 1];
    if (machine) |state| state.complete(value) catch |err| return machineError(err);
    return .{ .completed = value };
}

fn machineError(err: anyerror) RuntimeError {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.InvalidInstruction,
    };
}

const doCall = call_runtime.invoke;
