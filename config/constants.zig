//! Central KiranaLang configuration. Front-end and runtime code import this
//! module for O(1) keyword normalization, source profiles, and host builtins.

const std = @import("std");

pub const language_name = "KiranaLang";
pub const source_extension = ".krn";
pub const SourceLanguage = enum(u8) { en = 0, kn = 1, knu = 2 };
pub const default_language: SourceLanguage = .en;
pub const canonical_receiver_name = "tanna";
pub const receiver_names = [_][]const u8{ "tanna", "self", "ತನ್ನ" };
pub const super_names = [_][]const u8{ "super", "guru" };

pub fn isReceiverName(name: []const u8) bool {
    for (receiver_names) |candidate| if (std.mem.eql(u8, candidate, name)) return true;
    return false;
}

pub fn isSuperName(name: []const u8) bool {
    for (super_names) |candidate| if (std.mem.eql(u8, candidate, name)) return true;
    return false;
}
pub const LanguageHeaderError = error{InvalidLanguageHeader};
pub const spaces_per_indent: usize = 4;
pub const tab_width: usize = 4;
pub const max_identifier_bytes: usize = 256;
pub const max_string_bytes: usize = 16 * 1024 * 1024;

pub const HostBuiltin = enum(u8) {
    task_cancel,
    task_release,
    task_done,
    channel_create,
    channel_send,
    channel_recv,
    channel_close,
    read_text,
    write_text,
    path_join,
    path_basename,
    path_dirname,
    clock_mono,
    clock_wall,
    json_encode,
    json_decode,
    bytes_encode,
    bytes_decode,
    log,
    assert_equal,
    env_get,
    task_wait_timeout,
    channel_send_timeout,
    channel_recv_timeout,
    http_send,
    http_session_open,
    http_session_close,
    http_request_method,
    http_request_path,
    http_request_body,
    http_respond,
    http_req_headers,
    http_req_query,
    http_set_header,
    http_respond_json,
    buf_alloc,
    buf_from_str,
    buf_to_str,
    buf_len,
    buf_dtype,
    buf_get,
    buf_set,
    buf_fill,
    buf_slice,
    buf_concat,
    buf_sum,
    buf_dot,
    buf_set_i64_str,
    buf_get_i64_str,
    ffi_open,
    ffi_close,
    ffi_has_symbol,
    ffi_call_i64_1,
    ffi_call_i64_2,
    ffi_call_f64_2,
    ffi_call_cstr_i64,
    ffi_call_buf_i64,
    ffi_call_buf_f64,
    ffi_call_buf2_i64,
    fn_meta,
    cpu_count,
    task_is_cancelled,
    shared_int_create,
    shared_int_get,
    shared_int_set,
    shared_int_add,
    shared_int_cas,
    shared_dict_create,
    shared_dict_put,
    shared_dict_get,
    shared_dict_has,
    shared_dict_del,
    shared_dict_len,
    proc_exec,
    proc_spawn,
    proc_write,
    proc_write_line,
    proc_read_line,
    proc_read_available,
    proc_read_until,
    proc_read_err_line,
    proc_read_err_available,
    proc_close_stdin,
    proc_is_alive,
    proc_kill,
    proc_wait,
    conv_int,
    conv_float,
    conv_str,
    conv_bool,
    conv_list,
    conv_tuple,
    conv_set,
    range_list,
    has_method,
    file_open,
    file_read,
    file_readline,
    file_write,
    file_flush,
    file_seek,
    file_tell,
    file_close,
    file_exists,
    file_is_file,
    file_is_dir,
    file_size,
    file_remove,
    file_rename,
    file_mkdir,
    file_listdir,
    file_cwd,
    file_abs_path,
    net_tcp_connect,
    net_tcp_listen,
    net_tcp_accept,
    net_tcp_read,
    net_tcp_readline,
    net_tcp_write,
    net_tcp_close,
    net_listener_port,
    net_listener_close,
    net_udp_bind,
    net_udp_port,
    net_udp_send_to,
    net_udp_recv_from,
    net_udp_close,
};

pub const HostSpec = struct { name: []const u8, arguments: u8, blocking: bool = false };

