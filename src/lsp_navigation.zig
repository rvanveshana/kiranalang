const std = @import("std");
const config = @import("kirana_config");
const lsp_modules = @import("lsp_modules.zig");

pub fn findDeclInSource(comptime lsp: type, source: []const u8, target: []const u8) ?struct { line: usize, start_col: usize, end_col: usize, full_line: []const u8 } {
    const lang = (config.languageFromHeader(source) catch null) orelse config.default_language;
    var it = std.mem.splitScalar(u8, source, '\n');
    var line_idx: usize = 0;
    while (it.next()) |raw| : (line_idx += 1) {
        const trimmed = std.mem.trim(u8, raw, " \t\r");
        if (lsp.extractDeclName(trimmed, lang)) |decl| {
            if (std.mem.eql(u8, decl.name, target)) {
                const pos = std.mem.indexOf(u8, raw, target) orelse 0;
                return .{
                    .line = line_idx,
                    .start_col = lsp.byteColToUtf16(source, line_idx, pos),
                    .end_col = lsp.byteColToUtf16(source, line_idx, pos + target.len),
                    .full_line = trimmed,
                };
            }
        }
    }
    return null;
}

pub fn handleDefinition(comptime lsp: type, allocator: std.mem.Allocator, writer: anytype, docs: *const lsp.DocumentStore, lsp_ctx: lsp_modules.Context, root: std.json.ObjectMap, id_val: ?std.json.Value) !void {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(allocator);
    try out.appendSlice(allocator, "{\"jsonrpc\":\"2.0\",\"id\":");
    try lsp.appendJsonId(&out, allocator, id_val);

    var req_uri: []const u8 = "";
    var cursor_line: usize = 0;
    var cursor_char: usize = 0;
    if (lsp.getObject(root, "params")) |p| {
        if (lsp.getObject(p, "textDocument")) |td| req_uri = lsp.getString(td, "uri") orelse "";
        if (lsp.getObject(p, "position")) |pos| {
            cursor_line = lsp.getUsize(pos, "line") orelse 0;
            cursor_char = lsp.getUsize(pos, "character") orelse 0;
        }
    }

    const doc_text = docs.get(req_uri) orelse "";
    const word = lsp.wordAtPosition(doc_text, cursor_line, cursor_char);
    if (word) |target| {
        if (findDeclInSource(lsp, doc_text, target)) |hit| {
            const esc_uri = try lsp.escapeJson(allocator, req_uri);
            defer allocator.free(esc_uri);
            const loc = try std.fmt.allocPrint(allocator, ",\"result\":{{\"uri\":\"{s}\",\"range\":{{\"start\":{{\"line\":{d},\"character\":{d}}},\"end\":{{\"line\":{d},\"character\":{d}}}}}}}}}", .{ esc_uri, hit.line, hit.start_col, hit.line, hit.end_col });
            defer allocator.free(loc);
            try out.appendSlice(allocator, loc);
            try lsp.writeMessage(writer, out.items);
            return;
        }
        var it = docs.iterator();
        while (it.next()) |entry| {
            if (std.mem.eql(u8, entry.key_ptr.*, req_uri)) continue;
            if (findDeclInSource(lsp, entry.value_ptr.*, target)) |hit| {
                const esc_uri = try lsp.escapeJson(allocator, entry.key_ptr.*);
                defer allocator.free(esc_uri);
                const loc = try std.fmt.allocPrint(allocator, ",\"result\":{{\"uri\":\"{s}\",\"range\":{{\"start\":{{\"line\":{d},\"character\":{d}}},\"end\":{{\"line\":{d},\"character\":{d}}}}}}}}}", .{ esc_uri, hit.line, hit.start_col, hit.line, hit.end_col });
                defer allocator.free(loc);
                try out.appendSlice(allocator, loc);
                try lsp.writeMessage(writer, out.items);
                return;
            }
        }
        if (lsp_modules.findImportedSymbol(allocator, lsp_ctx, req_uri, doc_text, target)) |imp| {
            defer {
                allocator.free(imp.file_path);
                allocator.free(imp.module_name);
                allocator.free(imp.signature);
            }
            const target_uri = try lsp_modules.pathToUri(allocator, imp.file_path);
            defer allocator.free(target_uri);
            const esc_uri = try lsp.escapeJson(allocator, target_uri);
            defer allocator.free(esc_uri);
            const loc = try std.fmt.allocPrint(allocator, ",\"result\":{{\"uri\":\"{s}\",\"range\":{{\"start\":{{\"line\":{d},\"character\":0}},\"end\":{{\"line\":{d},\"character\":{d}}}}}}}}}", .{ esc_uri, imp.line, imp.line, imp.signature.len });
            defer allocator.free(loc);
            try out.appendSlice(allocator, loc);
            try lsp.writeMessage(writer, out.items);
            return;
        }
    }
    try out.appendSlice(allocator, ",\"result\":null}");
    try lsp.writeMessage(writer, out.items);
}

