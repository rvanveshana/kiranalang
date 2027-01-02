//! Embedded AOT HTTP/TLS, TCP/UDP Net, Files, Math & Sys runtime (`kirana_aot_net_http_rt.zig`).

const std = @import("std");
const builtin = @import("builtin");
const is_wasm = builtin.os.tag == .freestanding;
const rt = @import("kirana_aot_rt.zig");
const RtVal = rt.RtVal;
const RtList = rt.RtList;
const RtDict = rt.RtDict;
const RtBuf = rt.RtBuf;
const KiranaError = rt.KiranaError;

// --- HTTP/1.1 & HTTPS/TLS Client ---

const max_sessions: usize = 32;
const HttpSessionSlot = struct {
    in_use: bool = false,
    closing: bool = false,
    in_flight: u32 = 0,
    client: *std.http.Client = undefined,
};
var http_sessions: [max_sessions]HttpSessionSlot = @splat(.{});
var http_lock: std.atomic.Value(bool) = .init(false);

fn lockHttp() void {
    while (http_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
}
fn unlockHttp() void {
    http_lock.store(false, .release);
}

fn parseMethod(m: []const u8) ?std.http.Method {
    if (std.ascii.eqlIgnoreCase(m, "GET")) return .GET;
    if (std.ascii.eqlIgnoreCase(m, "POST")) return .POST;
    if (std.ascii.eqlIgnoreCase(m, "PUT")) return .PUT;
    if (std.ascii.eqlIgnoreCase(m, "DELETE")) return .DELETE;
    if (std.ascii.eqlIgnoreCase(m, "PATCH")) return .PATCH;
    if (std.ascii.eqlIgnoreCase(m, "HEAD")) return .HEAD;
    if (std.ascii.eqlIgnoreCase(m, "OPTIONS")) return .OPTIONS;
    return null;
}

pub fn httpSessionOpen() KiranaError!i64 {
    if (is_wasm) return rt.throwBuiltin("IoError", "HTTP unsupported on WASM");
    const a = std.heap.smp_allocator;
    const client = a.create(std.http.Client) catch return rt.throwBuiltin("MemoryError", "OOM");
    client.* = .{ .allocator = a, .io = rt.kirana_io };
    lockHttp();
    defer unlockHttp();
    for (&http_sessions, 0..) |*s, i| {
        if (!s.in_use) {
            s.* = .{ .in_use = true, .client = client };
            return @intCast(i + 1);
        }
    }
    client.deinit();
    a.destroy(client);
    return rt.throwBuiltin("IoError", "too many open HTTP sessions");
}

pub fn httpSessionClose(sid_in: anytype) void {
    const sid = RtVal.from(sid_in).asInt();
    if (is_wasm or sid <= 0 or sid > max_sessions) return;
    const idx: usize = @intCast(sid - 1);
    lockHttp();
    if (!http_sessions[idx].in_use) {
        unlockHttp();
        return;
    }
    if (http_sessions[idx].in_flight > 0) {
        http_sessions[idx].closing = true;
        unlockHttp();
        return;
    }
    const c = http_sessions[idx].client;
    http_sessions[idx] = .{};
    unlockHttp();
    c.deinit();
    std.heap.smp_allocator.destroy(c);
}

pub fn httpSend(session_id_in: anytype, method_in: anytype, url_in: anytype, body_in: anytype, headers_v: anytype, timeout_ms: anytype) KiranaError!*RtDict {
    _ = timeout_ms;
    const session_id = RtVal.from(session_id_in).asInt();
    const method = rt.kiranaToStr(method_in);
    const url = rt.kiranaToStr(url_in);
    const body = rt.kiranaToStr(body_in);
    if (is_wasm) return rt.throwBuiltin("IoError", "HTTP unsupported on WASM");
    const http_method = parseMethod(method) orelse return rt.throwBuiltin("TypeError", "invalid HTTP method");
    const a = std.heap.smp_allocator;
    var extra: std.ArrayListUnmanaged(std.http.Header) = .empty;
    defer extra.deinit(a);
    const hv = RtVal.from(headers_v);
    if (hv == .dict_v) {
        hv.dict_v.ensureDynamic();
        var it = hv.dict_v.map.iterator();
        while (it.next()) |e| {
            extra.append(a, .{ .name = rt.kiranaToStr(e.key_ptr.*), .value = rt.kiranaToStr(e.value_ptr.*) }) catch {};
        }
    }
    var owned: ?std.http.Client = null;
    defer if (owned) |*c| c.deinit();
    var client_ptr: *std.http.Client = undefined;
    var keep_alive = false;
    var leased_slot: ?usize = null;
    defer if (leased_slot) |sidx| {
        lockHttp();
        http_sessions[sidx].in_flight -|= 1;
        var to_destroy: ?*std.http.Client = null;
        if (http_sessions[sidx].closing and http_sessions[sidx].in_flight == 0) {
            to_destroy = http_sessions[sidx].client;
            http_sessions[sidx] = .{};
        }
        unlockHttp();
        if (to_destroy) |c| {
            c.deinit();
            std.heap.smp_allocator.destroy(c);
        }
    };
    if (session_id > 0 and session_id <= max_sessions) {
        const sidx: usize = @intCast(session_id - 1);
        lockHttp();
        const slot = &http_sessions[sidx];
        if (!slot.in_use or slot.closing) {
            unlockHttp();
            return rt.throwBuiltin("IoError", "closed HTTP session");
        }
        slot.in_flight += 1;
        client_ptr = slot.client;
        keep_alive = true;
        leased_slot = sidx;
        unlockHttp();
    } else {
        owned = .{ .allocator = a, .io = rt.kirana_io };
        client_ptr = &owned.?;
    }

    const uri = std.Uri.parse(url) catch return rt.throwBuiltin("IoError", "invalid URL");
    var req = client_ptr.request(http_method, uri, .{ .extra_headers = extra.items, .keep_alive = keep_alive }) catch return rt.throwBuiltin("IoError", "HTTP request failed");
    defer req.deinit();
    if (body.len > 0) {
        req.transfer_encoding = .{ .content_length = body.len };
        var bw = req.sendBodyUnflushed(&.{}) catch return rt.throwBuiltin("IoError", "HTTP send failed");
        bw.writer.writeAll(body) catch return rt.throwBuiltin("IoError", "HTTP write failed");
        bw.end() catch return rt.throwBuiltin("IoError", "HTTP end failed");
        if (req.connection) |conn| conn.flush() catch return rt.throwBuiltin("IoError", "HTTP flush failed");
    } else {
        req.sendBodiless() catch return rt.throwBuiltin("IoError", "HTTP send failed");
    }
    var rbuf: [8192]u8 = undefined;
    var response = req.receiveHead(&rbuf) catch return rt.throwBuiltin("IoError", "HTTP receive head failed");
    const status: i64 = @backingInt(response.head.status);
    const hdr_dict = RtDict.create(&.{}, &.{});
    var hit = response.head.iterateHeaders();
    while (hit.next()) |h| {
        const lower = a.alloc(u8, h.name.len) catch continue;
        for (h.name, 0..) |ch, i| lower[i] = std.ascii.toLower(ch);
        rt.trackBytes(lower);
        const val = a.dupe(u8, h.value) catch continue;
        rt.trackBytes(val);
        hdr_dict.update(lower, val);
    }
    var resp_body: []u8 = &.{};
    if (http_method != .HEAD) {
        var tbuf: [4096]u8 = undefined;
        var dbuf: [std.compress.flate.max_window_len]u8 = undefined;
        var dec: std.http.Decompress = undefined;
        const reader = switch (response.head.content_encoding) {
            .gzip, .deflate => response.readerDecompressing(&tbuf, &dec, &dbuf),
            else => response.reader(&tbuf),
        };
        resp_body = reader.allocRemaining(a, .limited(8 * 1024 * 1024)) catch return rt.throwBuiltin("IoError", "HTTP body read failed");
        rt.trackBytes(resp_body);
    }
    const out = RtDict.create(&.{}, &.{});
    out.update("status", status);
    out.update("ok", status >= 200 and status < 300);
    out.update("text", @as([]const u8, resp_body));
    out.update("url", url);
    out.update("headers", hdr_dict);
    return out;
}

pub fn httpGet(url: anytype) KiranaError!*RtDict {
    return httpSend(@as(i64, 0), "GET", url, "", RtVal.none, 30000);
}
pub fn httpPost(url: anytype, body: anytype) KiranaError!*RtDict {
    return httpSend(@as(i64, 0), "POST", url, body, RtVal.none, 30000);
}
pub fn httpDownload(url_in: anytype, dest_in: anytype, timeout_ms: anytype) KiranaError!i64 {
    _ = timeout_ms;
    const url = rt.kiranaToStr(url_in);
    const dest = rt.kiranaToStr(dest_in);
    if (is_wasm) return rt.throwBuiltin("IoError", "HTTP unsupported on WASM");
    const a = std.heap.smp_allocator;
    var client: std.http.Client = .{ .allocator = a, .io = rt.kirana_io };
    defer client.deinit();
    const uri = std.Uri.parse(url) catch return rt.throwBuiltin("IoError", "invalid URL");
    var req = client.request(.GET, uri, .{ .keep_alive = false }) catch return rt.throwBuiltin("IoError", "HTTP request failed");
    defer req.deinit();
    req.sendBodiless() catch return rt.throwBuiltin("IoError", "HTTP send failed");
    var rbuf: [8192]u8 = undefined;
    var response = req.receiveHead(&rbuf) catch return rt.throwBuiltin("IoError", "HTTP head failed");
    const status: u16 = @backingInt(response.head.status);
    if (status < 200 or status >= 300) return rt.throwBuiltin("IoError", "HTTP download non-2xx");
    var file = std.Io.Dir.cwd().createFile(rt.kirana_io, dest, .{ .read = false, .truncate = true }) catch return rt.throwBuiltin("IoError", "createFile failed");
    defer file.close(rt.kirana_io);
    var fbuf: [32 * 1024]u8 = undefined;
    var fw = file.writer(rt.kirana_io, &fbuf);
    var tbuf: [32 * 1024]u8 = undefined;
    var dbuf: [std.compress.flate.max_window_len]u8 = undefined;
    var dec: std.http.Decompress = undefined;
    const reader = switch (response.head.content_encoding) {
        .gzip, .deflate => response.readerDecompressing(&tbuf, &dec, &dbuf),
        else => response.reader(&tbuf),
    };
    var total: i64 = 0;
    while (true) {
        const chunk = reader.peekGreedy(1) catch |err| switch (err) {
            error.EndOfStream => break,
            else => {
                file.close(rt.kirana_io);
                std.Io.Dir.cwd().deleteFile(rt.kirana_io, dest) catch {};
                return rt.throwBuiltin("IoError", "HTTP download stream failed");
            },
        };
        if (chunk.len == 0) break;
        fw.interface.writeAll(chunk) catch return rt.throwBuiltin("IoError", "download write failed");
        total += @intCast(chunk.len);
        reader.toss(chunk.len);
    }
    fw.interface.flush() catch return rt.throwBuiltin("IoError", "download flush failed");
    return total;
}
pub fn httpNoop2(_: anytype, _: anytype) RtVal {
    return .none;
}
pub fn httpStubMethod() []const u8 {
    return "GET";
}
pub fn httpStubPath() []const u8 {
    return "/";
}
pub fn httpStubStr() []const u8 {
    return "";
}
pub fn httpStubDict() *RtDict {
    return RtDict.create(&.{}, &.{});
}

// --- Native TCP & UDP Sockets (`kirana.net`) ---

const max_tcp: usize = 64;
const max_srv: usize = 16;
const max_udp: usize = 32;
const TcpSlot = struct { in_use: bool = false, stream: std.Io.net.Stream = undefined, buf: [4096]u8 = undefined, pos: usize = 0, len: usize = 0 };
const SrvSlot = struct { in_use: bool = false, server: std.Io.net.Server = undefined, port: u16 = 0 };
const UdpSlot = struct { in_use: bool = false, sock: std.Io.net.Socket = undefined, port: u16 = 0 };
var tcp_slots: [max_tcp]TcpSlot = @splat(.{});
var srv_slots: [max_srv]SrvSlot = @splat(.{});
var udp_slots: [max_udp]UdpSlot = @splat(.{});
var net_lock: std.atomic.Value(bool) = .init(false);

fn lockNet() void {
    while (net_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
}
fn unlockNet() void {
    net_lock.store(false, .release);
}
fn parseAddr(host: []const u8, port: u16) ?std.Io.net.IpAddress {
    if (std.mem.eql(u8, host, "localhost")) return std.Io.net.IpAddress.parseIp4("127.0.0.1", port) catch null;
    return std.Io.net.IpAddress.parseIp4(host, port) catch (std.Io.net.IpAddress.parseIp6(host, port) catch null);
}

pub fn tcpConnect(host_in: anytype, port_in: anytype) KiranaError!i64 {
    const host = rt.kiranaToStr(host_in);
    const port = RtVal.from(port_in).asInt();
    if (is_wasm) return rt.throwBuiltin("IoError", "net unsupported on WASM");
    const p: u16 = @intCast(@max(1, @min(port, 65535)));
    const stream = if (parseAddr(host, p)) |addr|
        addr.connect(rt.kirana_io, .{ .mode = .stream }) catch return rt.throwBuiltin("IoError", "tcp connect failed")
    else blk: {
        const hn = std.Io.net.HostName.init(host) catch return rt.throwBuiltin("IoError", "invalid host");
        break :blk hn.connect(rt.kirana_io, p, .{ .mode = .stream }) catch return rt.throwBuiltin("IoError", "tcp connect failed");
    };
    lockNet();
    defer unlockNet();
    for (&tcp_slots, 0..) |*s, i| if (!s.in_use) {
        s.* = .{ .in_use = true, .stream = stream };
        return @intCast(i + 1);
    };
    stream.close(rt.kirana_io);
    return rt.throwBuiltin("IoError", "too many TCP sockets");
}

pub fn tcpListen(host_in: anytype, port_in: anytype) KiranaError!i64 {
    const host = rt.kiranaToStr(host_in);
    const port = RtVal.from(port_in).asInt();
    if (is_wasm) return rt.throwBuiltin("IoError", "net unsupported on WASM");
    const p: u16 = @intCast(@max(0, @min(port, 65535)));
    const addr = parseAddr(host, p) orelse return rt.throwBuiltin("IoError", "invalid bind address");
    const server = addr.listen(rt.kirana_io, .{ .reuse_address = true }) catch return rt.throwBuiltin("IoError", "tcp listen failed");
    const bp = server.socket.address.getPort();
    lockNet();
    defer unlockNet();
    for (&srv_slots, 0..) |*s, i| if (!s.in_use) {
        s.* = .{ .in_use = true, .server = server, .port = bp };
        return @intCast(i + 1);
    };
    var srv = server;
    srv.deinit(rt.kirana_io);
    return rt.throwBuiltin("IoError", "too many TCP listeners");
}

pub fn listenerPort(h_in: anytype) i64 {
    const h = RtVal.from(h_in).asInt();
    if (h <= 0 or h > max_srv) return 0;
    return @intCast(srv_slots[@intCast(h - 1)].port);
}

pub fn tcpAccept(h_in: anytype) KiranaError!i64 {
    const h = RtVal.from(h_in).asInt();
    if (is_wasm or h <= 0 or h > max_srv) return rt.throwBuiltin("IoError", "invalid listener");
    lockNet();
    const idx: usize = @intCast(h - 1);
    if (!srv_slots[idx].in_use) {
        unlockNet();
        return rt.throwBuiltin("IoError", "closed listener");
    }
    var srv = srv_slots[idx].server;
    unlockNet();
    const stream = srv.accept(rt.kirana_io) catch return rt.throwBuiltin("IoError", "tcp accept failed");
    lockNet();
    defer unlockNet();
    for (&tcp_slots, 0..) |*s, i| if (!s.in_use) {
        s.* = .{ .in_use = true, .stream = stream };
        return @intCast(i + 1);
    };
    stream.close(rt.kirana_io);
    return rt.throwBuiltin("IoError", "too many TCP sockets");
}

pub fn tcpWrite(h_in: anytype, data_in: anytype) KiranaError!i64 {
    const h = RtVal.from(h_in).asInt();
    const data = rt.kiranaToStr(data_in);
    if (is_wasm or h <= 0 or h > max_tcp) return rt.throwBuiltin("IoError", "invalid socket");
    const idx: usize = @intCast(h - 1);
    if (!tcp_slots[idx].in_use) return rt.throwBuiltin("IoError", "closed socket");
    var wbuf: [4096]u8 = undefined;
    var w = tcp_slots[idx].stream.writer(rt.kirana_io, &wbuf);
    w.interface.writeAll(data) catch return rt.throwBuiltin("IoError", "tcp write failed");
    w.interface.flush() catch return rt.throwBuiltin("IoError", "tcp flush failed");
    return @intCast(data.len);
}

pub fn tcpRead(h_in: anytype, max_bytes_in: anytype) KiranaError![]const u8 {
    const h = RtVal.from(h_in).asInt();
    const max_bytes = RtVal.from(max_bytes_in).asInt();
    if (is_wasm or h <= 0 or h > max_tcp) return rt.throwBuiltin("IoError", "invalid socket");
    const idx: usize = @intCast(h - 1);
    const limit: usize = @intCast(@max(1, @min(max_bytes, 65536)));
    const a = std.heap.smp_allocator;
    lockNet();
    if (!tcp_slots[idx].in_use) {
        unlockNet();
        return rt.throwBuiltin("IoError", "closed socket");
    }
    if (tcp_slots[idx].pos < tcp_slots[idx].len) {
        const take = @min(tcp_slots[idx].len - tcp_slots[idx].pos, limit);
        const dup = a.dupe(u8, tcp_slots[idx].buf[tcp_slots[idx].pos .. tcp_slots[idx].pos + take]) catch {
            unlockNet();
            return rt.throwBuiltin("MemoryError", "OOM");
        };
        tcp_slots[idx].pos += take;
        if (tcp_slots[idx].pos >= tcp_slots[idx].len) {
            tcp_slots[idx].pos = 0;
            tcp_slots[idx].len = 0;
        }
        unlockNet();
        rt.trackBytes(dup);
        return dup;
    }
    const stream = tcp_slots[idx].stream;
    unlockNet();
    var tmp: [4096]u8 = undefined;
    var r = stream.reader(rt.kirana_io, &tmp);
    const chunk = r.interface.peekGreedy(1) catch return "";
    const take = @min(chunk.len, limit);
    const dup = a.dupe(u8, chunk[0..take]) catch return rt.throwBuiltin("MemoryError", "OOM");
    rt.trackBytes(dup);
    return dup;
}

pub fn tcpReadLine(h_in: anytype) KiranaError![]const u8 {
    const h = RtVal.from(h_in).asInt();
    if (is_wasm or h <= 0 or h > max_tcp) return rt.throwBuiltin("IoError", "invalid socket");
    const idx: usize = @intCast(h - 1);
    const a = std.heap.smp_allocator;
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(a);
    while (out.items.len < 1024 * 1024) {
        lockNet();
        if (!tcp_slots[idx].in_use) {
            unlockNet();
            return rt.throwBuiltin("IoError", "closed socket");
        }
        if (tcp_slots[idx].pos < tcp_slots[idx].len) {
            const sl = tcp_slots[idx].buf[tcp_slots[idx].pos..tcp_slots[idx].len];
            if (std.mem.indexOfScalar(u8, sl, '\n')) |nl| {
                out.appendSlice(a, sl[0 .. nl + 1]) catch {};
                tcp_slots[idx].pos += nl + 1;
                if (tcp_slots[idx].pos >= tcp_slots[idx].len) {
                    tcp_slots[idx].pos = 0;
                    tcp_slots[idx].len = 0;
                }
                unlockNet();
                break;
            }
            out.appendSlice(a, sl) catch {};
            tcp_slots[idx].pos = 0;
            tcp_slots[idx].len = 0;
            unlockNet();
            continue;
        }
        const stream = tcp_slots[idx].stream;
        unlockNet();
        var tmp: [4096]u8 = undefined;
        var r = stream.reader(rt.kirana_io, &tmp);
        const bytes = r.interface.peekGreedy(1) catch break;
        if (bytes.len == 0) break;
        if (std.mem.indexOfScalar(u8, bytes, '\n')) |nl| {
            out.appendSlice(a, bytes[0 .. nl + 1]) catch {};
            if (nl + 1 < bytes.len) {
                const rem = bytes[nl + 1 ..];
                lockNet();
                if (tcp_slots[idx].in_use and rem.len <= tcp_slots[idx].buf.len) {
                    @memcpy(tcp_slots[idx].buf[0..rem.len], rem);
                    tcp_slots[idx].pos = 0;
                    tcp_slots[idx].len = rem.len;
                }
                unlockNet();
            }
            break;
        }
        out.appendSlice(a, bytes) catch {};
    }
    const owned = out.toOwnedSlice(a) catch return "";
    rt.trackBytes(owned);
    return owned;
}

pub fn tcpClose(h_in: anytype) void {
    const h = RtVal.from(h_in).asInt();
    if (is_wasm or h <= 0 or h > max_tcp) return;
    const idx: usize = @intCast(h - 1);
    lockNet();
    if (!tcp_slots[idx].in_use) {
        unlockNet();
        return;
    }
    const s = tcp_slots[idx].stream;
    tcp_slots[idx] = .{};
    unlockNet();
    s.close(rt.kirana_io);
}

pub fn listenerClose(h_in: anytype) void {
    const h = RtVal.from(h_in).asInt();
    if (is_wasm or h <= 0 or h > max_srv) return;
    const idx: usize = @intCast(h - 1);
    lockNet();
    if (!srv_slots[idx].in_use) {
        unlockNet();
        return;
    }
    var s = srv_slots[idx].server;
    srv_slots[idx] = .{};
    unlockNet();
    s.deinit(rt.kirana_io);
}

pub fn udpBind(host_in: anytype, port_in: anytype) KiranaError!i64 {
    const host = rt.kiranaToStr(host_in);
    const port = RtVal.from(port_in).asInt();
    if (is_wasm) return rt.throwBuiltin("IoError", "net unsupported on WASM");
    const addr = parseAddr(host, @intCast(@max(0, @min(port, 65535)))) orelse return rt.throwBuiltin("IoError", "invalid addr");
    const sock = addr.bind(rt.kirana_io, .{ .mode = .dgram }) catch return rt.throwBuiltin("IoError", "udp bind failed");
    const bp = sock.address.getPort();
    lockNet();
    defer unlockNet();
    for (&udp_slots, 0..) |*s, i| if (!s.in_use) {
        s.* = .{ .in_use = true, .sock = sock, .port = bp };
        return @intCast(i + 1);
    };
    sock.close(rt.kirana_io);
    return rt.throwBuiltin("IoError", "too many UDP sockets");
}

pub fn udpPort(h_in: anytype) i64 {
    const h = RtVal.from(h_in).asInt();
    if (h <= 0 or h > max_udp) return 0;
    return @intCast(udp_slots[@intCast(h - 1)].port);
}

pub fn udpSendTo(h_in: anytype, host_in: anytype, port_in: anytype, data_in: anytype) KiranaError!i64 {
    const h = RtVal.from(h_in).asInt();
    const host = rt.kiranaToStr(host_in);
    const port = RtVal.from(port_in).asInt();
    const data = rt.kiranaToStr(data_in);
    if (is_wasm or h <= 0 or h > max_udp) return rt.throwBuiltin("IoError", "invalid udp");
    const dest = parseAddr(host, @intCast(@max(1, @min(port, 65535)))) orelse return rt.throwBuiltin("IoError", "invalid addr");
    udp_slots[@intCast(h - 1)].sock.send(rt.kirana_io, &dest, data) catch return rt.throwBuiltin("IoError", "udp send failed");
    return @intCast(data.len);
}

pub fn udpRecvFrom(h_in: anytype, max_bytes_in: anytype) KiranaError!*RtDict {
    const h = RtVal.from(h_in).asInt();
    const max_bytes = RtVal.from(max_bytes_in).asInt();
    if (is_wasm or h <= 0 or h > max_udp) return rt.throwBuiltin("IoError", "invalid udp");
    const a = std.heap.smp_allocator;
    const lim: usize = @intCast(@max(1, @min(max_bytes, 65536)));
    const buf = a.alloc(u8, lim) catch return rt.throwBuiltin("MemoryError", "OOM");
    defer a.free(buf);
    const msg = udp_slots[@intCast(h - 1)].sock.receive(rt.kirana_io, buf) catch return rt.throwBuiltin("IoError", "udp recv failed");
    const dup = a.dupe(u8, msg.data) catch return rt.throwBuiltin("MemoryError", "OOM");
    rt.trackBytes(dup);
    var hb: [64]u8 = undefined;
    const hstr = switch (msg.from) {
        .ip4 => |ip4| std.fmt.bufPrint(&hb, "{d}.{d}.{d}.{d}", .{ ip4.bytes[0], ip4.bytes[1], ip4.bytes[2], ip4.bytes[3] }) catch "0.0.0.0",
        .ip6 => "::1",
    };
    const hdup = a.dupe(u8, hstr) catch return rt.throwBuiltin("MemoryError", "OOM");
    rt.trackBytes(hdup);
    const out = RtDict.create(&.{}, &.{});
    out.update("data", @as([]const u8, dup));
    out.update("host", @as([]const u8, hdup));
    out.update("port", @as(i64, @intCast(msg.from.getPort())));
    return out;
}

pub fn udpClose(h_in: anytype) void {
    const h = RtVal.from(h_in).asInt();
    if (is_wasm or h <= 0 or h > max_udp) return;
    const idx: usize = @intCast(h - 1);
    lockNet();
    if (!udp_slots[idx].in_use) {
        unlockNet();
        return;
    }
    const s = udp_slots[idx].sock;
    udp_slots[idx] = .{};
    unlockNet();
    s.close(rt.kirana_io);
}

// --- Files, Math & Sys Helpers ---

pub fn fileReadText(sub_path_in: anytype) KiranaError![]const u8 {
    const sub_path = rt.kiranaToStr(sub_path_in);
    if (is_wasm) return rt.throwBuiltin("IoError", "files unsupported on WASM");
    const raw = std.Io.Dir.cwd().readFileAlloc(rt.kirana_io, sub_path, std.heap.smp_allocator, .limited(8 * 1024 * 1024)) catch return rt.throwBuiltin("IoError", "read_text failed");
    rt.trackBytes(raw);
    return raw;
}
pub fn fileWriteText(sub_path_in: anytype, content_in: anytype) KiranaError!void {
    const sub_path = rt.kiranaToStr(sub_path_in);
    const content = rt.kiranaToStr(content_in);
    if (is_wasm) return rt.throwBuiltin("IoError", "files unsupported on WASM");
    std.Io.Dir.cwd().writeFile(rt.kirana_io, .{ .sub_path = sub_path, .data = content }) catch return rt.throwBuiltin("IoError", "write_text failed");
}
pub fn fileReadBytes(sub_path_in: anytype) KiranaError!*RtBuf {
    const sub_path = rt.kiranaToStr(sub_path_in);
    if (is_wasm) return rt.throwBuiltin("IoError", "files unsupported on WASM");
    const raw = std.Io.Dir.cwd().readFileAlloc(rt.kirana_io, sub_path, std.heap.smp_allocator, .limited(64 * 1024 * 1024)) catch return rt.throwBuiltin("IoError", "read_bytes failed");
    defer std.heap.smp_allocator.free(raw);
    const b = RtBuf.alloc("u8", @as(i64, @intCast(raw.len)));
    @memcpy(b.data, raw);
    return b;
}
pub fn fileWriteBytes(sub_path_in: anytype, buf_in: anytype) KiranaError!i64 {
    const sub_path = rt.kiranaToStr(sub_path_in);
    const bv = RtVal.from(buf_in);
    if (bv != .buf_v) return rt.throwBuiltin("TypeError", "write_bytes expects Buffer");
    const buf = bv.buf_v;
    if (is_wasm) return rt.throwBuiltin("IoError", "files unsupported on WASM");
    std.Io.Dir.cwd().writeFile(rt.kirana_io, .{ .sub_path = sub_path, .data = buf.data }) catch return rt.throwBuiltin("IoError", "write_bytes failed");
    return @intCast(buf.data.len);
}
pub fn fileExists(sub_path_in: anytype) bool {
    const sub_path = rt.kiranaToStr(sub_path_in);
    if (is_wasm) return false;
    if (std.Io.Dir.cwd().statFile(rt.kirana_io, sub_path, .{})) |_| return true else |_| {}
    if (std.Io.Dir.cwd().openDir(rt.kirana_io, sub_path, .{})) |d| {
        d.close(rt.kirana_io);
        return true;
    } else |_| return false;
}
pub fn fileRemove(sub_path_in: anytype) KiranaError!void {
    const sub_path = rt.kiranaToStr(sub_path_in);
    if (is_wasm) return rt.throwBuiltin("IoError", "files unsupported on WASM");
    std.Io.Dir.cwd().deleteFile(rt.kirana_io, sub_path) catch return rt.throwBuiltin("IoError", "remove failed");
}
pub fn fileIsFile(sub_path_in: anytype) bool {
    const p = rt.kiranaToStr(sub_path_in);
    if (is_wasm) return false;
    const st = std.Io.Dir.cwd().statFile(rt.kirana_io, p, .{}) catch return false;
    return st.kind == .file;
}
pub fn fileIsDir(sub_path_in: anytype) bool {
    const p = rt.kiranaToStr(sub_path_in);
    if (is_wasm) return false;
    if (std.Io.Dir.cwd().openDir(rt.kirana_io, p, .{})) |d| {
        d.close(rt.kirana_io);
        return true;
    } else |_| return false;
}
pub fn fileSize(sub_path_in: anytype) KiranaError!i64 {
    const p = rt.kiranaToStr(sub_path_in);
    if (is_wasm) return rt.throwBuiltin("IoError", "files unsupported on WASM");
    const st = std.Io.Dir.cwd().statFile(rt.kirana_io, p, .{}) catch return rt.throwBuiltin("IoError", "file_size failed");
    return @intCast(st.size);
}
pub fn fileRename(src_in: anytype, dst_in: anytype) KiranaError!void {
    if (is_wasm) return rt.throwBuiltin("IoError", "files unsupported on WASM");
    std.Io.Dir.cwd().rename(rt.kiranaToStr(src_in), std.Io.Dir.cwd(), rt.kiranaToStr(dst_in), rt.kirana_io) catch return rt.throwBuiltin("IoError", "rename failed");
}
pub fn fileMkdir(sub_path_in: anytype) KiranaError!void {
    if (is_wasm) return rt.throwBuiltin("IoError", "files unsupported on WASM");
    std.Io.Dir.cwd().createDirPath(rt.kirana_io, rt.kiranaToStr(sub_path_in)) catch return rt.throwBuiltin("IoError", "mkdir failed");
}
pub fn fileRmdir(sub_path_in: anytype) KiranaError!void {
    if (is_wasm) return rt.throwBuiltin("IoError", "files unsupported on WASM");
    std.Io.Dir.cwd().deleteDir(rt.kirana_io, rt.kiranaToStr(sub_path_in)) catch return rt.throwBuiltin("IoError", "rmdir failed");
}
pub fn fileListDir(sub_path_in: anytype) KiranaError!*RtList {
    if (is_wasm) return rt.throwBuiltin("IoError", "files unsupported on WASM");
    var dir = std.Io.Dir.cwd().openDir(rt.kirana_io, rt.kiranaToStr(sub_path_in), .{ .iterate = true }) catch return rt.throwBuiltin("IoError", "listdir failed");
    defer dir.close(rt.kirana_io);
    const out = RtList.create(&.{});
    var it = dir.iterate();
    while (it.next(rt.kirana_io) catch return rt.throwBuiltin("IoError", "listdir iter failed")) |entry| {
        const dup = std.heap.smp_allocator.dupe(u8, entry.name) catch return rt.throwBuiltin("MemoryError", "OOM");
        rt.trackBytes(dup);
        out.append(@as([]const u8, dup));
    }
    return out;
}
pub fn fileCwd() KiranaError![]const u8 {
    if (is_wasm) return rt.throwBuiltin("IoError", "files unsupported on WASM");
    const res = std.Io.Dir.cwd().realPathFileAlloc(rt.kirana_io, ".", std.heap.smp_allocator) catch return rt.throwBuiltin("IoError", "cwd failed");
    rt.trackBytes(res);
    return res;
}
pub fn fileAbsPath(sub_path_in: anytype) KiranaError![]const u8 {
    if (is_wasm) return rt.throwBuiltin("IoError", "files unsupported on WASM");
    const res = std.Io.Dir.cwd().realPathFileAlloc(rt.kirana_io, rt.kiranaToStr(sub_path_in), std.heap.smp_allocator) catch return rt.throwBuiltin("IoError", "abs_path failed");
    rt.trackBytes(res);
    return res;
}
pub fn fileStat(sub_path_in: anytype) KiranaError!*RtDict {
    if (is_wasm) return rt.throwBuiltin("IoError", "files unsupported on WASM");
    const p = rt.kiranaToStr(sub_path_in);
    var is_f = false;
    var is_d = false;
    var sz: i64 = 0;
    if (std.Io.Dir.cwd().statFile(rt.kirana_io, p, .{})) |st| {
        is_f = st.kind == .file;
        is_d = st.kind == .directory;
        sz = @intCast(st.size);
    } else |_| {
        if (std.Io.Dir.cwd().openDir(rt.kirana_io, p, .{})) |d| {
            d.close(rt.kirana_io);
            is_d = true;
        } else |_| return rt.throwBuiltin("IoError", "stat failed");
    }
    const out = RtDict.create(&.{}, &.{});
    out.update("size", sz);
    out.update("is_file", is_f);
    out.update("is_dir", is_d);
    return out;
}
pub fn pathJoin(left_in: anytype, right_in: anytype) []const u8 {
    const joined = std.fs.path.join(std.heap.smp_allocator, &.{ rt.kiranaToStr(left_in), rt.kiranaToStr(right_in) }) catch return "";
    rt.trackBytes(joined);
    return joined;
}
pub fn pathBasename(p_in: anytype) []const u8 {
    return std.fs.path.basename(rt.kiranaToStr(p_in));
}
pub fn pathDirname(p_in: anytype) []const u8 {
    return std.fs.path.dirname(rt.kiranaToStr(p_in)) orelse ".";
}

pub fn mathSqrt(x: anytype) f64 {
    return @sqrt(RtVal.from(x).asFloat());
}
pub fn mathSin(x: anytype) f64 {
    return @sin(RtVal.from(x).asFloat());
}
pub fn mathCos(x: anytype) f64 {
    return @cos(RtVal.from(x).asFloat());
}
pub fn mathTan(x: anytype) f64 {
    return @tan(RtVal.from(x).asFloat());
}
pub fn mathAtan2(y: anytype, x: anytype) f64 {
    return std.math.atan2(RtVal.from(y).asFloat(), RtVal.from(x).asFloat());
}
pub fn mathLog(x: anytype) f64 {
    return @log(RtVal.from(x).asFloat());
}
pub fn mathExp(x: anytype) f64 {
    return @exp(RtVal.from(x).asFloat());
}
pub fn mathFloor(x: anytype) i64 {
    return (RtVal{ .float_v = @floor(RtVal.from(x).asFloat()) }).asInt();
}
pub fn mathCeil(x: anytype) i64 {
    return (RtVal{ .float_v = @ceil(RtVal.from(x).asFloat()) }).asInt();
}
pub fn mathRound(x: anytype) i64 {
    return (RtVal{ .float_v = @round(RtVal.from(x).asFloat()) }).asInt();
}
pub fn mathIsNan(x: anytype) bool {
    return std.math.isNan(RtVal.from(x).asFloat());
}
pub fn mathIsInf(x: anytype) bool {
    return std.math.isInf(RtVal.from(x).asFloat());
}
var aot_rng: std.atomic.Value(u64) = .init(0x9e3779b97f4a7c15);
pub fn mathRandom() f64 {
    var x = aot_rng.fetchAdd(0x9e3779b97f4a7c15, .acq_rel);
    x = (x ^ (x >> 30)) *% 0xbf58476d1ce4e5b9;
    x = (x ^ (x >> 27)) *% 0x94d049bb133111eb;
    x = x ^ (x >> 31);
    return @as(f64, @floatFromInt(x >> 11)) * (1.0 / 9007199254740992.0);
}
pub fn sysExit(code_in: anytype) void {
    const code = RtVal.from(code_in).asInt();
    const clamped: u8 = @intCast(@max(0, @min(code, 255)));
    if (!is_wasm) std.process.exit(clamped);
}
pub fn sysPlatform() []const u8 {
    return switch (builtin.os.tag) {
        .windows => "windows",
        .linux => "linux",
        .macos => "macos",
        .freestanding => "wasm",
        else => @tagName(builtin.os.tag),
    };
}
pub fn sysArch() []const u8 {
    return @tagName(builtin.cpu.arch);
}

var saved_argv: std.ArrayListUnmanaged([]u8) = .empty;
var saved_environ: ?std.process.Environ = null;
pub fn initArgs(args_raw: anytype, env_raw: anytype) void {
    if (is_wasm) return;
    saved_environ = env_raw;
    var it = std.process.Args.Iterator.initAllocator(args_raw, std.heap.smp_allocator) catch return;
    defer it.deinit();
    _ = it.next(); // skip executable name to match VM script_args
    while (it.next()) |arg| {
        const dup = std.heap.smp_allocator.dupe(u8, arg) catch continue;
        saved_argv.append(std.heap.smp_allocator, dup) catch std.heap.smp_allocator.free(dup);
    }
}
pub fn envGet(name_in: anytype) RtVal {
    if (is_wasm) return .none;
    const env = saved_environ orelse return .none;
    const val = env.getAlloc(std.heap.smp_allocator, rt.kiranaToStr(name_in)) catch return .none;
    rt.trackBytes(val);
    return RtVal.from(@as([]const u8, val));
}
pub fn sysArgv() *rt.RtList {
    const out = rt.RtList.create(&.{});
    for (saved_argv.items) |arg| out.append(@as([]const u8, arg));
    return out;
}

pub fn deinitNetHttp() void {
    if (is_wasm) return;
    for (saved_argv.items) |arg| std.heap.smp_allocator.free(arg);
    saved_argv.deinit(std.heap.smp_allocator);
    for (1..max_sessions + 1) |i| httpSessionClose(@as(i64, @intCast(i)));
    for (1..max_tcp + 1) |i| tcpClose(@as(i64, @intCast(i)));
    for (1..max_srv + 1) |i| listenerClose(@as(i64, @intCast(i)));
    for (1..max_udp + 1) |i| udpClose(@as(i64, @intCast(i)));
}