pub const host_builtins = [_]HostSpec{
    .{ .name = "__kirana_task_cancel", .arguments = 1 },
    .{ .name = "__kirana_task_release", .arguments = 1 },
    .{ .name = "__kirana_task_done", .arguments = 1 },
    .{ .name = "__kirana_channel", .arguments = 1 },
    .{ .name = "__kirana_send", .arguments = 2 },
    .{ .name = "__kirana_receive", .arguments = 1 },
    .{ .name = "__kirana_close_channel", .arguments = 1 },
    .{ .name = "__kirana_read_text", .arguments = 1, .blocking = true },
    .{ .name = "__kirana_write_text", .arguments = 2, .blocking = true },
    .{ .name = "__kirana_path_join", .arguments = 2 },
    .{ .name = "__kirana_basename", .arguments = 1 },
    .{ .name = "__kirana_dirname", .arguments = 1 },
    .{ .name = "__kirana_monotonic", .arguments = 0 },
    .{ .name = "__kirana_wall_time", .arguments = 0 },
    .{ .name = "__kirana_json_encode", .arguments = 1 },
    .{ .name = "__kirana_json_decode", .arguments = 1 },
    .{ .name = "__kirana_encode_utf8", .arguments = 1 },
    .{ .name = "__kirana_decode_utf8", .arguments = 1 },
    .{ .name = "__kirana_log", .arguments = 2 },
    .{ .name = "__kirana_assert_equal", .arguments = 2 },
    .{ .name = "__kirana_env", .arguments = 1, .blocking = true },
    .{ .name = "__kirana_wait_for", .arguments = 2 },
    .{ .name = "__kirana_send_for", .arguments = 3 },
    .{ .name = "__kirana_receive_for", .arguments = 2 },
    .{ .name = "__kirana_http_send", .arguments = 6, .blocking = true },
    .{ .name = "__kirana_http_session_open", .arguments = 0 },
    .{ .name = "__kirana_http_session_close", .arguments = 1 },
    .{ .name = "__kirana_http_method", .arguments = 0 },
    .{ .name = "__kirana_http_path", .arguments = 0 },
    .{ .name = "__kirana_http_body", .arguments = 0 },
    .{ .name = "__kirana_http_respond", .arguments = 2 },
    .{ .name = "__kirana_http_req_headers", .arguments = 0 },
    .{ .name = "__kirana_http_req_query", .arguments = 0 },
    .{ .name = "__kirana_http_set_header", .arguments = 2 },
    .{ .name = "__kirana_http_respond_json", .arguments = 2 },
    .{ .name = "__kirana_buf_alloc", .arguments = 2 },
    .{ .name = "__kirana_buf_from_str", .arguments = 1 },
    .{ .name = "__kirana_buf_to_str", .arguments = 1 },
    .{ .name = "__kirana_buf_len", .arguments = 1 },
    .{ .name = "__kirana_buf_dtype", .arguments = 1 },
    .{ .name = "__kirana_buf_get", .arguments = 2 },
    .{ .name = "__kirana_buf_set", .arguments = 3 },
    .{ .name = "__kirana_buf_fill", .arguments = 2 },
    .{ .name = "__kirana_buf_slice", .arguments = 3 },
    .{ .name = "__kirana_buf_concat", .arguments = 2 },
    .{ .name = "__kirana_buf_sum", .arguments = 1 },
    .{ .name = "__kirana_buf_dot", .arguments = 2 },
    .{ .name = "__kirana_buf_set_i64_str", .arguments = 3 },
    .{ .name = "__kirana_buf_get_i64_str", .arguments = 2 },
    .{ .name = "__kirana_ffi_open", .arguments = 1 },
    .{ .name = "__kirana_ffi_close", .arguments = 1 },
    .{ .name = "__kirana_ffi_has_symbol", .arguments = 2 },
    .{ .name = "__kirana_ffi_call_i64_1", .arguments = 3 },
    .{ .name = "__kirana_ffi_call_i64_2", .arguments = 4 },
    .{ .name = "__kirana_ffi_call_f64_2", .arguments = 4 },
    .{ .name = "__kirana_ffi_call_cstr_i64", .arguments = 3 },
    .{ .name = "__kirana_ffi_call_buf_i64", .arguments = 3 },
    .{ .name = "__kirana_ffi_call_buf_f64", .arguments = 3 },
    .{ .name = "__kirana_ffi_call_buf2_i64", .arguments = 4 },
    .{ .name = "__kirana_fn_meta", .arguments = 1 },
    .{ .name = "__kirana_cpu_count", .arguments = 0 },
    .{ .name = "__kirana_task_is_cancelled", .arguments = 0 },
    .{ .name = "__kirana_shared_int", .arguments = 1 },
    .{ .name = "__kirana_shared_get", .arguments = 1 },
    .{ .name = "__kirana_shared_set", .arguments = 2 },
    .{ .name = "__kirana_shared_add", .arguments = 2 },
    .{ .name = "__kirana_shared_cas", .arguments = 3 },
    .{ .name = "__kirana_shared_dict", .arguments = 0 },
    .{ .name = "__kirana_shared_put", .arguments = 3 },
    .{ .name = "__kirana_shared_get_key", .arguments = 2 },
    .{ .name = "__kirana_shared_has", .arguments = 2 },
    .{ .name = "__kirana_shared_del", .arguments = 2 },
    .{ .name = "__kirana_shared_len", .arguments = 1 },
    .{ .name = "__kirana_proc_exec", .arguments = 3, .blocking = true },
    .{ .name = "__kirana_proc_spawn", .arguments = 1 },
    .{ .name = "__kirana_proc_write", .arguments = 2 },
    .{ .name = "__kirana_proc_write_line", .arguments = 2 },
    .{ .name = "__kirana_proc_read_line", .arguments = 2, .blocking = true },
    .{ .name = "__kirana_proc_read_available", .arguments = 2, .blocking = true },
    .{ .name = "__kirana_proc_read_until", .arguments = 3, .blocking = true },
    .{ .name = "__kirana_proc_read_err_line", .arguments = 2, .blocking = true },
    .{ .name = "__kirana_proc_read_err_available", .arguments = 2, .blocking = true },
    .{ .name = "__kirana_proc_close_stdin", .arguments = 1 },
    .{ .name = "__kirana_proc_is_alive", .arguments = 1 },
    .{ .name = "__kirana_proc_kill", .arguments = 1 },
    .{ .name = "__kirana_proc_wait", .arguments = 1, .blocking = true },
    .{ .name = "__kirana_to_int", .arguments = 1 },
    .{ .name = "__kirana_to_float", .arguments = 1 },
    .{ .name = "__kirana_to_str", .arguments = 1 },
    .{ .name = "__kirana_to_bool", .arguments = 1 },
    .{ .name = "__kirana_to_list", .arguments = 1 },
    .{ .name = "__kirana_to_tuple", .arguments = 1 },
    .{ .name = "__kirana_to_set", .arguments = 1 },
    .{ .name = "__kirana_range_list", .arguments = 3 },
    .{ .name = "__kirana_has_method", .arguments = 2 },
    .{ .name = "__kirana_file_open", .arguments = 2 },
    .{ .name = "__kirana_file_read", .arguments = 2 },
    .{ .name = "__kirana_file_readline", .arguments = 1 },
    .{ .name = "__kirana_file_write", .arguments = 2 },
    .{ .name = "__kirana_file_flush", .arguments = 1 },
    .{ .name = "__kirana_file_seek", .arguments = 2 },
    .{ .name = "__kirana_file_tell", .arguments = 1 },
    .{ .name = "__kirana_file_close", .arguments = 1 },
    .{ .name = "__kirana_file_exists", .arguments = 1 },
    .{ .name = "__kirana_file_is_file", .arguments = 1 },
    .{ .name = "__kirana_file_is_dir", .arguments = 1 },
    .{ .name = "__kirana_file_size", .arguments = 1 },
    .{ .name = "__kirana_file_remove", .arguments = 1 },
    .{ .name = "__kirana_file_rename", .arguments = 2 },
    .{ .name = "__kirana_file_mkdir", .arguments = 1 },
    .{ .name = "__kirana_file_listdir", .arguments = 1 },
    .{ .name = "__kirana_file_cwd", .arguments = 0 },
    .{ .name = "__kirana_file_abs_path", .arguments = 1 },
    .{ .name = "__kirana_net_tcp_connect", .arguments = 2, .blocking = true },
    .{ .name = "__kirana_net_tcp_listen", .arguments = 2 },
    .{ .name = "__kirana_net_tcp_accept", .arguments = 1, .blocking = true },
    .{ .name = "__kirana_net_tcp_read", .arguments = 2, .blocking = true },
    .{ .name = "__kirana_net_tcp_readline", .arguments = 1, .blocking = true },
    .{ .name = "__kirana_net_tcp_write", .arguments = 2, .blocking = true },
    .{ .name = "__kirana_net_tcp_close", .arguments = 1 },
    .{ .name = "__kirana_net_listener_port", .arguments = 1 },
    .{ .name = "__kirana_net_listener_close", .arguments = 1 },
    .{ .name = "__kirana_net_udp_bind", .arguments = 2 },
    .{ .name = "__kirana_net_udp_port", .arguments = 1 },
    .{ .name = "__kirana_net_udp_send_to", .arguments = 4, .blocking = true },
    .{ .name = "__kirana_net_udp_recv_from", .arguments = 2, .blocking = true },
    .{ .name = "__kirana_net_udp_close", .arguments = 1 },
};

