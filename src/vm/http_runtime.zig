//! HTTP/1.1 & HTTPS/TLS client, concurrent multi-worker HTTP server, and
//! serverless/CGI runtime for KiranaLang with full header, query, and JSON support.

const std = @import("std");
const bytecode = @import("kirana_bytecode");
const Value = @import("kirana_vm_value").Value;
const collections = @import("kirana_vm_collections");
const Error = @import("errors.zig").RuntimeError;
const state = @import("state_helpers.zig");
const storage = @import("object_storage.zig");
const io_runtime = @import("host_io.zig");
const Scheduler = @import("kirana_scheduler").Scheduler;
const Vm = @import("vm.zig").Vm;

pub const Header = struct {
    name: []u8,
    value: []u8,
};

pub const Request = struct {
    method: []const u8 = "GET",
    path: []const u8 = "/",
    headers_raw: []const u8 = "",
    body: []const u8 = "",
};

pub const Response = struct {
    status: u16,
    content_type: []u8,
    headers: []Header,
    body: []u8,

    pub fn deinit(self: Response, allocator: std.mem.Allocator) void {
        allocator.free(self.content_type);
        for (self.headers) |h| {
            allocator.free(h.name);
            allocator.free(h.value);
        }
        allocator.free(self.headers);
        allocator.free(self.body);
    }
};

pub const ParsedUrl = struct {
    host: []const u8,
    port: u16,
    path: []const u8,
    is_tls: bool = false,
};

pub fn parseHttpUrl(url: []const u8) !ParsedUrl {
    var is_tls = false;
    var rest: []const u8 = undefined;
    if (std.mem.startsWith(u8, url, "https://")) {
        is_tls = true;
        rest = url["https://".len..];
    } else if (std.mem.startsWith(u8, url, "http://")) {
        rest = url["http://".len..];
    } else {
        return error.IoError;
    }
    if (rest.len == 0 or rest.len > 4096) return error.IoError;
    for (rest) |ch| if (ch == '\r' or ch == '\n' or ch == 0 or ch == ' ') return error.IoError;
    const slash = std.mem.indexOfScalar(u8, rest, '/');
    const authority = if (slash) |idx| rest[0..idx] else rest;
    const path = if (slash) |idx| rest[idx..] else "/";
    if (authority.len == 0) return error.IoError;
    if (std.mem.indexOfScalar(u8, authority, ':')) |colon| {
        const host = authority[0..colon];
        const port = std.fmt.parseInt(u16, authority[colon + 1 ..], 10) catch return error.IoError;
        if (host.len == 0 or port == 0) return error.IoError;
        return .{ .host = host, .port = port, .path = path, .is_tls = is_tls };
    }
    return .{ .host = authority, .port = if (is_tls) 443 else 80, .path = path, .is_tls = is_tls };
}

pub fn parseHttpRequest(raw: []const u8) Request {
    var req = Request{};
    const line_end = std.mem.indexOf(u8, raw, "\r\n") orelse std.mem.indexOfScalar(u8, raw, '\n') orelse raw.len;
    const request_line = raw[0..line_end];
    var parts = std.mem.splitScalar(u8, request_line, ' ');
    if (parts.next()) |m| if (m.len > 0) {
        req.method = m;
    };
    if (parts.next()) |p| if (p.len > 0) {
        req.path = p;
    };
    const header_start = if (line_end + 2 <= raw.len and raw[line_end] == '\r') line_end + 2 else if (line_end + 1 <= raw.len) line_end + 1 else raw.len;
    if (std.mem.indexOf(u8, raw, "\r\n\r\n")) |sep| {
        if (sep >= header_start) req.headers_raw = raw[header_start..sep];
        req.body = raw[sep + 4 ..];
    } else if (std.mem.indexOf(u8, raw, "\n\n")) |sep| {
        if (sep >= header_start) req.headers_raw = raw[header_start..sep];
        req.body = raw[sep + 2 ..];
    } else if (header_start <= raw.len) {
        req.headers_raw = raw[header_start..];
    }
    return req;
}

