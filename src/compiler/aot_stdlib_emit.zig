//! AOT Host Intrinsic & String/F-String Emission Helpers (`aot_stdlib_emit.zig`).
//! Maps every `config.HostBuiltin` exhaustively so Zig enforces VM <-> AOT parity at compile time.

const std = @import("std");
const ast = @import("kirana_ast");
const config = @import("kirana_config");

pub const HostEmitSpec = struct {
    z: []const u8,
    is_try: bool = false,
};

/// Exhaustive compile-time mapping from every `config.HostBuiltin` to its AOT Zig runtime call.
/// Adding a new host builtin in `config/constants.zig` without adding it here fails compilation.
pub fn hostIntrinsicSpec(id: config.HostBuiltin) HostEmitSpec {
    return switch (id) {
        .task_cancel => .{ .z = "task_rt.taskCancel(" },
        .task_release => .{ .z = "task_rt.taskRelease(" },
        .task_done => .{ .z = "task_rt.taskDone(" },
        .channel_create => .{ .z = "task_rt.RtChannel.create(", .is_try = true },
        .channel_send => .{ .z = "task_rt.chanSend(", .is_try = true },
        .channel_recv => .{ .z = "task_rt.chanRecv(", .is_try = true },
        .channel_close => .{ .z = "task_rt.chanClose(" },
        .channel_try_recv => .{ .z = "task_rt.chanTryRecv(" },
        .task_wait_timeout => .{ .z = "task_rt.waitFor(", .is_try = true },
        .channel_send_timeout => .{ .z = "task_rt.chanSendFor(", .is_try = true },
        .channel_recv_timeout => .{ .z = "task_rt.chanRecvFor(", .is_try = true },
        .cpu_count => .{ .z = "task_rt.cpuCount(" },
        .task_is_cancelled => .{ .z = "task_rt.isCancelled(" },
        .shared_int_create => .{ .z = "task_rt.RtSharedInt.create(" },
        .shared_int_get => .{ .z = "task_rt.sharedGet(" },
        .shared_int_set => .{ .z = "task_rt.sharedSet(" },
        .shared_int_add => .{ .z = "task_rt.sharedAdd(" },
        .shared_int_cas => .{ .z = "task_rt.sharedCas(" },
        .shared_dict_create => .{ .z = "task_rt.RtSharedDict.create(" },
        .shared_dict_put => .{ .z = "task_rt.sharedDictPut(" },
        .shared_dict_get => .{ .z = "task_rt.sharedDictGet(" },
        .shared_dict_has => .{ .z = "task_rt.sharedDictHas(" },
        .shared_dict_del => .{ .z = "task_rt.sharedDictDel(" },
        .shared_dict_len => .{ .z = "task_rt.sharedDictLen(" },
        .read_text => .{ .z = "net_http_rt.fileReadText(", .is_try = true },
        .write_text => .{ .z = "net_http_rt.fileWriteText(", .is_try = true },
        .path_join => .{ .z = "net_http_rt.pathJoin(" },
        .path_basename => .{ .z = "net_http_rt.pathBasename(" },
        .path_dirname => .{ .z = "net_http_rt.pathDirname(" },
        .clock_mono => .{ .z = "kiranaMonotonicMs(" },
        .clock_wall => .{ .z = "kiranaWallMs(" },
        .json_encode => .{ .z = "rt.jsonEncode(" },
        .json_decode => .{ .z = "rt.jsonDecode(", .is_try = true },
        .bytes_encode => .{ .z = "rt.kiranaEncodeUtf8(" },
        .bytes_decode => .{ .z = "rt.kiranaDecodeUtf8(", .is_try = true },
        .log => .{ .z = "rt.kiranaLog(" },
        .assert_equal => .{ .z = "rt.kiranaAssertEqual(", .is_try = true },
        .env_get => .{ .z = "net_http_rt.envGet(" },
        .http_send => .{ .z = "net_http_rt.httpSend(", .is_try = true },
        .http_session_open => .{ .z = "net_http_rt.httpSessionOpen(", .is_try = true },
        .http_session_close => .{ .z = "net_http_rt.httpSessionClose(" },
        .http_request_method => .{ .z = "net_http_rt.httpStubMethod(" },
        .http_request_path => .{ .z = "net_http_rt.httpStubPath(" },
        .http_request_body => .{ .z = "net_http_rt.httpStubStr(" },
        .http_respond => .{ .z = "net_http_rt.httpNoop2(" },
        .http_req_headers => .{ .z = "net_http_rt.httpStubDict(" },
        .http_req_query => .{ .z = "net_http_rt.httpStubDict(" },
        .http_set_header => .{ .z = "net_http_rt.httpNoop2(" },
        .http_respond_json => .{ .z = "net_http_rt.httpNoop2(" },
        .http_download => .{ .z = "net_http_rt.httpDownload(", .is_try = true },
        .buf_alloc => .{ .z = "rt.RtBuf.alloc(" },
        .buf_from_str => .{ .z = "rt.RtBuf.fromString(" },
        .buf_to_str => .{ .z = "rt.RtBuf.toString(" },
        .buf_len => .{ .z = "rt.kiranaLen(" },
        .buf_dtype => .{ .z = "rt.RtBuf.dtypeName(" },
        .buf_get => .{ .z = "rt.bufGet(", .is_try = true },
        .buf_set => .{ .z = "rt.bufSet(", .is_try = true },
        .buf_fill => .{ .z = "rt.RtBuf.fill(" },
        .buf_slice => .{ .z = "rt.RtBuf.slice(", .is_try = true },
        .buf_concat => .{ .z = "rt.RtBuf.concat(", .is_try = true },
        .buf_sum => .{ .z = "rt.RtBuf.sum(" },
        .buf_dot => .{ .z = "rt.RtBuf.dot(" },
        .buf_set_i64_str => .{ .z = "rt.bufSetI64Str(", .is_try = true },
        .buf_get_i64_str => .{ .z = "rt.bufGetI64Str(", .is_try = true },
        .buf_free => .{ .z = "rt.RtBuf.free(" },
        .ffi_open => .{ .z = "ffi_rt.open(", .is_try = true },
        .ffi_close => .{ .z = "ffi_rt.close(" },
        .ffi_has_symbol => .{ .z = "ffi_rt.hasSymbol(" },
        .ffi_call_i64_1 => .{ .z = "ffi_rt.callI64_1(", .is_try = true },
        .ffi_call_i64_2 => .{ .z = "ffi_rt.callI64_2(", .is_try = true },
        .ffi_call_f64_2 => .{ .z = "ffi_rt.callF64_2(", .is_try = true },
        .ffi_call_cstr_i64 => .{ .z = "ffi_rt.callCstrI64(", .is_try = true },
        .ffi_call_buf_i64 => .{ .z = "ffi_rt.callBufI64(", .is_try = true },
        .ffi_call_buf_f64 => .{ .z = "ffi_rt.callBufF64(", .is_try = true },
        .ffi_call_buf2_i64 => .{ .z = "ffi_rt.callBuf2I64(", .is_try = true },
        .ffi_ptr_null => .{ .z = "ffi_rt.ptrNull(" },
        .ffi_ptr_is_null => .{ .z = "ffi_rt.ptrIsNull(" },
        .ffi_ptr_release => .{ .z = "ffi_rt.ptrRelease(" },
        .ffi_buf_ptr => .{ .z = "ffi_rt.bufPtr(", .is_try = true },
        .ffi_callback_trampoline => .{ .z = "ffi_rt.callbackTrampoline(", .is_try = true },
        .ffi_poll_event => .{ .z = "ffi_rt.pollEvent(" },
        .ffi_call_cstr_0 => .{ .z = "ffi_rt.callCStr0(", .is_try = true },
        .ffi_call_ptr_0 => .{ .z = "ffi_rt.callPtr0(", .is_try = true },
        .ffi_call_ptr_1 => .{ .z = "ffi_rt.callPtr1(", .is_try = true },
        .ffi_call_void_ptr => .{ .z = "ffi_rt.callVoidPtr(", .is_try = true },
        .ffi_call_ptr_i64 => .{ .z = "ffi_rt.callPtrI64(", .is_try = true },
        .ffi_call_ptr_i64_i64 => .{ .z = "ffi_rt.callPtrI64I64(", .is_try = true },
        .ffi_call_ptr_i64_i64_i64 => .{ .z = "ffi_rt.callPtrI64I64I64(", .is_try = true },
        .ffi_call_ptr_cstr_i64 => .{ .z = "ffi_rt.callPtrCStrI64(", .is_try = true },
        .ffi_call_ptr_cstr_ptr => .{ .z = "ffi_rt.callPtrCStrPtr(", .is_try = true },
        .ffi_call_ptr_cstr_i64_i64 => .{ .z = "ffi_rt.callPtrCStrI64I64(", .is_try = true },
        .ffi_call_ptr_ptr_i64 => .{ .z = "ffi_rt.callPtrPtrI64(", .is_try = true },
        .ffi_call_ptr_cstr_cstr_i64 => .{ .z = "ffi_rt.callPtrCStrCStrI64(", .is_try = true },
        .ffi_call_ptr_i64_cstr_i64 => .{ .z = "ffi_rt.callPtrI64CStrI64(", .is_try = true },
        .ffi_call_ptr_i64_cstr_ret => .{ .z = "ffi_rt.callPtrI64CStrRet(", .is_try = true },
        .ffi_call_ptr_buf_i64 => .{ .z = "ffi_rt.callPtrBufI64(", .is_try = true },
        .ffi_call_ptr_cb => .{ .z = "ffi_rt.callPtrCb(", .is_try = true },
        .ffi_call_ptr_buf2_i64 => .{ .z = "ffi_rt.callPtrBuf2I64(", .is_try = true },
        .ffi_call_ptr_i64_buf_i64 => .{ .z = "ffi_rt.callPtrI64BufI64(", .is_try = true },
        .ffi_call_ptr_i64_f64_i64 => .{ .z = "ffi_rt.callPtrI64F64I64(", .is_try = true },
        .ffi_call_ptr_i64_f64_ret => .{ .z = "ffi_rt.callPtrI64F64Ret(", .is_try = true },
        .ffi_call_ptr_cstr_buf_i64 => .{ .z = "ffi_rt.callPtrCStrBufI64(", .is_try = true },
        .ffi_call_ptr_cstr_ret => .{ .z = "ffi_rt.callPtrCStrRet(", .is_try = true },
        .ffi_call_ptr_i64_1 => .{ .z = "ffi_rt.callPtrI64_1(", .is_try = true },
        .ffi_call_ptr_i64_i64_i64_buf => .{ .z = "ffi_rt.callPtrI64I64I64Buf(", .is_try = true },
        .ffi_call_ptr_i64_f64_f64_f64 => .{ .z = "ffi_rt.callPtrI64F64F64F64(", .is_try = true },
        .fn_meta => .{ .z = "rt.kiranaFnMeta(" },
        .proc_exec => .{ .z = "proc_rt.procExec(", .is_try = true },
        .proc_spawn => .{ .z = "proc_rt.procStart(" },
        .proc_write => .{ .z = "proc_rt.procWriteRaw(" },
        .proc_write_line => .{ .z = "proc_rt.procWriteLine(" },
        .proc_read_line => .{ .z = "proc_rt.procReadLine(", .is_try = true },
        .proc_read_available => .{ .z = "proc_rt.procReadAvailable(", .is_try = true },
        .proc_read_until => .{ .z = "proc_rt.procReadUntil(", .is_try = true },
        .proc_read_err_line => .{ .z = "proc_rt.procReadErrLine(", .is_try = true },
        .proc_read_err_available => .{ .z = "proc_rt.procReadErrAvailable(", .is_try = true },
        .proc_close_stdin => .{ .z = "proc_rt.procCloseStdin(" },
        .proc_is_alive => .{ .z = "proc_rt.procIsAlive(" },
        .proc_kill => .{ .z = "proc_rt.procKill(" },
        .proc_wait => .{ .z = "proc_rt.procJoin(" },
        .conv_int => .{ .z = "rt.kiranaToInt(", .is_try = true },
        .conv_float => .{ .z = "rt.kiranaToFloat(", .is_try = true },
        .conv_str => .{ .z = "rt.kiranaToStr(" },
        .conv_bool => .{ .z = "rt.kiranaToBool(" },
        .conv_list => .{ .z = "rt.kiranaToList(" },
        .conv_tuple => .{ .z = "rt.kiranaToTuple(" },
        .conv_set => .{ .z = "rt.kiranaToSet(" },
        .range_list => .{ .z = "rt.kiranaRangeList(", .is_try = true },
        .has_method => .{ .z = "rt.kiranaHasMethod(" },
        .is_missing_arg => .{ .z = "rt.kiranaIsMissingArg(" },
        .file_open => .{ .z = "file_rt.fileOpen(", .is_try = true },
        .file_read => .{ .z = "file_rt.fileRead(", .is_try = true },
        .file_readline => .{ .z = "file_rt.fileReadline(", .is_try = true },
        .file_write => .{ .z = "file_rt.fileWrite(", .is_try = true },
        .file_flush => .{ .z = "file_rt.fileFlush(", .is_try = true },
        .file_seek => .{ .z = "file_rt.fileSeek(", .is_try = true },
        .file_tell => .{ .z = "file_rt.fileTell(", .is_try = true },
        .file_close => .{ .z = "file_rt.fileClose(" },
        .file_exists => .{ .z = "net_http_rt.fileExists(" },
        .file_is_file => .{ .z = "net_http_rt.fileIsFile(" },
        .file_is_dir => .{ .z = "net_http_rt.fileIsDir(" },
        .file_size => .{ .z = "net_http_rt.fileSize(", .is_try = true },
        .file_remove => .{ .z = "net_http_rt.fileRemove(", .is_try = true },
        .file_rename => .{ .z = "net_http_rt.fileRename(", .is_try = true },
        .file_mkdir => .{ .z = "net_http_rt.fileMkdir(", .is_try = true },
        .file_listdir => .{ .z = "net_http_rt.fileListDir(", .is_try = true },
        .file_cwd => .{ .z = "net_http_rt.fileCwd(", .is_try = true },
        .file_abs_path => .{ .z = "net_http_rt.fileAbsPath(", .is_try = true },
        .file_read_bytes => .{ .z = "net_http_rt.fileReadBytes(", .is_try = true },
        .file_write_bytes => .{ .z = "net_http_rt.fileWriteBytes(", .is_try = true },
        .file_rmdir => .{ .z = "net_http_rt.fileRmdir(", .is_try = true },
        .file_stat => .{ .z = "net_http_rt.fileStat(", .is_try = true },
        .net_tcp_connect => .{ .z = "net_http_rt.tcpConnect(", .is_try = true },
        .net_tcp_listen => .{ .z = "net_http_rt.tcpListen(", .is_try = true },
        .net_tcp_accept => .{ .z = "net_http_rt.tcpAccept(", .is_try = true },
        .net_tcp_read => .{ .z = "net_http_rt.tcpRead(", .is_try = true },
        .net_tcp_readline => .{ .z = "net_http_rt.tcpReadLine(", .is_try = true },
        .net_tcp_write => .{ .z = "net_http_rt.tcpWrite(", .is_try = true },
        .net_tcp_close => .{ .z = "net_http_rt.tcpClose(" },
        .net_listener_port => .{ .z = "net_http_rt.listenerPort(" },
        .net_listener_close => .{ .z = "net_http_rt.listenerClose(" },
        .net_udp_bind => .{ .z = "net_http_rt.udpBind(", .is_try = true },
        .net_udp_port => .{ .z = "net_http_rt.udpPort(" },
        .net_udp_send_to => .{ .z = "net_http_rt.udpSendTo(", .is_try = true },
        .net_udp_recv_from => .{ .z = "net_http_rt.udpRecvFrom(", .is_try = true },
        .net_udp_close => .{ .z = "net_http_rt.udpClose(" },
        .op_floordiv => .{ .z = "rt.kiranaFloorDiv(", .is_try = true },
        .op_pow => .{ .z = "rt.kiranaPow(" },
        .op_bit_and => .{ .z = "rt.kiranaBitAnd(" },
        .op_bit_or => .{ .z = "rt.kiranaBitOr(" },
        .op_bit_xor => .{ .z = "rt.kiranaBitXor(" },
        .op_bit_shl => .{ .z = "rt.kiranaShl(" },
        .op_bit_shr => .{ .z = "rt.kiranaShr(" },
        .op_bit_not => .{ .z = "rt.kiranaBitNot(" },
        .math_sqrt => .{ .z = "net_http_rt.mathSqrt(" },
        .math_sin => .{ .z = "net_http_rt.mathSin(" },
        .math_cos => .{ .z = "net_http_rt.mathCos(" },
        .math_tan => .{ .z = "net_http_rt.mathTan(" },
        .math_atan2 => .{ .z = "net_http_rt.mathAtan2(" },
        .math_log => .{ .z = "net_http_rt.mathLog(" },
        .math_exp => .{ .z = "net_http_rt.mathExp(" },
        .math_floor => .{ .z = "net_http_rt.mathFloor(" },
        .math_ceil => .{ .z = "net_http_rt.mathCeil(" },
        .math_round => .{ .z = "net_http_rt.mathRound(" },
        .math_isnan => .{ .z = "net_http_rt.mathIsNan(" },
        .math_isinf => .{ .z = "net_http_rt.mathIsInf(" },
        .math_random => .{ .z = "net_http_rt.mathRandom(" },
        .sys_argv => .{ .z = "net_http_rt.sysArgv(" },
        .sys_exit => .{ .z = "net_http_rt.sysExit(" },
        .sys_platform => .{ .z = "net_http_rt.sysPlatform(" },
        .sys_arch => .{ .z = "net_http_rt.sysArch(" },
        .sys_stdin_line => .{ .z = "rt.kiranaStdinLine(", .is_try = true },
    };
}

pub fn emitHostIntrinsic(comptime AotError: type, self: anytype, line: usize, n: []const u8, args: []const ast.ExprId, super_base: ?[]const u8, emitExpr: anytype) AotError!bool {
    if (!std.mem.startsWith(u8, n, "__kirana_")) return false;
    const spec: HostEmitSpec = if (std.mem.eql(u8, n, "__kirana_exception"))
        .{ .z = "rt.RtVal.from(" }
    else if (config.hostBuiltin(n)) |id|
        hostIntrinsicSpec(id)
    else
        return self.fail(line, "unsupported host intrinsic in AOT mode");
    if (spec.is_try) try self.write("(try ");
    try self.write(spec.z);
    for (args, 0..) |a, i| {
        if (i > 0) try self.write(", ");
        try emitExpr(AotError, self, a, super_base);
    }
    try self.write(if (spec.is_try) "))" else ")");
    return true;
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
