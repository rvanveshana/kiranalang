const std = @import("std");

pub fn lookup(path: []const u8) ?[]const u8 {
    if (std.mem.endsWith(u8, path, "kirana/math.krn") or std.mem.endsWith(u8, path, "kirana\\math.krn")) return @embedFile("kirana/math.krn");
    if (std.mem.endsWith(u8, path, "kirana/collections.krn") or std.mem.endsWith(u8, path, "kirana\\collections.krn")) return @embedFile("kirana/collections.krn");
    if (std.mem.endsWith(u8, path, "kirana/json.krn") or std.mem.endsWith(u8, path, "kirana\\json.krn")) return @embedFile("kirana/json.krn");
    if (std.mem.endsWith(u8, path, "kirana/buffers.krn") or std.mem.endsWith(u8, path, "kirana\\buffers.krn")) return @embedFile("kirana/buffers.krn");
    if (std.mem.endsWith(u8, path, "kirana/inspect.krn") or std.mem.endsWith(u8, path, "kirana\\inspect.krn")) return @embedFile("kirana/inspect.krn");
    if (std.mem.endsWith(u8, path, "kirana/testing.krn") or std.mem.endsWith(u8, path, "kirana\\testing.krn")) return @embedFile("kirana/testing.krn");
    if (std.mem.endsWith(u8, path, "kirana/time.krn") or std.mem.endsWith(u8, path, "kirana\\time.krn")) return @embedFile("kirana/time.krn");
    if (std.mem.endsWith(u8, path, "kirana/tasks.krn") or std.mem.endsWith(u8, path, "kirana\\tasks.krn")) return @embedFile("kirana/tasks.krn");
    if (std.mem.endsWith(u8, path, "kirana/http.krn") or std.mem.endsWith(u8, path, "kirana\\http.krn")) return @embedFile("kirana/http.krn");
    if (std.mem.endsWith(u8, path, "kirana/net.krn") or std.mem.endsWith(u8, path, "kirana\\net.krn")) return @embedFile("kirana/net.krn");
    if (std.mem.endsWith(u8, path, "kirana/files.krn") or std.mem.endsWith(u8, path, "kirana\\files.krn")) return @embedFile("kirana/files.krn");
    if (std.mem.endsWith(u8, path, "kirana/ffi.krn") or std.mem.endsWith(u8, path, "kirana\\ffi.krn")) return @embedFile("kirana/ffi.krn");
    if (std.mem.endsWith(u8, path, "kirana/process.krn") or std.mem.endsWith(u8, path, "kirana\\process.krn")) return @embedFile("kirana/process.krn");
    if (std.mem.endsWith(u8, path, "kirana/sys.krn") or std.mem.endsWith(u8, path, "kirana\\sys.krn")) return @embedFile("kirana/sys.krn");
    if (std.mem.endsWith(u8, path, "kirana/path.krn") or std.mem.endsWith(u8, path, "kirana\\path.krn")) return @embedFile("kirana/path.krn");
    if (std.mem.endsWith(u8, path, "kirana/regex.krn") or std.mem.endsWith(u8, path, "kirana\\regex.krn")) return @embedFile("kirana/regex.krn");
    if (std.mem.endsWith(u8, path, "kirana/regex_parse.krn") or std.mem.endsWith(u8, path, "kirana\\regex_parse.krn")) return @embedFile("kirana/regex_parse.krn");
    if (std.mem.endsWith(u8, path, "kirana/regex_nfa.krn") or std.mem.endsWith(u8, path, "kirana\\regex_nfa.krn")) return @embedFile("kirana/regex_nfa.krn");
    return null;
}