const host_builtin_map = std.StaticStringMap(HostBuiltin).initComptime(.{
    .{ "__kirana_task_cancel", .task_cancel },
    .{ "__kirana_task_release", .task_release },
    .{ "__kirana_task_done", .task_done },
    .{ "__kirana_channel", .channel_create },
    .{ "__kirana_send", .channel_send },
    .{ "__kirana_receive", .channel_recv },
    .{ "__kirana_close_channel", .channel_close },
    .{ "__kirana_read_text", .read_text },
    .{ "__kirana_write_text", .write_text },
    .{ "__kirana_path_join", .path_join },
    .{ "__kirana_basename", .path_basename },
    .{ "__kirana_dirname", .path_dirname },
    .{ "__kirana_monotonic", .clock_mono },
    .{ "__kirana_wall_time", .clock_wall },
    .{ "__kirana_json_encode", .json_encode },
    .{ "__kirana_json_decode", .json_decode },
    .{ "__kirana_encode_utf8", .bytes_encode },
    .{ "__kirana_decode_utf8", .bytes_decode },
    .{ "__kirana_log", .log },
    .{ "__kirana_assert_equal", .assert_equal },
    .{ "__kirana_env", .env_get },
    .{ "__kirana_wait_for", .task_wait_timeout },
    .{ "__kirana_send_for", .channel_send_timeout },
    .{ "__kirana_receive_for", .channel_recv_timeout },
    .{ "__kirana_http_send", .http_send },
    .{ "__kirana_http_session_open", .http_session_open },
    .{ "__kirana_http_session_close", .http_session_close },
    .{ "__kirana_http_method", .http_request_method },
    .{ "__kirana_http_path", .http_request_path },
    .{ "__kirana_http_body", .http_request_body },
    .{ "__kirana_http_respond", .http_respond },
    .{ "__kirana_http_req_headers", .http_req_headers },
    .{ "__kirana_http_req_query", .http_req_query },
    .{ "__kirana_http_set_header", .http_set_header },
    .{ "__kirana_http_respond_json", .http_respond_json },
    .{ "__kirana_buf_alloc", .buf_alloc },
    .{ "__kirana_buf_from_str", .buf_from_str },
    .{ "__kirana_buf_to_str", .buf_to_str },
    .{ "__kirana_buf_len", .buf_len },
    .{ "__kirana_buf_dtype", .buf_dtype },
    .{ "__kirana_buf_get", .buf_get },
    .{ "__kirana_buf_set", .buf_set },
    .{ "__kirana_buf_fill", .buf_fill },
    .{ "__kirana_buf_slice", .buf_slice },
    .{ "__kirana_buf_concat", .buf_concat },
    .{ "__kirana_buf_sum", .buf_sum },
    .{ "__kirana_buf_dot", .buf_dot },
    .{ "__kirana_buf_set_i64_str", .buf_set_i64_str },
    .{ "__kirana_buf_get_i64_str", .buf_get_i64_str },
    .{ "__kirana_ffi_open", .ffi_open },
    .{ "__kirana_ffi_close", .ffi_close },
    .{ "__kirana_ffi_has_symbol", .ffi_has_symbol },
    .{ "__kirana_ffi_call_i64_1", .ffi_call_i64_1 },
    .{ "__kirana_ffi_call_i64_2", .ffi_call_i64_2 },
    .{ "__kirana_ffi_call_f64_2", .ffi_call_f64_2 },
    .{ "__kirana_ffi_call_cstr_i64", .ffi_call_cstr_i64 },
    .{ "__kirana_ffi_call_buf_i64", .ffi_call_buf_i64 },
    .{ "__kirana_ffi_call_buf_f64", .ffi_call_buf_f64 },
    .{ "__kirana_ffi_call_buf2_i64", .ffi_call_buf2_i64 },
    .{ "__kirana_fn_meta", .fn_meta },
    .{ "__kirana_cpu_count", .cpu_count },
    .{ "__kirana_task_is_cancelled", .task_is_cancelled },
    .{ "__kirana_shared_int", .shared_int_create },
    .{ "__kirana_shared_get", .shared_int_get },
    .{ "__kirana_shared_set", .shared_int_set },
    .{ "__kirana_shared_add", .shared_int_add },
    .{ "__kirana_shared_cas", .shared_int_cas },
    .{ "__kirana_shared_dict", .shared_dict_create },
    .{ "__kirana_shared_put", .shared_dict_put },
    .{ "__kirana_shared_get_key", .shared_dict_get },
    .{ "__kirana_shared_has", .shared_dict_has },
    .{ "__kirana_shared_del", .shared_dict_del },
    .{ "__kirana_shared_len", .shared_dict_len },
    .{ "__kirana_proc_exec", .proc_exec },
    .{ "__kirana_proc_spawn", .proc_spawn },
    .{ "__kirana_proc_write", .proc_write },
    .{ "__kirana_proc_write_line", .proc_write_line },
    .{ "__kirana_proc_read_line", .proc_read_line },
    .{ "__kirana_proc_read_available", .proc_read_available },
    .{ "__kirana_proc_read_until", .proc_read_until },
    .{ "__kirana_proc_read_err_line", .proc_read_err_line },
    .{ "__kirana_proc_read_err_available", .proc_read_err_available },
    .{ "__kirana_proc_close_stdin", .proc_close_stdin },
    .{ "__kirana_proc_is_alive", .proc_is_alive },
    .{ "__kirana_proc_kill", .proc_kill },
    .{ "__kirana_proc_wait", .proc_wait },
    .{ "__kirana_to_int", .conv_int },
    .{ "__kirana_to_float", .conv_float },
    .{ "__kirana_to_str", .conv_str },
    .{ "__kirana_to_bool", .conv_bool },
    .{ "__kirana_to_list", .conv_list },
    .{ "__kirana_to_tuple", .conv_tuple },
    .{ "__kirana_to_set", .conv_set },
    .{ "__kirana_range_list", .range_list },
    .{ "__kirana_has_method", .has_method },
    .{ "__kirana_file_open", .file_open },
    .{ "__kirana_file_read", .file_read },
    .{ "__kirana_file_readline", .file_readline },
    .{ "__kirana_file_write", .file_write },
    .{ "__kirana_file_flush", .file_flush },
    .{ "__kirana_file_seek", .file_seek },
    .{ "__kirana_file_tell", .file_tell },
    .{ "__kirana_file_close", .file_close },
    .{ "__kirana_file_exists", .file_exists },
    .{ "__kirana_file_is_file", .file_is_file },
    .{ "__kirana_file_is_dir", .file_is_dir },
    .{ "__kirana_file_size", .file_size },
    .{ "__kirana_file_remove", .file_remove },
    .{ "__kirana_file_rename", .file_rename },
    .{ "__kirana_file_mkdir", .file_mkdir },
    .{ "__kirana_file_listdir", .file_listdir },
    .{ "__kirana_file_cwd", .file_cwd },
    .{ "__kirana_file_abs_path", .file_abs_path },
    .{ "__kirana_net_tcp_connect", .net_tcp_connect },
    .{ "__kirana_net_tcp_listen", .net_tcp_listen },
    .{ "__kirana_net_tcp_accept", .net_tcp_accept },
    .{ "__kirana_net_tcp_read", .net_tcp_read },
    .{ "__kirana_net_tcp_readline", .net_tcp_readline },
    .{ "__kirana_net_tcp_write", .net_tcp_write },
    .{ "__kirana_net_tcp_close", .net_tcp_close },
    .{ "__kirana_net_listener_port", .net_listener_port },
    .{ "__kirana_net_listener_close", .net_listener_close },
    .{ "__kirana_net_udp_bind", .net_udp_bind },
    .{ "__kirana_net_udp_port", .net_udp_port },
    .{ "__kirana_net_udp_send_to", .net_udp_send_to },
    .{ "__kirana_net_udp_recv_from", .net_udp_recv_from },
    .{ "__kirana_net_udp_close", .net_udp_close },
});

