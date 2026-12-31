//! Modular DAP variable scope classifier, expandable container inspector,
//! path evaluator (`self.field`, `arr[0]`, `d["k"]`), and live `setVariable` support.

const std = @import("std");
const bytecode = @import("kirana_bytecode");
const config = @import("kirana_config");
const Vm = @import("kirana_vm").Vm;
const Value = @import("kirana_vm").RuntimeValue;

pub const ScopeKind = enum(usize) {
    locals = 0,
    globals = 1,
    imported = 2,
};

const container_base: usize = 0x10000;
const ContainerTag = enum(usize) {
    sequence = 0,
    dictionary = 1,
    instance = 2,
};

pub fn encodeScopeRef(frame_idx: usize, kind: ScopeKind) usize {
    return (frame_idx << 2) + @backingInt(kind) + 1;
}

pub fn encodeValueRef(vm: *const Vm, val: Value) usize {
    const kind = val.handleKind() orelse return 0;
    const slot = val.handleIndex() orelse return 0;
    return switch (kind) {
        .array, .tuple, .set => if (slot < vm.array_count and vm.arrays[slot].len > 0)
            container_base + (slot << 2) + @backingInt(ContainerTag.sequence)
        else
            0,
        .dictionary => if (slot < vm.dict_count and vm.dicts[slot].len > 0)
            container_base + (slot << 2) + @backingInt(ContainerTag.dictionary)
        else
            0,
        .instance => if (slot < vm.instance_count and vm.instances[slot].fields.len > 0)
            container_base + (slot << 2) + @backingInt(ContainerTag.instance)
        else
            0,
        else => 0,
    };
}

pub fn cleanSymbolName(name: []const u8) []const u8 {
    if (std.mem.startsWith(u8, name, "@m")) {
        if (std.mem.indexOfScalar(u8, name, ':')) |c| return name[c + 1 ..];
    }
    return name;
}

pub fn isImportedSymbol(raw_name: []const u8) bool {
    return std.mem.startsWith(u8, raw_name, "@m") and !std.mem.startsWith(u8, raw_name, "@m0:");
}

pub fn isInternalTempName(name: []const u8) bool {
    const clean = cleanSymbolName(name);
    return clean.len == 0 or std.mem.startsWith(u8, clean, "__") or std.mem.startsWith(u8, clean, "$");
}

fn isCallableOrTypeValue(val: Value) bool {
    const kind = val.handleKind() orelse return false;
    return kind == .function or kind == .closure;
}

pub fn resolveRawLocalName(chunk: *const bytecode.Chunk, frame: anytype, slot: usize) ?[]const u8 {
    if (frame.function_index) |fi| {
        if (fi < chunk.functions.items.len) {
            const info = chunk.functions.items[fi];
            if (slot < info.local_names.len and info.local_names[slot].len > 0) {
                return info.local_names[slot];
            }
            const has_recv = frame.owner_class != null;
            if (has_recv and slot == 0) return "self";
            const p_idx = if (has_recv) slot - 1 else slot;
            if (p_idx < info.arity and p_idx < info.param_names.len and info.param_names[p_idx].len > 0) {
                return info.param_names[p_idx];
            }
        }
    } else if (slot < chunk.top_level_locals.items.len and chunk.top_level_locals.items[slot].len > 0) {
        return chunk.top_level_locals.items[slot];
    }
    return null;
}

pub fn displayName(raw_name: []const u8) []const u8 {
    const clean = cleanSymbolName(raw_name);
    if (std.mem.eql(u8, clean, config.canonical_receiver_name)) return "self";
    return clean;
}

pub fn valTypeName(vm: *const Vm, chunk: *const bytecode.Chunk, val: Value) []const u8 {
    if (val.isInt()) return "int";
    if (val.isFloat()) return "float";
    if (val.isBool()) return "bool";
    if (val.isNil()) return "none";
    if (val.handleKind()) |k| return switch (k) {
        .string => "str",
        .array => "list",
        .tuple => "tuple",
        .set => "set",
        .dictionary => "dict",
        .instance => blk: {
            const slot = val.handleIndex() orelse break :blk "object";
            if (slot < vm.instance_count) {
                const ci = vm.instances[slot].class_index;
                if (ci < chunk.classes.items.len) break :blk cleanSymbolName(chunk.classes.items[ci].name);
            }
            break :blk "object";
        },
        else => @tagName(k),
    };
    return "any";
}

fn utf8Truncate(s: []const u8, max_bytes: usize) []const u8 {
    if (s.len <= max_bytes) return s;
    var end = max_bytes;
    while (end > 0 and (s[end] & 0xC0) == 0x80) end -= 1;
    return s[0..end];
}

