//! AOT Stdlib, Host Intrinsic & String/F-String Emission Helpers (`aot_stdlib_emit.zig`).

const std = @import("std");
const ast = @import("kirana_ast");
const aot_helpers = @import("aot_helpers.zig");
const unprefix = aot_helpers.unprefix;

pub fn emitHostIntrinsic(comptime AotError: type, self: anytype, line: usize, n: []const u8, args: []const ast.ExprId, super_base: ?[]const u8, emitExpr: anytype) AotError!bool {
    if (!std.mem.startsWith(u8, n, "__kirana_")) return false;
    const Entry = struct { k: []const u8, z: []const u8, is_try: bool = false };
    const table = [_]Entry{
        .{ .k = "__kirana_monotonic", .z = "kiranaMonotonicMs(" },
        .{ .k = "__kirana_wall_time", .z = "kiranaWallMs(" },
        .{ .k = "__kirana_exception", .z = "rt.RtVal.from(" },
        .{ .k = "__kirana_fn_meta", .z = "rt.kiranaFnMeta(" },
        .{ .k = "__kirana_http_session_open", .z = "net_http_rt.httpSessionOpen(", .is_try = true },
        .{ .k = "__kirana_http_session_close", .z = "net_http_rt.httpSessionClose(" },
        .{ .k = "__kirana_http_send", .z = "net_http_rt.httpSend(", .is_try = true },
        .{ .k = "__kirana_http_set_header", .z = "net_http_rt.httpNoop2(" },
        .{ .k = "__kirana_http_respond", .z = "net_http_rt.httpNoop2(" },
        .{ .k = "__kirana_http_method", .z = "net_http_rt.httpStubStr(" },
        .{ .k = "__kirana_http_path", .z = "net_http_rt.httpStubStr(" },
        .{ .k = "__kirana_http_body", .z = "net_http_rt.httpStubStr(" },
        .{ .k = "__kirana_http_req_headers", .z = "net_http_rt.httpStubDict(" },
        .{ .k = "__kirana_http_req_query", .z = "net_http_rt.httpStubDict(" },
        .{ .k = "__kirana_json_encode", .z = "rt.jsonEncode(" },
        .{ .k = "__kirana_json_decode", .z = "rt.jsonDecode(", .is_try = true },
        .{ .k = "__kirana_buf_alloc", .z = "rt.RtBuf.alloc(" },
        .{ .k = "__kirana_buf_from_str", .z = "rt.RtBuf.fromString(" },
        .{ .k = "__kirana_buf_to_str", .z = "rt.RtBuf.toString(" },
        .{ .k = "__kirana_buf_fill", .z = "rt.RtBuf.fill(" },
        .{ .k = "__kirana_buf_dtype", .z = "rt.RtBuf.dtypeName(" },
        .{ .k = "__kirana_buf_slice", .z = "rt.RtBuf.slice(", .is_try = true },
        .{ .k = "__kirana_buf_concat", .z = "rt.RtBuf.concat(", .is_try = true },
        .{ .k = "__kirana_buf_sum", .z = "rt.RtBuf.sum(" },
        .{ .k = "__kirana_buf_dot", .z = "rt.RtBuf.dot(" },
        .{ .k = "__kirana_buf_get", .z = "rt.bufGet(", .is_try = true },
        .{ .k = "__kirana_buf_set", .z = "rt.bufSet(", .is_try = true },
        .{ .k = "__kirana_buf_len", .z = "rt.kiranaLen(" },
        .{ .k = "__kirana_net_tcp_connect", .z = "net_http_rt.tcpConnect(", .is_try = true },
        .{ .k = "__kirana_net_tcp_listen", .z = "net_http_rt.tcpListen(", .is_try = true },
        .{ .k = "__kirana_net_listener_port", .z = "net_http_rt.listenerPort(" },
        .{ .k = "__kirana_net_tcp_accept", .z = "net_http_rt.tcpAccept(", .is_try = true },
        .{ .k = "__kirana_net_tcp_read", .z = "net_http_rt.tcpRead(", .is_try = true },
        .{ .k = "__kirana_net_tcp_readline", .z = "net_http_rt.tcpReadLine(", .is_try = true },
        .{ .k = "__kirana_net_tcp_write", .z = "net_http_rt.tcpWrite(", .is_try = true },
        .{ .k = "__kirana_net_tcp_close", .z = "net_http_rt.tcpClose(" },
        .{ .k = "__kirana_net_listener_close", .z = "net_http_rt.listenerClose(" },
        .{ .k = "__kirana_net_udp_bind", .z = "net_http_rt.udpBind(", .is_try = true },
        .{ .k = "__kirana_net_udp_port", .z = "net_http_rt.udpPort(" },
        .{ .k = "__kirana_net_udp_send_to", .z = "net_http_rt.udpSendTo(", .is_try = true },
        .{ .k = "__kirana_net_udp_recv_from", .z = "net_http_rt.udpRecvFrom(", .is_try = true },
        .{ .k = "__kirana_net_udp_close", .z = "net_http_rt.udpClose(" },
        .{ .k = "__kirana_cpu_count", .z = "task_rt.cpuCount(" },
        .{ .k = "__kirana_task_is_cancelled", .z = "task_rt.isCancelled(" },
        .{ .k = "__kirana_task_done", .z = "task_rt.taskDone(" },
        .{ .k = "__kirana_task_cancel", .z = "task_rt.taskCancel(" },
        .{ .k = "__kirana_task_release", .z = "task_rt.taskRelease(" },
        .{ .k = "__kirana_wait_for", .z = "task_rt.waitFor(", .is_try = true },
        .{ .k = "__kirana_channel", .z = "task_rt.RtChannel.create(", .is_try = true },
        .{ .k = "__kirana_chan_send_for", .z = "task_rt.chanSendFor(", .is_try = true },
        .{ .k = "__kirana_chan_recv_for", .z = "task_rt.chanRecvFor(", .is_try = true },
        .{ .k = "__kirana_ffi_open", .z = "ffi_rt.open(", .is_try = true },
        .{ .k = "__kirana_ffi_close", .z = "ffi_rt.close(" },
        .{ .k = "__kirana_ffi_has_symbol", .z = "ffi_rt.hasSymbol(" },
        .{ .k = "__kirana_ffi_call_i64_1", .z = "ffi_rt.callI64_1(", .is_try = true },
        .{ .k = "__kirana_ffi_call_i64_2", .z = "ffi_rt.callI64_2(", .is_try = true },
        .{ .k = "__kirana_ffi_call_f64_2", .z = "ffi_rt.callF64_2(", .is_try = true },
        .{ .k = "__kirana_ffi_call_cstr_i64", .z = "ffi_rt.callCstrI64(", .is_try = true },
        .{ .k = "__kirana_ffi_call_buf_i64", .z = "ffi_rt.callBufI64(", .is_try = true },
        .{ .k = "__kirana_ffi_call_buf_f64", .z = "ffi_rt.callBufF64(", .is_try = true },
        .{ .k = "__kirana_ffi_call_buf2_i64", .z = "ffi_rt.callBuf2I64(", .is_try = true },
        .{ .k = "__kirana_ffi_ptr_null", .z = "ffi_rt.ptrNull(" },
        .{ .k = "__kirana_ffi_ptr_is_null", .z = "ffi_rt.ptrIsNull(" },
        .{ .k = "__kirana_ffi_ptr_release", .z = "ffi_rt.ptrRelease(" },
        .{ .k = "__kirana_ffi_buf_ptr", .z = "ffi_rt.bufPtr(", .is_try = true },
        .{ .k = "__kirana_ffi_callback_trampoline", .z = "ffi_rt.callbackTrampoline(", .is_try = true },
        .{ .k = "__kirana_ffi_poll_event", .z = "ffi_rt.pollEvent(" },
        .{ .k = "__kirana_ffi_call_cstr_0", .z = "ffi_rt.callCStr0(", .is_try = true },
        .{ .k = "__kirana_ffi_call_ptr_0", .z = "ffi_rt.callPtr0(", .is_try = true },
        .{ .k = "__kirana_ffi_call_ptr_1", .z = "ffi_rt.callPtr1(", .is_try = true },
        .{ .k = "__kirana_ffi_call_void_ptr", .z = "ffi_rt.callVoidPtr(", .is_try = true },
        .{ .k = "__kirana_ffi_call_ptr_i64", .z = "ffi_rt.callPtrI64(", .is_try = true },
        .{ .k = "__kirana_ffi_call_ptr_i64_i64", .z = "ffi_rt.callPtrI64I64(", .is_try = true },
        .{ .k = "__kirana_ffi_call_ptr_i64_i64_i64", .z = "ffi_rt.callPtrI64I64I64(", .is_try = true },
        .{ .k = "__kirana_ffi_call_ptr_cstr_i64", .z = "ffi_rt.callPtrCStrI64(", .is_try = true },
        .{ .k = "__kirana_ffi_call_ptr_cstr_ptr", .z = "ffi_rt.callPtrCStrPtr(", .is_try = true },
        .{ .k = "__kirana_ffi_call_ptr_cstr_i64_i64", .z = "ffi_rt.callPtrCStrI64I64(", .is_try = true },
        .{ .k = "__kirana_ffi_call_ptr_ptr_i64", .z = "ffi_rt.callPtrPtrI64(", .is_try = true },
        .{ .k = "__kirana_ffi_call_ptr_cstr_cstr_i64", .z = "ffi_rt.callPtrCStrCStrI64(", .is_try = true },
        .{ .k = "__kirana_ffi_call_ptr_i64_cstr_i64", .z = "ffi_rt.callPtrI64CStrI64(", .is_try = true },
        .{ .k = "__kirana_ffi_call_ptr_i64_cstr_ret", .z = "ffi_rt.callPtrI64CStrRet(", .is_try = true },
        .{ .k = "__kirana_ffi_call_ptr_buf_i64", .z = "ffi_rt.callPtrBufI64(", .is_try = true },
        .{ .k = "__kirana_ffi_call_ptr_cb", .z = "ffi_rt.callPtrCb(", .is_try = true },
        .{ .k = "__kirana_ffi_call_ptr_buf2_i64", .z = "ffi_rt.callPtrBuf2I64(", .is_try = true },
        .{ .k = "__kirana_ffi_call_ptr_i64_buf_i64", .z = "ffi_rt.callPtrI64BufI64(", .is_try = true },
        .{ .k = "__kirana_ffi_call_ptr_i64_f64_i64", .z = "ffi_rt.callPtrI64F64I64(", .is_try = true },
        .{ .k = "__kirana_ffi_call_ptr_i64_f64_ret", .z = "ffi_rt.callPtrI64F64Ret(", .is_try = true },
        .{ .k = "__kirana_ffi_call_ptr_cstr_buf_i64", .z = "ffi_rt.callPtrCStrBufI64(", .is_try = true },
        .{ .k = "__kirana_ffi_call_ptr_cstr_ret", .z = "ffi_rt.callPtrCStrRet(", .is_try = true },
        .{ .k = "__kirana_http_download", .z = "net_http_rt.httpDownload(", .is_try = true },
        .{ .k = "__kirana_read_text", .z = "net_http_rt.fileReadText(", .is_try = true },
        .{ .k = "__kirana_write_text", .z = "net_http_rt.fileWriteText(", .is_try = true },
        .{ .k = "__kirana_file_read_bytes", .z = "net_http_rt.fileReadBytes(", .is_try = true },
        .{ .k = "__kirana_file_write_bytes", .z = "net_http_rt.fileWriteBytes(", .is_try = true },
        .{ .k = "__kirana_file_open", .z = "file_rt.fileOpen(", .is_try = true },
        .{ .k = "__kirana_file_read", .z = "file_rt.fileRead(", .is_try = true },
        .{ .k = "__kirana_file_readline", .z = "file_rt.fileReadline(", .is_try = true },
        .{ .k = "__kirana_file_write", .z = "file_rt.fileWrite(", .is_try = true },
        .{ .k = "__kirana_file_flush", .z = "file_rt.fileFlush(", .is_try = true },
        .{ .k = "__kirana_file_seek", .z = "file_rt.fileSeek(", .is_try = true },
        .{ .k = "__kirana_file_tell", .z = "file_rt.fileTell(", .is_try = true },
        .{ .k = "__kirana_file_close", .z = "file_rt.fileClose(" },
        .{ .k = "__kirana_file_exists", .z = "net_http_rt.fileExists(" },
        .{ .k = "__kirana_file_is_file", .z = "net_http_rt.fileIsFile(" },
        .{ .k = "__kirana_file_is_dir", .z = "net_http_rt.fileIsDir(" },
        .{ .k = "__kirana_file_size", .z = "net_http_rt.fileSize(", .is_try = true },
        .{ .k = "__kirana_file_remove", .z = "net_http_rt.fileRemove(", .is_try = true },
        .{ .k = "__kirana_file_rename", .z = "net_http_rt.fileRename(", .is_try = true },
        .{ .k = "__kirana_file_mkdir", .z = "net_http_rt.fileMkdir(", .is_try = true },
        .{ .k = "__kirana_file_listdir", .z = "net_http_rt.fileListDir(", .is_try = true },
        .{ .k = "__kirana_file_cwd", .z = "net_http_rt.fileCwd(", .is_try = true },
        .{ .k = "__kirana_file_abs_path", .z = "net_http_rt.fileAbsPath(", .is_try = true },
        .{ .k = "__kirana_file_rmdir", .z = "net_http_rt.fileRmdir(", .is_try = true },
        .{ .k = "__kirana_file_stat", .z = "net_http_rt.fileStat(", .is_try = true },
        .{ .k = "__kirana_path_join", .z = "net_http_rt.pathJoin(" },
        .{ .k = "__kirana_basename", .z = "net_http_rt.pathBasename(" },
        .{ .k = "__kirana_dirname", .z = "net_http_rt.pathDirname(" },
        .{ .k = "__kirana_env", .z = "net_http_rt.envGet(" },
        .{ .k = "__kirana_math_sqrt", .z = "net_http_rt.mathSqrt(" },
        .{ .k = "__kirana_math_sin", .z = "net_http_rt.mathSin(" },
        .{ .k = "__kirana_math_cos", .z = "net_http_rt.mathCos(" },
        .{ .k = "__kirana_math_tan", .z = "net_http_rt.mathTan(" },
        .{ .k = "__kirana_math_atan2", .z = "net_http_rt.mathAtan2(" },
        .{ .k = "__kirana_math_log", .z = "net_http_rt.mathLog(" },
        .{ .k = "__kirana_math_exp", .z = "net_http_rt.mathExp(" },
        .{ .k = "__kirana_math_floor", .z = "net_http_rt.mathFloor(" },
        .{ .k = "__kirana_math_ceil", .z = "net_http_rt.mathCeil(" },
        .{ .k = "__kirana_math_round", .z = "net_http_rt.mathRound(" },
        .{ .k = "__kirana_math_isnan", .z = "net_http_rt.mathIsNan(" },
        .{ .k = "__kirana_math_isinf", .z = "net_http_rt.mathIsInf(" },
        .{ .k = "__kirana_math_random", .z = "net_http_rt.mathRandom(" },
        .{ .k = "__kirana_sys_platform", .z = "net_http_rt.sysPlatform(" },
        .{ .k = "__kirana_sys_arch", .z = "net_http_rt.sysArch(" },
        .{ .k = "__kirana_sys_argv", .z = "net_http_rt.sysArgv(" },
        .{ .k = "__kirana_sys_exit", .z = "net_http_rt.sysExit(" },
    };
    for (table) |e| if (std.mem.eql(u8, n, e.k)) {
        if (e.is_try) try self.write("(try ");
        try self.write(e.z);
        for (args, 0..) |a, i| {
            if (i > 0) try self.write(", ");
            try emitExpr(AotError, self, a, super_base);
        }
        try self.write(if (e.is_try) "))" else ")");
        return true;
    };
    return self.fail(line, "unsupported host intrinsic in AOT mode");
}