pub fn hostBuiltin(name: []const u8) ?HostBuiltin {
    return host_builtin_map.get(name);
}

comptime {
    if (host_builtins.len != @typeInfo(HostBuiltin).@"enum".field_names.len)
        @compileError("host builtin descriptors must match the opcode registry");
}

pub const CoreBuiltin = enum { print, type_query, sleep, range };
pub const CoreBuiltinDescriptor = struct {
    kind: CoreBuiltin,
    english: []const u8,
    kanglish: []const u8,
    kannada: []const u8,
    doc: []const u8,
};

pub const core_builtins = [_]CoreBuiltinDescriptor{
    .{ .kind = .print, .english = "print", .kanglish = "mudrisu", .kannada = "ಮುದ್ರಿಸು", .doc = "Writes a value to stdout." },
    .{ .kind = .type_query, .english = "type", .kanglish = "vidha", .kannada = "ವಿಧ", .doc = "Returns the runtime type name of a value." },
    .{ .kind = .sleep, .english = "sleep", .kanglish = "malagu", .kannada = "ಮಲಗು", .doc = "Cooperatively suspends the current task for ms milliseconds." },
    .{ .kind = .range, .english = "range", .kanglish = "shreni", .kannada = "ಶ್ರೇಣಿ", .doc = "Zero-allocation integer loop range in for loops." },
};