pub fn parseContentLength(headers_raw: []const u8) usize {
    var lines = std.mem.splitScalar(u8, headers_raw, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const name = std.mem.trim(u8, line[0..colon], " \t");
        if (std.ascii.eqlIgnoreCase(name, "content-length")) {
            const val = std.mem.trim(u8, line[colon + 1 ..], " \t");
            return std.fmt.parseInt(usize, val, 10) catch 0;
        }
    }
    return 0;
}

pub fn requestHeadersDict(vm: anytype) Error!Value {
    const transaction = @import("allocation_transaction.zig").Snapshot.begin(vm);
    errdefer transaction.rollback(vm);
    const slot = try storage.newDict(vm);
    var lines = std.mem.splitScalar(u8, vm.http_headers_raw, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const raw_name = std.mem.trim(u8, line[0..colon], " \t");
        const val = std.mem.trim(u8, line[colon + 1 ..], " \t");
        if (raw_name.len == 0) continue;
        const lower = vm.allocator.alloc(u8, raw_name.len) catch return error.OutOfMemory;
        defer vm.allocator.free(lower);
        for (raw_name, 0..) |ch, i| lower[i] = std.ascii.toLower(ch);
        try collections.put(vm.dicts[slot], try state.internString(vm, lower), try state.internString(vm, val));
    }
    return Value.fromHandle(.dictionary, slot) catch return error.InvalidInstruction;
}

fn decodeUrlComponent(allocator: std.mem.Allocator, raw: []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i < raw.len) : (i += 1) {
        if (raw[i] == '+') {
            try out.append(allocator, ' ');
        } else if (raw[i] == '%' and i + 2 < raw.len) {
            const hi = std.fmt.charToDigit(raw[i + 1], 16) catch {
                try out.append(allocator, raw[i]);
                continue;
            };
            const lo = std.fmt.charToDigit(raw[i + 2], 16) catch {
                try out.append(allocator, raw[i]);
                continue;
            };
            try out.append(allocator, (hi << 4) | lo);
            i += 2;
        } else {
            try out.append(allocator, raw[i]);
        }
    }
    return out.toOwnedSlice(allocator);
}

pub fn requestQueryDict(vm: anytype) Error!Value {
    const transaction = @import("allocation_transaction.zig").Snapshot.begin(vm);
    errdefer transaction.rollback(vm);
    const slot = try storage.newDict(vm);
    const q_idx = std.mem.indexOfScalar(u8, vm.http_path, '?') orelse return Value.fromHandle(.dictionary, slot) catch return error.InvalidInstruction;
    const query = vm.http_path[q_idx + 1 ..];
    var pairs = std.mem.splitScalar(u8, query, '&');
    while (pairs.next()) |pair| {
        if (pair.len == 0) continue;
        const eq = std.mem.indexOfScalar(u8, pair, '=');
        const raw_k = if (eq) |idx| pair[0..idx] else pair;
        const raw_v = if (eq) |idx| pair[idx + 1 ..] else "";
        const k = decodeUrlComponent(vm.allocator, raw_k) catch return error.OutOfMemory;
        defer vm.allocator.free(k);
        const v = decodeUrlComponent(vm.allocator, raw_v) catch return error.OutOfMemory;
        defer vm.allocator.free(v);
        if (!std.unicode.utf8ValidateSlice(k) or !std.unicode.utf8ValidateSlice(v)) continue;
        try collections.put(vm.dicts[slot], try state.internString(vm, k), try state.internString(vm, v));
    }
    return Value.fromHandle(.dictionary, slot) catch return error.InvalidInstruction;
}

pub fn statusText(code: u16) []const u8 {
    return switch (code) {
        200 => "OK",
        201 => "Created",
        204 => "No Content",
        301 => "Moved Permanently",
        302 => "Found",
        304 => "Not Modified",
        400 => "Bad Request",
        401 => "Unauthorized",
        403 => "Forbidden",
        404 => "Not Found",
        405 => "Method Not Allowed",
        408 => "Request Timeout",
        409 => "Conflict",
        422 => "Unprocessable Entity",
        429 => "Too Many Requests",
        500 => "Internal Server Error",
        502 => "Bad Gateway",
        503 => "Service Unavailable",
        504 => "Gateway Timeout",
        else => "OK",
    };
}

