const std = @import("std");
const is_freestanding = @import("builtin").os.tag == .freestanding;
const bytecode = @import("kirana_bytecode");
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
const runGcSafepoint = state_helpers.runGcSafepoint;
const rebuildTraceFromFrames = state_helpers.rebuildTraceFromFrames;

pub const ResumableResult = union(enum) { suspended: Value, completed: Value };
pub fn execute(self: anytype, chunk: *const bytecode.Chunk) RuntimeError!Value {
    errdefer if (!is_freestanding) @import("tasks.zig").cancelScope(self);
    const result = try executeInternal(self, chunk, null, 0, null, true);
    if (!is_freestanding) try @import("tasks.zig").joinScope(self);
    const ret = switch (result) {
        .completed => |value| value,
        .suspended => unreachable,
    };
    // Keep the returned value rooted on the stack during final GC sweep.
    try state_helpers.push(self, ret);
    defer self.stack_top -|= 1;
    try object_storage.refreshRoots(self);
    self.collector.collect() catch return error.OutOfMemory;
    try object_storage.sweepDeadSlots(self);
    return ret;
}

pub fn executeResumable(self: anytype, chunk: *const bytecode.Chunk, machine: *async_state.Machine, next_ip: *usize, reset: bool) RuntimeError!ResumableResult {
    return executeInternal(self, chunk, machine, next_ip.*, next_ip, reset);
}
pub fn invokeMethodZeroArg(self: anytype, chunk: *const bytecode.Chunk, fn_idx: usize, declaring_class: usize, receiver: Value) RuntimeError!Value {
    const saved_frame_top = self.frame_top;
    const saved_stack_top = self.stack_top;
    const saved_trace_count = self.trace_count;
    const saved_handlers_len = self.handlers.items.len;
    try state_helpers.ensureCallCapacity(self);
    const stop_frame = saved_frame_top + 1;
    self.frame_top = stop_frame;
    defer {
        state_helpers.unwindFrames(self, saved_frame_top);
        self.frame_top = saved_frame_top;
        self.stack_top = saved_stack_top;
        self.trace_count = saved_trace_count;
        self.handlers.shrinkRetainingCapacity(saved_handlers_len);
    }
    self.frames[stop_frame] = .{ .return_ip = 0, .base = saved_stack_top, .owner_class = declaring_class, .function_index = fn_idx };
    try self.frames[stop_frame].ensureLocals(self.allocator, 1);
    self.frames[stop_frame].localsSlice()[0] = receiver;
    const res = try executeInternalBounded(self, chunk, null, chunk.functions.items[fn_idx].entry, null, false, stop_frame);
    return if (res == .completed) res.completed else error.InvalidInstruction;
}
pub fn executeInternal(self: anytype, chunk: *const bytecode.Chunk, machine: ?*async_state.Machine, ip_start: usize, next_ip: ?*usize, reset: bool) RuntimeError!ResumableResult {
    return executeInternalBounded(self, chunk, machine, ip_start, next_ip, reset, 0);
}

fn executeInternalBounded(self: anytype, chunk: *const bytecode.Chunk, machine: ?*async_state.Machine, ip_start: usize, next_ip: ?*usize, reset: bool, stop_frame: usize) RuntimeError!ResumableResult {
    const prev_chunk = self.active_chunk;
    self.active_chunk = chunk;
    defer self.active_chunk = prev_chunk;
    const verified = (prev_chunk == chunk) or (self.cooperative and self.task_program != null and chunk == &self.task_program.?.chunk);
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
        self.clearErrorDetail();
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
    const has_hooks = self.cooperative or self.debugger != null or self.metrics.enabled;
    if (!has_hooks) return executeLoop(true, self, chunk, machine, ip_start, next_ip, stop_frame);
    return executeLoop(false, self, chunk, machine, ip_start, next_ip, stop_frame);
}

inline fn tickSafepoint(self: anytype, ticks: *u16) RuntimeError!void {
    if (ticks.* == 0) {
        if (self.collector.shouldCollect()) try runGcSafepoint(self);
        ticks.* = 4095;
    } else ticks.* -= 1;
}

