//! Central KiranaLang configuration. Front-end and runtime code import this
//! module for O(1) keyword normalization, source profiles, and host builtins.

const std = @import("std");

pub const language_name = "KiranaLang";
pub const source_extension = ".krn";
pub const legacy_extension = ".rk";
pub const SourceLanguage = enum { kn, en };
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
    http_serve,
    http_request_method,
    http_request_path,
    http_request_body,
    http_respond,
};

pub const HostSpec = struct { name: []const u8, arguments: u8, blocking: bool = false };

pub const host_builtins = [_]HostSpec{
    .{ .name = "__ravi_task_cancel", .arguments = 1 },
    .{ .name = "__ravi_task_release", .arguments = 1 },
    .{ .name = "__ravi_task_done", .arguments = 1 },
    .{ .name = "__ravi_channel", .arguments = 1 },
    .{ .name = "__ravi_send", .arguments = 2 },
    .{ .name = "__ravi_receive", .arguments = 1 },
    .{ .name = "__ravi_close_channel", .arguments = 1 },
    .{ .name = "__ravi_read_text", .arguments = 1, .blocking = true },
    .{ .name = "__ravi_write_text", .arguments = 2, .blocking = true },
    .{ .name = "__ravi_path_join", .arguments = 2 },
    .{ .name = "__ravi_basename", .arguments = 1 },
    .{ .name = "__ravi_dirname", .arguments = 1 },
    .{ .name = "__ravi_monotonic", .arguments = 0 },
    .{ .name = "__ravi_wall_time", .arguments = 0 },
    .{ .name = "__ravi_json_encode", .arguments = 1 },
    .{ .name = "__ravi_json_decode", .arguments = 1 },
    .{ .name = "__ravi_encode_utf8", .arguments = 1 },
    .{ .name = "__ravi_decode_utf8", .arguments = 1 },
    .{ .name = "__ravi_log", .arguments = 2 },
    .{ .name = "__ravi_assert_equal", .arguments = 2 },
    .{ .name = "__ravi_env", .arguments = 1, .blocking = true },
    .{ .name = "__ravi_wait_for", .arguments = 2 },
    .{ .name = "__ravi_send_for", .arguments = 3 },
    .{ .name = "__ravi_receive_for", .arguments = 2 },
    .{ .name = "__kirana_http_serve", .arguments = 2, .blocking = true },
    .{ .name = "__kirana_http_method", .arguments = 0 },
    .{ .name = "__kirana_http_path", .arguments = 0 },
    .{ .name = "__kirana_http_body", .arguments = 0 },
    .{ .name = "__kirana_http_respond", .arguments = 2 },
};

const host_builtin_map = std.StaticStringMap(HostBuiltin).initComptime(.{
    .{ "__ravi_task_cancel", .task_cancel },       .{ "__kirana_task_cancel", .task_cancel },
    .{ "__ravi_task_release", .task_release },     .{ "__kirana_task_release", .task_release },
    .{ "__ravi_task_done", .task_done },           .{ "__kirana_task_done", .task_done },
    .{ "__ravi_channel", .channel_create },        .{ "__kirana_channel", .channel_create },
    .{ "__ravi_send", .channel_send },             .{ "__kirana_send", .channel_send },
    .{ "__ravi_receive", .channel_recv },          .{ "__kirana_receive", .channel_recv },
    .{ "__ravi_close_channel", .channel_close },   .{ "__kirana_close_channel", .channel_close },
    .{ "__ravi_read_text", .read_text },           .{ "__kirana_read_text", .read_text },
    .{ "__ravi_write_text", .write_text },         .{ "__kirana_write_text", .write_text },
    .{ "__ravi_path_join", .path_join },           .{ "__kirana_path_join", .path_join },
    .{ "__ravi_basename", .path_basename },        .{ "__kirana_basename", .path_basename },
    .{ "__ravi_dirname", .path_dirname },          .{ "__kirana_dirname", .path_dirname },
    .{ "__ravi_monotonic", .clock_mono },          .{ "__kirana_monotonic", .clock_mono },
    .{ "__ravi_wall_time", .clock_wall },          .{ "__kirana_wall_time", .clock_wall },
    .{ "__ravi_json_encode", .json_encode },       .{ "__kirana_json_encode", .json_encode },
    .{ "__ravi_json_decode", .json_decode },       .{ "__kirana_json_decode", .json_decode },
    .{ "__ravi_encode_utf8", .bytes_encode },      .{ "__kirana_encode_utf8", .bytes_encode },
    .{ "__ravi_decode_utf8", .bytes_decode },      .{ "__kirana_decode_utf8", .bytes_decode },
    .{ "__ravi_log", .log },                       .{ "__kirana_log", .log },
    .{ "__ravi_assert_equal", .assert_equal },     .{ "__kirana_assert_equal", .assert_equal },
    .{ "__ravi_env", .env_get },                   .{ "__kirana_env", .env_get },
    .{ "__ravi_wait_for", .task_wait_timeout },    .{ "__kirana_wait_for", .task_wait_timeout },
    .{ "__ravi_send_for", .channel_send_timeout }, .{ "__kirana_send_for", .channel_send_timeout },
    .{ "__ravi_receive_for", .channel_recv_timeout }, .{ "__kirana_receive_for", .channel_recv_timeout },
    .{ "__kirana_http_serve", .http_serve },
    .{ "__kirana_http_method", .http_request_method },
    .{ "__kirana_http_path", .http_request_path },
    .{ "__kirana_http_body", .http_request_body },
    .{ "__kirana_http_respond", .http_respond },
});