const max_http_sessions: usize = 64;
const HttpSessionSlot = struct {
    in_use: bool = false,
    closing: bool = false,
    in_flight: usize = 0,
    owner: usize = 0,
    busy: std.atomic.Value(bool) = .init(false),
    client: *std.http.Client = undefined,
    allocator: std.mem.Allocator = undefined,
};
var session_slots: [max_http_sessions]HttpSessionSlot = @splat(.{});
var session_lock: std.atomic.Value(bool) = .init(false);

fn acquireSessions() void {
    if (comptime @import("builtin").os.tag == .freestanding) return;
    var spins: u32 = 0;
    while (session_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) {
        spins += 1;
        if (spins < 64) std.atomic.spinLoopHint() else std.Thread.yield() catch std.atomic.spinLoopHint();
    }
}
fn releaseSessions() void {
    session_lock.store(false, .release);
}
fn acquireSlotBusy(slot: *HttpSessionSlot) void {
    if (comptime @import("builtin").os.tag == .freestanding) return;
    var spins: u32 = 0;
    while (slot.busy.cmpxchgWeak(false, true, .acquire, .monotonic) != null) {
        spins += 1;
        if (spins < 64) std.atomic.spinLoopHint() else std.Thread.yield() catch std.atomic.spinLoopHint();
    }
}
fn releaseSlotBusy(slot: *HttpSessionSlot) void {
    slot.busy.store(false, .release);
}

pub fn sessionOpen(vm: anytype) Error!Value {
    const io = try io_runtime.runtime(vm);
    const alloc = std.heap.smp_allocator;
    const client = alloc.create(std.http.Client) catch return error.OutOfMemory;
    client.* = .{ .allocator = alloc, .io = io };
    acquireSessions();
    defer releaseSessions();
    for (&session_slots, 0..) |*slot, i| {
        if (!slot.in_use) {
            slot.* = .{ .in_use = true, .owner = vm.resourceOwnerId(), .client = client, .allocator = alloc };
            return Value.fromInt(@intCast(i + 1));
        }
    }
    client.deinit();
    alloc.destroy(client);
    return error.IoError;
}

pub fn sessionClose(session_val: Value) Error!Value {
    if (!session_val.isInt()) return error.TypeGuardFailed;
    const raw = session_val.asInt();
    if (raw <= 0 or raw > @as(i64, @intCast(max_http_sessions))) return Value.nil();
    const idx: usize = @intCast(raw - 1);
    acquireSessions();
    if (!session_slots[idx].in_use) {
        releaseSessions();
        return Value.nil();
    }
    if (session_slots[idx].in_flight > 0) {
        session_slots[idx].closing = true;
        releaseSessions();
        return Value.nil();
    }
    const client = session_slots[idx].client;
    const alloc = session_slots[idx].allocator;
    session_slots[idx] = .{};
    releaseSessions();
    client.deinit();
    alloc.destroy(client);
    return Value.nil();
}

pub fn closeOwned(vm: anytype) void {
    const owner = @intFromPtr(vm);
    var to_destroy_clients: [max_http_sessions]*std.http.Client = undefined;
    var to_destroy_allocs: [max_http_sessions]std.mem.Allocator = undefined;
    var count: usize = 0;
    acquireSessions();
    for (&session_slots) |*slot| {
        if (slot.in_use and slot.owner == owner) {
            if (slot.in_flight > 0) {
                slot.closing = true;
                slot.owner = 0;
            } else {
                to_destroy_clients[count] = slot.client;
                to_destroy_allocs[count] = slot.allocator;
                count += 1;
                slot.* = .{};
            }
        }
    }
    releaseSessions();
    for (0..count) |i| {
        to_destroy_clients[i].deinit();
        to_destroy_allocs[i].destroy(to_destroy_clients[i]);
    }
}

fn parseHttpMethod(method: []const u8) ?std.http.Method {
    if (std.ascii.eqlIgnoreCase(method, "GET")) return .GET;
    if (std.ascii.eqlIgnoreCase(method, "POST")) return .POST;
    if (std.ascii.eqlIgnoreCase(method, "PUT")) return .PUT;
    if (std.ascii.eqlIgnoreCase(method, "DELETE")) return .DELETE;
    if (std.ascii.eqlIgnoreCase(method, "PATCH")) return .PATCH;
    if (std.ascii.eqlIgnoreCase(method, "HEAD")) return .HEAD;
    if (std.ascii.eqlIgnoreCase(method, "OPTIONS")) return .OPTIONS;
    return null;
}