pub fn emitStdlibCall(comptime AotError: type, self: anytype, raw_name: []const u8, args: []const ast.ExprId, super_base: ?[]const u8, emitExpr: anytype) AotError!bool {
    if (!std.mem.startsWith(u8, raw_name, "@m")) return false;
    const name = unprefix(raw_name);
    const Entry = struct { k: []const u8, z: []const u8, is_try: bool = false };
    if (args.len == 0) {
        const map0 = [_]Entry{
            .{ .k = "monotonic_ms", .z = "kiranaMonotonicMs()" },
            .{ .k = "wall_ms", .z = "kiranaWallMs()" },
            .{ .k = "now_ms", .z = "kiranaWallMs()" },
            .{ .k = "cpu_count", .z = "task_rt.cpuCount()" },
            .{ .k = "is_cancelled", .z = "task_rt.isCancelled()" },
            .{ .k = "shared_dict", .z = "task_rt.RtSharedDict.create()" },
            .{ .k = "platform", .z = "net_http_rt.sysPlatform()" },
            .{ .k = "arch", .z = "net_http_rt.sysArch()" },
            .{ .k = "argv", .z = "net_http_rt.sysArgv()" },
            .{ .k = "random", .z = "net_http_rt.mathRandom()" },
            .{ .k = "exit", .z = "net_http_rt.sysExit(0)" },
        };
        for (map0) |m| if (std.mem.eql(u8, name, m.k)) {
            try self.write(m.z);
            return true;
        };
    } else if (args.len == 1) {
        if (std.mem.eql(u8, name, "close")) {
            try self.write("ffi_rt.closeAny(");
            try emitExpr(AotError, self, args[0], super_base);
            try self.write(")");
            return true;
        }
        if (std.mem.eql(u8, name, "receive") or std.mem.eql(u8, name, "try_receive")) {
            if (std.mem.eql(u8, name, "receive")) {
                try self.write("(try task_rt.chanRecv(");
                try emitExpr(AotError, self, args[0], super_base);
                try self.write("))");
            } else {
                try self.write("task_rt.chanTryRecv(");
                try emitExpr(AotError, self, args[0], super_base);
                try self.write(")");
            }
            return true;
        }
        if (std.mem.eql(u8, name, "shared_get")) {
            try self.write("task_rt.sharedGet(");
            try emitExpr(AotError, self, args[0], super_base);
            try self.write(")");
            return true;
        }
        if (std.mem.eql(u8, name, "shared_len")) {
            try emitExpr(AotError, self, args[0], super_base);
            try self.write(".len()");
            return true;
        }
        const map1 = [_]Entry{
            .{ .k = "sleep_ms", .z = "kiranaSleepMs(" },
            .{ .k = "bytes_alloc", .z = "rt.RtBuf.alloc(\"u8\", " },
            .{ .k = "from_string", .z = "rt.RtBuf.fromString(" },
            .{ .k = "to_string", .z = "rt.RtBuf.toString(" },
            .{ .k = "dtype", .z = "rt.RtBuf.dtypeName(" },
            .{ .k = "length", .z = "rt.kiranaLen(" },
            .{ .k = "sum", .z = "rt.RtBuf.sum(" },
            .{ .k = "encode", .z = "rt.jsonEncode(" },
            .{ .k = "decode", .z = "rt.jsonDecode(", .is_try = true },
            .{ .k = "start", .z = "proc_rt.procStart(" },
            .{ .k = "close_stdin", .z = "proc_rt.procCloseStdin(" },
            .{ .k = "is_alive", .z = "proc_rt.procIsAlive(" },
            .{ .k = "kill", .z = "proc_rt.procKill(" },
            .{ .k = "join", .z = "proc_rt.procJoin(" },
            .{ .k = "channel", .z = "task_rt.RtChannel.create(", .is_try = true },
            .{ .k = "done", .z = "task_rt.taskDone(" },
            .{ .k = "cancel", .z = "task_rt.taskCancel(" },
            .{ .k = "release", .z = "task_rt.taskRelease(" },
            .{ .k = "shared_int", .z = "task_rt.RtSharedInt.create(" },
            .{ .k = "fn_meta", .z = "rt.kiranaFnMeta(" },
            .{ .k = "open", .z = "ffi_rt.open(", .is_try = true },
            .{ .k = "read_text", .z = "net_http_rt.fileReadText(", .is_try = true },
            .{ .k = "read_bytes", .z = "net_http_rt.fileReadBytes(", .is_try = true },
            .{ .k = "exists", .z = "net_http_rt.fileExists(" },
            .{ .k = "remove", .z = "net_http_rt.fileRemove(", .is_try = true },
            .{ .k = "sqrt", .z = "net_http_rt.mathSqrt(" },
            .{ .k = "sin", .z = "net_http_rt.mathSin(" },
            .{ .k = "cos", .z = "net_http_rt.mathCos(" },
            .{ .k = "tan", .z = "net_http_rt.mathTan(" },
            .{ .k = "log", .z = "net_http_rt.mathLog(" },
            .{ .k = "exp", .z = "net_http_rt.mathExp(" },
            .{ .k = "floor", .z = "net_http_rt.mathFloor(" },
            .{ .k = "ceil", .z = "net_http_rt.mathCeil(" },
            .{ .k = "round", .z = "net_http_rt.mathRound(" },
            .{ .k = "is_nan", .z = "net_http_rt.mathIsNan(" },
            .{ .k = "is_inf", .z = "net_http_rt.mathIsInf(" },
            .{ .k = "exit", .z = "net_http_rt.sysExit(" },
        };
        for (map1) |m| if (std.mem.eql(u8, name, m.k)) {
            if (m.is_try) try self.write("(try ");
            try self.write(m.z);
            try emitExpr(AotError, self, args[0], super_base);
            try self.write(if (m.is_try) "))" else ")");
            return true;
        };
    } else if (args.len == 2) {
        if (std.mem.eql(u8, name, "send")) {
            try self.write("(try task_rt.chanSend(");
            try emitExpr(AotError, self, args[0], super_base);
            try self.write(", ");
            try emitExpr(AotError, self, args[1], super_base);
            try self.write("))");
            return true;
        }
        if (std.mem.eql(u8, name, "shared_set") or std.mem.eql(u8, name, "shared_add")) {
            try self.write(if (std.mem.eql(u8, name, "shared_set")) "task_rt.sharedSet(" else "task_rt.sharedAdd(");
            try emitExpr(AotError, self, args[0], super_base);
            try self.write(", ");
            try emitExpr(AotError, self, args[1], super_base);
            try self.write(")");
            return true;
        }
        if (std.mem.eql(u8, name, "shared_get_key") or std.mem.eql(u8, name, "shared_has") or std.mem.eql(u8, name, "shared_del")) {
            try emitExpr(AotError, self, args[0], super_base);
            const mfn = if (std.mem.eql(u8, name, "shared_get_key")) ".getKey(" else if (std.mem.eql(u8, name, "shared_has")) ".has(" else ".del(";
            try self.write(mfn);
            try emitExpr(AotError, self, args[1], super_base);
            try self.write(")");
            return true;
        }
        if (std.mem.eql(u8, name, "write") or std.mem.eql(u8, name, "write_line")) {
            try self.write("proc_rt.procWrite(");
            try emitExpr(AotError, self, args[0], super_base);
            try self.write(", ");
            try emitExpr(AotError, self, args[1], super_base);
            try self.write(if (std.mem.eql(u8, name, "write_line")) ", true)" else ", false)");
            return true;
        }
        const map2 = [_]Entry{
            .{ .k = "alloc", .z = "rt.RtBuf.alloc(" },
            .{ .k = "fill", .z = "rt.RtBuf.fill(" },
            .{ .k = "concat", .z = "rt.RtBuf.concat(", .is_try = true },
            .{ .k = "dot", .z = "rt.RtBuf.dot(" },
            .{ .k = "read_line", .z = "proc_rt.procReadLine(" },
            .{ .k = "read_available", .z = "proc_rt.procReadAvailable(" },
            .{ .k = "read_err_line", .z = "proc_rt.procReadErrLine(" },
            .{ .k = "read_err_available", .z = "proc_rt.procReadErrAvailable(" },
            .{ .k = "wait_for", .z = "task_rt.waitFor(", .is_try = true },
            .{ .k = "receive_for", .z = "task_rt.chanRecvFor(", .is_try = true },
            .{ .k = "has_symbol", .z = "ffi_rt.hasSymbol(" },
            .{ .k = "write_text", .z = "net_http_rt.fileWriteText(", .is_try = true },
            .{ .k = "write_bytes", .z = "net_http_rt.fileWriteBytes(", .is_try = true },
            .{ .k = "atan2", .z = "net_http_rt.mathAtan2(" },
        };
        for (map2) |m| if (std.mem.eql(u8, name, m.k)) {
            if (m.is_try) try self.write("(try ");
            try self.write(m.z);
            try emitExpr(AotError, self, args[0], super_base);
            try self.write(", ");
            try emitExpr(AotError, self, args[1], super_base);
            try self.write(if (m.is_try) "))" else ")");
            return true;
        };
    } else if (args.len == 3) {
        if (std.mem.eql(u8, name, "shared_cas") or std.mem.eql(u8, name, "shared_put")) {
            try emitExpr(AotError, self, args[0], super_base);
            try self.write(if (std.mem.eql(u8, name, "shared_cas")) ".cas(" else ".put(");
            try emitExpr(AotError, self, args[1], super_base);
            try self.write(", ");
            try emitExpr(AotError, self, args[2], super_base);
            try self.write(")");
            return true;
        }
        const map3 = [_]Entry{
            .{ .k = "slice", .z = "rt.RtBuf.slice(", .is_try = true },
            .{ .k = "send_for", .z = "task_rt.chanSendFor(", .is_try = true },
            .{ .k = "read_until", .z = "proc_rt.procReadUntil(" },
            .{ .k = "call_i64_1", .z = "ffi_rt.callI64_1(", .is_try = true },
            .{ .k = "call_cstr_i64", .z = "ffi_rt.callCstrI64(", .is_try = true },
            .{ .k = "call_buf_i64", .z = "ffi_rt.callBufI64(", .is_try = true },
            .{ .k = "call_buf_f64", .z = "ffi_rt.callBufF64(", .is_try = true },
        };
        for (map3) |m| if (std.mem.eql(u8, name, m.k)) {
            if (m.is_try) try self.write("(try ");
            try self.write(m.z);
            for (args, 0..) |a, i| {
                if (i > 0) try self.write(", ");
                try emitExpr(AotError, self, a, super_base);
            }
            try self.write(if (m.is_try) "))" else ")");
            return true;
        };
    } else if (args.len == 4) {
        const map4 = [_]Entry{
            .{ .k = "call_i64_2", .z = "ffi_rt.callI64_2(", .is_try = true },
            .{ .k = "call_f64_2", .z = "ffi_rt.callF64_2(", .is_try = true },
            .{ .k = "call_buf2_i64", .z = "ffi_rt.callBuf2I64(", .is_try = true },
        };
        for (map4) |m| if (std.mem.eql(u8, name, m.k)) {
            if (m.is_try) try self.write("(try ");
            try self.write(m.z);
            for (args, 0..) |a, i| {
                if (i > 0) try self.write(", ");
                try emitExpr(AotError, self, a, super_base);
            }
            try self.write(if (m.is_try) "))" else ")");
            return true;
        };
    }
    return false;
}

