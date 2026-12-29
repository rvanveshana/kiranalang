const std = @import("std");

pub const Owner = struct {
    pub const str: u8 = 1 << 0;
    pub const list: u8 = 1 << 1;
    pub const tuple: u8 = 1 << 2;
    pub const dict: u8 = 1 << 3;
    pub const set: u8 = 1 << 4;
    pub const all: u8 = str | list | tuple | dict | set;

    pub fn label(mask: u8) []const u8 {
        return switch (mask) {
            str => "str",
            list => "list",
            tuple => "tuple",
            dict => "dict",
            set => "set",
            else => "collection",
        };
    }
};

pub const Method = struct {
    english: []const u8,
    kannada: []const u8,
    kannada_unicode: []const u8,
    opcode: []const u8,
    arguments: usize,
    mutates: bool,
    owners: u8,
};

pub const methods = [_]Method{
    .{ .english = "lower", .kannada = "chikku", .kannada_unicode = "ಚಿಕ್ಕದು", .opcode = "string_lower", .arguments = 0, .mutates = false, .owners = Owner.str },
    .{ .english = "upper", .kannada = "doddu", .kannada_unicode = "ದೊಡ್ಡದು", .opcode = "string_upper", .arguments = 0, .mutates = false, .owners = Owner.str },
    .{ .english = "strip", .kannada = "kadi", .kannada_unicode = "ಕಡಿ", .opcode = "string_strip", .arguments = 0, .mutates = false, .owners = Owner.str },
    .{ .english = "find", .kannada = "huduk", .kannada_unicode = "ಹುಡುಕು", .opcode = "string_find", .arguments = 1, .mutates = false, .owners = Owner.str },
    .{ .english = "replace", .kannada = "badla", .kannada_unicode = "ಬದಲಿಸು", .opcode = "string_replace", .arguments = 2, .mutates = false, .owners = Owner.str },
    .{ .english = "split", .kannada = "ode", .kannada_unicode = "ಒಡೆ", .opcode = "string_split", .arguments = 1, .mutates = false, .owners = Owner.str },
    .{ .english = "join", .kannada = "jote", .kannada_unicode = "ಜೊತೆ", .opcode = "string_join", .arguments = 1, .mutates = false, .owners = Owner.str },
    .{ .english = "length", .kannada = "gatra", .kannada_unicode = "ಗಾತ್ರ", .opcode = "length", .arguments = 0, .mutates = false, .owners = Owner.all },
    .{ .english = "append", .kannada = "serisu", .kannada_unicode = "ಸೇರಿಸು", .opcode = "append_collection", .arguments = 1, .mutates = true, .owners = Owner.list | Owner.set },
    .{ .english = "insert", .kannada = "haku", .kannada_unicode = "ಹಾಕು", .opcode = "insert_collection", .arguments = 2, .mutates = true, .owners = Owner.list },
    .{ .english = "remove", .kannada = "tegi", .kannada_unicode = "ತೆಗೆ", .opcode = "remove_collection", .arguments = 1, .mutates = true, .owners = Owner.list | Owner.dict | Owner.set },
    .{ .english = "contains", .kannada = "olagide", .kannada_unicode = "ಒಳಗಿದೆ", .opcode = "contains_collection", .arguments = 1, .mutates = false, .owners = Owner.all },
    .{ .english = "clear", .kannada = "khaali", .kannada_unicode = "ಖಾಲಿ", .opcode = "clear_collection", .arguments = 0, .mutates = true, .owners = Owner.list | Owner.dict | Owner.set },
    .{ .english = "pop", .kannada = "kithu", .kannada_unicode = "ಕಿತ್ತು", .opcode = "pop_collection", .arguments = 0, .mutates = false, .owners = Owner.list },
    .{ .english = "count", .kannada = "enisu", .kannada_unicode = "ಎಣಿಸು", .opcode = "count_collection", .arguments = 0, .mutates = false, .owners = Owner.list | Owner.tuple | Owner.set },
    .{ .english = "reverse", .kannada = "ultha", .kannada_unicode = "ಉಲ್ಟಾ", .opcode = "reverse_collection", .arguments = 0, .mutates = true, .owners = Owner.list },
    .{ .english = "sort", .kannada = "jodisu", .kannada_unicode = "ಜೋಡಿಸು", .opcode = "sort_collection", .arguments = 0, .mutates = true, .owners = Owner.list },
    .{ .english = "get", .kannada = "tago", .kannada_unicode = "ತಗೋ", .opcode = "dict_get", .arguments = 1, .mutates = false, .owners = Owner.dict },
    .{ .english = "update", .kannada = "badala", .kannada_unicode = "ನವೀಕರಿಸು", .opcode = "dict_put", .arguments = 2, .mutates = true, .owners = Owner.dict },
    .{ .english = "keys", .kannada = "kili", .kannada_unicode = "ಕೀಲಿ", .opcode = "dict_keys", .arguments = 0, .mutates = false, .owners = Owner.dict },
    .{ .english = "values", .kannada = "bele", .kannada_unicode = "ಬೆಲೆ", .opcode = "dict_values", .arguments = 0, .mutates = false, .owners = Owner.dict },
    .{ .english = "items", .kannada = "jodi", .kannada_unicode = "ಜೋಡಿ", .opcode = "dict_items", .arguments = 0, .mutates = false, .owners = Owner.dict },
    .{ .english = "union", .kannada = "koodu", .kannada_unicode = "ಕೂಡು", .opcode = "set_union", .arguments = 1, .mutates = false, .owners = Owner.set },
    .{ .english = "intersection", .kannada = "ondu", .kannada_unicode = "ಒಂದು", .opcode = "set_intersection", .arguments = 1, .mutates = false, .owners = Owner.set },
    .{ .english = "difference", .kannada = "bere", .kannada_unicode = "ಬೇರೆ", .opcode = "set_difference", .arguments = 1, .mutates = false, .owners = Owner.set },
    .{ .english = "pop", .kannada = "kithu", .kannada_unicode = "ಕಿತ್ತು", .opcode = "pop_collection", .arguments = 1, .mutates = false, .owners = Owner.list | Owner.dict },
};
pub fn resolve(name: []const u8, language: anytype, arguments: usize) ?usize {
    for (methods, 0..) |method, index| {
        if (method.arguments != arguments) continue;
        switch (language) {
            .en => if (std.mem.eql(u8, method.english, name)) return index,
            .kn => if (std.mem.eql(u8, method.kannada, name)) return index,
            .knu => if (std.mem.eql(u8, method.kannada_unicode, name)) return index,
        }
    }
    return null;
}