pub fn isCoreBuiltin(language: SourceLanguage, name: []const u8, kind: CoreBuiltin) bool {
    const desc = core_builtins[@backingInt(kind)];
    return switch (language) {
        .en => std.mem.eql(u8, name, desc.english),
        .kn => std.mem.eql(u8, name, desc.kanglish),
        .knu => std.mem.eql(u8, name, desc.kannada),
    };
}

pub fn isCoreBuiltinAny(name: []const u8, kind: CoreBuiltin) bool {
    const desc = core_builtins[@backingInt(kind)];
    return std.mem.eql(u8, name, desc.english) or std.mem.eql(u8, name, desc.kanglish) or std.mem.eql(u8, name, desc.kannada);
}

pub fn findCoreBuiltin(name: []const u8) ?CoreBuiltinDescriptor {
    for (core_builtins) |desc| {
        if (std.mem.eql(u8, name, desc.english) or std.mem.eql(u8, name, desc.kanglish) or std.mem.eql(u8, name, desc.kannada)) return desc;
    }
    return null;
}

/// Canonical type/conversion tag shared across type analysis, AST lowering,
/// semantic analysis, and native AOT compilation. All multilingual spellings live here.
pub const TypeTag = enum { dynamic, none, boolean, integer, float, string, function, list, tuple, set, never };