pub fn hostBuiltin(name: []const u8) ?HostBuiltin {
    return host_builtin_map.get(name);
}

comptime {
    if (host_builtins.len != @typeInfo(HostBuiltin).@"enum".field_names.len)
        @compileError("host builtin descriptors must match the opcode registry");
}

pub const Keyword = struct {
    spelling: []const u8,
    canonical: []const u8,
};

pub const keywords = [_]Keyword{
    .{ .spelling = "adre", .canonical = "if" },
    .{ .spelling = "inadre", .canonical = "elif" },
    .{ .spelling = "illa", .canonical = "else" },
    .{ .spelling = "vargu", .canonical = "while" },
    .{ .spelling = "prati", .canonical = "for" },
    .{ .spelling = "nillu", .canonical = "break" },
    .{ .spelling = "munde", .canonical = "continue" },
    .{ .spelling = "bidu", .canonical = "pass" },
    .{ .spelling = "kriya", .canonical = "function" },
    .{ .spelling = "asama", .canonical = "async" },
    .{ .spelling = "horabidu", .canonical = "spawn" },
    .{ .spelling = "kaayu", .canonical = "wait" },
    .{ .spelling = "kodu", .canonical = "return" },
    .{ .spelling = "taru", .canonical = "yield" },
    .{ .spelling = "nodu", .canonical = "try" },
    .{ .spelling = "tappu", .canonical = "except" },
    .{ .spelling = "kone", .canonical = "finally" },
    .{ .spelling = "yese", .canonical = "raise" },
    .{ .spelling = "tago", .canonical = "import" },
    .{ .spelling = "inda", .canonical = "from" },
    .{ .spelling = "jote", .canonical = "with" },
    .{ .spelling = "aagi", .canonical = "as" },
    .{ .spelling = "true", .canonical = "true" },
    .{ .spelling = "false", .canonical = "false" },
    .{ .spelling = "none", .canonical = "none" },
    .{ .spelling = "houdu", .canonical = "true" },
    .{ .spelling = "sullu", .canonical = "false" },
    .{ .spelling = "shunya", .canonical = "none" },
    .{ .spelling = "mattu", .canonical = "and" },
    .{ .spelling = "athva", .canonical = "or" },
    .{ .spelling = "alla", .canonical = "not" },
    .{ .spelling = "alli", .canonical = "in" },
    .{ .spelling = "ide", .canonical = "is" },
    .{ .spelling = "roopa", .canonical = "class" },
    .{ .spelling = "ella", .canonical = "global" },
    .{ .spelling = "saarva", .canonical = "public" },
    .{ .spelling = "swanta", .canonical = "private" },
    .{ .spelling = "vansha", .canonical = "protected" },
    .{ .spelling = "olage", .canonical = "internal" },
};