pub fn emitZigEscapedBytes(comptime AotError: type, self: anytype, bytes: []const u8) AotError!void {
    try self.write("\"");
    for (bytes) |ch| switch (ch) {
        '\\' => try self.write("\\\\"),
        '"' => try self.write("\\\""),
        '\n' => try self.write("\\n"),
        '\r' => try self.write("\\r"),
        '\t' => try self.write("\\t"),
        0 => try self.write("\\x00"),
        else => try self.write(&.{ch}),
    };
    try self.write("\"");
}

pub fn emitDecodedZigString(comptime AotError: type, self: anytype, raw: []const u8) AotError!void {
    if (raw.len < 2) {
        try self.write("\"\"");
        return;
    }
    const is_raw = raw[0] == 'r' or raw[0] == 'R';
    const content_start: usize = if (is_raw) 1 else 0;
    const quote = raw[content_start];
    const triple = raw.len >= content_start + 6 and raw[content_start] == quote and raw[content_start + 1] == quote and raw[content_start + 2] == quote;
    const start = content_start + @as(usize, if (triple) 3 else 1);
    const end = raw.len - @as(usize, if (triple) 3 else 1);
    if (start >= end) {
        try self.write("\"\"");
        return;
    }
    try self.write("\"");
    var i = start;
    while (i < end) : (i += 1) {
        const ch = if (!is_raw and raw[i] == '\\' and i + 1 < end) blk: {
            i += 1;
            break :blk switch (raw[i]) {
                'n' => @as(u8, '\n'),
                'r' => '\r',
                't' => '\t',
                '\\' => '\\',
                '\'' => '\'',
                '"' => '"',
                else => raw[i],
            };
        } else raw[i];
        switch (ch) {
            '\\' => try self.write("\\\\"),
            '"' => try self.write("\\\""),
            '\n' => try self.write("\\n"),
            '\r' => try self.write("\\r"),
            '\t' => try self.write("\\t"),
            0 => try self.write("\\x00"),
            else => try self.write(&.{ch}),
        }
    }
    try self.write("\"");
}

