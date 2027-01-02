const std = @import("std");
const config = @import("kirana_config");
const Value = @import("kirana_vm_value").Value;
const Error = @import("errors.zig").RuntimeError;
const state = @import("state_helpers.zig");
const tasks = @import("tasks.zig");
const shared = @import("shared_channel.zig");
const io_runtime = @import("host_io.zig");
const storage = @import("object_storage.zig");
const collections = @import("kirana_vm_collections");

pub fn invoke(vm: anytype, operand: i64, ip: usize, next_ip: ?*usize) Error!bool {
    if (operand < 0) return error.InvalidInstruction;
    const index: usize = @intCast(@divTrunc(operand, 256));
    const count: usize = @intCast(@mod(operand, 256));
    if (index >= config.host_builtins.len or count != config.host_builtins[index].arguments or vm.stack_top < count) return error.InvalidInstruction;
    const id: config.HostBuiltin = @fromBackingInt(@intCast(index));
    const args = vm.stack[vm.stack_top - count .. vm.stack_top];
    var result: Value = undefined;
    if (id == .task_wait_timeout) {
        result = (try @import("task_suspension.zig").waitTimeout(vm, args, ip)) orelse {
            (next_ip orelse return error.InvalidInstruction).* = ip;
            return true;
        };
    } else if (id == .channel_send or id == .channel_recv or id == .channel_close or id == .channel_send_timeout or id == .channel_recv_timeout) {
        result = (try shared.operate(vm, id, args, ip)) orelse {
            (next_ip orelse return error.InvalidInstruction).* = ip;
            return true;
        };
    } else if (vm.cooperative and config.host_builtins[index].blocking) {
        if (vm.pending_io) |future| {
            if (!future.ready.isSet()) {
                vm.task_waiting = future;
                (next_ip orelse return error.InvalidInstruction).* = ip;
                return true;
            }
            if (vm.pending_io_ip == ip) {
                result = tasks.consume(vm, future) catch |err| {
                    future.destroy();
                    vm.pending_io = null;
                    return err;
                };
                future.destroy();
                vm.pending_io = null;
            } else {
                future.awaitReady(vm.task_scheduler.?);
                future.destroy();
                vm.pending_io = null;
                try io_runtime.start(vm, id, args, ip);
                vm.task_waiting = vm.pending_io;
                (next_ip orelse return error.InvalidInstruction).* = ip;
                return true;
            }
        } else {
            try io_runtime.start(vm, id, args, ip);
            vm.task_waiting = vm.pending_io;
            (next_ip orelse return error.InvalidInstruction).* = ip;
            return true;
        }
    } else result = try perform(vm, id, args);
    vm.stack_top -= count;
    try state.push(vm, result);
    return false;
}

