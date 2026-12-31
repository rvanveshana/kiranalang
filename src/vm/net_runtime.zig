//! Thin, high-performance native TCP and UDP sockets runtime for `kirana.net`.
//! Enables external packages (HTTP/2, WebSockets, database drivers, custom protocols)
//! without bloating the core compiler or language.

const std = @import("std");
const Value = @import("kirana_vm_value").Value;
const Error = @import("errors.zig").RuntimeError;
const collections = @import("kirana_vm_collections");
const state = @import("state_helpers.zig");
const storage = @import("object_storage.zig");
const io_runtime = @import("host_io.zig");

const max_tcp_sockets: usize = 128;
const max_listeners: usize = 32;
const max_udp_sockets: usize = 64;
const max_chunk_bytes: usize = 4 * 1024 * 1024;

const TcpSlot = struct {
    in_use: bool = false,
    owner: usize = 0,
    stream: std.Io.net.Stream = undefined,
    read_buf: [4096]u8 = undefined,
    read_pos: usize = 0,
    read_len: usize = 0,
};
const ListenerSlot = struct {
    in_use: bool = false,
    owner: usize = 0,
    server: std.Io.net.Server = undefined,
    port: u16 = 0,
};
const UdpSlot = struct {
    in_use: bool = false,
    owner: usize = 0,
    socket: std.Io.net.Socket = undefined,
    port: u16 = 0,
};

var tcp_slots: [max_tcp_sockets]TcpSlot = @splat(.{});
var listener_slots: [max_listeners]ListenerSlot = @splat(.{});
var udp_slots: [max_udp_sockets]UdpSlot = @splat(.{});
var net_lock: std.atomic.Value(bool) = .init(false);