pub fn handleDocumentSymbol(comptime lsp: type, allocator: std.mem.Allocator, writer: anytype, docs: *const lsp.DocumentStore, root: std.json.ObjectMap, id_val: ?std.json.Value) !void {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(allocator);
    try out.appendSlice(allocator, "{\"jsonrpc\":\"2.0\",\"id\":");
    try lsp.appendJsonId(&out, allocator, id_val);
    try out.appendSlice(allocator, ",\"result\":[");

    var req_uri: []const u8 = "";
    if (lsp.getObject(root, "params")) |p| {
        if (lsp.getObject(p, "textDocument")) |td| req_uri = lsp.getString(td, "uri") orelse "";
    }
    const doc_text = docs.get(req_uri) orelse "";
    const lang = (config.languageFromHeader(doc_text) catch null) orelse config.default_language;
    var it = std.mem.splitScalar(u8, doc_text, '\n');
    var line_idx: usize = 0;
    var count: usize = 0;
    while (it.next()) |raw| : (line_idx += 1) {
        const trimmed = std.mem.trim(u8, raw, " \t\r");
        if (lsp.extractDeclName(trimmed, lang)) |decl| {
            if (count > 0) try out.append(allocator, ',');
            const esc_name = try lsp.escapeJson(allocator, decl.name);
            defer allocator.free(esc_name);
            const pos = std.mem.indexOf(u8, raw, decl.name) orelse 0;
            const start_c = lsp.byteColToUtf16(doc_text, line_idx, pos);
            const end_c = lsp.byteColToUtf16(doc_text, line_idx, pos + decl.name.len);
            const kind: u8 = if (decl.is_class) 5 else 12;
            const entry = try std.fmt.allocPrint(allocator, "{{\"name\":\"{s}\",\"kind\":{d},\"range\":{{\"start\":{{\"line\":{d},\"character\":0}},\"end\":{{\"line\":{d},\"character\":{d}}}}},\"selectionRange\":{{\"start\":{{\"line\":{d},\"character\":{d}}},\"end\":{{\"line\":{d},\"character\":{d}}}}}}}", .{ esc_name, kind, line_idx, line_idx, lsp.utf16Len(raw), line_idx, start_c, line_idx, end_c });
            defer allocator.free(entry);
            try out.appendSlice(allocator, entry);
            count += 1;
        }
    }
    try out.appendSlice(allocator, "]}");
    try lsp.writeMessage(writer, out.items);
}

pub fn handleReferences(comptime lsp: type, allocator: std.mem.Allocator, writer: anytype, docs: *const lsp.DocumentStore, root: std.json.ObjectMap, id_val: ?std.json.Value) !void {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(allocator);
    try out.appendSlice(allocator, "{\"jsonrpc\":\"2.0\",\"id\":");
    try lsp.appendJsonId(&out, allocator, id_val);
    try out.appendSlice(allocator, ",\"result\":[");

    var req_uri: []const u8 = "";
    var cursor_line: usize = 0;
    var cursor_char: usize = 0;
    if (lsp.getObject(root, "params")) |p| {
        if (lsp.getObject(p, "textDocument")) |td| req_uri = lsp.getString(td, "uri") orelse "";
        if (lsp.getObject(p, "position")) |pos| {
            cursor_line = lsp.getUsize(pos, "line") orelse 0;
            cursor_char = lsp.getUsize(pos, "character") orelse 0;
        }
    }
    const doc_text = docs.get(req_uri) orelse "";
    if (lsp.wordAtPosition(doc_text, cursor_line, cursor_char)) |target| {
        var count: usize = 0;
        var doc_it = docs.iterator();
        while (doc_it.next()) |entry| {
            const uri = entry.key_ptr.*;
            const src = entry.value_ptr.*;
            const esc_uri = try lsp.escapeJson(allocator, uri);
            defer allocator.free(esc_uri);
            var lines = std.mem.splitScalar(u8, src, '\n');
            var line_idx: usize = 0;
            while (lines.next()) |raw| : (line_idx += 1) {
                var search_pos: usize = 0;
                while (std.mem.indexOfPos(u8, raw, search_pos, target)) |hit| {
                    const left_ok = hit == 0 or !lsp.isIdentByte(raw[hit - 1]);
                    const right_pos = hit + target.len;
                    const right_ok = right_pos >= raw.len or !lsp.isIdentByte(raw[right_pos]);
                    if (left_ok and right_ok) {
                        if (count > 0) try out.append(allocator, ',');
                        const start_c = lsp.byteColToUtf16(src, line_idx, hit);
                        const end_c = lsp.byteColToUtf16(src, line_idx, right_pos);
                        const loc = try std.fmt.allocPrint(allocator, "{{\"uri\":\"{s}\",\"range\":{{\"start\":{{\"line\":{d},\"character\":{d}}},\"end\":{{\"line\":{d},\"character\":{d}}}}}}}", .{ esc_uri, line_idx, start_c, line_idx, end_c });
                        defer allocator.free(loc);
                        try out.appendSlice(allocator, loc);
                        count += 1;
                    }
                    search_pos = hit + 1;
                }
            }
        }
    }
    try out.appendSlice(allocator, "]}");
    try lsp.writeMessage(writer, out.items);
}

