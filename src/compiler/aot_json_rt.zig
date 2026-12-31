//! Embedded AOT JSON encoder/decoder runtime (`kirana_aot_json_rt.zig`).
//! Single-pass streaming `std.json.Scanner` decoder (no intermediate AST) with
//! full RFC 8259 compliance, `\uXXXX` surrogate pairs, and bounded recursion depth.

const std = @import("std");
const rt = @import("kirana_aot_rt.zig");
const RtVal = rt.RtVal;
const RtList = rt.RtList;
const RtDict = rt.RtDict;

const max_json_depth: usize = 64;

fn appendJsonStr(out: *std.ArrayListUnmanaged(u8), a: std.mem.Allocator, s: []const u8) void {
    out.append(a, '"') catch {};
    var start: usize = 0;
    for (s, 0..) |ch, i| {
        if (ch < 0x20 or ch == '"' or ch == '\\') {
            if (i > start) out.appendSlice(a, s[start..i]) catch {};
            switch (ch) {
                '"' => out.appendSlice(a, "\\\"") catch {},
                '\\' => out.appendSlice(a, "\\\\") catch {},
                '\n' => out.appendSlice(a, "\\n") catch {},
                '\r' => out.appendSlice(a, "\\r") catch {},
                '\t' => out.appendSlice(a, "\\t") catch {},
                0x08 => out.appendSlice(a, "\\b") catch {},
                0x0c => out.appendSlice(a, "\\f") catch {},
                else => {
                    var esc: [6]u8 = undefined;
                    const text = std.fmt.bufPrint(&esc, "\\u00{x:0>2}", .{ch}) catch "";
                    out.appendSlice(a, text) catch {};
                },
            }
            start = i + 1;
        }
    }
    if (start < s.len) out.appendSlice(a, s[start..]) catch {};
    out.append(a, '"') catch {};
}

fn appendJsonVal(out: *std.ArrayListUnmanaged(u8), a: std.mem.Allocator, v: RtVal, depth: usize) void {
    if (depth > max_json_depth) {
        out.appendSlice(a, "null") catch {};
        return;
    }
    switch (v) {
        .none => out.appendSlice(a, "null") catch {},
        .bool_v => |b| out.appendSlice(a, if (b) "true" else "false") catch {},
        .int_v => |n| {
            var tmp: [24]u8 = undefined;
            var neg = false;
            var u: u64 = if (n < 0) blk: { neg = true; break :blk @as(u64, 0) -% @as(u64, @bitCast(n)); } else @intCast(n);
            var pos: usize = tmp.len;
            while (true) { pos -= 1; tmp[pos] = @intCast('0' + (u % 10)); u /= 10; if (u == 0) break; }
            if (neg) { pos -= 1; tmp[pos] = '-'; }
            out.appendSlice(a, tmp[pos..]) catch {};
        },
        .float_v => |f| {
            if (!std.math.isFinite(f)) {
                out.appendSlice(a, "null") catch {};
                return;
            }
            var tmp: [64]u8 = undefined;
            const s = std.fmt.bufPrint(&tmp, "{d}", .{f}) catch "0";
            out.appendSlice(a, s) catch {};
        },
        .str_v => |s| appendJsonStr(out, a, s),
        .list_v => |l| {
            out.append(a, '[') catch {};
            for (l.items.items, 0..) |it, idx| {
                if (idx > 0) out.append(a, ',') catch {};
                appendJsonVal(out, a, it, depth + 1);
            }
            out.append(a, ']') catch {};
        },
        .dict_v => |d| {
            out.append(a, '{') catch {};
            var first = true;
            if (d.int_only) {
                var it = d.int_map.iterator();
                while (it.next()) |entry| {
                    if (!first) out.append(a, ',') catch {};
                    first = false;
                    out.append(a, '"') catch {};
                    appendJsonVal(out, a, .{ .int_v = entry.key_ptr.* }, depth + 1);
                    out.appendSlice(a, "\":") catch {};
                    appendJsonVal(out, a, .{ .int_v = entry.value_ptr.* }, depth + 1);
                }
            } else {
                var it = d.map.iterator();
                while (it.next()) |entry| {
                    if (!first) out.append(a, ',') catch {};
                    first = false;
                    appendJsonStr(out, a, rt.kiranaToStr(entry.key_ptr.*));
                    out.append(a, ':') catch {};
                    appendJsonVal(out, a, entry.value_ptr.*, depth + 1);
                }
            }
            out.append(a, '}') catch {};
        },
        .buf_v, .closure_v, .ptr_v, .object_v => out.appendSlice(a, "null") catch {},
    }
}