/// Unified HTTP/1.1 & HTTPS/TLS client (`session_id == 0` for one-shot, `> 0` for keep-alive Session).
/// Returns dict: {"status": int, "ok": bool, "text": str, "url": str, "headers": dict}
pub fn clientSend(vm: anytype, session_id: i64, method: []const u8, url: []const u8, body: []const u8, headers_val: ?Value, timeout_ms: i64) Error!Value {
    const http_method = parseHttpMethod(method) orelse return error.TypeGuardFailed;
    if (timeout_ms <= 0 or timeout_ms > 300_000) return error.TypeGuardFailed;
    if (std.mem.indexOfAny(u8, url, "\r\n ") != null) return error.IoError;
    _ = parseHttpUrl(url) catch return error.IoError;
    const io = try io_runtime.runtime(vm);

    var extra_headers: std.ArrayListUnmanaged(std.http.Header) = .empty;
    defer extra_headers.deinit(vm.allocator);
    if (headers_val) |hv| {
        if (!hv.isNil()) {
            if (hv.handleKind() != .dictionary) return error.TypeGuardFailed;
            const dslot = hv.handleIndex() orelse return error.InvalidInstruction;
            if (dslot >= vm.dict_count or !vm.collector.isManaged(@ptrCast(vm.dicts[dslot]))) return error.InvalidInstruction;
            const dict = vm.dicts[dslot];
            for (dict.occupied, 0..) |occupied, i| if (occupied) {
                const k = vm.stringSlice(dict.keys[i]) orelse return error.TypeGuardFailed;
                const v = vm.stringSlice(dict.values[i]) orelse return error.TypeGuardFailed;
                if (std.mem.indexOfAny(u8, k, "\r\n:") != null or std.mem.indexOfAny(u8, v, "\r\n") != null) return error.IoError;
                extra_headers.append(vm.allocator, .{ .name = k, .value = v }) catch return error.OutOfMemory;
            };
        }
    }

    var owned_client: ?std.http.Client = null;
    defer if (owned_client) |*c| c.deinit();
    var client_ptr: *std.http.Client = undefined;
    var use_keep_alive = false;
    var active_slot: ?*HttpSessionSlot = null;
    defer if (active_slot) |slot| {
        releaseSlotBusy(slot);
        acquireSessions();
        slot.in_flight -= 1;
        var dead_client: ?*std.http.Client = null;
        var dead_alloc: std.mem.Allocator = undefined;
        if (slot.closing and slot.in_flight == 0) {
            dead_client = slot.client;
            dead_alloc = slot.allocator;
            slot.* = .{};
        }
        releaseSessions();
        if (dead_client) |c| {
            c.deinit();
            dead_alloc.destroy(c);
        }
    };

    if (session_id > 0) {
        if (session_id > @as(i64, @intCast(max_http_sessions))) return error.IoError;
        acquireSessions();
        const slot = &session_slots[@intCast(session_id - 1)];
        if (!slot.in_use or slot.closing) {
            releaseSessions();
            return error.IoError;
        }
        slot.in_flight += 1;
        client_ptr = slot.client;
        use_keep_alive = true;
        releaseSessions();
        acquireSlotBusy(slot);
        active_slot = slot;
    } else {
        owned_client = .{ .allocator = vm.allocator, .io = io };
        client_ptr = &owned_client.?;
    }

    const uri = std.Uri.parse(url) catch return error.IoError;
    var req = client_ptr.request(http_method, uri, .{
        .extra_headers = extra_headers.items,
        .keep_alive = use_keep_alive,
    }) catch return error.IoError;
    defer req.deinit();

    if (body.len > 0) {
        req.transfer_encoding = .{ .content_length = body.len };
        var body_writer = req.sendBodyUnflushed(&.{}) catch return error.IoError;
        body_writer.writer.writeAll(body) catch return error.IoError;
        body_writer.end() catch return error.IoError;
        if (req.connection) |conn| conn.flush() catch return error.IoError;
    } else {
        req.sendBodiless() catch return error.IoError;
    }

    var redirect_buf: [8 * 1024]u8 = undefined;
    var response = req.receiveHead(&redirect_buf) catch return error.IoError;

    const status: i64 = @backingInt(response.head.status);

    var resp_headers: std.ArrayListUnmanaged(Header) = .empty;
    defer {
        for (resp_headers.items) |h| {
            vm.allocator.free(h.name);
            vm.allocator.free(h.value);
        }
        resp_headers.deinit(vm.allocator);
    }
    var hit = response.head.iterateHeaders();
    while (hit.next()) |hdr| {
        const lower = vm.allocator.alloc(u8, hdr.name.len) catch return error.OutOfMemory;
        for (hdr.name, 0..) |ch, i| lower[i] = std.ascii.toLower(ch);
        const val_dup = vm.allocator.dupe(u8, hdr.value) catch {
            vm.allocator.free(lower);
            return error.OutOfMemory;
        };
        resp_headers.append(vm.allocator, .{ .name = lower, .value = val_dup }) catch {
            vm.allocator.free(lower);
            vm.allocator.free(val_dup);
            return error.OutOfMemory;
        };
    }

    var resp_body: []u8 = &.{};
    defer if (resp_body.len > 0) vm.allocator.free(resp_body);
    if (http_method != .HEAD) {
        var transfer_buf: [4096]u8 = undefined;
        var decompress_buf: [std.compress.flate.max_window_len]u8 = undefined;
        var decompress: std.http.Decompress = undefined;
        const reader = switch (response.head.content_encoding) {
            .identity => response.reader(&transfer_buf),
            .gzip, .deflate => response.readerDecompressing(&transfer_buf, &decompress, &decompress_buf),
            else => response.reader(&transfer_buf),
        };
        resp_body = reader.allocRemaining(vm.allocator, .limited(8 * 1024 * 1024)) catch return error.IoError;
    }

    const transaction = @import("allocation_transaction.zig").Snapshot.begin(vm);
    errdefer transaction.rollback(vm);
    const hdr_slot = try storage.newDict(vm);
    for (resp_headers.items) |h| {
        if (std.unicode.utf8ValidateSlice(h.name) and std.unicode.utf8ValidateSlice(h.value)) {
            try collections.put(vm.dicts[hdr_slot], try state.internString(vm, h.name), try state.internString(vm, h.value));
        }
    }
    const slot = try storage.newDict(vm);
    try collections.put(vm.dicts[slot], try state.internString(vm, "status"), Value.fromInt(status));
    try collections.put(vm.dicts[slot], try state.internString(vm, "ok"), Value.fromBool(status >= 200 and status < 300));
    try collections.put(vm.dicts[slot], try state.internString(vm, "text"), try state.internString(vm, resp_body));
    try collections.put(vm.dicts[slot], try state.internString(vm, "url"), try state.internString(vm, url));
    try collections.put(vm.dicts[slot], try state.internString(vm, "headers"), Value.fromHandle(.dictionary, hdr_slot) catch return error.InvalidInstruction);
    return Value.fromHandle(.dictionary, slot) catch return error.InvalidInstruction;
}