fn acquire() void {
    while (net_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
}
fn release() void {
    net_lock.store(false, .release);
}

fn requirePort(v: Value, allow_zero: bool) Error!u16 {
    if (!v.isInt()) return error.TypeGuardFailed;
    const n = v.asInt();
    if (n < (if (allow_zero) @as(i64, 0) else 1) or n > 65535) return error.TypeGuardFailed;
    return @intCast(n);
}

fn resolveAddress(host: []const u8, port: u16) Error!std.Io.net.IpAddress {
    if (std.mem.eql(u8, host, "localhost")) {
        return std.Io.net.IpAddress.parseIp4("127.0.0.1", port) catch return error.IoError;
    }
    return std.Io.net.IpAddress.parseIp4(host, port) catch
        (std.Io.net.IpAddress.parseIp6(host, port) catch return error.IoError);
}

fn allocTcpSlot(owner: usize, stream: std.Io.net.Stream, io: std.Io) Error!Value {
    acquire();
    defer release();
    for (&tcp_slots, 0..) |*slot, i| {
        if (!slot.in_use) {
            slot.* = .{ .in_use = true, .owner = owner, .stream = stream };
            return Value.fromInt(@intCast(i + 1));
        }
    }
    var s = stream;
    s.close(io);
    return error.IoError;
}

pub fn tcpConnect(vm: anytype, host_val: Value, port_val: Value) Error!Value {
    const host = vm.stringSlice(host_val) orelse return error.TypeGuardFailed;
    const port = try requirePort(port_val, false);
    const io = try io_runtime.runtime(vm);

    const stream = if (resolveAddress(host, port)) |addr|
        addr.connect(io, .{ .mode = .stream }) catch return error.IoError
    else |_| blk: {
        const hn = std.Io.net.HostName.init(host) catch return error.IoError;
        break :blk hn.connect(io, port, .{ .mode = .stream }) catch return error.IoError;
    };
    return allocTcpSlot(vm.resourceOwnerId(), stream, io);
}

pub fn tcpListen(vm: anytype, host_val: Value, port_val: Value) Error!Value {
    const host = vm.stringSlice(host_val) orelse return error.TypeGuardFailed;
    const port = try requirePort(port_val, true);
    const io = try io_runtime.runtime(vm);
    const addr = try resolveAddress(host, port);
    const server = addr.listen(io, .{ .reuse_address = true }) catch return error.IoError;
    const bound_port = server.socket.address.getPort();

    acquire();
    defer release();
    for (&listener_slots, 0..) |*slot, i| {
        if (!slot.in_use) {
            slot.* = .{ .in_use = true, .owner = vm.resourceOwnerId(), .server = server, .port = bound_port };
            return Value.fromInt(@intCast(i + 1));
        }
    }
    var srv = server;
    srv.deinit(io);
    return error.IoError;
}

pub fn listenerPort(handle_val: Value) Error!Value {
    if (!handle_val.isInt()) return error.TypeGuardFailed;
    const raw = handle_val.asInt();
    if (raw <= 0 or raw > @as(i64, @intCast(max_listeners))) return error.IoError;
    acquire();
    defer release();
    const slot = &listener_slots[@intCast(raw - 1)];
    if (!slot.in_use) return error.IoError;
    return Value.fromInt(@intCast(slot.port));
}

pub fn tcpAccept(vm: anytype, handle_val: Value) Error!Value {
    if (!handle_val.isInt()) return error.TypeGuardFailed;
    const raw = handle_val.asInt();
    if (raw <= 0 or raw > @as(i64, @intCast(max_listeners))) return error.IoError;
    const io = try io_runtime.runtime(vm);
    acquire();
    const idx: usize = @intCast(raw - 1);
    if (!listener_slots[idx].in_use) {
        release();
        return error.IoError;
    }
    var server = listener_slots[idx].server;
    release();
    const stream = server.accept(io) catch return error.IoError;
    return allocTcpSlot(vm.resourceOwnerId(), stream, io);
}

pub fn listenerClose(vm: anytype, handle_val: Value) Error!Value {
    if (!handle_val.isInt()) return error.TypeGuardFailed;
    const raw = handle_val.asInt();
    if (raw <= 0 or raw > @as(i64, @intCast(max_listeners))) return Value.nil();
    const io = try io_runtime.runtime(vm);
    acquire();
    const idx: usize = @intCast(raw - 1);
    if (!listener_slots[idx].in_use) {
        release();
        return Value.nil();
    }
    var server = listener_slots[idx].server;
    listener_slots[idx].in_use = false;
    release();
    server.deinit(io);
    return Value.nil();
}

pub fn tcpRead(vm: anytype, handle_val: Value, max_val: Value) Error!Value {
    if (!handle_val.isInt() or !max_val.isInt()) return error.TypeGuardFailed;
    const raw = handle_val.asInt();
    if (raw <= 0 or raw > @as(i64, @intCast(max_tcp_sockets))) return error.IoError;
    const req_max = max_val.asInt();
    if (req_max <= 0) return error.TypeGuardFailed;
    const limit: usize = @min(@as(usize, @intCast(req_max)), max_chunk_bytes);
    const io = try io_runtime.runtime(vm);

    acquire();
    const idx: usize = @intCast(raw - 1);
    if (!tcp_slots[idx].in_use) {
        release();
        return error.IoError;
    }
    if (tcp_slots[idx].read_pos < tcp_slots[idx].read_len) {
        const avail = tcp_slots[idx].read_len - tcp_slots[idx].read_pos;
        const take = @min(avail, limit);
        const dup = vm.allocator.dupe(u8, tcp_slots[idx].read_buf[tcp_slots[idx].read_pos .. tcp_slots[idx].read_pos + take]) catch {
            release();
            return error.OutOfMemory;
        };
        tcp_slots[idx].read_pos += take;
        if (tcp_slots[idx].read_pos >= tcp_slots[idx].read_len) {
            tcp_slots[idx].read_pos = 0;
            tcp_slots[idx].read_len = 0;
        }
        release();
        defer vm.allocator.free(dup);
        if (!std.unicode.utf8ValidateSlice(dup)) return error.InvalidUtf8;
        return state.internString(vm, dup);
    }
    const stream = tcp_slots[idx].stream;
    release();

    const buf_size = @min(@max(limit, 1), 4096);
    const buf = vm.allocator.alloc(u8, buf_size) catch return error.OutOfMemory;
    defer vm.allocator.free(buf);
    var reader = stream.reader(io, buf);
    const chunk = reader.interface.peekGreedy(1) catch |err| switch (err) {
        error.EndOfStream => return state.internString(vm, ""),
        else => return error.IoError,
    };
    const take = @min(chunk.len, limit);
    const extra = chunk.len - take;
    if (extra > 0) {
        acquire();
        if (tcp_slots[idx].in_use and extra <= tcp_slots[idx].read_buf.len) {
            @memcpy(tcp_slots[idx].read_buf[0..extra], chunk[take..chunk.len]);
            tcp_slots[idx].read_pos = 0;
            tcp_slots[idx].read_len = extra;
        }
        release();
    }
    if (!std.unicode.utf8ValidateSlice(chunk[0..take])) return error.InvalidUtf8;
    return state.internString(vm, chunk[0..take]);
}

pub fn tcpReadLine(vm: anytype, handle_val: Value) Error!Value {
    if (!handle_val.isInt()) return error.TypeGuardFailed;
    const raw = handle_val.asInt();
    if (raw <= 0 or raw > @as(i64, @intCast(max_tcp_sockets))) return error.IoError;
    const io = try io_runtime.runtime(vm);

    const idx: usize = @intCast(raw - 1);
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(vm.allocator);

    while (out.items.len < max_chunk_bytes) {
        acquire();
        if (!tcp_slots[idx].in_use) {
            release();
            return error.IoError;
        }
        if (tcp_slots[idx].read_pos < tcp_slots[idx].read_len) {
            const slice = tcp_slots[idx].read_buf[tcp_slots[idx].read_pos..tcp_slots[idx].read_len];
            if (std.mem.indexOfScalar(u8, slice, '\n')) |nl| {
                const take = nl + 1;
                out.appendSlice(vm.allocator, slice[0..take]) catch {
                    release();
                    return error.OutOfMemory;
                };
                tcp_slots[idx].read_pos += take;
                if (tcp_slots[idx].read_pos >= tcp_slots[idx].read_len) {
                    tcp_slots[idx].read_pos = 0;
                    tcp_slots[idx].read_len = 0;
                }
                release();
                break;
            }
            out.appendSlice(vm.allocator, slice) catch {
                release();
                return error.OutOfMemory;
            };
            tcp_slots[idx].read_pos = 0;
            tcp_slots[idx].read_len = 0;
            release();
            continue;
        }
        const stream = tcp_slots[idx].stream;
        release();

        var tmp: [4096]u8 = undefined;
        var reader = stream.reader(io, &tmp);
        const bytes = reader.interface.peekGreedy(1) catch break;
        if (bytes.len == 0) break;
        if (std.mem.indexOfScalar(u8, bytes, '\n')) |nl| {
            const take = nl + 1;
            out.appendSlice(vm.allocator, bytes[0..take]) catch return error.OutOfMemory;
            if (take < bytes.len) {
                const rem = bytes[take..];
                acquire();
                if (tcp_slots[idx].in_use and rem.len <= tcp_slots[idx].read_buf.len) {
                    @memcpy(tcp_slots[idx].read_buf[0..rem.len], rem);
                    tcp_slots[idx].read_pos = 0;
                    tcp_slots[idx].read_len = rem.len;
                }
                release();
            }
            break;
        }
        out.appendSlice(vm.allocator, bytes) catch return error.OutOfMemory;
    }
    if (!std.unicode.utf8ValidateSlice(out.items)) return error.InvalidUtf8;
    return state.internString(vm, out.items);
}

pub fn tcpWrite(vm: anytype, handle_val: Value, data_val: Value) Error!Value {
    if (!handle_val.isInt()) return error.TypeGuardFailed;
    const raw = handle_val.asInt();
    if (raw <= 0 or raw > @as(i64, @intCast(max_tcp_sockets))) return error.IoError;
    const data = vm.stringSlice(data_val) orelse return error.TypeGuardFailed;
    const io = try io_runtime.runtime(vm);

    acquire();
    const idx: usize = @intCast(raw - 1);
    if (!tcp_slots[idx].in_use) {
        release();
        return error.IoError;
    }
    const stream = tcp_slots[idx].stream;
    release();

    var wbuf: [4096]u8 = undefined;
    var writer = stream.writer(io, &wbuf);
    writer.interface.writeAll(data) catch return error.IoError;
    writer.interface.flush() catch return error.IoError;
    return Value.tryFromInt(@intCast(data.len)) catch return error.IntegerOutOfRange;
}

pub fn tcpClose(vm: anytype, handle_val: Value) Error!Value {
    if (!handle_val.isInt()) return error.TypeGuardFailed;
    const raw = handle_val.asInt();
    if (raw <= 0 or raw > @as(i64, @intCast(max_tcp_sockets))) return Value.nil();
    const io = try io_runtime.runtime(vm);
    acquire();
    const idx: usize = @intCast(raw - 1);
    if (!tcp_slots[idx].in_use) {
        release();
        return Value.nil();
    }
    const stream = tcp_slots[idx].stream;
    tcp_slots[idx].in_use = false;
    release();
    stream.close(io);
    return Value.nil();
}

pub fn udpBind(vm: anytype, host_val: Value, port_val: Value) Error!Value {
    const host = vm.stringSlice(host_val) orelse return error.TypeGuardFailed;
    const port = try requirePort(port_val, true);
    const io = try io_runtime.runtime(vm);
    const addr = try resolveAddress(host, port);
    const sock = addr.bind(io, .{ .mode = .dgram }) catch return error.IoError;
    const bound_port = sock.address.getPort();

    acquire();
    defer release();
    for (&udp_slots, 0..) |*slot, i| {
        if (!slot.in_use) {
            slot.* = .{ .in_use = true, .owner = vm.resourceOwnerId(), .socket = sock, .port = bound_port };
            return Value.fromInt(@intCast(i + 1));
        }
    }
    sock.close(io);
    return error.IoError;
}

pub fn udpPort(handle_val: Value) Error!Value {
    if (!handle_val.isInt()) return error.TypeGuardFailed;
    const raw = handle_val.asInt();
    if (raw <= 0 or raw > @as(i64, @intCast(max_udp_sockets))) return error.IoError;
    acquire();
    defer release();
    const slot = &udp_slots[@intCast(raw - 1)];
    if (!slot.in_use) return error.IoError;
    return Value.fromInt(@intCast(slot.port));
}

pub fn udpSendTo(vm: anytype, handle_val: Value, host_val: Value, port_val: Value, data_val: Value) Error!Value {
    if (!handle_val.isInt()) return error.TypeGuardFailed;
    const raw = handle_val.asInt();
    if (raw <= 0 or raw > @as(i64, @intCast(max_udp_sockets))) return error.IoError;
    const host = vm.stringSlice(host_val) orelse return error.TypeGuardFailed;
    const port = try requirePort(port_val, false);
    const data = vm.stringSlice(data_val) orelse return error.TypeGuardFailed;
    const io = try io_runtime.runtime(vm);
    const dest = try resolveAddress(host, port);

    acquire();
    const idx: usize = @intCast(raw - 1);
    if (!udp_slots[idx].in_use) {
        release();
        return error.IoError;
    }
    const sock = udp_slots[idx].socket;
    release();

    sock.send(io, &dest, data) catch return error.IoError;
    return Value.tryFromInt(@intCast(data.len)) catch return error.IntegerOutOfRange;
}

pub fn udpRecvFrom(vm: anytype, handle_val: Value, max_val: Value) Error!Value {
    if (!handle_val.isInt() or !max_val.isInt()) return error.TypeGuardFailed;
    const raw = handle_val.asInt();
    if (raw <= 0 or raw > @as(i64, @intCast(max_udp_sockets))) return error.IoError;
    const req_max = max_val.asInt();
    if (req_max <= 0) return error.TypeGuardFailed;
    const limit: usize = @min(@as(usize, @intCast(req_max)), 65536);
    const io = try io_runtime.runtime(vm);

    acquire();
    const idx: usize = @intCast(raw - 1);
    if (!udp_slots[idx].in_use) {
        release();
        return error.IoError;
    }
    const sock = udp_slots[idx].socket;
    release();

    const buf = vm.allocator.alloc(u8, limit) catch return error.OutOfMemory;
    defer vm.allocator.free(buf);
    const msg = sock.receive(io, buf) catch return error.IoError;
    if (!std.unicode.utf8ValidateSlice(msg.data)) return error.InvalidUtf8;

    var host_buf: [64]u8 = undefined;
    const host_str = switch (msg.from) {
        .ip4 => |ip4| std.fmt.bufPrint(&host_buf, "{d}.{d}.{d}.{d}", .{ ip4.bytes[0], ip4.bytes[1], ip4.bytes[2], ip4.bytes[3] }) catch "0.0.0.0",
        .ip6 => |ip6| std.fmt.bufPrint(&host_buf, "{x}:{x}:{x}:{x}:{x}:{x}:{x}:{x}", .{
            std.mem.readInt(u16, ip6.bytes[0..2], .big),
            std.mem.readInt(u16, ip6.bytes[2..4], .big),
            std.mem.readInt(u16, ip6.bytes[4..6], .big),
            std.mem.readInt(u16, ip6.bytes[6..8], .big),
            std.mem.readInt(u16, ip6.bytes[8..10], .big),
            std.mem.readInt(u16, ip6.bytes[10..12], .big),
            std.mem.readInt(u16, ip6.bytes[12..14], .big),
            std.mem.readInt(u16, ip6.bytes[14..16], .big),
        }) catch "::1",
    };

    const transaction = @import("allocation_transaction.zig").Snapshot.begin(vm);
    errdefer transaction.rollback(vm);
    const dslot = try storage.newDict(vm);
    try collections.put(vm.dicts[dslot], try state.internString(vm, "data"), try state.internString(vm, msg.data));
    try collections.put(vm.dicts[dslot], try state.internString(vm, "host"), try state.internString(vm, host_str));
    try collections.put(vm.dicts[dslot], try state.internString(vm, "port"), Value.fromInt(@intCast(msg.from.getPort())));
    return Value.fromHandle(.dictionary, dslot) catch return error.InvalidInstruction;
}

pub fn udpClose(vm: anytype, handle_val: Value) Error!Value {
    if (!handle_val.isInt()) return error.TypeGuardFailed;
    const raw = handle_val.asInt();
    if (raw <= 0 or raw > @as(i64, @intCast(max_udp_sockets))) return Value.nil();
    const io = try io_runtime.runtime(vm);
    acquire();
    const idx: usize = @intCast(raw - 1);
    if (!udp_slots[idx].in_use) {
        release();
        return Value.nil();
    }
    const sock = udp_slots[idx].socket;
    udp_slots[idx].in_use = false;
    release();
    sock.close(io);
    return Value.nil();
}

pub fn closeOwned(vm: anytype) void {
    const owner = @intFromPtr(vm);
    const io = vm.host_io orelse (if (vm.host_backend) |b| b.io() else return);
    var dead_tcp: [max_tcp_sockets]std.Io.net.Stream = undefined;
    var dead_tcp_n: usize = 0;
    var dead_srv: [max_listeners]std.Io.net.Server = undefined;
    var dead_srv_n: usize = 0;
    var dead_udp: [max_udp_sockets]std.Io.net.Socket = undefined;
    var dead_udp_n: usize = 0;
    acquire();
    for (&tcp_slots) |*slot| {
        if (slot.in_use and slot.owner == owner) {
            dead_tcp[dead_tcp_n] = slot.stream;
            dead_tcp_n += 1;
            slot.* = .{};
        }
    }
    for (&listener_slots) |*slot| {
        if (slot.in_use and slot.owner == owner) {
            dead_srv[dead_srv_n] = slot.server;
            dead_srv_n += 1;
            slot.* = .{};
        }
    }
    for (&udp_slots) |*slot| {
        if (slot.in_use and slot.owner == owner) {
            dead_udp[dead_udp_n] = slot.socket;
            dead_udp_n += 1;
            slot.* = .{};
        }
    }
    release();
    for (dead_tcp[0..dead_tcp_n]) |s| s.close(io);
    for (dead_srv[0..dead_srv_n]) |*s| s.deinit(io);
    for (dead_udp[0..dead_udp_n]) |s| s.close(io);
}