const type_alias_map = std.StaticStringMap(TypeTag).initComptime(.{
    .{ "int", .integer },     .{ "integer", .integer },  .{ "sankhye", .integer },
    .{ "ಸಂಖ್ಯೆ", .integer },
    .{ "float", .float },     .{ "dashamsha", .float },
    .{ "ದಶಾಂಶ", .float },
    .{ "bool", .boolean },    .{ "boolean", .boolean },  .{ "tarka", .boolean },
    .{ "ತರ್ಕ", .boolean },
    .{ "str", .string },      .{ "string", .string },    .{ "padya", .string },
    .{ "ಪಠ್ಯ", .string },
    .{ "none", .none },       .{ "shunya", .none },
    .{ "ಶೂನ್ಯ", .none },
    .{ "dynamic", .dynamic }, .{ "dinamika", .dynamic }, .{ "function", .function },
    .{ "kriya", .function },
    .{ "ಕ್ರಿಯೆ", .function },
    .{ "list", .list },       .{ "patti", .list },
    .{ "ಪಟ್ಟಿ", .list },
    .{ "tuple", .tuple },     .{ "set", .set },          .{ "gumpu", .set },
    .{ "ಗುಂಪು", .set },
    .{ "never", .never },
});

pub fn resolveTypeTag(name: []const u8) ?TypeTag {
    return type_alias_map.get(name);
}

pub fn conversionBuiltin(name: []const u8) ?HostBuiltin {
    const tag = resolveTypeTag(name) orelse return null;
    // Exclude non-callable type keywords like "integer"/"boolean"/"none"/"dynamic"/"function"/"never"
    if (std.mem.eql(u8, name, "integer") or std.mem.eql(u8, name, "boolean")) return null;
    return switch (tag) {
        .integer => .conv_int,
        .float => .conv_float,
        .string => .conv_str,
        .boolean => .conv_bool,
        .list => .conv_list,
        .tuple => .conv_tuple,
        .set => .conv_set,
        else => null,
    };
}

pub fn isBuiltinName(name: []const u8) bool {
    if (hostBuiltin(name) != null) return true;
    if (findCoreBuiltin(name) != null) return true;
    if (conversionBuiltin(name) != null) return true;
    if (isSuperName(name)) return true;
    const legacy = [_][]const u8{ "add", "sub", "mul", "div", "mod", "__kirana_exception" };
    for (legacy) |entry| if (std.mem.eql(u8, name, entry)) return true;
    return false;
}