pub const english_keywords = [_]Keyword{
    .{ .spelling = "if", .canonical = "if" },               .{ .spelling = "elif", .canonical = "elif" },         .{ .spelling = "else", .canonical = "else" },
    .{ .spelling = "while", .canonical = "while" },         .{ .spelling = "for", .canonical = "for" },           .{ .spelling = "break", .canonical = "break" },
    .{ .spelling = "continue", .canonical = "continue" },   .{ .spelling = "pass", .canonical = "pass" },         .{ .spelling = "function", .canonical = "function" },
    .{ .spelling = "fn", .canonical = "function" },         .{ .spelling = "def", .canonical = "function" },      .{ .spelling = "async", .canonical = "async" },
    .{ .spelling = "spawn", .canonical = "spawn" },         .{ .spelling = "wait", .canonical = "wait" },         .{ .spelling = "await", .canonical = "wait" },
    .{ .spelling = "return", .canonical = "return" },       .{ .spelling = "yield", .canonical = "yield" },       .{ .spelling = "try", .canonical = "try" },
    .{ .spelling = "except", .canonical = "except" },       .{ .spelling = "finally", .canonical = "finally" },   .{ .spelling = "raise", .canonical = "raise" },
    .{ .spelling = "import", .canonical = "import" },       .{ .spelling = "from", .canonical = "from" },         .{ .spelling = "with", .canonical = "with" },
    .{ .spelling = "as", .canonical = "as" },               .{ .spelling = "true", .canonical = "true" },         .{ .spelling = "false", .canonical = "false" },
    .{ .spelling = "none", .canonical = "none" },           .{ .spelling = "and", .canonical = "and" },           .{ .spelling = "or", .canonical = "or" },
    .{ .spelling = "not", .canonical = "not" },             .{ .spelling = "in", .canonical = "in" },             .{ .spelling = "is", .canonical = "is" },
    .{ .spelling = "class", .canonical = "class" },         .{ .spelling = "global", .canonical = "global" },     .{ .spelling = "public", .canonical = "public" },
    .{ .spelling = "private", .canonical = "private" },     .{ .spelling = "protected", .canonical = "protected" }, .{ .spelling = "internal", .canonical = "internal" },
};

const kn_keyword_map = std.StaticStringMap([]const u8).initComptime(.{
    // Kanglish profile
    .{ "adre", "if" },       .{ "inadre", "elif" },     .{ "illa", "else" },
    .{ "vargu", "while" },   .{ "prati", "for" },       .{ "nillu", "break" },
    .{ "munde", "continue" }, .{ "bidu", "pass" },      .{ "kriya", "function" },
    .{ "asama", "async" },   .{ "horabidu", "spawn" },  .{ "kaayu", "wait" },
    .{ "kodu", "return" },   .{ "taru", "yield" },      .{ "nodu", "try" },
    .{ "tappu", "except" },  .{ "kone", "finally" },    .{ "yese", "raise" },
    .{ "tago", "import" },   .{ "inda", "from" },       .{ "jote", "with" },
    .{ "aagi", "as" },       .{ "true", "true" },       .{ "false", "false" },
    .{ "none", "none" },     .{ "houdu", "true" },      .{ "sullu", "false" },
    .{ "shunya", "none" },   .{ "mattu", "and" },       .{ "athva", "or" },
    .{ "alla", "not" },      .{ "alli", "in" },         .{ "ide", "is" },
    .{ "roopa", "class" },   .{ "ella", "global" },     .{ "saarva", "public" },
    .{ "swanta", "private" }, .{ "vansha", "protected" }, .{ "olage", "internal" },
    // Kannada Unicode script profile (zero runtime overhead — same canonical tokens!)
    .{ "ಆದರೆ", "if" },       .{ "ಇಲ್ಲದಿದ್ದರೆ", "elif" }, .{ "ಇಲ್ಲ", "else" },
    .{ "ವರೆಗೆ", "while" },    .{ "ಪ್ರತಿ", "for" },        .{ "ನಿಲ್ಲು", "break" },
    .{ "ಮುಂದೆ", "continue" }, .{ "ಬಿಡು", "pass" },       .{ "ಕ್ರಿಯೆ", "function" },
    .{ "ಅಸಮ", "async" },     .{ "ಹೊರಬಿಡು", "spawn" },    .{ "ಕಾಯು", "wait" },
    .{ "ಕೊಡು", "return" },    .{ "ತರು", "yield" },        .{ "ನೋಡು", "try" },
    .{ "ತಪ್ಪು", "except" },   .{ "ಕೊನೆ", "finally" },     .{ "ಎಸೆ", "raise" },
    .{ "ತಗೋ", "import" },    .{ "ಇಂದ", "from" },         .{ "ಜೊತೆ", "with" },
    .{ "ಆಗಿ", "as" },         .{ "ಸರಿ", "true" },         .{ "ಸುಳ್ಳು", "false" },
    .{ "ಶೂನ್ಯ", "none" },     .{ "ಮತ್ತು", "and" },        .{ "ಅಥವಾ", "or" },
    .{ "ಅಲ್ಲ", "not" },       .{ "ಅಲ್ಲಿ", "in" },          .{ "ಇದೆ", "is" },
    .{ "ರೂಪ", "class" },      .{ "ಎಲ್ಲ", "global" },       .{ "ಸಾರ್ವ", "public" },
    .{ "ಸ್ವಂತ", "private" },  .{ "ವಂಶ", "protected" },    .{ "ಒಳಗೆ", "internal" },
});

