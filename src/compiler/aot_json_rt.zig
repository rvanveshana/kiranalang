//! Embedded AOT JSON encoder/decoder runtime (`kirana_aot_json_rt.zig`).

const std = @import("std");
const rt = @import("kirana_aot_rt.zig");
const RtVal = rt.RtVal;
const RtList = rt.RtList;
const RtDict = rt.RtDict;

fn appendJsonVal(out: *std.ArrayListUnmanaged(u8), a: std.mem.Allocator, v: RtVal) void {
    switch (v) {
        .none => out.appendSlice(a, "null") catch {},
        .bool_v => |b| out.appendSlice(a, if (b) "true" else "false") catch {},
        .int_v => |n| {
            var tmp: [32]u8 = undefined;
            const s = std.fmt.bufPrint(&tmp, "{d}", .{n}) catch "";
            out.appendSlice(a, s) catch {};
        },
        .float_v => |f| {
            var tmp: [64]u8 = undefined;
            const s = std.fmt.bufPrint(&tmp, "{d}", .{f}) catch "";
            out.appendSlice(a, s) catch {};
        },
        .str_v => |s| {
            out.append(a, '"') catch {};
            for (s) |ch| switch (ch) {
                '"' => out.appendSlice(a, "\\\"") catch {},
                '\\' => out.appendSlice(a, "\\\\") catch {},
                '\n' => out.appendSlice(a, "\\n") catch {},
                '\r' => out.appendSlice(a, "\\r") catch {},
                '\t' => out.appendSlice(a, "\\t") catch {},
                else => out.append(a, ch) catch {},
            };
            out.append(a, '"') catch {};
        },
        .list_v => |l| {
            out.append(a, '[') catch {};
            for (l.items.items, 0..) |it, idx| {
                if (idx > 0) out.append(a, ',') catch {};
                appendJsonVal(out, a, it);
            }
            out.append(a, ']') catch {};
        },
        .dict_v => |d| {
            out.append(a, '{') catch {};
            var it = d.map.iterator();
            var first = true;
            while (it.next()) |entry| {
                if (!first) out.append(a, ',') catch {};
                first = false;
                appendJsonVal(out, a, entry.key_ptr.*);
                out.append(a, ':') catch {};
                appendJsonVal(out, a, entry.value_ptr.*);
            }
            out.append(a, '}') catch {};
        },
        .buf_v, .closure_v, .ptr_v, .object_v => out.appendSlice(a, "null") catch {},
    }
}

pub fn jsonEncode(v: anytype) []const u8 {
    const a = rt.allocator();
    var out: std.ArrayListUnmanaged(u8) = .empty;
    appendJsonVal(&out, a, RtVal.from(v));
    const owned = out.toOwnedSlice(a) catch return "";
    rt.trackBytes(owned);
    return owned;
}

const JsonParser = struct {
    src: []const u8,
    pos: usize = 0,

    fn skipWs(self: *JsonParser) void {
        while (self.pos < self.src.len and (self.src[self.pos] == ' ' or self.src[self.pos] == '\t' or self.src[self.pos] == '\n' or self.src[self.pos] == '\r')) self.pos += 1;
    }

    fn parseVal(self: *JsonParser) rt.KiranaError!RtVal {
        self.skipWs();
        if (self.pos >= self.src.len) return rt.throwBuiltin("JsonError", "unexpected end of JSON");
        return switch (self.src[self.pos]) {
            '"' => .{ .str_v = self.parseStr() },
            '[' => try self.parseArr(),
            '{' => try self.parseObj(),
            't' => blk: {
                self.pos += 4;
                break :blk .{ .bool_v = true };
            },
            'f' => blk: {
                self.pos += 5;
                break :blk .{ .bool_v = false };
            },
            'n' => blk: {
                self.pos += 4;
                break :blk .none;
            },
            else => self.parseNum(),
        };
    }

    fn parseStr(self: *JsonParser) []const u8 {
        self.pos += 1;
        const start = self.pos;
        while (self.pos < self.src.len and self.src[self.pos] != '"') {
            if (self.src[self.pos] == '\\') self.pos += 1;
            self.pos += 1;
        }
        const s = self.src[start..self.pos];
        if (self.pos < self.src.len) self.pos += 1;
        return s;
    }

    fn parseNum(self: *JsonParser) RtVal {
        const start = self.pos;
        var is_float = false;
        while (self.pos < self.src.len) {
            const c = self.src[self.pos];
            if ((c >= '0' and c <= '9') or c == '-' or c == '+') {
                self.pos += 1;
            } else if (c == '.' or c == 'e' or c == 'E') {
                is_float = true;
                self.pos += 1;
            } else break;
        }
        const slice = self.src[start..self.pos];
        if (is_float) return .{ .float_v = std.fmt.parseFloat(f64, slice) catch 0.0 };
        return .{ .int_v = std.fmt.parseInt(i64, slice, 10) catch 0 };
    }

    fn parseArr(self: *JsonParser) rt.KiranaError!RtVal {
        self.pos += 1;
        const list = RtList.create(&.{});
        self.skipWs();
        if (self.pos < self.src.len and self.src[self.pos] == ']') {
            self.pos += 1;
            return .{ .list_v = list };
        }
        while (self.pos < self.src.len) {
            list.append(try self.parseVal());
            self.skipWs();
            if (self.pos < self.src.len and self.src[self.pos] == ',') self.pos += 1 else break;
        }
        if (self.pos < self.src.len and self.src[self.pos] == ']') self.pos += 1;
        return .{ .list_v = list };
    }

    fn parseObj(self: *JsonParser) rt.KiranaError!RtVal {
        self.pos += 1;
        const dict = RtDict.create(&.{}, &.{});
        self.skipWs();
        if (self.pos < self.src.len and self.src[self.pos] == '}') {
            self.pos += 1;
            return .{ .dict_v = dict };
        }
        while (self.pos < self.src.len) {
            self.skipWs();
            const k = self.parseStr();
            self.skipWs();
            if (self.pos < self.src.len and self.src[self.pos] == ':') self.pos += 1;
            dict.update(k, try self.parseVal());
            self.skipWs();
            if (self.pos < self.src.len and self.src[self.pos] == ',') self.pos += 1 else break;
        }
        if (self.pos < self.src.len and self.src[self.pos] == '}') self.pos += 1;
        return .{ .dict_v = dict };
    }
};

pub fn jsonDecode(s_in: anytype) rt.KiranaError!RtVal {
    const s = rt.kiranaToStr(s_in);
    var p = JsonParser{ .src = s };
    return p.parseVal();
}