pub fn conversionItemsFor(language: SourceLanguage) []const [2][]const u8 {
    return switch (language) {
        .en => &[_][2][]const u8{
            .{ "int", "int(x) -> int" },           .{ "float", "float(x) -> float" },
            .{ "str", "str(x) -> str" },           .{ "bool", "bool(x) -> bool" },
            .{ "list", "list(iter) -> list" },     .{ "tuple", "tuple(iter) -> tuple" },
            .{ "set", "set(iter) -> set" },        .{ "self", "current class instance" },
            .{ "super", "parent class receiver" },
        },
        .kn => &[_][2][]const u8{
            .{ "sankhye", "sankhye(x) -> int" },  .{ "dashamsha", "dashamsha(x) -> float" },
            .{ "padya", "padya(x) -> str" },      .{ "tarka", "tarka(x) -> bool" },
            .{ "patti", "patti(iter) -> list" },  .{ "tuple", "tuple(iter) -> tuple" },
            .{ "gumpu", "gumpu(iter) -> set" },   .{ "tanna", "current class instance" },
            .{ "guru", "parent class receiver" },
        },
        .knu => &[_][2][]const u8{
            .{ "ಸಂಖ್ಯೆ", "ಸಂಖ್ಯೆ(x) -> int" },
            .{ "ದಶಾಂಶ", "ದಶಾಂಶ(x) -> float" },
            .{ "ಪಠ್ಯ", "ಪಠ್ಯ(x) -> str" },
            .{ "ತರ್ಕ", "ತರ್ಕ(x) -> bool" },
            .{ "ಪಟ್ಟಿ", "ಪಟ್ಟಿ(iter) -> list" },
            .{ "tuple", "tuple(iter) -> tuple" },
            .{ "ಗುಂಪು", "ಗುಂಪು(iter) -> set" },
            .{ "ತನ್ನ", "current class instance" },
        },
    };
}

pub fn isBuiltinOrReceiver(name: []const u8) bool {
    return isReceiverName(name) or isBuiltinName(name);
}

pub const KeywordEntry = struct { []const u8, []const u8 };

pub const kn_keywords = [_]KeywordEntry{
    // Kanglish profile
    .{ "adre", "if" },        .{ "inadre", "elif" },      .{ "illa", "else" },
    .{ "vargu", "while" },    .{ "prati", "for" },        .{ "nillu", "break" },
    .{ "munde", "continue" }, .{ "bidu", "pass" },        .{ "kriya", "function" },
    .{ "asama", "spawn" },    .{ "horabidu", "spawn" },   .{ "kaayu", "wait" },
    .{ "kodu", "return" },    .{ "taru", "yield" },       .{ "nodu", "try" },
    .{ "tappu", "except" },   .{ "kone", "finally" },     .{ "yese", "raise" },
    .{ "tago", "import" },    .{ "inda", "from" },        .{ "jote", "with" },
    .{ "aagi", "as" },        .{ "true", "true" },        .{ "false", "false" },
    .{ "none", "none" },      .{ "houdu", "true" },       .{ "sullu", "false" },
    .{ "shunya", "none" },    .{ "mattu", "and" },        .{ "athva", "or" },
    .{ "alla", "not" },       .{ "alli", "in" },          .{ "ide", "is" },
    .{ "roopa", "class" },    .{ "ella", "global" },      .{ "saarva", "public" },
    .{ "swanta", "private" }, .{ "vansha", "protected" }, .{ "olage", "internal" },
};

pub const knu_keywords = [_]KeywordEntry{
    // Kannada Unicode script profile (`# kirana: language=knu`)
    .{ "ಆದರೆ", "if" },
    .{ "ಇಲ್ಲದಿದ್ದರೆ", "elif" },
    .{ "ಇಲ್ಲ", "else" },
    .{ "ವರೆಗೆ", "while" },
    .{ "ಪ್ರತಿ", "for" },
    .{ "ನಿಲ್ಲು", "break" },
    .{ "ಮುಂದೆ", "continue" },
    .{ "ಬಿಡು", "pass" },
    .{ "ಕ್ರಿಯೆ", "function" },
    .{ "ಅಸಮ", "spawn" },
    .{ "ಹೊರಬಿಡು", "spawn" },
    .{ "ಕಾಯು", "wait" },
    .{ "ಕೊಡು", "return" },
    .{ "ತರು", "yield" },
    .{ "ನೋಡು", "try" },
    .{ "ತಪ್ಪು", "except" },
    .{ "ಕೊನೆ", "finally" },
    .{ "ಎಸೆ", "raise" },
    .{ "ತಗೋ", "import" },
    .{ "ಇಂದ", "from" },
    .{ "ಜೊತೆ", "with" },
    .{ "ಆಗಿ", "as" },
    .{ "ಸರಿ", "true" },
    .{ "ಸುಳ್ಳು", "false" },
    .{ "ಶೂನ್ಯ", "none" },
    .{ "ಮತ್ತು", "and" },
    .{ "ಅಥವಾ", "or" },
    .{ "ಅಲ್ಲ", "not" },
    .{ "ಅಲ್ಲಿ", "in" },
    .{ "ಇದೆ", "is" },
    .{ "ರೂಪ", "class" },
    .{ "ಎಲ್ಲ", "global" },
    .{ "ಸಾರ್ವ", "public" },
    .{ "ಸ್ವಂತ", "private" },
    .{ "ವಂಶ", "protected" },
    .{ "ಒಳಗೆ", "internal" },
};

