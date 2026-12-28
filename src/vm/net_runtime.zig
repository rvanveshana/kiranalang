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
    stream: std.Io.net.Stream = undefined,
};
const ListenerSlot = struct {
    in_use: bool = false,
    server: std.Io.net.Server = undefined,
    port: u16 = 0,
};
const UdpSlot = struct {
    in_use: bool = false,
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

fn allocTcpSlot(stream: std.Io.net.Stream, io: std.Io) Error!Value {
    acquire();
    defer release();
    for (&tcp_slots, 0..) |*slot, i| {
        if (!slot.in_use) {
            slot.* = .{ .in_use = true, .stream = stream };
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
    return allocTcpSlot(stream, io);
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
            slot.* = .{ .in_use = true, .server = server, .port = bound_port };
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
    return allocTcpSlot(stream, io);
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
    const stream = tcp_slots[idx].stream;
    release();

    const buf = vm.allocator.alloc(u8, @min(limit, 65536)) catch return error.OutOfMemory;
    defer vm.allocator.free(buf);
    var reader = stream.reader(io, buf);
    const chunk = reader.interface.peekGreedy(1) catch return state.internString(vm, "");
    const take = @min(chunk.len, limit);
    if (!std.unicode.utf8ValidateSlice(chunk[0..take])) return error.InvalidUtf8;
    return state.internString(vm, chunk[0..take]);
}

pub fn tcpReadLine(vm: anytype, handle_val: Value) Error!Value {
    if (!handle_val.isInt()) return error.TypeGuardFailed;
    const raw = handle_val.asInt();
    if (raw <= 0 or raw > @as(i64, @intCast(max_tcp_sockets))) return error.IoError;
    const io = try io_runtime.runtime(vm);

    acquire();
    const idx: usize = @intCast(raw - 1);
    if (!tcp_slots[idx].in_use) {
        release();
        return error.IoError;
    }
    const stream = tcp_slots[idx].stream;
    release();

    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(vm.allocator);
    var one: [1]u8 = undefined;
    while (out.items.len < max_chunk_bytes) {
        var reader = stream.reader(io, &one);
        const bytes = reader.interface.peekGreedy(1) catch break;
        if (bytes.len == 0) break;
        const b = bytes[0];
        out.append(vm.allocator, b) catch return error.OutOfMemory;
        if (b == '\n') break;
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
            slot.* = .{ .in_use = true, .socket = sock, .port = bound_port };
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
        .ip6 => "::1",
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