fn executeLoop(comptime fast: bool, self: anytype, chunk: *const bytecode.Chunk, machine: ?*async_state.Machine, ip_start: usize, next_ip: ?*usize, stop_frame: usize) RuntimeError!ResumableResult {
    var ip: usize = ip_start;
    const code = chunk.code.items;
    const code_len = code.len;
    const floats = chunk.floats.items;
    const functions = chunk.functions.items;
    const range_loops = chunk.range_loops.items;
    const iter_loops = chunk.iter_loops.items;
    var safepoint_ticks: u16 = 4095;
    var quantum: usize = 0;
    while (ip < code_len) : (ip += 1) {
        errdefer {
            self.fault_ip = ip;
            if (fast) rebuildTraceFromFrames(self, chunk, ip) else if (self.trace_count > 0) self.trace[self.trace_count - 1].instruction = ip;
        }
        if (!fast) {
            if (!is_freestanding) {
                if (self.cooperative and try task_suspension.poll(self, &ip, next_ip, &quantum)) return .{ .suspended = Value.nil() };
            }
            if (self.debugger) |debugger| {
                try runGcSafepoint(self);
                const dbg_loc = if (ip < chunk.source_map.items.len) chunk.source_map.items[ip] else bytecode.SourceLocation{ .start_offset = 0, .end_offset = 0, .line = 0, .column = 0 };
                if (debugger.onInstructionAt(ip, self.frame_top, dbg_loc.line, dbg_loc.source_id)) return error.DebuggerPaused;
            }
            self.fault_ip = ip;
            if (self.trace_count > 0) self.trace[self.trace_count - 1].instruction = ip;
            self.metrics.record();
        }

        const instruction_result: RuntimeError!void = blk: {
            sw: switch (code[ip].op) {
                .constant => {
                    const opnd = code[ip].operand;
                    if (self.stack_top < self.stack.len and opnd >= Value.min_int and opnd <= Value.max_int) {
                        self.stack[self.stack_top] = Value.fromInt(opnd);
                        self.stack_top += 1;
                        if (fast) {
                            ip += 1;
                            if (ip < code_len) continue :sw code[ip].op;
                        }
                        break :blk {};
                    }
                    try state_helpers.push(self, try integer(opnd));
                },
                .load_local => {
                    const opnd = code[ip].operand;
                    const locals = self.frames[self.frame_top].localsSlice();
                    if (opnd >= 0) {
                        const slot: usize = @intCast(opnd);
                        if (slot < locals.len) {
                            const val = locals[slot];
                            if (val.handleKind() != .cell and self.stack_top < self.stack.len) {
                                self.stack[self.stack_top] = val;
                                self.stack_top += 1;
                                if (fast) {
                                    ip += 1;
                                    if (ip < code_len) continue :sw code[ip].op;
                                }
                                break :blk {};
                            }
                        }
                    }
                    try frame_access.loadLocal(RuntimeError, self, opnd);
                },
                .store_local, .store_local_pop => |s_op| {
                    const opnd = code[ip].operand;
                    if (opnd >= 0 and self.stack_top > 0) {
                        const slot: usize = @intCast(opnd);
                        const locals = self.frames[self.frame_top].localsSlice();
                        if (slot < locals.len and locals[slot].handleKind() != .cell) {
                            locals[slot] = self.stack[self.stack_top - 1];
                            if (s_op == .store_local_pop) self.stack_top -= 1;
                            if (fast) {
                                ip += 1;
                                if (ip < code_len) continue :sw code[ip].op;
                            }
                            break :blk {};
                        }
                    }
                    try frame_access.storeLocal(RuntimeError, self, opnd);
                    if (s_op == .store_local_pop) self.stack_top -= 1;
                },
                .add_local_int => {
                    const opnd = code[ip].operand;
                    if (opnd >= 0) {
                        const slot: usize = @intCast(opnd >> 8);
                        const delta: i8 = @bitCast(@as(u8, @truncate(@as(u64, @intCast(opnd)))));
                        const locals = self.frames[self.frame_top].localsSlice();
                        if (slot < locals.len and locals[slot].isInt()) {
                            const sum = locals[slot].asInt() + delta;
                            if (sum >= Value.min_int and sum <= Value.max_int) {
                                locals[slot] = Value.fromInt(sum);
                                if (fast) {
                                    ip += 1;
                                    if (ip < code_len) continue :sw code[ip].op;
                                }
                                break :blk {};
                            }
                        }
                    }
                    try range_operations.addLocalIntSlow(RuntimeError, self, opnd, &ip);
                },
                .pop => {
                    if (self.stack_top > 0) {
                        self.stack_top -= 1;
                        if (fast) {
                            ip += 1;
                            if (ip < code_len) continue :sw code[ip].op;
                        }
                        break :blk {};
                    }
                    try stack_operations.discard(RuntimeError, self);
                },
                .add, .subtract, .multiply, .divide, .modulo => |bin_op| {
                    if (self.stack_top >= 2) {
                        const lhs = self.stack[self.stack_top - 2];
                        const rhs = self.stack[self.stack_top - 1];
                        if (lhs.isInt() and rhs.isInt()) {
                            const a = lhs.asInt();
                            const b = rhs.asInt();
                            const res_opt: ?i64 = switch (bin_op) {
                                .add => a + b,
                                .subtract => a - b,
                                .multiply => blk_m: {
                                    const m = @mulWithOverflow(a, b);
                                    break :blk_m if (m[1] == 0) m[0] else null;
                                },
                                .divide => if (b != 0) @divTrunc(a, b) else null,
                                .modulo => if (b != 0) @rem(a, b) else null,
                                else => unreachable,
                            };
                            if (res_opt) |r| {
                                if (r >= Value.min_int and r <= Value.max_int) {
                                    self.stack[self.stack_top - 2] = Value.fromInt(r);
                                    self.stack_top -= 1;
                                    if (fast) {
                                        ip += 1;
                                        if (ip < code_len) continue :sw code[ip].op;
                                    }
                                    break :blk {};
                                }
                            }
                        } else if (lhs.isFloat() and rhs.isFloat() and bin_op != .modulo) {
                            const a = lhs.asFloat();
                            const b = rhs.asFloat();
                            const res_opt: ?f64 = switch (bin_op) {
                                .add => a + b,
                                .subtract => a - b,
                                .multiply => a * b,
                                .divide => if (b != 0.0) a / b else null,
                                else => null,
                            };
                            if (res_opt) |r| {
                                self.stack[self.stack_top - 2] = Value.fromFloat(r);
                                self.stack_top -= 1;
                                if (fast) {
                                    ip += 1;
                                    if (ip < code_len) continue :sw code[ip].op;
                                }
                                break :blk {};
                            }
                        }
                    }
                    if (bin_op == .modulo) {
                        _ = try arithmetic_operations.modulo(RuntimeError, self, &ip);
                    } else {
                        try arithmetic_operations.binary(RuntimeError, self, bin_op, &ip);
                    }
                },
                .less, .less_equal, .greater, .greater_equal, .equal, .not_equal => |cmp_op| {
                    if (self.stack_top >= 2) {
                        const lhs = self.stack[self.stack_top - 2];
                        const rhs = self.stack[self.stack_top - 1];
                        const res_opt: ?bool = if (lhs.isInt() and rhs.isInt()) switch (cmp_op) {
                            .less => lhs.asInt() < rhs.asInt(),
                            .less_equal => lhs.asInt() <= rhs.asInt(),
                            .greater => lhs.asInt() > rhs.asInt(),
                            .greater_equal => lhs.asInt() >= rhs.asInt(),
                            .equal => lhs.asInt() == rhs.asInt(),
                            .not_equal => lhs.asInt() != rhs.asInt(),
                            else => unreachable,
                        } else if (lhs.isFloat() and rhs.isFloat() and cmp_op != .equal and cmp_op != .not_equal) switch (cmp_op) {
                            .less => lhs.asFloat() < rhs.asFloat(),
                            .less_equal => lhs.asFloat() <= rhs.asFloat(),
                            .greater => lhs.asFloat() > rhs.asFloat(),
                            .greater_equal => lhs.asFloat() >= rhs.asFloat(),
                            else => unreachable,
                        } else null;
                        if (res_opt) |res| {
                            self.stack[self.stack_top - 2] = Value.fromBool(res);
                            self.stack_top -= 1;
                            if (fast) {
                                ip += 1;
                                if (ip < code_len) continue :sw code[ip].op;
                            }
                            break :blk {};
                        }
                    }
                    try arithmetic_operations.compare(RuntimeError, self, cmp_op, &ip);
                },
                .jump => {
                    const opnd = code[ip].operand;
                    if (opnd >= 0 and opnd < @as(i64, @intCast(code_len))) {
                        const target: usize = @intCast(opnd);
                        if (fast) {
                            if (target <= ip) try tickSafepoint(self, &safepoint_ticks);
                            ip = target;
                            continue :sw code[ip].op;
                        }
                        if (target > 0) {
                            ip = target - 1;
                            break :blk {};
                        }
                    }
                    try control_flow.jump(RuntimeError, opnd, &ip, code_len);
                },
                .jump_if_false, .jump_if_true => |j_op| {
                    const opnd = code[ip].operand;
                    if (self.stack_top > 0 and opnd >= 0 and opnd < @as(i64, @intCast(code_len))) {
                        const cond = @import("conversions.zig").isTruthy(self, self.stack[self.stack_top - 1]);
                        self.stack_top -= 1;
                        const take = if (j_op == .jump_if_true) cond else !cond;
                        const target: usize = @intCast(opnd);
                        if (fast) {
                            if (take and target <= ip) try tickSafepoint(self, &safepoint_ticks);
                            ip = if (take) target else ip + 1;
                            if (ip < code_len) continue :sw code[ip].op;
                            break :blk {};
                        }
                        if (take) {
                            if (target > 0) {
                                ip = target - 1;
                                break :blk {};
                            }
                            try control_flow.jump(RuntimeError, opnd, &ip, code_len);
                        }
                        break :blk {};
                    }
                    if (j_op == .jump_if_false) {
                        try control_flow.jumpIfFalse(RuntimeError, self, opnd, &ip, code_len);
                    } else {
                        if (self.stack_top == 0) return error.StackUnderflow;
                        const cond = @import("conversions.zig").isTruthy(self, self.stack[self.stack_top - 1]);
                        self.stack_top -= 1;
                        if (cond) try control_flow.jump(RuntimeError, opnd, &ip, code_len);
                    }
                },
                .jump_if_lt, .jump_if_le, .jump_if_gt, .jump_if_ge, .jump_if_not_lt, .jump_if_not_le, .jump_if_not_gt, .jump_if_not_ge => |jb_op| {
                    const opnd = code[ip].operand;
                    if (self.stack_top >= 2 and opnd >= 0 and opnd < @as(i64, @intCast(code_len))) {
                        const lhs = self.stack[self.stack_top - 2];
                        const rhs = self.stack[self.stack_top - 1];
                        const take_opt: ?bool = if (lhs.isInt() and rhs.isInt()) switch (jb_op) {
                            .jump_if_lt => lhs.asInt() < rhs.asInt(),
                            .jump_if_le => lhs.asInt() <= rhs.asInt(),
                            .jump_if_gt => lhs.asInt() > rhs.asInt(),
                            .jump_if_ge => lhs.asInt() >= rhs.asInt(),
                            .jump_if_not_lt => !(lhs.asInt() < rhs.asInt()),
                            .jump_if_not_le => !(lhs.asInt() <= rhs.asInt()),
                            .jump_if_not_gt => !(lhs.asInt() > rhs.asInt()),
                            .jump_if_not_ge => !(lhs.asInt() >= rhs.asInt()),
                            else => unreachable,
                        } else if (lhs.isFloat() and rhs.isFloat()) switch (jb_op) {
                            .jump_if_lt => lhs.asFloat() < rhs.asFloat(),
                            .jump_if_le => lhs.asFloat() <= rhs.asFloat(),
                            .jump_if_gt => lhs.asFloat() > rhs.asFloat(),
                            .jump_if_ge => lhs.asFloat() >= rhs.asFloat(),
                            .jump_if_not_lt => !(lhs.asFloat() < rhs.asFloat()),
                            .jump_if_not_le => !(lhs.asFloat() <= rhs.asFloat()),
                            .jump_if_not_gt => !(lhs.asFloat() > rhs.asFloat()),
                            .jump_if_not_ge => !(lhs.asFloat() >= rhs.asFloat()),
                            else => unreachable,
                        } else null;
                        if (take_opt) |take| {
                            self.stack_top -= 2;
                            const target: usize = @intCast(opnd);
                            if (fast) {
                                if (take and target <= ip) try tickSafepoint(self, &safepoint_ticks);
                                ip = if (take) target else ip + 1;
                                if (ip < code_len) continue :sw code[ip].op;
                                break :blk {};
                            }
                            if (take) {
                                if (target > 0) {
                                    ip = target - 1;
                                    break :blk {};
                                }
                                try control_flow.jump(RuntimeError, opnd, &ip, code_len);
                            }
                            break :blk {};
                        }
                    }
                    try range_operations.compareBranchSlow(RuntimeError, self, jb_op, opnd, &ip, code_len);
                },
                .for_range_next => {
                    const info = range_loops[@intCast(code[ip].operand)];
                    if (range_operations.rangeStep(RuntimeError, self, info, true) catch |err| break :blk err) {
                        if (fast) {
                            ip += 1;
                            if (ip < code_len) continue :sw code[ip].op;
                        }
                    } else if (fast) {
                        ip = info.exit_ip;
                        if (ip < code_len) continue :sw code[ip].op;
                    } else ip = @as(usize, info.exit_ip) - 1;
                },
                .for_range_back => {
                    const info = range_loops[@intCast(code[ip].operand)];
                    const locals = self.frames[self.frame_top].localsSlice();
                    const cur_v = locals[info.current_slot];
                    const lim_v = locals[info.limit_slot];
                    const step_v = locals[info.step_slot];
                    if (cur_v.isInt() and lim_v.isInt() and step_v.isInt() and locals[info.target_slot].handleKind() != .cell) {
                        const cur = cur_v.asInt();
                        const lim = lim_v.asInt();
                        const inc = step_v.asInt();
                        if (inc == 0) break :blk error.DivisionByZero;
                        if (if (inc > 0) cur < lim else cur > lim) {
                            const next = cur + inc;
                            if (next >= Value.min_int and next <= Value.max_int) {
                                locals[info.target_slot] = cur_v;
                                locals[info.current_slot] = Value.fromInt(next);
                                if (fast) {
                                    try tickSafepoint(self, &safepoint_ticks);
                                    ip = info.body_ip;
                                    continue :sw code[ip].op;
                                }
                                ip = @as(usize, info.body_ip) - 1;
                                break :blk {};
                            }
                        } else {
                            if (fast) {
                                ip += 1;
                                if (ip < code_len) continue :sw code[ip].op;
                            }
                            break :blk {};
                        }
                    }
                    if (range_operations.rangeStep(RuntimeError, self, info, false) catch |err| break :blk err) {
                        if (fast) {
                            ip = info.body_ip;
                            continue :sw code[ip].op;
                        }
                        ip = @as(usize, info.body_ip) - 1;
                    }
                },
                .for_iter_next => {
                    const info = iter_loops[@intCast(code[ip].operand)];
                    if (range_operations.iterStep(RuntimeError, self, info, true) catch |err| break :blk err) {
                        if (fast) {
                            ip += 1;
                            if (ip < code_len) continue :sw code[ip].op;
                        }
                    } else if (fast) {
                        ip = info.exit_ip;
                        if (ip < code_len) continue :sw code[ip].op;
                    } else ip = @as(usize, info.exit_ip) - 1;
                },
                .for_iter_back => {
                    const info = iter_loops[@intCast(code[ip].operand)];
                    const locals = self.frames[self.frame_top].localsSlice();
                    if (locals[info.target_slot].handleKind() != .cell) {
                        const col = locals[info.collection_slot];
                        const idx_v = locals[info.index_slot];
                        if (idx_v.isInt() and idx_v.asInt() >= 0) {
                            const idx_i = idx_v.asInt();
                            if (info.mode == .auto) {
                                if (value_runtime.arraySlot(col)) |slot| {
                                    if (slot < self.array_count) {
                                        const arr = self.arrays[slot];
                                        const pos: usize = @intCast(idx_i);
                                        if (pos < arr.len) {
                                            locals[info.target_slot] = arr.items[pos];
                                            locals[info.index_slot] = Value.fromInt(@intCast(pos + 1));
                                            if (fast) {
                                                try tickSafepoint(self, &safepoint_ticks);
                                                ip = info.body_ip;
                                                continue :sw code[ip].op;
                                            }
                                            ip = @as(usize, info.body_ip) - 1;
                                            break :blk {};
                                        }
                                        if (fast) {
                                            ip += 1;
                                            if (ip < code_len) continue :sw code[ip].op;
                                        }
                                        break :blk {};
                                    }
                                } else if (col.handleKind() == .string) {
                                    const s_slot = col.handleIndex().?;
                                    if (s_slot < self.strings.items.len) {
                                        const bytes = self.strings.items[s_slot].bytes;
                                        const pos: usize = @intCast(idx_i);
                                        if (pos < bytes.len and bytes[pos] < 0x80) {
                                            locals[info.target_slot] = Value.fromInt(bytes[pos]);
                                            locals[info.index_slot] = Value.fromInt(@intCast(pos + 1));
                                            if (fast) {
                                                try tickSafepoint(self, &safepoint_ticks);
                                                ip = info.body_ip;
                                                continue :sw code[ip].op;
                                            }
                                            ip = @as(usize, info.body_ip) - 1;
                                            break :blk {};
                                        }
                                    }
                                }
                            }
                            if (col.handleKind() == .dictionary) {
                                const d_slot = col.handleIndex().?;
                                if (d_slot < self.dict_count) {
                                    const d = self.dicts[d_slot];
                                    var pos: usize = @intCast(idx_i);
                                    const occ = d.occupied;
                                    while (pos < occ.len and !occ[pos]) : (pos += 1) {}
                                    if (pos < occ.len) {
                                        locals[info.target_slot] = if (info.mode == .dict_values) d.values[pos] else d.keys[pos];
                                        locals[info.index_slot] = Value.fromInt(@intCast(pos + 1));
                                        if (fast) {
                                            try tickSafepoint(self, &safepoint_ticks);
                                            ip = info.body_ip;
                                            continue :sw code[ip].op;
                                        }
                                        ip = @as(usize, info.body_ip) - 1;
                                        break :blk {};
                                    }
                                    if (fast) {
                                        ip += 1;
                                        if (ip < code_len) continue :sw code[ip].op;
                                    }
                                    break :blk {};
                                }
                            }
                        }
                    }
                    if (try range_operations.iterStep(RuntimeError, self, info, false)) {
                        if (fast) {
                            ip = info.body_ip;
                            continue :sw code[ip].op;
                        }
                        ip = @as(usize, info.body_ip) - 1;
                    }
                },
                .host_call => {
                    const opnd = code[ip].operand;
                    if (is_freestanding) {
                        @import("wasm_host_calls.zig").invoke(self, opnd) catch |err| break :blk err;
                    } else if (@import("host_calls.zig").invoke(self, opnd, ip, next_ip) catch |err| break :blk err) {
                        return .{ .suspended = Value.nil() };
                    }
                    if (self.collector.external_bytes >= self.collector.byte_threshold) try runGcSafepoint(self);
                },
                .halt => {
                    const value = if (self.stack_top == 0) Value.nil() else self.stack[self.stack_top - 1];
                    if (machine) |state| state.complete(value) catch |err| return machineError(err);
                    return .{ .completed = value };
                },
                .suspend_point => {
                    if (machine) |state| {
                        const value = if (self.stack_top == 0) Value.nil() else self.stack[self.stack_top - 1];
                        state.yieldValue(ip, @intCast(@max(code[ip].operand, 0)), value) catch |err| return machineError(err);
                        if (next_ip) |resume_ip| resume_ip.* = ip + 1;
                        return .{ .suspended = value };
                    }
                },
                .make_float => {
                    const opnd = code[ip].operand;
                    if (opnd >= 0 and opnd < @as(i64, @intCast(floats.len)) and self.stack_top < self.stack.len) {
                        self.stack[self.stack_top] = Value.fromFloat(floats[@intCast(opnd)]);
                        self.stack_top += 1;
                        if (fast) {
                            ip += 1;
                            if (ip < code_len) continue :sw code[ip].op;
                        }
                        break :blk {};
                    }
                    if (opnd < 0 or opnd >= @as(i64, @intCast(floats.len))) return error.InvalidInstruction;
                    try state_helpers.push(self, Value.fromFloat(floats[@intCast(opnd)]));
                },
                .true_value => try state_helpers.push(self, Value.fromBool(true)),
                .false_value => try state_helpers.push(self, Value.fromBool(false)),
                .none_value => try state_helpers.push(self, Value.nil()),
                .make_string => try string_construction.string(RuntimeError, self, code[ip].operand, chunk.strings.items),
                .make_exception => try construction.exception(RuntimeError, self),
                .make_format => try string_construction.format(RuntimeError, self, code[ip].operand, chunk.formats.items),
                .make_function => {
                    const opnd = code[ip].operand;
                    if (opnd < 0 or opnd >= @as(i64, @intCast(functions.len))) return error.InvalidFunction;
                    try state_helpers.push(self, try makeHandle(.function, @intCast(opnd)));
                },
                .make_instance => try construction.instance(RuntimeError, self, code[ip].operand, chunk.classes.items.len),
                .get_property => try collection_access.getProperty(RuntimeError, self, code[ip].operand),
                .set_property => try collection_access.setProperty(RuntimeError, self, code[ip].operand),
                .load_local_ref => try frame_access.loadLocalRef(RuntimeError, self, code[ip].operand),
                .load_capture => try frame_access.loadCapture(RuntimeError, self, code[ip].operand),
                .load_capture_ref => try frame_access.loadCaptureRef(RuntimeError, self, code[ip].operand),
                .store_capture => try frame_access.storeCapture(RuntimeError, self, code[ip].operand),
                .make_closure => try construction.closure(RuntimeError, self, code[ip].operand, functions),
                .box_dynamic => {},
                .unbox_integer, .guard_integer, .guard_float, .guard_boolean, .guard_string => |g_op| {
                    if (self.stack_top > 0) {
                        const top = self.stack[self.stack_top - 1];
                        const ok = switch (g_op) {
                            .unbox_integer, .guard_integer => top.isInt(),
                            .guard_float => top.isFloat(),
                            .guard_boolean => top.isBool(),
                            .guard_string => top.handleKind() == .string,
                            else => unreachable,
                        };
                        if (ok) {
                            if (fast) {
                                ip += 1;
                                if (ip < code_len) continue :sw code[ip].op;
                            }
                            break :blk {};
                        }
                    }
                    switch (g_op) {
                        .unbox_integer, .guard_integer => stack_operations.guardInteger(RuntimeError, self) catch |err| break :blk err,
                        .guard_float => stack_operations.guardFloat(RuntimeError, self) catch |err| break :blk err,
                        .guard_boolean => stack_operations.guardBoolean(RuntimeError, self) catch |err| break :blk err,
                        .guard_string => stack_operations.guardString(RuntimeError, self) catch |err| break :blk err,
                        else => unreachable,
                    }
                },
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
                    const opnd = code[ip].operand;
                    if (opnd < 0) return error.InvalidInstruction;
                    const arity: usize = @intCast(opnd);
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
                .make_array, .make_tuple, .make_set => |col_op| try construction.collection(RuntimeError, self, code[ip].operand, col_op == .make_tuple, col_op == .make_set),
                .make_dict => try construction.dictionary(RuntimeError, self, code[ip].operand),
                .index => collection_access.index(RuntimeError, self) catch |err| break :blk err,
                .slice => slicing.slice(RuntimeError, self) catch |err| break :blk err,
                .store_index => collection_mutation.storeIndex(RuntimeError, self) catch |err| break :blk err,
                .length => try value_operations.length(RuntimeError, self),
                .iterable => try value_operations.iterable(RuntimeError, self),
                .type_query => try value_operations.typeQuery(RuntimeError, self),
                .string_lower, .string_upper, .string_strip => |str_op| try string_operations.transform(RuntimeError, self, if (str_op == .string_lower) .lower else if (str_op == .string_upper) .upper else .strip),
                .string_find => try string_operations.find(RuntimeError, self),
                .string_replace => try string_operations.replace(RuntimeError, self),
                .string_split => try string_operations.split(RuntimeError, self),
                .string_join => try string_operations.join(RuntimeError, self),
                .append_collection => try collection_mutation.append(RuntimeError, self),
                .insert_collection => try collection_mutation.insert(RuntimeError, self),
                .remove_collection => try collection_mutation.remove(RuntimeError, self),
                .contains_collection => try collection_mutation.contains(RuntimeError, self),
                .clear_collection => try collection_mutation.clear(RuntimeError, self),
                .pop_collection => collection_mutation.pop(RuntimeError, self, code[ip].operand) catch |err| break :blk err,
                .count_collection => try collection_mutation.count(RuntimeError, self),
                .reverse_collection, .sort_collection => |rs_op| try collection_mutation.reverseOrSort(RuntimeError, self, rs_op == .reverse_collection),
                .dict_get, .dict_contains => |dict_op| try collection_access.dictGetOrContains(RuntimeError, self, chunk, dict_op == .dict_contains, &ip),
                .dict_put => try collection_mutation.dictPut(RuntimeError, self),
                .dict_remove => try collection_mutation.dictRemove(RuntimeError, self),
                .dict_keys, .dict_values, .dict_items => |dv_op| try collection_views.dictView(RuntimeError, self, dv_op),
                .set_union, .set_intersection, .set_difference => |set_op| try collection_mutation.setOperation(RuntimeError, self, set_op == .set_union, set_op == .set_intersection),
                .range_condition => try range_operations.condition(RuntimeError, self),
                .range_step => try range_operations.step(RuntimeError, self, code[ip].operand),
                .dup => try stack_operations.duplicate(RuntimeError, self),
                .raise_value => try exceptions.raiseValue(RuntimeError, self, &ip, code_len),
                .exception_match => try exceptions.matchType(self, chunk),
                .print => try @import("conversions.zig").printTop(self, is_freestanding),
                .negate => try stack_operations.negate(RuntimeError, self),
                .not => try stack_operations.logicalNot(RuntimeError, self),
                .call => {
                    const opnd = code[ip].operand;
                    if (fast and opnd >= 0) {
                        const fn_idx: usize = @intCast(opnd);
                        if (fn_idx < functions.len and self.frame_top + 1 < self.frames.len) {
                            const function = &functions[fn_idx];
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
                                try tickSafepoint(self, &safepoint_ticks);
                                ip = function.entry;
                                continue :sw code[ip].op;
                            }
                        }
                    }
                    try doCall(self, .call, chunk, opnd, &ip);
                },
                .tail_call => {
                    const opnd = code[ip].operand;
                    if (fast and opnd >= 0 and self.frame_top > 0) {
                        const fn_idx: usize = @intCast(opnd);
                        if (fn_idx < functions.len) {
                            const function = &functions[fn_idx];
                            const frame = &self.frames[self.frame_top];
                            if (frame.heap_locals.len == 0 and self.stack_top >= function.arity and function.arity <= @import("frames.zig").inline_local_capacity and function.entry > 0 and (self.handlers.items.len == 0 or self.handlers.items[self.handlers.items.len - 1].frame_top < self.frame_top)) {
                                const arg_base = self.stack_top - function.arity;
                                for (0..function.arity) |i| frame.inline_locals[i] = self.stack[arg_base + i];
                                frame.local_count = function.arity;
                                frame.captures = &.{};
                                frame.owner_class = null;
                                frame.function_index = fn_idx;
                                self.stack_top = frame.base;
                                try tickSafepoint(self, &safepoint_ticks);
                                ip = function.entry;
                                continue :sw code[ip].op;
                            }
                        }
                    }
                    try range_operations.tailCallSlow(RuntimeError, self, chunk, opnd, &ip);
                },
                .return_value => {
                    if (fast and self.frame_top > stop_frame and self.stack_top > 0 and (self.handlers.items.len == 0 or self.handlers.items[self.handlers.items.len - 1].frame_top < self.frame_top)) {
                        const frame = &self.frames[self.frame_top];
                        if (frame.heap_locals.len == 0) {
                            const ret_val = self.stack[self.stack_top - 1];
                            const old_base = frame.base;
                            const return_ip = frame.return_ip;
                            frame.local_count = 0;
                            frame.closure_handle = Value.nil();
                            self.frame_top -= 1;
                            self.stack_top = old_base + 1;
                            self.stack[old_base] = ret_val;
                            ip = return_ip + 1;
                            if (ip < code_len) continue :sw code[ip].op;
                            break :blk {};
                        }
                    }
                    if (try control_flow.returnValue(RuntimeError, self, &ip, stop_frame)) |value| {
                        if (machine) |state| state.complete(value) catch |err| return machineError(err);
                        return .{ .completed = value };
                    }
                },
                .logic_and, .logic_or => |logic_op| try arithmetic_operations.compare(RuntimeError, self, logic_op, &ip),
                .try_begin => try exceptions.begin(RuntimeError, self, code[ip].operand, code_len),
                .try_end => exceptions.end(self),
                .call_method => try doCall(self, .call_method, chunk, code[ip].operand, &ip),
                .call_super => try doCall(self, .call_super, chunk, code[ip].operand, &ip),
                .call_value => try doCall(self, .call_value, chunk, code[ip].operand, &ip),
            }
            break :blk {};
        };
        instruction_result catch |err| {
            self.fault_ip = ip;
            if (fast) rebuildTraceFromFrames(self, chunk, ip) else if (self.trace_count > 0) self.trace[self.trace_count - 1].instruction = ip;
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