fn emitZigEscapedKiranaLit(comptime AotError: type, self: anytype, raw: []const u8) AotError!void {
    try self.write("\"");
    var i: usize = 0;
    while (i < raw.len) : (i += 1) {
        const ch = if (raw[i] == '\\' and i + 1 < raw.len) blk: {
            i += 1;
            break :blk switch (raw[i]) {
                'n' => @as(u8, '\n'),
                'r' => '\r',
                't' => '\t',
                '\\' => '\\',
                '\'' => '\'',
                '"' => '"',
                else => raw[i],
            };
        } else raw[i];
        switch (ch) {
            '\\' => try self.write("\\\\"),
            '"' => try self.write("\\\""),
            '\n' => try self.write("\\n"),
            '\r' => try self.write("\\r"),
            '\t' => try self.write("\\t"),
            0 => try self.write("\\x00"),
            else => try self.write(&.{ch}),
        }
    }
    try self.write("\"");
}

fn fstringInner(tmpl: []const u8) ?[]const u8 {
    if (tmpl.len >= 7 and (std.mem.startsWith(u8, tmpl, "f\"\"\"") or std.mem.startsWith(u8, tmpl, "f'''"))) {
        return tmpl[4 .. tmpl.len - 3];
    }
    if (tmpl.len >= 3) return tmpl[2 .. tmpl.len - 1];
    return null;
}

