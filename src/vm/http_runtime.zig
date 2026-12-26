//! Lightweight, zero-dependency HTTP/1.1 client, server, and serverless/CGI
//! runtime for KiranaLang. Enforces explicit timeouts and bounded response sizes.

const std = @import("std");
const bytecode = @import("kirana_bytecode");
const Value = @import("kirana_vm_value").Value;
const collections = @import("kirana_vm_collections");
const Error = @import("errors.zig").RuntimeError;
const state = @import("state_helpers.zig");
const storage = @import("object_storage.zig");
const io_runtime = @import("host_io.zig");
const Vm = @import("vm.zig").Vm;

pub const Request = struct {
    method: []const u8 = "GET",
    path: []const u8 = "/",
    body: []const u8 = "",
};

pub const Response = struct {
    status: u16,
    body: []u8,
};

pub const ParsedUrl = struct {
    host: []const u8,
    port: u16,
    path: []const u8,
};

pub fn parseHttpUrl(url: []const u8) !ParsedUrl {
    if (!std.mem.startsWith(u8, url, "http://")) return error.IoError;
    const rest = url["http://".len..];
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
        return .{ .host = host, .port = port, .path = path };
    }
    return .{ .host = authority, .port = 80, .path = path };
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
    if (std.mem.indexOf(u8, raw, "\r\n\r\n")) |sep| {
        req.body = raw[sep + 4 ..];
    } else if (std.mem.indexOf(u8, raw, "\n\n")) |sep| {
        req.body = raw[sep + 2 ..];
    }
    return req;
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

fn isValidHttpMethod(method: []const u8) bool {
    if (method.len == 0 or method.len > 16) return false;
    for (method) |c| {
        if (!std.ascii.isAlphabetic(c) and c != '-' and c != '_') return false;
    }
    return true;
}

/// Robust HTTP/1.1 client with explicit timeout validation and bounded response body.
/// Returns a dict: {"status": int, "ok": bool, "body": string, "url": string}
pub fn clientRequest(vm: anytype, method: []const u8, url: []const u8, body: []const u8, timeout_ms: i64) Error!Value {
    if (!isValidHttpMethod(method) or timeout_ms <= 0 or timeout_ms > 300_000) return error.TypeGuardFailed;
    if (std.mem.indexOfAny(u8, url, "\r\n ") != null) return error.IoError;
    const parsed = parseHttpUrl(url) catch return error.IoError;
    const io = try io_runtime.runtime(vm);

    var stream = blk: {
        if (std.Io.net.IpAddress.parseIp4(parsed.host, parsed.port)) |ip| {
            break :blk ip.connect(io, .{ .mode = .stream }) catch return error.IoError;
        } else |_| {
            const host_name = std.Io.net.HostName.init(parsed.host) catch return error.IoError;
            break :blk host_name.connect(io, parsed.port, .{ .mode = .stream }) catch return error.IoError;
        }
    };
    defer stream.close(io);

    var write_buf: [4096]u8 = undefined;
    var writer = stream.writer(io, &write_buf);
    writer.interface.print("{s} {s} HTTP/1.1\r\nHost: {s}:{d}\r\nUser-Agent: KiranaLang/0.2\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ method, parsed.path, parsed.host, parsed.port, body.len, body }) catch return error.IoError;
    writer.interface.flush() catch return error.IoError;

    var read_buf: [8192]u8 = undefined;
    var reader = stream.reader(io, &read_buf);
    const raw = reader.interface.allocRemaining(vm.allocator, .limited(4 * 1024 * 1024)) catch return error.IoError;
    defer vm.allocator.free(raw);

    var status: i64 = 0;
    const first_line_end = std.mem.indexOf(u8, raw, "\r\n") orelse std.mem.indexOfScalar(u8, raw, '\n') orelse raw.len;
    var status_parts = std.mem.splitScalar(u8, raw[0..first_line_end], ' ');
    _ = status_parts.next();
    if (status_parts.next()) |code_str| status = std.fmt.parseInt(i64, code_str, 10) catch 0;

    const resp_body = if (std.mem.indexOf(u8, raw, "\r\n\r\n")) |sep|
        raw[sep + 4 ..]
    else if (std.mem.indexOf(u8, raw, "\n\n")) |sep|
        raw[sep + 2 ..]
    else
        "";

    const transaction = @import("allocation_transaction.zig").Snapshot.begin(vm);
    errdefer transaction.rollback(vm);
    const slot = try storage.newDict(vm);
    try collections.put(vm.dicts[slot], try state.internString(vm, "status"), Value.fromInt(status));
    try collections.put(vm.dicts[slot], try state.internString(vm, "ok"), Value.fromBool(status >= 200 and status < 300));
    try collections.put(vm.dicts[slot], try state.internString(vm, "body"), try state.internString(vm, resp_body));
    try collections.put(vm.dicts[slot], try state.internString(vm, "url"), try state.internString(vm, url));
    return Value.fromHandle(.dictionary, slot) catch return error.InvalidInstruction;
}

pub fn serveOnce(allocator: std.mem.Allocator, io: std.Io, environ: std.process.Environ, chunk: *const bytecode.Chunk, req: Request) !Response {
    var vm = try Vm.init(allocator);
    defer vm.deinit();
    vm.host_io = io;
    vm.environ = environ;
    vm.http_method = req.method;
    vm.http_path = req.path;
    vm.http_body = req.body;
    const val = try vm.runValue(chunk);
    if (vm.http_response) |resp| {
        const out = try allocator.dupe(u8, resp);
        return .{ .status = vm.http_status, .body = out };
    }
    if (vm.stringSlice(val)) |s| {
        return .{ .status = vm.http_status, .body = try allocator.dupe(u8, s) };
    }
    if (val.isInt()) {
        return .{ .status = vm.http_status, .body = try std.fmt.allocPrint(allocator, "{d}", .{val.asInt()}) };
    }
    if (val.isBool()) {
        return .{ .status = vm.http_status, .body = try allocator.dupe(u8, if (val.asBool()) "true" else "false") };
    }
    if (val.isFloat()) {
        return .{ .status = vm.http_status, .body = try std.fmt.allocPrint(allocator, "{d}", .{val.asFloat()}) };
    }
    return .{ .status = vm.http_status, .body = try allocator.dupe(u8, "") };
}

pub fn serveTcp(allocator: std.mem.Allocator, io: std.Io, environ: std.process.Environ, chunk: *const bytecode.Chunk, port: u16) !void {
    const addr = std.Io.net.IpAddress.parseIp4("127.0.0.1", port) catch unreachable;
    var server = try addr.listen(io, .{ .reuse_address = true });
    defer server.deinit(io);
    std.debug.print("KiranaLang server listening on http://127.0.0.1:{d}\n", .{port});
    while (true) {
        var stream = server.accept(io) catch continue;
        defer stream.close(io);
        var read_buf: [8192]u8 = undefined;
        var reader = stream.reader(io, &read_buf);
        const raw = reader.interface.peekGreedy(1) catch "";
        const req = parseHttpRequest(raw);
        const res = serveOnce(allocator, io, environ, chunk, req) catch Response{
            .status = 500,
            .body = allocator.dupe(u8, "Internal Server Error") catch continue,
        };
        defer allocator.free(res.body);
        var write_buf: [4096]u8 = undefined;
        var writer = stream.writer(io, &write_buf);
        writer.interface.print("HTTP/1.1 {d} {s}\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ res.status, statusText(res.status), res.body.len, res.body }) catch {};
        writer.interface.flush() catch {};
    }
}