pub const en_keywords = [_]KeywordEntry{
    .{ "if", "if" },             .{ "elif", "elif" },           .{ "else", "else" },
    .{ "while", "while" },       .{ "for", "for" },             .{ "break", "break" },
    .{ "continue", "continue" }, .{ "pass", "pass" },           .{ "function", "function" },
    .{ "fn", "function" },       .{ "def", "function" },        .{ "async", "spawn" },
    .{ "spawn", "spawn" },       .{ "wait", "wait" },           .{ "await", "wait" },
    .{ "return", "return" },     .{ "yield", "yield" },         .{ "try", "try" },
    .{ "except", "except" },     .{ "finally", "finally" },     .{ "raise", "raise" },
    .{ "import", "import" },     .{ "from", "from" },           .{ "with", "with" },
    .{ "as", "as" },             .{ "true", "true" },           .{ "false", "false" },
    .{ "none", "none" },         .{ "and", "and" },             .{ "or", "or" },
    .{ "not", "not" },           .{ "in", "in" },               .{ "is", "is" },
    .{ "class", "class" },       .{ "global", "global" },       .{ "public", "public" },
    .{ "private", "private" },   .{ "protected", "protected" }, .{ "internal", "internal" },
};

const kn_keyword_map = std.StaticStringMap([]const u8).initComptime(kn_keywords);
const knu_keyword_map = std.StaticStringMap([]const u8).initComptime(knu_keywords);
const en_keyword_map = std.StaticStringMap([]const u8).initComptime(en_keywords);

pub fn keywordsFor(language: SourceLanguage) []const KeywordEntry {
    return switch (language) {
        .en => &en_keywords,
        .kn => &kn_keywords,
        .knu => &knu_keywords,
    };
}

pub fn keywordCanonical(spelling: []const u8) ?[]const u8 {
    return kn_keyword_map.get(spelling) orelse knu_keyword_map.get(spelling);
}

pub fn keywordCanonicalFor(language: SourceLanguage, spelling: []const u8) ?[]const u8 {
    return switch (language) {
        .en => en_keyword_map.get(spelling),
        .kn => kn_keyword_map.get(spelling),
        .knu => knu_keyword_map.get(spelling),
    };
}

pub fn keywordIsCanonical(language: SourceLanguage, spelling: []const u8, canonical: []const u8) bool {
    return std.mem.eql(u8, keywordCanonicalFor(language, spelling) orelse "", canonical);
}

pub fn belongsToOtherLanguage(language: SourceLanguage, spelling: []const u8) bool {
    return switch (language) {
        .en => kn_keyword_map.has(spelling) or knu_keyword_map.has(spelling),
        .kn => en_keyword_map.has(spelling) or knu_keyword_map.has(spelling),
        .knu => en_keyword_map.has(spelling) or kn_keyword_map.has(spelling),
    };
}

pub fn languageFromHeader(source: []const u8) LanguageHeaderError!?SourceLanguage {
    const end = std.mem.indexOfScalar(u8, source, '\n') orelse source.len;
    const line = std.mem.trim(u8, source[0..end], " \t\r");
    const prefix = "# kirana: language=";
    if (!std.mem.startsWith(u8, line, prefix)) return null;
    const value = line[prefix.len..];
    if (std.mem.eql(u8, value, "en")) return .en;
    if (std.mem.eql(u8, value, "kn")) return .kn;
    if (std.mem.eql(u8, value, "knu")) return .knu;
    return error.InvalidLanguageHeader;
}