fn formatScalar(vm: *const Vm, chunk: *const bytecode.Chunk, val: Value, buf: []u8) []const u8 {
    if (val.isInt()) return std.fmt.bufPrint(buf, "{d}", .{val.asInt()}) catch "<int>";
    if (val.isFloat()) return std.fmt.bufPrint(buf, "{d}", .{val.asFloat()}) catch "<float>";
    if (val.isBool()) return if (val.asBool()) "true" else "false";
    if (val.isNil()) return "none";
    if (vm.stringSlice(val)) |s| return std.fmt.bufPrint(buf, "\"{s}\"", .{utf8Truncate(s, 80)}) catch "\"...\"";
    return valTypeName(vm, chunk, val);
}

fn appendBuf(buf: []u8, pos: *usize, slice: []const u8) void {
    const avail = buf.len - pos.*;
    const n = @min(avail, slice.len);
    @memcpy(buf[pos.* .. pos.* + n], slice[0..n]);
    pos.* += n;
}

pub fn formatValuePreview(vm: *const Vm, chunk: *const bytecode.Chunk, val: Value, buf: []u8) []const u8 {
    if (val.isInt() or val.isFloat() or val.isBool() or val.isNil() or vm.stringSlice(val) != null) {
        return formatScalar(vm, chunk, val, buf);
    }
    const kind = val.handleKind() orelse return "<value>";
    const slot = val.handleIndex() orelse return @tagName(kind);
    var pos: usize = 0;
    var tmp: [64]u8 = undefined;
    switch (kind) {
        .array, .tuple, .set => {
            if (slot >= vm.array_count) return @tagName(kind);
            const arr = vm.arrays[slot];
            const open: [1]u8 = .{if (kind == .tuple) '(' else if (kind == .set) '{' else '['};
            const close: [1]u8 = .{if (kind == .tuple) ')' else if (kind == .set) '}' else ']'};
            appendBuf(buf, &pos, &open);
            const show = @min(arr.len, 6);
            for (arr.items[0..show], 0..) |item, idx| {
                if (idx > 0) appendBuf(buf, &pos, ", ");
                var ibuf: [48]u8 = undefined;
                appendBuf(buf, &pos, formatScalar(vm, chunk, item, &ibuf));
            }
            if (arr.len > show) appendBuf(buf, &pos, std.fmt.bufPrint(&tmp, ", ... ({d})", .{arr.len}) catch "");
            appendBuf(buf, &pos, &close);
            return buf[0..pos];
        },
        .dictionary => {
            if (slot >= vm.dict_count) return "dict";
            const d = vm.dicts[slot];
            appendBuf(buf, &pos, "{");
            var shown: usize = 0;
            for (d.occupied, 0..) |occ, i| {
                if (!occ) continue;
                if (shown >= 4) {
                    appendBuf(buf, &pos, std.fmt.bufPrint(&tmp, ", ... ({d})", .{d.len}) catch "");
                    break;
                }
                if (shown > 0) appendBuf(buf, &pos, ", ");
                var kbuf: [32]u8 = undefined;
                var vbuf: [32]u8 = undefined;
                appendBuf(buf, &pos, formatScalar(vm, chunk, d.keys[i], &kbuf));
                appendBuf(buf, &pos, ": ");
                appendBuf(buf, &pos, formatScalar(vm, chunk, d.values[i], &vbuf));
                shown += 1;
            }
            appendBuf(buf, &pos, "}");
            return buf[0..pos];
        },
        .instance => {
            if (slot >= vm.instance_count) return "object";
            const inst = vm.instances[slot];
            const cname = if (inst.class_index < chunk.classes.items.len) cleanSymbolName(chunk.classes.items[inst.class_index].name) else "object";
            appendBuf(buf, &pos, cname);
            appendBuf(buf, &pos, " {");
            var shown: usize = 0;
            for (inst.fields.occupied, 0..) |occ, i| {
                if (!occ) continue;
                if (shown >= 4) {
                    appendBuf(buf, &pos, ", ...");
                    break;
                }
                const k = inst.fields.keys[i];
                const fname = if (k.isInt() and k.asInt() >= 0 and @as(usize, @intCast(k.asInt())) < chunk.strings.items.len)
                    chunk.strings.items[@intCast(k.asInt())]
                else
                    "?";
                var vbuf: [32]u8 = undefined;
                appendBuf(buf, &pos, if (shown > 0) ", " else " ");
                appendBuf(buf, &pos, fname);
                appendBuf(buf, &pos, "=");
                appendBuf(buf, &pos, formatScalar(vm, chunk, inst.fields.values[i], &vbuf));
                shown += 1;
            }
            appendBuf(buf, &pos, " }");
            return buf[0..pos];
        },
        else => return @tagName(kind),
    }
}