/// Streams an HTTP/HTTPS binary resource directly to a local file in chunks (constant RAM).
pub fn downloadFile(vm: anytype, url: []const u8, dest_path: []const u8, timeout_ms: i64) Error!Value {
    if (timeout_ms <= 0 or timeout_ms > 3_600_000) return error.TypeGuardFailed;
    if (dest_path.len == 0 or dest_path.len > 32768 or std.mem.indexOfScalar(u8, dest_path, 0) != null) return error.IoError;
    _ = parseHttpUrl(url) catch return error.IoError;
    const io = try io_runtime.runtime(vm);
    var client: std.http.Client = .{ .allocator = vm.allocator, .io = io };
    defer client.deinit();
    const uri = std.Uri.parse(url) catch return error.IoError;
    var req = client.request(.GET, uri, .{ .keep_alive = false }) catch return error.IoError;
    defer req.deinit();
    req.sendBodiless() catch return error.IoError;
    var redirect_buf: [8 * 1024]u8 = undefined;
    var response = req.receiveHead(&redirect_buf) catch return error.IoError;
    const status: u16 = @backingInt(response.head.status);
    if (status < 200 or status >= 300) return error.IoError;

    var file = std.Io.Dir.cwd().createFile(io, dest_path, .{ .read = false, .truncate = true }) catch return error.IoError;
    defer file.close(io);
    var fbuf: [32 * 1024]u8 = undefined;
    var fw = file.writer(io, &fbuf);

    var tbuf: [32 * 1024]u8 = undefined;
    var dbuf: [std.compress.flate.max_window_len]u8 = undefined;
    var decompress: std.http.Decompress = undefined;
    const reader = switch (response.head.content_encoding) {
        .gzip, .deflate => response.readerDecompressing(&tbuf, &decompress, &dbuf),
        else => response.reader(&tbuf),
    };
    var total: i64 = 0;
    while (true) {
        const chunk = reader.peekGreedy(1) catch |err| switch (err) {
            error.EndOfStream => break,
            else => {
                file.close(io);
                std.Io.Dir.cwd().deleteFile(io, dest_path) catch {};
                return error.IoError;
            },
        };
        if (chunk.len == 0) break;
        fw.interface.writeAll(chunk) catch return error.IoError;
        total += @intCast(chunk.len);
        reader.toss(chunk.len);
    }
    fw.interface.flush() catch return error.IoError;
    return Value.tryFromInt(total) catch error.IntegerOutOfRange;
}

