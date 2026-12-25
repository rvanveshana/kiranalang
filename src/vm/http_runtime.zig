//! Lightweight, zero-dependency HTTP/1.1 & serverless/CGI request runner for KiranaLang.
//! Combines PHP's zero-boilerplate file-per-endpoint model with Go/Zig's single-binary
//! pre-compiled bytecode execution (compile once, serve requests in microseconds).

const std = @import("std");
const bytecode = @import("ravi_bytecode");
const Vm = @import("vm.zig").Vm;

pub const Request = struct {
    method: []const u8 = "GET",
    path: []const u8 = "/",
    body: []const u8 = "",
};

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
        400 => "Bad Request",
        401 => "Unauthorized",
        403 => "Forbidden",
        404 => "Not Found",
        405 => "Method Not Allowed",
        500 => "Internal Server Error",
        else => "OK",
    };
}

pub const Response = struct {
    status: u16,
    body: []u8,
};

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