pub fn appendEscaped(out: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, text: []const u8) !void {
    for (text) |ch| switch (ch) {
        '"' => try out.appendSlice(allocator, "\\\""),
        '\\' => try out.appendSlice(allocator, "\\\\"),
        '\n' => try out.appendSlice(allocator, "\\n"),
        '\r' => try out.appendSlice(allocator, "\\r"),
        '\t' => try out.appendSlice(allocator, "\\t"),
        else => if (ch < 0x20) {
            var esc: [6]u8 = undefined;
            try out.appendSlice(allocator, std.fmt.bufPrint(&esc, "\\u00{x:0>2}", .{ch}) catch "");
        } else try out.append(allocator, ch),
    };
}

fn appendVarEntry(out: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, vm: *const Vm, chunk: *const bytecode.Chunk, name: []const u8, val: Value, emitted: *usize) !void {
    if (emitted.* > 0) try out.append(allocator, ',');
    var vbuf: [200]u8 = undefined;
    var nbuf: [32]u8 = undefined;
    const preview = formatValuePreview(vm, chunk, val, &vbuf);
    const tname = valTypeName(vm, chunk, val);
    const vref = encodeValueRef(vm, val);
    try out.appendSlice(allocator, "{\"name\":\"");
    try appendEscaped(out, allocator, name);
    try out.appendSlice(allocator, "\",\"value\":\"");
    try appendEscaped(out, allocator, preview);
    try out.appendSlice(allocator, "\",\"type\":\"");
    try appendEscaped(out, allocator, tname);
    try out.appendSlice(allocator, "\",\"variablesReference\":");
    try out.appendSlice(allocator, try std.fmt.bufPrint(&nbuf, "{d}", .{vref}));
    try out.append(allocator, '}');
    emitted.* += 1;
}

pub fn writeScopesJson(allocator: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), frame_idx: usize) !void {
    var nb: [32]u8 = undefined;
    try out.appendSlice(allocator, "{\"scopes\":[");
    try out.appendSlice(allocator, "{\"name\":\"Locals\",\"presentationHint\":\"locals\",\"variablesReference\":");
    try out.appendSlice(allocator, try std.fmt.bufPrint(&nb, "{d}", .{encodeScopeRef(frame_idx, .locals)}));
    try out.appendSlice(allocator, ",\"expensive\":false},");
    try out.appendSlice(allocator, "{\"name\":\"Globals\",\"variablesReference\":");
    try out.appendSlice(allocator, try std.fmt.bufPrint(&nb, "{d}", .{encodeScopeRef(frame_idx, .globals)}));
    try out.appendSlice(allocator, ",\"expensive\":");
    try out.appendSlice(allocator, if (frame_idx == 0) "true" else "false");
    try out.appendSlice(allocator, "},{\"name\":\"Imported / Modules\",\"variablesReference\":");
    try out.appendSlice(allocator, try std.fmt.bufPrint(&nb, "{d}", .{encodeScopeRef(frame_idx, .imported)}));
    try out.appendSlice(allocator, ",\"expensive\":true}]}");
}