fn copyResponseHeaders(allocator: std.mem.Allocator, vm: *const Vm) ![]Header {
    const out = try allocator.alloc(Header, vm.http_response_headers.items.len);
    var built: usize = 0;
    errdefer {
        for (out[0..built]) |h| {
            allocator.free(h.name);
            allocator.free(h.value);
        }
        allocator.free(out);
    }
    for (vm.http_response_headers.items, 0..) |h, i| {
        const n = try allocator.dupe(u8, h.name);
        errdefer allocator.free(n);
        const v = try allocator.dupe(u8, h.value);
        out[i] = .{ .name = n, .value = v };
        built += 1;
    }
    return out;
}

pub fn serveOnce(allocator: std.mem.Allocator, io: std.Io, environ: std.process.Environ, chunk: *const bytecode.Chunk, req: Request) !Response {
    var vm = try Vm.init(allocator);
    defer vm.deinit();
    vm.host_io = io;
    vm.environ = environ;
    vm.http_method = req.method;
    vm.http_path = req.path;
    vm.http_headers_raw = req.headers_raw;
    vm.http_body = req.body;
    const val = try vm.runValue(chunk);
    const ct = try allocator.dupe(u8, vm.http_response_content_type orelse "text/plain; charset=utf-8");
    errdefer allocator.free(ct);
    const headers = try copyResponseHeaders(allocator, &vm);
    errdefer {
        for (headers) |h| {
            allocator.free(h.name);
            allocator.free(h.value);
        }
        allocator.free(headers);
    }
    const body = if (vm.http_response) |resp|
        try allocator.dupe(u8, resp)
    else if (vm.stringSlice(val)) |s|
        try allocator.dupe(u8, s)
    else if (val.isInt())
        try std.fmt.allocPrint(allocator, "{d}", .{val.asInt()})
    else if (val.isBool())
        try allocator.dupe(u8, if (val.asBool()) "true" else "false")
    else if (val.isFloat())
        try std.fmt.allocPrint(allocator, "{d}", .{val.asFloat()})
    else
        try allocator.dupe(u8, "");
    return .{ .status = vm.http_status, .content_type = ct, .headers = headers, .body = body };
}