pub fn emitPrintFormatted(comptime AotError: type, self: anytype, line: usize, fmt: anytype, super_base: ?[]const u8, emitExpr: anytype) AotError!void {
    const inner = fstringInner(fmt.template) orelse return self.fail(line, "malformed f-string in AOT mode");
    try self.write("blk_fmt: {\n");
    var i: usize = 0;
    var arg_idx: usize = 0;
    var lit_start: usize = 0;
    while (i < inner.len) {
        if (inner[i] == '{' and i + 1 < inner.len and inner[i + 1] == '{') {
            if (i > lit_start) {
                try self.write("kiranaWriteStr(");
                try emitZigEscapedKiranaLit(AotError, self, inner[lit_start..i]);
                try self.write("); ");
            }
            try self.write("kiranaWriteStr(\"{\"); ");
            i += 2;
            lit_start = i;
        } else if (inner[i] == '}' and i + 1 < inner.len and inner[i + 1] == '}') {
            if (i > lit_start) {
                try self.write("kiranaWriteStr(");
                try emitZigEscapedKiranaLit(AotError, self, inner[lit_start..i]);
                try self.write("); ");
            }
            try self.write("kiranaWriteStr(\"}\"); ");
            i += 2;
            lit_start = i;
        } else if (inner[i] == '{') {
            if (i > lit_start) {
                try self.write("kiranaWriteStr(");
                try emitZigEscapedKiranaLit(AotError, self, inner[lit_start..i]);
                try self.write("); ");
            }
            const close = std.mem.indexOfScalarPos(u8, inner, i + 1, '}') orelse return self.fail(line, "unclosed '{' in f-string");
            if (arg_idx >= fmt.arg_count) return self.fail(line, "f-string placeholder count mismatch");
            try self.write("kiranaWriteVal(");
            try emitExpr(AotError, self, self.module.format_args.items[fmt.first_arg + arg_idx], super_base);
            try self.write("); ");
            arg_idx += 1;
            i = close + 1;
            lit_start = i;
        } else i += 1;
    }
    if (lit_start < inner.len) {
        try self.write("kiranaWriteStr(");
        try emitZigEscapedKiranaLit(AotError, self, inner[lit_start..]);
        try self.write("); ");
    }
    try self.write("kiranaWriteStr(\"\\n\"); break :blk_fmt; }");
}