const en_keyword_map = std.StaticStringMap([]const u8).initComptime(.{
    .{ "if", "if" },           .{ "elif", "elif" },           .{ "else", "else" },
    .{ "while", "while" },     .{ "for", "for" },             .{ "break", "break" },
    .{ "continue", "continue" }, .{ "pass", "pass" },         .{ "function", "function" },
    .{ "fn", "function" },     .{ "def", "function" },        .{ "async", "async" },
    .{ "spawn", "spawn" },     .{ "wait", "wait" },           .{ "await", "wait" },
    .{ "return", "return" },   .{ "yield", "yield" },         .{ "try", "try" },
    .{ "except", "except" },   .{ "finally", "finally" },     .{ "raise", "raise" },
    .{ "import", "import" },   .{ "from", "from" },           .{ "with", "with" },
    .{ "as", "as" },           .{ "true", "true" },           .{ "false", "false" },
    .{ "none", "none" },       .{ "and", "and" },             .{ "or", "or" },
    .{ "not", "not" },         .{ "in", "in" },               .{ "is", "is" },
    .{ "class", "class" },     .{ "global", "global" },       .{ "public", "public" },
    .{ "private", "private" }, .{ "protected", "protected" }, .{ "internal", "internal" },
});

pub fn keywordCanonical(spelling: []const u8) ?[]const u8 {
    return kn_keyword_map.get(spelling);
}

pub fn keywordCanonicalFor(language: SourceLanguage, spelling: []const u8) ?[]const u8 {
    return if (language == .kn) kn_keyword_map.get(spelling) else en_keyword_map.get(spelling);
}

pub fn keywordIsCanonical(language: SourceLanguage, spelling: []const u8, canonical: []const u8) bool {
    return std.mem.eql(u8, keywordCanonicalFor(language, spelling) orelse "", canonical);
}

pub fn belongsToOtherLanguage(language: SourceLanguage, spelling: []const u8) bool {
    return if (language == .kn) en_keyword_map.has(spelling) else kn_keyword_map.has(spelling);
}

pub fn languageFromHeader(source: []const u8) LanguageHeaderError!?SourceLanguage {
    const end = std.mem.indexOfScalar(u8, source, '\n') orelse source.len;
    const line = std.mem.trim(u8, source[0..end], " \t\r");
    const prefixes = [_][]const u8{ "# kirana: language=", "# ravi: language=" };
    for (prefixes) |prefix| {
        if (std.mem.startsWith(u8, line, prefix)) {
            const value = line[prefix.len..];
            if (std.mem.eql(u8, value, "kn")) return .kn;
            if (std.mem.eql(u8, value, "en")) return .en;
            return error.InvalidLanguageHeader;
        }
    }
    return null;
}