pub fn jsonEncode(v: anytype) []const u8 {
    const a = rt.allocator();
    var out: std.ArrayListUnmanaged(u8) = .empty;
    out.ensureTotalCapacity(a, 128) catch {};
    appendJsonVal(&out, a, RtVal.from(v), 0);
    const owned = out.toOwnedSlice(a) catch return "";
    rt.trackBytes(owned);
    return owned;
}

fn decodeToken(sc: *std.json.Scanner, tok: std.json.Token, depth: usize) rt.KiranaError!RtVal {
    if (depth > max_json_depth) return rt.throwBuiltin("JsonError", "JSON nesting too deep");
    const a = rt.allocator();
    return switch (tok) {
        .null => .none,
        .true => .{ .bool_v = true },
        .false => .{ .bool_v = false },
        .number => |ns| blk: {
            if (std.fmt.parseInt(i64, ns, 10)) |iv| break :blk .{ .int_v = iv } else |_| {}
            if (std.fmt.parseFloat(f64, ns)) |fv| break :blk .{ .float_v = fv } else |_| {}
            return rt.throwBuiltin("JsonError", "invalid JSON number");
        },
        .allocated_number => |ns| blk: {
            defer a.free(ns);
            if (std.fmt.parseInt(i64, ns, 10)) |iv| break :blk .{ .int_v = iv } else |_| {}
            if (std.fmt.parseFloat(f64, ns)) |fv| break :blk .{ .float_v = fv } else |_| {}
            return rt.throwBuiltin("JsonError", "invalid JSON number");
        },
        .string => |slice| .{ .str_v = slice },
        .allocated_string => |owned| blk: {
            rt.trackBytes(owned);
            break :blk .{ .str_v = owned };
        },
        .array_begin => blk: {
            const list = RtList.create(&.{});
            while (true) {
                const nt = sc.nextAlloc(a, .alloc_if_needed) catch return rt.throwBuiltin("JsonError", "invalid JSON array");
                if (nt == .array_end) break;
                list.append(try decodeToken(sc, nt, depth + 1));
            }
            break :blk .{ .list_v = list };
        },
        .object_begin => blk: {
            const dict = RtDict.create(&.{}, &.{});
            dict.int_only = false;
            dict.map.ensureTotalCapacity(a, 4) catch {};
            while (true) {
                const kt = sc.nextAlloc(a, .alloc_if_needed) catch return rt.throwBuiltin("JsonError", "invalid JSON object");
                if (kt == .object_end) break;
                const key: []const u8 = switch (kt) {
                    .string => |sl| sl,
                    .allocated_string => |ow| blk_k: {
                        rt.trackBytes(ow);
                        break :blk_k ow;
                    },
                    else => return rt.throwBuiltin("JsonError", "expected JSON object key"),
                };
                const vt = sc.nextAlloc(a, .alloc_if_needed) catch return rt.throwBuiltin("JsonError", "invalid JSON value");
                dict.update(key, try decodeToken(sc, vt, depth + 1));
            }
            break :blk .{ .dict_v = dict };
        },
        else => return rt.throwBuiltin("JsonError", "unexpected JSON token"),
    };
}

pub fn jsonDecode(s_in: anytype) rt.KiranaError!RtVal {
    const s = rt.kiranaToStr(s_in);
    const a = rt.allocator();
    var sc = std.json.Scanner.initCompleteInput(a, s);
    defer sc.deinit();
    const first = sc.nextAlloc(a, .alloc_if_needed) catch return rt.throwBuiltin("JsonError", "invalid JSON");
    const val = try decodeToken(&sc, first, 0);
    const tail = sc.next() catch return rt.throwBuiltin("JsonError", "trailing JSON data");
    if (tail != .end_of_document) return rt.throwBuiltin("JsonError", "trailing JSON data");
    return val;
}