fn text(vm: anytype, value: Value) Error![]const u8 {
    return vm.stringSlice(value) orelse error.TypeGuardFailed;
}
fn path(vm: anytype, value: Value) Error![]const u8 {
    const bytes = try text(vm, value);
    if (bytes.len > 32768 or std.mem.indexOfScalar(u8, bytes, 0) != null) return error.IoError;
    return bytes;
}
pub fn perform(vm: anytype, id: config.HostBuiltin, args: []const Value) Error!Value {
    switch (id) {
        .task_cancel => {
            try tasks.cancel(vm, args[0]);
            return Value.nil();
        },
        .task_release => {
            try tasks.release(vm, args[0]);
            return Value.nil();
        },
        .task_done => return Value.fromBool((try tasks.resolve(vm, args[0])).ready.isSet()),
        .channel_create => {
            if (!args[0].isInt() or args[0].asInt() <= 0) return error.TypeGuardFailed;
            const channel = try shared.Shared.create(@intCast(args[0].asInt()));
            defer channel.release();
            return shared.attach(vm, channel);
        },
        .channel_send, .channel_recv, .channel_close, .channel_send_timeout, .channel_recv_timeout => return (try shared.operate(vm, id, args, 0)).?,
        .task_wait_timeout => return (try @import("task_suspension.zig").waitTimeout(vm, args, 0)).?,
        .read_text => {
            const contents = std.Io.Dir.cwd().readFileAlloc(try io_runtime.runtime(vm), try path(vm, args[0]), vm.allocator, .limited(8 * 1024 * 1024)) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.IoError;
            defer vm.allocator.free(contents);
            if (!std.unicode.utf8ValidateSlice(contents)) return error.InvalidUtf8;
            return state.internString(vm, contents);
        },
        .write_text => {
            const contents = try text(vm, args[1]);
            if (contents.len > 8 * 1024 * 1024) return error.StringTooLong;
            if (!std.unicode.utf8ValidateSlice(contents)) return error.InvalidUtf8;
            std.Io.Dir.cwd().writeFile(try io_runtime.runtime(vm), .{ .sub_path = try path(vm, args[0]), .data = contents }) catch return error.IoError;
            return Value.nil();
        },
        .path_join => {
            const joined = std.fs.path.join(vm.allocator, &.{ try path(vm, args[0]), try path(vm, args[1]) }) catch return error.OutOfMemory;
            defer vm.allocator.free(joined);
            return state.internString(vm, joined);
        },
        .path_basename => return state.internString(vm, std.fs.path.basename(try path(vm, args[0]))),
        .path_dirname => return state.internString(vm, std.fs.path.dirname(try path(vm, args[0])) orelse "."),
        .clock_mono, .clock_wall => {
            const clock: std.Io.Clock = if (id == .clock_mono) .awake else .real;
            const milliseconds = @divTrunc(std.Io.Clock.now(clock, try io_runtime.runtime(vm)).nanoseconds, std.time.ns_per_ms);
            if (milliseconds > Value.max_int or milliseconds < Value.min_int) return error.IntegerOutOfRange;
            return Value.fromInt(@intCast(milliseconds));
        },
        .json_encode => return @import("json_runtime.zig").encode(vm, args[0]),
        .json_decode => return @import("json_runtime.zig").decode(vm, try text(vm, args[0])),
        .bytes_encode => {
            const bytes = try text(vm, args[0]);
            if (!std.unicode.utf8ValidateSlice(bytes)) return error.InvalidUtf8;
            const transaction = @import("allocation_transaction.zig").Snapshot.begin(vm);
            errdefer transaction.rollback(vm);
            const slot = try storage.newArray(vm);
            for (bytes) |byte| try collections.append(vm.arrays[slot], Value.fromInt(byte));
            return Value.fromHandle(.array, slot) catch return error.InvalidInstruction;
        },
        .bytes_decode => {
            if (args[0].handleKind() != .array and args[0].handleKind() != .tuple) return error.TypeGuardFailed;
            if (storage.objectPointer(vm, args[0]) == null) return error.InvalidInstruction;
            const array = vm.arrays[args[0].handleIndex().?];
            if (array.len > 8 * 1024 * 1024) return error.StringTooLong;
            const bytes = vm.allocator.alloc(u8, array.len) catch return error.OutOfMemory;
            defer vm.allocator.free(bytes);
            for (array.items[0..array.len], 0..) |value, i| {
                if (!value.isInt() or value.asInt() < 0 or value.asInt() > 255) return error.TypeGuardFailed;
                bytes[i] = @intCast(value.asInt());
            }
            if (!std.unicode.utf8ValidateSlice(bytes)) return error.InvalidUtf8;
            return state.internString(vm, bytes);
        },
        .log => {
            std.debug.print("[{s}] {s}\n", .{ try text(vm, args[0]), try text(vm, args[1]) });
            return Value.nil();
        },
        .assert_equal => {
            if (!@import("operators.zig").valuesEqual(vm, args[0], args[1], 0)) return error.AssertionFailed;
            return Value.nil();
        },
        .env_get => {
            const name = try text(vm, args[0]);
            const value = vm.environ.getAlloc(vm.allocator, name) catch |err| return if (err == error.EnvironmentVariableMissing) Value.nil() else if (err == error.OutOfMemory) error.OutOfMemory else error.IoError;
            defer vm.allocator.free(value);
            if (!std.unicode.utf8ValidateSlice(value)) return error.InvalidUtf8;
            return state.internString(vm, value);
        },
        .http_send => {
            if (@import("builtin").os.tag == .freestanding) return error.IoError;
            if (!args[0].isInt() or !args[5].isInt()) return error.TypeGuardFailed;
            return @import("http_runtime.zig").clientSend(vm, args[0].asInt(), try text(vm, args[1]), try text(vm, args[2]), try text(vm, args[3]), args[4], args[5].asInt());
        },
        .http_session_open => {
            if (@import("builtin").os.tag == .freestanding) return error.IoError;
            return @import("http_runtime.zig").sessionOpen(vm);
        },
        .http_session_close => {
            if (@import("builtin").os.tag == .freestanding) return error.IoError;
            return @import("http_runtime.zig").sessionClose(args[0]);
        },
        .http_request_method => return state.internString(vm, vm.http_method),
        .http_request_path => return state.internString(vm, vm.http_path),
        .http_request_body => return state.internString(vm, vm.http_body),
        .http_req_headers => {
            if (@import("builtin").os.tag == .freestanding) return error.IoError;
            return @import("http_runtime.zig").requestHeadersDict(vm);
        },
        .http_req_query => {
            if (@import("builtin").os.tag == .freestanding) return error.IoError;
            return @import("http_runtime.zig").requestQueryDict(vm);
        },
        .http_set_header => {
            const name = try text(vm, args[0]);
            const val = try text(vm, args[1]);
            if (name.len == 0 or std.mem.indexOfAny(u8, name, "\r\n:") != null or std.mem.indexOfAny(u8, val, "\r\n") != null) return error.IoError;
            if (std.ascii.eqlIgnoreCase(name, "content-type")) {
                const ct = vm.allocator.dupe(u8, val) catch return error.OutOfMemory;
                if (vm.http_response_content_type) |old| vm.allocator.free(old);
                vm.http_response_content_type = ct;
                return Value.nil();
            }
            const name_dup = vm.allocator.dupe(u8, name) catch return error.OutOfMemory;
            errdefer vm.allocator.free(name_dup);
            const val_dup = vm.allocator.dupe(u8, val) catch return error.OutOfMemory;
            errdefer vm.allocator.free(val_dup);
            vm.http_response_headers.append(vm.allocator, .{ .name = name_dup, .value = val_dup }) catch return error.OutOfMemory;
            return Value.nil();
        },
        .http_respond => {
            if (!args[0].isInt() or args[0].asInt() < 100 or args[0].asInt() > 599) return error.TypeGuardFailed;
            const body = try text(vm, args[1]);
            const copy = vm.allocator.dupe(u8, body) catch return error.OutOfMemory;
            if (vm.http_response) |old| vm.allocator.free(old);
            vm.http_status = @intCast(args[0].asInt());
            vm.http_response = copy;
            return Value.nil();
        },
        .http_respond_json => {
            if (!args[0].isInt() or args[0].asInt() < 100 or args[0].asInt() > 599) return error.TypeGuardFailed;
            const body = try text(vm, args[1]);
            const copy = vm.allocator.dupe(u8, body) catch return error.OutOfMemory;
            errdefer vm.allocator.free(copy);
            const ct = vm.allocator.dupe(u8, "application/json; charset=utf-8") catch return error.OutOfMemory;
            if (vm.http_response) |old| vm.allocator.free(old);
            if (vm.http_response_content_type) |old_ct| vm.allocator.free(old_ct);
            vm.http_status = @intCast(args[0].asInt());
            vm.http_response = copy;
            vm.http_response_content_type = ct;
            return Value.nil();
        },
        .buf_alloc => {
            if (!args[1].isInt()) return error.TypeGuardFailed;
            return @import("buffer_runtime.zig").alloc(vm, try text(vm, args[0]), args[1].asInt());
        },
        .buf_from_str => return @import("buffer_runtime.zig").fromString(vm, try text(vm, args[0])),
        .buf_to_str => return @import("buffer_runtime.zig").toString(vm, args[0]),
        .buf_len => return @import("buffer_runtime.zig").length(vm, args[0]),
        .buf_dtype => return @import("buffer_runtime.zig").dtypeName(vm, args[0]),
        .buf_get => return @import("buffer_runtime.zig").get(vm, args[0], args[1]),
        .buf_set => return @import("buffer_runtime.zig").set(vm, args[0], args[1], args[2]),
        .buf_fill => return @import("buffer_runtime.zig").fill(vm, args[0], args[1]),
        .buf_slice => return @import("buffer_runtime.zig").slice(vm, args[0], args[1], args[2]),
        .buf_concat => return @import("buffer_runtime.zig").concat(vm, args[0], args[1]),
        .buf_sum => return @import("buffer_runtime.zig").sum(vm, args[0]),
        .buf_dot => return @import("buffer_runtime.zig").dot(vm, args[0], args[1]),
        .buf_set_i64_str => return @import("buffer_runtime.zig").setI64Str(vm, args[0], args[1], try text(vm, args[2])),
        .buf_get_i64_str => return @import("buffer_runtime.zig").getI64Str(vm, args[0], args[1]),
        .buf_free => return @import("buffer_runtime.zig").free(vm, args[0]),
        .ffi_open => return @import("ffi_runtime.zig").open(vm, try text(vm, args[0])),
        .ffi_close => return @import("ffi_runtime.zig").close(vm, args[0]),
        .ffi_has_symbol => return @import("ffi_runtime.zig").hasSymbol(vm, args[0], try text(vm, args[1])),
        .ffi_call_i64_1 => return @import("ffi_runtime.zig").callI64_1(vm, args[0], try text(vm, args[1]), args[2]),
        .ffi_call_i64_2 => return @import("ffi_runtime.zig").callI64_2(vm, args[0], try text(vm, args[1]), args[2], args[3]),
        .ffi_call_f64_2 => return @import("ffi_runtime.zig").callF64_2(vm, args[0], try text(vm, args[1]), args[2], args[3]),
        .ffi_call_cstr_i64 => return @import("ffi_runtime.zig").callCStrI64(vm, args[0], try text(vm, args[1]), try text(vm, args[2])),
        .ffi_call_buf_i64 => return @import("ffi_runtime.zig").callBufI64(vm, args[0], try text(vm, args[1]), args[2]),
        .ffi_call_buf_f64 => return @import("ffi_runtime.zig").callBufF64(vm, args[0], try text(vm, args[1]), args[2]),
        .ffi_call_buf2_i64 => return @import("ffi_runtime.zig").callBuf2I64(vm, args[0], try text(vm, args[1]), args[2], args[3]),
        .ffi_ptr_null => return @import("ffi_pointers.zig").ptrNull(),
        .ffi_ptr_is_null => return @import("ffi_pointers.zig").ptrIsNull(args[0]),
        .ffi_ptr_release => return @import("ffi_pointers.zig").ptrRelease(args[0]),
        .ffi_buf_ptr => return @import("ffi_pointers.zig").bufPtr(vm, args[0]),
        .ffi_callback_trampoline => return @import("ffi_pointers.zig").callbackTrampoline(),
        .ffi_poll_event => return @import("ffi_pointers.zig").pollEvent(vm),
        .ffi_call_cstr_0 => return @import("ffi_pointers.zig").callCStr0(vm, args[0], try text(vm, args[1])),
        .ffi_call_ptr_0 => return @import("ffi_pointers.zig").callPtr0(vm, args[0], try text(vm, args[1])),
        .ffi_call_ptr_1 => return @import("ffi_pointers.zig").callPtr1(vm, args[0], try text(vm, args[1]), args[2]),
        .ffi_call_void_ptr => return @import("ffi_pointers.zig").callVoidPtr(vm, args[0], try text(vm, args[1]), args[2]),
        .ffi_call_ptr_i64 => return @import("ffi_pointers.zig").callPtrI64(vm, args[0], try text(vm, args[1]), args[2]),
        .ffi_call_ptr_i64_i64 => return @import("ffi_pointers.zig").callPtrI64I64(vm, args[0], try text(vm, args[1]), args[2], args[3], args[4]),
        .ffi_call_ptr_i64_i64_i64 => return @import("ffi_pointers.zig").callPtrI64I64I64(vm, args[0], try text(vm, args[1]), args[2], args[3], args[4], args[5]),
        .ffi_call_ptr_cstr_i64 => return @import("ffi_pointers.zig").callPtrCStrI64(vm, args[0], try text(vm, args[1]), args[2], try text(vm, args[3])),
        .ffi_call_ptr_cstr_ptr => return @import("ffi_pointers.zig").callPtrCStrPtr(vm, args[0], try text(vm, args[1]), args[2], try text(vm, args[3])),
        .ffi_call_ptr_cstr_i64_i64 => return @import("ffi_pointers.zig").callPtrCStrI64I64(vm, args[0], try text(vm, args[1]), try text(vm, args[2]), args[3], args[4]),
        .ffi_call_ptr_ptr_i64 => return @import("ffi_pointers.zig").callPtrPtrI64(vm, args[0], try text(vm, args[1]), args[2], args[3]),
        .ffi_call_ptr_cstr_cstr_i64 => return @import("ffi_pointers.zig").callPtrCStrCStrI64(vm, args[0], try text(vm, args[1]), args[2], try text(vm, args[3]), try text(vm, args[4])),
        .ffi_call_ptr_i64_cstr_i64 => return @import("ffi_pointers.zig").callPtrI64CStrI64(vm, args[0], try text(vm, args[1]), args[2], args[3], try text(vm, args[4])),
        .ffi_call_ptr_i64_cstr_ret => return @import("ffi_pointers.zig").callPtrI64CStrRet(vm, args[0], try text(vm, args[1]), args[2], args[3]),
        .ffi_call_ptr_buf_i64 => return @import("ffi_pointers.zig").callPtrBufI64(vm, args[0], try text(vm, args[1]), args[2], args[3]),
        .ffi_call_ptr_cb => return @import("ffi_pointers.zig").callPtrCb(vm, args[0], try text(vm, args[1]), args[2], args[3], args[4]),
        .ffi_call_ptr_buf2_i64 => return @import("ffi_pointers.zig").callPtrBuf2I64(vm, args[0], try text(vm, args[1]), args[2], args[3], args[4]),
        .ffi_call_ptr_i64_buf_i64 => return @import("ffi_pointers.zig").callPtrI64BufI64(vm, args[0], try text(vm, args[1]), args[2], args[3], args[4]),
        .ffi_call_ptr_i64_f64_i64 => return @import("ffi_pointers.zig").callPtrI64F64I64(vm, args[0], try text(vm, args[1]), args[2], args[3], args[4]),
        .ffi_call_ptr_i64_f64_ret => return @import("ffi_pointers.zig").callPtrI64F64Ret(vm, args[0], try text(vm, args[1]), args[2], args[3]),
        .ffi_call_ptr_cstr_buf_i64 => return @import("ffi_pointers.zig").callPtrCStrBufI64(vm, args[0], try text(vm, args[1]), args[2], try text(vm, args[3]), args[4]),
        .ffi_call_ptr_cstr_ret => return @import("ffi_pointers.zig").callPtrCStrRet(vm, args[0], try text(vm, args[1]), args[2]),
        .ffi_call_ptr_i64_1 => return @import("ffi_pointers.zig").callPtrI64_1(vm, args[0], try text(vm, args[1]), args[2], args[3]),
        .ffi_call_ptr_i64_i64_i64_buf => return @import("ffi_pointers.zig").callPtrI64I64I64Buf(vm, args[0], try text(vm, args[1]), args[2], args[3], args[4], args[5], args[6]),
        .ffi_call_ptr_i64_f64_f64_f64 => return @import("ffi_pointers.zig").callPtrI64F64F64F64(vm, args[0], try text(vm, args[1]), args[2], args[3], args[4], args[5], args[6]),
        .http_download => {
            if (@import("builtin").os.tag == .freestanding) return error.IoError;
            if (!args[2].isInt()) return error.TypeGuardFailed;
            return @import("http_runtime.zig").downloadFile(vm, try text(vm, args[0]), try text(vm, args[1]), args[2].asInt());
        },
        .fn_meta => return fnMetaDict(vm, args[0]),
        .cpu_count => {
            if (@import("builtin").os.tag == .freestanding) return Value.fromInt(1);
            const count = std.Thread.getCpuCount() catch 1;
            return Value.fromInt(@intCast(@max(count, 1)));
        },
        .task_is_cancelled => return Value.fromBool(if (vm.task_cancelled) |flag| flag.load(.acquire) else false),
        .shared_int_create => return @import("shared_memory.zig").newInt(vm, args[0]),
        .shared_int_get => return @import("shared_memory.zig").intGet(vm, args[0]),
        .shared_int_set => return @import("shared_memory.zig").intSet(vm, args[0], args[1]),
        .shared_int_add => return @import("shared_memory.zig").intAdd(vm, args[0], args[1]),
        .shared_int_cas => return @import("shared_memory.zig").intCas(vm, args[0], args[1], args[2]),
        .shared_dict_create => return @import("shared_memory.zig").newDict(vm),
        .shared_dict_put => return @import("shared_memory.zig").dictPut(vm, args[0], try text(vm, args[1]), args[2]),
        .shared_dict_get => return @import("shared_memory.zig").dictGet(vm, args[0], try text(vm, args[1])),
        .shared_dict_has => return @import("shared_memory.zig").dictHas(vm, args[0], try text(vm, args[1])),
        .shared_dict_del => return @import("shared_memory.zig").dictDel(vm, args[0], try text(vm, args[1])),
        .shared_dict_len => return @import("shared_memory.zig").dictLen(vm, args[0]),
        .proc_exec => return @import("process_runtime.zig").exec(vm, args[0], try text(vm, args[1]), args[2]),
        .proc_spawn => return @import("process_runtime.zig").spawn(vm, args[0]),
        .proc_write => return @import("process_runtime.zig").writeBytes(vm, args[0], try text(vm, args[1]), false),
        .proc_write_line => return @import("process_runtime.zig").writeBytes(vm, args[0], try text(vm, args[1]), true),
        .proc_read_line => return @import("process_runtime.zig").readLine(vm, args[0], args[1]),
        .proc_read_available => return @import("process_runtime.zig").readAvailable(vm, args[0], args[1]),
        .proc_read_until => {
            const marker = vm.stringSlice(args[1]) orelse return error.TypeGuardFailed;
            return @import("process_runtime.zig").readUntil(vm, args[0], marker, args[2]);
        },
        .proc_read_err_line => return @import("process_runtime.zig").readErrLine(vm, args[0], args[1]),
        .proc_read_err_available => return @import("process_runtime.zig").readErrAvailable(vm, args[0], args[1]),
        .proc_close_stdin => return @import("process_runtime.zig").closeStdin(vm, args[0]),
        .proc_is_alive => return @import("process_runtime.zig").isAlive(vm, args[0]),
        .proc_kill => return @import("process_runtime.zig").kill(vm, args[0]),
        .proc_wait => return @import("process_runtime.zig").wait(vm, args[0]),
        .conv_int => return @import("conversions.zig").toInt(vm, args[0]),
        .conv_float => return @import("conversions.zig").toFloat(vm, args[0]),
        .conv_str => return @import("conversions.zig").toStr(vm, args[0]),
        .conv_bool => return @import("conversions.zig").toBool(vm, args[0]),
        .conv_list => return @import("conversions.zig").toList(vm, args[0]),
        .conv_tuple => return @import("conversions.zig").toTuple(vm, args[0]),
        .conv_set => return @import("conversions.zig").toSet(vm, args[0]),
        .range_list => return @import("conversions.zig").rangeList(vm, args[0], args[1], args[2]),
        .has_method => return hasMethod(vm, args[0], try text(vm, args[1])),
        .file_open => return @import("file_runtime.zig").open(vm, args[0], args[1]),
        .file_read => return @import("file_runtime.zig").read(vm, args[0], args[1]),
        .file_readline => return @import("file_runtime.zig").readline(vm, args[0]),
        .file_write => return @import("file_runtime.zig").write(vm, args[0], args[1]),
        .file_flush => return @import("file_runtime.zig").flush(vm, args[0]),
        .file_seek => return @import("file_runtime.zig").seek(vm, args[0], args[1]),
        .file_tell => return @import("file_runtime.zig").tell(args[0]),
        .file_close => return @import("file_runtime.zig").close(vm, args[0]),
        .file_exists => return @import("file_runtime.zig").exists(vm, args[0]),
        .file_is_file => return @import("file_runtime.zig").isFile(vm, args[0]),
        .file_is_dir => return @import("file_runtime.zig").isDir(vm, args[0]),
        .file_size => return @import("file_runtime.zig").fileSize(vm, args[0]),
        .file_remove => return @import("file_runtime.zig").remove(vm, args[0]),
        .file_rename => return @import("file_runtime.zig").rename(vm, args[0], args[1]),
        .file_mkdir => return @import("file_runtime.zig").mkdir(vm, args[0]),
        .file_listdir => return @import("file_runtime.zig").listDir(vm, args[0]),
        .file_cwd => return @import("file_runtime.zig").cwd(vm),
        .file_abs_path => return @import("file_runtime.zig").absPath(vm, args[0]),
        .net_tcp_connect => return @import("net_runtime.zig").tcpConnect(vm, args[0], args[1]),
        .net_tcp_listen => return @import("net_runtime.zig").tcpListen(vm, args[0], args[1]),
        .net_tcp_accept => return @import("net_runtime.zig").tcpAccept(vm, args[0]),
        .net_tcp_read => return @import("net_runtime.zig").tcpRead(vm, args[0], args[1]),
        .net_tcp_readline => return @import("net_runtime.zig").tcpReadLine(vm, args[0]),
        .net_tcp_write => return @import("net_runtime.zig").tcpWrite(vm, args[0], args[1]),
        .net_tcp_close => return @import("net_runtime.zig").tcpClose(vm, args[0]),
        .net_listener_port => return @import("net_runtime.zig").listenerPort(args[0]),
        .net_listener_close => return @import("net_runtime.zig").listenerClose(vm, args[0]),
        .net_udp_bind => return @import("net_runtime.zig").udpBind(vm, args[0], args[1]),
        .net_udp_port => return @import("net_runtime.zig").udpPort(args[0]),
        .net_udp_send_to => return @import("net_runtime.zig").udpSendTo(vm, args[0], args[1], args[2], args[3]),
        .net_udp_recv_from => return @import("net_runtime.zig").udpRecvFrom(vm, args[0], args[1]),
        .net_udp_close => return @import("net_runtime.zig").udpClose(vm, args[0]),
        .file_read_bytes => return @import("file_runtime.zig").readBytes(vm, args[0]),
        .file_write_bytes => return @import("file_runtime.zig").writeBytes(vm, args[0], args[1]),
        .file_rmdir => return @import("file_runtime.zig").rmdir(vm, args[0]),
        .file_stat => return @import("file_runtime.zig").stat(vm, args[0]),
        .channel_try_recv => return (try shared.operate(vm, id, args, 0)).?,
        .sys_exit => {
            if (!args[0].isInt()) return error.TypeGuardFailed;
            const code: u8 = @intCast(@max(@min(args[0].asInt(), 255), 0));
            std.process.exit(code);
        },
        .sys_stdin_line => {
            const io = try io_runtime.runtime(vm);
            var stdin_file = std.Io.File.stdin();
            var out: std.ArrayListUnmanaged(u8) = .empty;
            defer out.deinit(vm.allocator);
            var rbuf: [1]u8 = undefined;
            while (out.items.len < 65536) {
                var r = stdin_file.reader(io, &rbuf);
                const chunk = r.interface.peekGreedy(1) catch break;
                if (chunk.len == 0) break;
                const b = chunk[0];
                if (b == '\n') break;
                if (b != '\r') out.append(vm.allocator, b) catch return error.OutOfMemory;
            }
            return state.internString(vm, out.items);
        },
        else => return (try @import("math_ops_runtime.zig").eval(vm, id, args)) orelse error.InvalidInstruction,
    }
}