pub fn handleSignatureHelp(comptime lsp: type, allocator: std.mem.Allocator, writer: anytype, docs: *const lsp.DocumentStore, lsp_ctx: lsp_modules.Context, root: std.json.ObjectMap, id_val: ?std.json.Value) !void {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(allocator);
    try out.appendSlice(allocator, "{\"jsonrpc\":\"2.0\",\"id\":");
    try lsp.appendJsonId(&out, allocator, id_val);

    var req_uri: []const u8 = "";
    var cursor_line: usize = 0;
    var cursor_char: usize = 0;
    if (lsp.getObject(root, "params")) |p| {
        if (lsp.getObject(p, "textDocument")) |td| req_uri = lsp.getString(td, "uri") orelse "";
        if (lsp.getObject(p, "position")) |pos| {
            cursor_line = lsp.getUsize(pos, "line") orelse 0;
            cursor_char = lsp.getUsize(pos, "character") orelse 0;
        }
    }
    const doc_text = docs.get(req_uri) orelse "";
    const line = lsp.lineSlice(doc_text, cursor_line);
    const byte_pos = @min(lsp.utf16ColToByte(line, cursor_char), line.len);
    const prefix = line[0..byte_pos];
    var depth: usize = 0;
    var commas: usize = 0;
    var open_paren: ?usize = null;
    var i = prefix.len;
    while (i > 0) {
        i -= 1;
        const ch = prefix[i];
        if (ch == ')') {
            depth += 1;
        } else if (ch == '(') {
            if (depth == 0) {
                open_paren = i;
                break;
            }
            depth -= 1;
        } else if (ch == ',' and depth == 0) {
            commas += 1;
        }
    }
    if (open_paren) |paren_idx| {
        var name_end = paren_idx;
        while (name_end > 0 and (prefix[name_end - 1] == ' ' or prefix[name_end - 1] == '\t')) name_end -= 1;
        var name_start = name_end;
        while (name_start > 0 and lsp.isIdentByte(prefix[name_start - 1])) name_start -= 1;
        if (name_end > name_start) {
            const callee = prefix[name_start..name_end];
            var found_line: ?[]const u8 = null;
            if (findDeclInSource(lsp, doc_text, callee)) |hit| {
                found_line = hit.full_line;
            } else {
                var doc_it = docs.iterator();
                while (doc_it.next()) |entry| {
                    if (findDeclInSource(lsp, entry.value_ptr.*, callee)) |hit| {
                        found_line = hit.full_line;
                        break;
                    }
                }
            }
            var owned_sig: ?[]u8 = null;
            defer if (owned_sig) |s| allocator.free(s);
            if (found_line == null) {
                if (lsp_modules.findImportedSymbol(allocator, lsp_ctx, req_uri, doc_text, callee)) |imp| {
                    allocator.free(imp.file_path);
                    allocator.free(imp.module_name);
                    owned_sig = imp.signature;
                    found_line = imp.signature;
                }
            }
            if (found_line) |sig| {
                const esc_sig = try lsp.escapeJson(allocator, sig);
                defer allocator.free(esc_sig);
                const res = try std.fmt.allocPrint(allocator, ",\"result\":{{\"signatures\":[{{\"label\":\"{s}\"}}],\"activeSignature\":0,\"activeParameter\":{d}}}}}", .{ esc_sig, commas });
                defer allocator.free(res);
                try out.appendSlice(allocator, res);
                try lsp.writeMessage(writer, out.items);
                return;
            }
        }
    }
    try out.appendSlice(allocator, ",\"result\":null}");
    try lsp.writeMessage(writer, out.items);
}