pub fn writeVariablesJson(allocator: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), vm: *const Vm, chunk: *const bytecode.Chunk, vref: usize) !void {
    try out.appendSlice(allocator, "{\"variables\":[");
    var emitted: usize = 0;

    if (vref >= container_base) {
        const raw = vref - container_base;
        if ((raw & 3) > 2) {
            try out.appendSlice(allocator, "]}");
            return;
        }
        const tag: ContainerTag = @fromBackingInt(@intCast(raw & 3));
        const slot = raw >> 2;
        switch (tag) {
            .sequence => if (slot < vm.array_count) {
                const arr = vm.arrays[slot];
                const limit = @min(arr.len, 200);
                for (arr.items[0..limit], 0..) |item, i| {
                    var ibuf: [24]u8 = undefined;
                    const key = std.fmt.bufPrint(&ibuf, "[{d}]", .{i}) catch "[?]";
                    try appendVarEntry(out, allocator, vm, chunk, key, item, &emitted);
                }
            },
            .dictionary => if (slot < vm.dict_count) {
                const d = vm.dicts[slot];
                for (d.occupied, 0..) |occ, i| {
                    if (!occ) continue;
                    var kbuf: [64]u8 = undefined;
                    const kstr = formatScalar(vm, chunk, d.keys[i], &kbuf);
                    try appendVarEntry(out, allocator, vm, chunk, kstr, d.values[i], &emitted);
                }
            },
            .instance => if (slot < vm.instance_count) {
                const inst = vm.instances[slot];
                for (inst.fields.occupied, 0..) |occ, i| {
                    if (!occ) continue;
                    const k = inst.fields.keys[i];
                    const fname = if (k.isInt() and k.asInt() >= 0 and @as(usize, @intCast(k.asInt())) < chunk.strings.items.len)
                        chunk.strings.items[@intCast(k.asInt())]
                    else
                        "?";
                    try appendVarEntry(out, allocator, vm, chunk, fname, inst.fields.values[i], &emitted);
                }
            },
        }
        try out.appendSlice(allocator, "]}");
        return;
    }

    if (vref == 0) {
        try out.appendSlice(allocator, "]}");
        return;
    }
    const decoded = vref - 1;
    const kind: ScopeKind = @fromBackingInt(@intCast(decoded & 3));
    const frame_idx = @min(decoded >> 2, vm.frame_top);

    switch (kind) {
        .locals => {
            const frame = &vm.frames[frame_idx];
            const locals = frame.localsConstSlice();
            for (locals, 0..) |val, slot| {
                const raw = resolveRawLocalName(chunk, frame, slot) orelse continue;
                if (isInternalTempName(raw)) continue;
                if (frame.function_index == null) {
                    // Module top-level Locals: only user module data variables (exclude stdlib imports & def/class bindings)
                    if (isImportedSymbol(raw) or isCallableOrTypeValue(val)) continue;
                }
                try appendVarEntry(out, allocator, vm, chunk, displayName(raw), val, &emitted);
            }
        },
        .globals => {
            const root_frame = &vm.frames[0];
            const locals = root_frame.localsConstSlice();
            for (locals, 0..) |val, slot| {
                const raw = resolveRawLocalName(chunk, root_frame, slot) orelse continue;
                if (isInternalTempName(raw) or isImportedSymbol(raw)) continue;
                if (frame_idx == 0 and !isCallableOrTypeValue(val)) continue;
                try appendVarEntry(out, allocator, vm, chunk, displayName(raw), val, &emitted);
            }
        },
        .imported => {
            const root_frame = &vm.frames[0];
            const locals = root_frame.localsConstSlice();
            for (locals, 0..) |val, slot| {
                const raw = resolveRawLocalName(chunk, root_frame, slot) orelse continue;
                if (isInternalTempName(raw) or !isImportedSymbol(raw)) continue;
                try appendVarEntry(out, allocator, vm, chunk, displayName(raw), val, &emitted);
            }
        },
    }
    try out.appendSlice(allocator, "]}");
}

fn lookupInFrame(vm: *const Vm, chunk: *const bytecode.Chunk, frame_idx: usize, name: []const u8, allow_imported: bool) ?Value {
    const frame = &vm.frames[@min(frame_idx, vm.frame_top)];
    const locals = frame.localsConstSlice();
    for (locals, 0..) |val, slot| {
        const raw = resolveRawLocalName(chunk, frame, slot) orelse continue;
        if (isInternalTempName(raw)) continue;
        if (!allow_imported and isImportedSymbol(raw)) continue;
        if (std.mem.eql(u8, displayName(raw), name)) return val;
    }
    return null;
}

/// Evaluates variable names, dotted attribute paths (`self.balance`), and indexing (`xs[0]`, `d["k"]`).
pub fn evaluatePath(vm: *const Vm, chunk: *const bytecode.Chunk, frame_idx: usize, raw_expr: []const u8) ?Value {
    const expr = std.mem.trim(u8, raw_expr, " \t\r\n");
    if (expr.len == 0) return null;

    var pos: usize = 0;
    while (pos < expr.len and expr[pos] != '.' and expr[pos] != '[') : (pos += 1) {}
    const root_name = std.mem.trim(u8, expr[0..pos], " \t");
    var current = lookupInFrame(vm, chunk, frame_idx, root_name, false) orelse
        lookupInFrame(vm, chunk, 0, root_name, false) orelse
        lookupInFrame(vm, chunk, 0, root_name, true) orelse return null;

    while (pos < expr.len) {
        if (expr[pos] == '.') {
            pos += 1;
            const start = pos;
            while (pos < expr.len and expr[pos] != '.' and expr[pos] != '[') : (pos += 1) {}
            const field = std.mem.trim(u8, expr[start..pos], " \t");
            current = lookupField(vm, chunk, current, field) orelse return null;
        } else if (expr[pos] == '[') {
            const close = std.mem.indexOfScalarPos(u8, expr, pos + 1, ']') orelse return null;
            const inner = std.mem.trim(u8, expr[pos + 1 .. close], " \t");
            pos = close + 1;
            current = lookupIndex(vm, current, inner) orelse return null;
        } else break;
    }
    return current;
}