pub fn emitFormattedStringExpr(comptime AotError: type, self: anytype, line: usize, fmt: anytype, super_base: ?[]const u8, emitExpr: anytype) AotError!void {
    const inner = fstringInner(fmt.template) orelse return self.fail(line, "malformed f-string in AOT mode");
    try self.write("rt.kiranaFormat(&.{");
    var i: usize = 0;
    var arg_idx: usize = 0;
    var lit_start: usize = 0;
    var first = true;
    while (i < inner.len) {
        if ((inner[i] == '{' and i + 1 < inner.len and inner[i + 1] == '{') or (inner[i] == '}' and i + 1 < inner.len and inner[i + 1] == '}')) {
            if (i > lit_start) {
                if (!first) try self.write(", ");
                first = false;
                try self.write("rt.RtVal.from(");
                try emitZigEscapedKiranaLit(AotError, self, inner[lit_start..i]);
                try self.write(")");
            }
            if (!first) try self.write(", ");
            first = false;
            try self.write(if (inner[i] == '{') "rt.RtVal.from(\"{\")" else "rt.RtVal.from(\"}\")");
            i += 2;
            lit_start = i;
        } else if (inner[i] == '{') {
            if (i > lit_start) {
                if (!first) try self.write(", ");
                first = false;
                try self.write("rt.RtVal.from(");
                try emitZigEscapedKiranaLit(AotError, self, inner[lit_start..i]);
                try self.write(")");
            }
            const close = std.mem.indexOfScalarPos(u8, inner, i + 1, '}') orelse return self.fail(line, "unclosed '{' in f-string");
            if (arg_idx >= fmt.arg_count) return self.fail(line, "f-string placeholder count mismatch");
            if (!first) try self.write(", ");
            first = false;
            try self.write("rt.RtVal.from(");
            try emitExpr(AotError, self, self.module.format_args.items[fmt.first_arg + arg_idx], super_base);
            try self.write(")");
            arg_idx += 1;
            i = close + 1;
            lit_start = i;
        } else i += 1;
    }
    if (lit_start < inner.len) {
        if (!first) try self.write(", ");
        try self.write("rt.RtVal.from(");
        try emitZigEscapedKiranaLit(AotError, self, inner[lit_start..]);
        try self.write(")");
    }
    try self.write("})");
}