fn readFullHttpRequest(allocator: std.mem.Allocator, io: std.Io, stream: *std.Io.net.Stream) ![]u8 {
    var raw: std.ArrayListUnmanaged(u8) = .empty;
    errdefer raw.deinit(allocator);
    var read_buf: [8192]u8 = undefined;
    var reader = stream.reader(io, &read_buf);
    var header_end: ?usize = null;
    var expected_total: ?usize = null;
    const max_req_bytes: usize = 4 * 1024 * 1024;
    while (raw.items.len < max_req_bytes) {
        const chunk_bytes = reader.interface.peekGreedy(1) catch break;
        if (chunk_bytes.len == 0) break;
        const take = @min(chunk_bytes.len, max_req_bytes - raw.items.len);
        try raw.appendSlice(allocator, chunk_bytes[0..take]);
        reader.interface.toss(take);
        if (header_end == null) {
            if (std.mem.indexOf(u8, raw.items, "\r\n\r\n")) |sep| {
                header_end = sep + 4;
                const req_head = parseHttpRequest(raw.items[0..header_end.?]);
                const cl = parseContentLength(req_head.headers_raw);
                expected_total = @min(header_end.? + cl, max_req_bytes);
            } else if (std.mem.indexOf(u8, raw.items, "\n\n")) |sep| {
                header_end = sep + 2;
                const req_head = parseHttpRequest(raw.items[0..header_end.?]);
                const cl = parseContentLength(req_head.headers_raw);
                expected_total = @min(header_end.? + cl, max_req_bytes);
            }
        }
        if (expected_total) |need| {
            if (raw.items.len >= need) break;
        }
    }
    return raw.toOwnedSlice(allocator);
}

const ConnJob = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    environ: std.process.Environ,
    chunk: *const bytecode.Chunk,
    stream: std.Io.net.Stream,

    fn handle(raw_ctx: ?*anyopaque) void {
        const self: *ConnJob = @ptrCast(@alignCast(raw_ctx.?));
        defer self.allocator.destroy(self);
        defer self.stream.close(self.io);
        const raw = readFullHttpRequest(self.allocator, self.io, &self.stream) catch return;
        defer self.allocator.free(raw);
        if (raw.len == 0) return;
        const req = parseHttpRequest(raw);
        const res = serveOnce(self.allocator, self.io, self.environ, self.chunk, req) catch {
            var wbuf: [512]u8 = undefined;
            var w = self.stream.writer(self.io, &wbuf);
            w.interface.writeAll("HTTP/1.1 500 Internal Server Error\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: 21\r\nConnection: close\r\n\r\nInternal Server Error") catch {};
            w.interface.flush() catch {};
            return;
        };
        defer res.deinit(self.allocator);
        var write_buf: [4096]u8 = undefined;
        var writer = self.stream.writer(self.io, &write_buf);
        writer.interface.print("HTTP/1.1 {d} {s}\r\nContent-Type: {s}\r\n", .{ res.status, statusText(res.status), res.content_type }) catch return;
        for (res.headers) |h| {
            writer.interface.print("{s}: {s}\r\n", .{ h.name, h.value }) catch return;
        }
        writer.interface.print("Content-Length: {d}\r\nConnection: close\r\n\r\n", .{res.body.len}) catch return;
        writer.interface.writeAll(res.body) catch return;
        writer.interface.flush() catch {};
    }
};

pub fn serveTcp(allocator: std.mem.Allocator, io: std.Io, environ: std.process.Environ, chunk: *const bytecode.Chunk, port: u16) !void {
    return serveTcpHost(allocator, io, environ, chunk, "127.0.0.1", port);
}

pub fn serveTcpHost(allocator: std.mem.Allocator, io: std.Io, environ: std.process.Environ, chunk: *const bytecode.Chunk, host: []const u8, port: u16) !void {
    const addr = std.Io.net.IpAddress.parseIp4(host, port) catch return error.IoError;
    var server = try addr.listen(io, .{ .reuse_address = true });
    defer server.deinit(io);
    const pool = try Scheduler.initWithCapacity(allocator, 0, 1024);
    defer pool.deinit();
    std.debug.print("KiranaLang concurrent HTTP server listening on http://{s}:{d}\n", .{ host, port });
    while (true) {
        const stream = server.accept(io) catch continue;
        const job = allocator.create(ConnJob) catch {
            var s = stream;
            s.close(io);
            continue;
        };
        job.* = .{ .allocator = allocator, .io = io, .environ = environ, .chunk = chunk, .stream = stream };
        pool.spawnTask(ConnJob.handle, job) catch {
            var s = job.stream;
            s.close(io);
            allocator.destroy(job);
        };
    }
}