fn lookupField(vm: *const Vm, chunk: *const bytecode.Chunk, val: Value, field: []const u8) ?Value {
    const kind = val.handleKind() orelse return null;
    const slot = val.handleIndex() orelse return null;
    if (kind == .instance and slot < vm.instance_count) {
        const inst = vm.instances[slot];
        for (inst.fields.occupied, 0..) |occ, i| {
            if (!occ) continue;
            const k = inst.fields.keys[i];
            if (k.isInt() and k.asInt() >= 0 and @as(usize, @intCast(k.asInt())) < chunk.strings.items.len) {
                if (std.mem.eql(u8, chunk.strings.items[@intCast(k.asInt())], field)) return inst.fields.values[i];
            }
        }
    }
    return null;
}

fn lookupIndex(vm: *const Vm, val: Value, inner: []const u8) ?Value {
    const kind = val.handleKind() orelse return null;
    const slot = val.handleIndex() orelse return null;
    if ((kind == .array or kind == .tuple or kind == .set) and slot < vm.array_count) {
        const raw_i = std.fmt.parseInt(i64, inner, 10) catch return null;
        const len: i64 = @intCast(vm.arrays[slot].len);
        const i = if (raw_i < 0) len + raw_i else raw_i;
        if (i < 0 or i >= len) return null;
        return vm.arrays[slot].items[@intCast(i)];
    }
    if (kind == .dictionary and slot < vm.dict_count) {
        const d = vm.dicts[slot];
        const unquoted = if (inner.len >= 2 and ((inner[0] == '"' and inner[inner.len - 1] == '"') or (inner[0] == '\'' and inner[inner.len - 1] == '\''))) inner[1 .. inner.len - 1] else inner;
        for (d.occupied, 0..) |occ, i| {
            if (!occ) continue;
            if (vm.stringSlice(d.keys[i])) |ks| {
                if (std.mem.eql(u8, ks, unquoted)) return d.values[i];
            } else if (d.keys[i].isInt()) {
                if (std.fmt.parseInt(i64, inner, 10)) |ki| {
                    if (d.keys[i].asInt() == ki) return d.values[i];
                } else |_| {}
            }
        }
    }
    return null;
}

/// Live-edits a variable while paused in the debugger (`setVariable` DAP request).
pub fn setVariableValue(vm: *Vm, chunk: *const bytecode.Chunk, vref: usize, name: []const u8, raw_val: []const u8) ?Value {
    if (vref == 0 or vref >= container_base) return null;
    const decoded = vref - 1;
    const kind: ScopeKind = @fromBackingInt(@intCast(decoded & 3));
    const frame_idx = if (kind == .locals) @min(decoded >> 2, vm.frame_top) else 0;
    const new_val = parseLiteralValue(vm, std.mem.trim(u8, raw_val, " \t\r\n")) orelse return null;

    const frame = &vm.frames[frame_idx];
    const locals = frame.localsSlice();
    for (locals, 0..) |*slot_val, slot| {
        const raw = resolveRawLocalName(chunk, frame, slot) orelse continue;
        if (std.mem.eql(u8, displayName(raw), name)) {
            slot_val.* = new_val;
            return new_val;
        }
    }
    return null;
}

fn parseLiteralValue(vm: *Vm, text: []const u8) ?Value {
    if (std.mem.eql(u8, text, "true")) return Value.fromBool(true);
    if (std.mem.eql(u8, text, "false")) return Value.fromBool(false);
    if (std.mem.eql(u8, text, "none") or std.mem.eql(u8, text, "None")) return Value.nil();
    if (text.len >= 2 and ((text[0] == '"' and text[text.len - 1] == '"') or (text[0] == '\'' and text[text.len - 1] == '\''))) {
        return vm.internString(text[1 .. text.len - 1]) catch null;
    }
    if (std.fmt.parseInt(i64, text, 10)) |i| return Value.tryFromInt(i) catch null else |_| {}
    if (std.fmt.parseFloat(f64, text)) |f| return Value.fromFloat(f) else |_| {}
    return null;
}
