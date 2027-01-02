//! Embedded AOT JSON encoder/decoder runtime (`kirana_aot_json_rt.zig`).
//! Single-pass streaming `std.json.Scanner` decoder (no intermediate AST) with
//! full RFC 8259 compliance, `\uXXXX` surrogate pairs, and bounded recursion depth.

const std = @import("std");
const rt = @import("kirana_aot_rt.zig");
const RtVal = rt.RtVal;
const RtList = rt.RtList;
const KiranaError = rt.KiranaError;

const IntKeyCtx = struct {
    pub inline fn hash(_: @This(), k: i64) u64 {
        const x: u64 = @bitCast(k);
        return (x ^ (x >> 30)) *% 0xbf58476d1ce4e5b9;
    }
    pub inline fn eql(_: @This(), a: i64, b: i64) bool {
        return a == b;
    }
};

pub const RtDict = struct {
    gc: rt.GcHeader = .{ .kind = .dict },
    int_map: std.HashMapUnmanaged(i64, i64, IntKeyCtx, 80) = .empty,
    map: std.HashMapUnmanaged(RtVal, RtVal, rt.RtValContext, 80) = .empty,
    int_only: bool = true,

    pub fn create(ks: []const RtVal, vs: []const RtVal) *RtDict {
        const a = rt.allocator();
        var all_int = true;
        for (ks, vs) |k, v| if (k != .int_v or v != .int_v) {
            all_int = false;
            break;
        };
        const extra = ks.len * (if (all_int) @as(usize, 16) else @sizeOf(RtVal) * 2);
        const self = rt.allocDict(all_int, extra);
        if (ks.len > 0) {
            if (all_int) {
                self.int_map.ensureTotalCapacity(a, @intCast(ks.len)) catch @panic("OOM");
                for (ks, vs) |k, v| self.int_map.putAssumeCapacity(k.int_v, v.int_v);
            } else {
                self.map.ensureTotalCapacity(a, @intCast(ks.len)) catch @panic("OOM");
                for (ks, vs) |k, v| self.map.putAssumeCapacity(k, v);
            }
        }
        return self;
    }

    pub fn ensureDynamic(self: *RtDict) void {
        if (self.int_only) self.promote();
    }

    fn promote(self: *RtDict) void {
        const a = rt.allocator();
        if (self.int_map.count() > 0) {
            self.map.ensureTotalCapacity(a, self.int_map.count()) catch @panic("OOM");
            var it = self.int_map.iterator();
            while (it.next()) |e| self.map.putAssumeCapacity(.{ .int_v = e.key_ptr.* }, .{ .int_v = e.value_ptr.* });
            self.int_map.deinit(a);
            self.int_map = .empty;
        }
        self.int_only = false;
    }

    pub fn update(self: *RtDict, k: anytype, v: anytype) void {
        const kv = RtVal.from(k);
        const vv = RtVal.from(v);
        if (self.int_only) {
            if (kv == .int_v and vv == .int_v) {
                const old_cap = self.int_map.capacity();
                self.int_map.put(rt.allocator(), kv.int_v, vv.int_v) catch @panic("OOM");
                if (self.int_map.capacity() > old_cap) rt.gcAddAllocBytes((self.int_map.capacity() - old_cap) * 16);
                return;
            }
            self.promote();
        }
        const old_cap = self.map.capacity();
        self.map.put(rt.allocator(), kv, vv) catch @panic("OOM");
        if (self.map.capacity() > old_cap) rt.gcAddAllocBytes((self.map.capacity() - old_cap) * (@sizeOf(RtVal) * 2));
    }

    pub fn set(self: *RtDict, k: anytype, v: anytype) KiranaError!void {
        self.update(k, v);
    }

    pub fn getOpt(self: *const RtDict, k: RtVal) ?RtVal {
        if (self.int_only) return if (k == .int_v) (if (self.int_map.get(k.int_v)) |v| .{ .int_v = v } else null) else null;
        return self.map.get(k);
    }

    pub fn get(self: *const RtDict, k: anytype) RtVal {
        return self.getOpt(RtVal.from(k)) orelse .none;
    }

    pub fn getRequired(self: *const RtDict, k: anytype) KiranaError!RtVal {
        return self.getOpt(RtVal.from(k)) orelse rt.throwBuiltin("KeyError", "key not found");
    }

    pub fn contains(self: *const RtDict, k: anytype) bool {
        return self.getOpt(RtVal.from(k)) != null;
    }

    pub fn length(self: *const RtDict) i64 {
        return @intCast(if (self.int_only) self.int_map.count() else self.map.count());
    }

    pub fn pop(self: *RtDict, k: anytype) KiranaError!RtVal {
        const kv = RtVal.from(k);
        if (self.int_only) return if (kv == .int_v) (if (self.int_map.fetchRemove(kv.int_v)) |r| .{ .int_v = r.value } else rt.throwBuiltin("KeyError", "key not found")) else rt.throwBuiltin("KeyError", "key not found");
        const r = self.map.fetchRemove(kv) orelse return rt.throwBuiltin("KeyError", "key not found");
        return r.value;
    }

    pub fn remove(self: *RtDict, k: anytype) void {
        const kv = RtVal.from(k);
        if (self.int_only) {
            if (kv == .int_v) _ = self.int_map.remove(kv.int_v);
        } else _ = self.map.remove(kv);
    }

    pub fn clear(self: *RtDict) void {
        self.int_map.clearRetainingCapacity();
        self.map.clearRetainingCapacity();
    }

    pub fn keys(self: *const RtDict) *RtList {
        const out = RtList.create(&.{});
        if (self.int_only) {
            var it = self.int_map.keyIterator();
            while (it.next()) |k| out.append(k.*);
            return out;
        }
        var it = self.map.keyIterator();
        while (it.next()) |k| out.append(k.*);
        return out;
    }

    pub fn values(self: *const RtDict) *RtList {
        const out = RtList.create(&.{});
        if (self.int_only) {
            var it = self.int_map.valueIterator();
            while (it.next()) |v| out.append(v.*);
            return out;
        }
        var it = self.map.valueIterator();
        while (it.next()) |v| out.append(v.*);
        return out;
    }

    pub fn items(self: *const RtDict) *RtList {
        const out = RtList.create(&.{});
        if (self.int_only) {
            var it = self.int_map.iterator();
            while (it.next()) |e| out.append(RtList.create(&.{ .{ .int_v = e.key_ptr.* }, .{ .int_v = e.value_ptr.* } }));
            return out;
        }
        var it = self.map.iterator();
        while (it.next()) |e| out.append(RtList.create(&.{ e.key_ptr.*, e.value_ptr.* }));
        return out;
    }
};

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
            var u: u64 = if (n < 0) blk: {
                neg = true;
                break :blk @as(u64, 0) -% @as(u64, @bitCast(n));
            } else @intCast(n);
            var pos: usize = tmp.len;
            while (true) {
                pos -= 1;
                tmp[pos] = @intCast('0' + (u % 10));
                u /= 10;
                if (u == 0) break;
            }
            if (neg) {
                pos -= 1;
                tmp[pos] = '-';
            }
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
