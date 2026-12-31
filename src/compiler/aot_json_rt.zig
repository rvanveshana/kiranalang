//! Embedded AOT JSON encoder/decoder runtime (`kirana_aot_json_rt.zig`).
//! Uses `std.json` for standards-compliant parsing (escape sequences, `\uXXXX`,
//! surrogate pairs, strict validation) with bounded recursion depth.

const std = @import("std");
const rt = @import("kirana_aot_rt.zig");
const RtVal = rt.RtVal;
const RtList = rt.RtList;
const RtDict = rt.RtDict;

const max_json_depth: usize = 64;

fn appendJsonStr(out: *std.ArrayListUnmanaged(u8), a: std.mem.Allocator, s: []const u8) void {
    out.append(a, '"') catch {};
    for (s) |ch| switch (ch) {
        '"' => out.appendSlice(a, "\\\"") catch {},
        '\\' => out.appendSlice(a, "\\\\") catch {},
        '\n' => out.appendSlice(a, "\\n") catch {},
        '\r' => out.appendSlice(a, "\\r") catch {},
        '\t' => out.appendSlice(a, "\\t") catch {},
        0x08 => out.appendSlice(a, "\\b") catch {},
        0x0c => out.appendSlice(a, "\\f") catch {},
        else => if (ch < 0x20) {
            var esc: [6]u8 = undefined;
            const text = std.fmt.bufPrint(&esc, "\\u00{x:0>2}", .{ch}) catch "";
            out.appendSlice(a, text) catch {};
        } else {
            out.append(a, ch) catch {};
        },
    };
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
            var tmp: [32]u8 = undefined;
            const s = std.fmt.bufPrint(&tmp, "{d}", .{n}) catch "0";
            out.appendSlice(a, s) catch {};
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
            var it = d.map.iterator();
            var first = true;
            while (it.next()) |entry| {
                if (!first) out.append(a, ',') catch {};
                first = false;
                appendJsonStr(out, a, rt.kiranaToStr(entry.key_ptr.*));
                out.append(a, ':') catch {};
                appendJsonVal(out, a, entry.value_ptr.*, depth + 1);
            }
            out.append(a, '}') catch {};
        },
        .buf_v, .closure_v, .ptr_v, .object_v => out.appendSlice(a, "null") catch {},
    }
}

pub fn jsonEncode(v: anytype) []const u8 {
    const a = rt.allocator();
    var out: std.ArrayListUnmanaged(u8) = .empty;
    appendJsonVal(&out, a, RtVal.from(v), 0);
    const owned = out.toOwnedSlice(a) catch return "";
    rt.trackBytes(owned);
    return owned;
}

fn convertJson(val: std.json.Value, depth: usize) rt.KiranaError!RtVal {
    if (depth > max_json_depth) return rt.throwBuiltin("JsonError", "JSON nesting too deep");
    const a = rt.allocator();
    return switch (val) {
        .null => .none,
        .bool => |b| .{ .bool_v = b },
        .integer => |n| .{ .int_v = n },
        .float => |f| .{ .float_v = f },
        .number_string => |ns| blk: {
            if (std.fmt.parseInt(i64, ns, 10)) |iv| break :blk .{ .int_v = iv } else |_| {}
            if (std.fmt.parseFloat(f64, ns)) |fv| break :blk .{ .float_v = fv } else |_| {}
            return rt.throwBuiltin("JsonError", "invalid JSON number");
        },
        .string => |s| blk: {
            const owned = a.dupe(u8, s) catch return rt.throwBuiltin("MemoryError", "OOM");
            rt.trackBytes(owned);
            break :blk .{ .str_v = owned };
        },
        .array => |arr| blk: {
            const list = RtList.create(&.{});
            for (arr.items) |item| list.append(try convertJson(item, depth + 1));
            break :blk .{ .list_v = list };
        },
        .object => |obj| blk: {
            const dict = RtDict.create(&.{}, &.{});
            var it = obj.iterator();
            while (it.next()) |e| {
                const k = a.dupe(u8, e.key_ptr.*) catch return rt.throwBuiltin("MemoryError", "OOM");
                rt.trackBytes(k);
                dict.update(k, try convertJson(e.value_ptr.*, depth + 1));
            }
            break :blk .{ .dict_v = dict };
        },
    };
}

pub fn jsonDecode(s_in: anytype) rt.KiranaError!RtVal {
    const s = rt.kiranaToStr(s_in);
    const parsed = std.json.parseFromSlice(std.json.Value, rt.allocator(), s, .{ .allocate = .alloc_always }) catch {
        return rt.throwBuiltin("JsonError", "invalid JSON");
    };
    defer parsed.deinit();
    return convertJson(parsed.value, 0);
}