fn hasMethod(vm: anytype, target: Value, name: []const u8) Value {
    if (target.handleKind() != .instance) return Value.fromBool(false);
    const slot = target.handleIndex() orelse return Value.fromBool(false);
    if (slot >= vm.instance_count) return Value.fromBool(false);
    const chunk = vm.active_chunk orelse return Value.fromBool(false);
    const class_index = vm.instances[slot].class_index;
    return Value.fromBool(@import("kirana_bytecode").lookupMethod(chunk.classes.items, chunk.methods.items, class_index, name) != null);
}

fn fnMetaDict(vm: anytype, target: Value) Error!Value {
    const chunk = vm.active_chunk orelse return error.InvalidInstruction;
    const fn_index: usize = switch (target.handleKind() orelse return error.TypeGuardFailed) {
        .function => target.handleIndex() orelse return error.InvalidFunction,
        .closure => blk: {
            const cslot = target.handleIndex() orelse return error.InvalidFunction;
            if (cslot >= vm.closure_count or !vm.collector.isManaged(@ptrCast(vm.closures[cslot]))) return error.InvalidFunction;
            break :blk vm.closures[cslot].function_index;
        },
        else => return error.TypeGuardFailed,
    };
    if (fn_index >= chunk.functions.items.len) return error.InvalidFunction;
    const info = chunk.functions.items[fn_index];
    const transaction = @import("allocation_transaction.zig").Snapshot.begin(vm);
    errdefer transaction.rollback(vm);
    const params_slot = try storage.newArray(vm);
    const types_slot = try storage.newDict(vm);
    var i: usize = 0;
    while (i < info.arity and i < 64) : (i += 1) {
        const raw_name = info.param_names[i];
        const pname = stripModulePrefix(raw_name);
        const name_val = try state.internString(vm, pname);
        try collections.append(vm.arrays[params_slot], name_val);
        try collections.put(vm.dicts[types_slot], name_val, try state.internString(vm, info.param_types[i]));
    }
    const dict_slot = try storage.newDict(vm);
    try collections.put(vm.dicts[dict_slot], try state.internString(vm, "name"), try state.internString(vm, stripModulePrefix(info.name)));
    try collections.put(vm.dicts[dict_slot], try state.internString(vm, "arity"), Value.fromInt(@intCast(info.arity)));
    try collections.put(vm.dicts[dict_slot], try state.internString(vm, "fixed_count"), Value.fromInt(@intCast(info.fixed_count)));
    try collections.put(vm.dicts[dict_slot], try state.internString(vm, "params"), Value.fromHandle(.array, params_slot) catch return error.InvalidInstruction);
    try collections.put(vm.dicts[dict_slot], try state.internString(vm, "param_types"), Value.fromHandle(.dictionary, types_slot) catch return error.InvalidInstruction);
    try collections.put(vm.dicts[dict_slot], try state.internString(vm, "return_type"), try state.internString(vm, info.return_type));
    try collections.put(vm.dicts[dict_slot], try state.internString(vm, "has_varargs"), Value.fromBool(info.varargs_index != null));
    try collections.put(vm.dicts[dict_slot], try state.internString(vm, "has_kwargs"), Value.fromBool(info.kwargs_index != null));
    return Value.fromHandle(.dictionary, dict_slot) catch return error.InvalidInstruction;
}

fn stripModulePrefix(name: []const u8) []const u8 {
    if (std.mem.startsWith(u8, name, "@m")) {
        if (std.mem.indexOfScalar(u8, name, ':')) |colon| return name[colon + 1 ..];
    }
    return name;
}
