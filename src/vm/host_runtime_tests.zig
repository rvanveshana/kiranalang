const std = @import("std");
const Vm = @import("vm.zig").Vm;
const Value = @import("kirana_vm_value").Value;
const host = @import("host_calls.zig");
const state = @import("state_helpers.zig");
const storage = @import("object_storage.zig");
const collections = @import("kirana_vm_collections");
const json = @import("json_runtime.zig");

test "JSON rejects duplicate keys cycles invalid UTF8 and integer overflow" {
    var vm = try Vm.init(std.testing.allocator);
    defer vm.deinit();
    try std.testing.expectError(error.JsonError, json.decode(&vm, "{\"x\":1,\"x\":2}"));
    try std.testing.expectError(error.InvalidUtf8, json.decode(&vm, "\"\xff\""));
    try std.testing.expectError(error.IntegerOutOfRange, json.decode(&vm, "140737488355328"));
    const slot = try storage.newArray(&vm);
    const value = try Value.fromHandle(.array, slot);
    try collections.append(vm.arrays[slot], value);
    try std.testing.expectError(error.JsonError, json.encode(&vm, value));
    try std.testing.expectError(error.JsonError, json.encode(&vm, Value.fromFloat(std.math.inf(f64))));
}

test "UTF8 byte conversion validates bytes and preserves Kannada" {
    var vm = try Vm.init(std.testing.allocator);
    defer vm.deinit();
    const text = try state.internString(&vm, "ಕನ್ನಡ");
    const bytes = try host.perform(&vm, .bytes_encode, &.{text});
    const restored = try host.perform(&vm, .bytes_decode, &.{bytes});
    try std.testing.expectEqualStrings("ಕನ್ನಡ", vm.stringSlice(restored).?);
    vm.arrays[bytes.handleIndex().?].items[0] = Value.fromInt(256);
    try std.testing.expectError(error.TypeGuardFailed, host.perform(&vm, .bytes_decode, &.{bytes}));
    vm.arrays[bytes.handleIndex().?].items[0] = Value.fromInt(255);
    try std.testing.expectError(error.InvalidUtf8, host.perform(&vm, .bytes_decode, &.{bytes}));
}

test "channel deadlines close drain and null messages have distinct outcomes" {
    var vm = try Vm.init(std.testing.allocator);
    defer vm.deinit();
    const channel = try host.perform(&vm, .channel_create, &.{Value.fromInt(1)});
    try std.testing.expectError(error.TimedOut, host.perform(&vm, .channel_recv_timeout, &.{ channel, Value.fromInt(1) }));
    _ = try host.perform(&vm, .channel_send, &.{ channel, Value.nil() });
    try std.testing.expectError(error.TimedOut, host.perform(&vm, .channel_send_timeout, &.{ channel, Value.fromInt(1), Value.fromInt(1) }));
    _ = try host.perform(&vm, .channel_close, &.{channel});
    try std.testing.expect((try host.perform(&vm, .channel_recv, &.{channel})).isNil());
    try std.testing.expectError(error.ChannelClosed, host.perform(&vm, .channel_recv, &.{channel}));
    try std.testing.expectError(error.ChannelClosed, host.perform(&vm, .channel_send, &.{ channel, Value.nil() }));
}

test "channel messages reject channel identities to avoid reference cycles" {
    var vm = try Vm.init(std.testing.allocator);
    defer vm.deinit();
    const channel = try host.perform(&vm, .channel_create, &.{Value.fromInt(1)});
    try std.testing.expectError(error.UnsupportedTransfer, host.perform(&vm, .channel_send, &.{ channel, channel }));
}

test "JSON decoder rolls back allocations on OOM" {
    var i: usize = 0;
    while (i < 80) : (i += 1) {
        var allocator = std.testing.FailingAllocator.init(std.testing.allocator, .{});
        var vm = try Vm.init(allocator.allocator());
        defer vm.deinit();
        allocator.fail_index = allocator.alloc_index + i;
        if (json.decode(&vm, "{\"name\":\"ಕನ್ನಡ\",\"list\":[1,2]}")) |_| break else |err| {
            try std.testing.expectEqual(error.OutOfMemory, err);
            try std.testing.expectEqual(@as(usize, 0), vm.dict_count);
            try std.testing.expectEqual(@as(usize, 0), vm.array_count);
            try std.testing.expectEqual(@as(usize, 0), vm.strings.items.len);
        }
    }
    try std.testing.expect(i < 80);
}

test "contiguous typed buffers support u8 f32 i64 math and cross-VM packet transfer" {
    var vm = try Vm.init(std.testing.allocator);
    defer vm.deinit();
    const s = try state.internString(&vm, "Kirana ಕಿರಣ");
    const raw = try host.perform(&vm, .buf_from_str, &.{s});
    const back = try host.perform(&vm, .buf_to_str, &.{raw});
    try std.testing.expectEqualStrings("Kirana ಕಿರಣ", vm.stringSlice(back).?);

    const dtype_f32 = try state.internString(&vm, "f32");
    const a = try host.perform(&vm, .buf_alloc, &.{ dtype_f32, Value.fromInt(3) });
    const b = try host.perform(&vm, .buf_alloc, &.{ dtype_f32, Value.fromInt(3) });
    _ = try host.perform(&vm, .buf_set, &.{ a, Value.fromInt(0), Value.fromFloat(1.5) });
    _ = try host.perform(&vm, .buf_set, &.{ a, Value.fromInt(1), Value.fromFloat(2.5) });
    _ = try host.perform(&vm, .buf_set, &.{ a, Value.fromInt(2), Value.fromFloat(3.0) });
    _ = try host.perform(&vm, .buf_fill, &.{ b, Value.fromFloat(2.0) });
    const dot_val = try host.perform(&vm, .buf_dot, &.{ a, b });
    try std.testing.expectApproxEqAbs(@as(f64, 14.0), dot_val.asFloat(), 1e-5);

    const Packet = @import("transfer.zig").Packet;
    const pkt = try Packet.create(&vm, &.{raw});
    defer pkt.destroy();
    var vm2 = try Vm.init(std.testing.allocator);
    defer vm2.deinit();
    const restored = try pkt.restore(&vm2);
    defer vm2.allocator.free(restored);
    const str2 = try host.perform(&vm2, .buf_to_str, &.{restored[0]});
    try std.testing.expectEqualStrings("Kirana ಕಿರಣ", vm2.stringSlice(str2).?);
}

test "http runtime parses https URLs request headers query params and JSON response headers" {
    const http = @import("http_runtime.zig");
    const https_u = try http.parseHttpUrl("https://api.example.com/v1/users?role=admin");
    try std.testing.expect(https_u.is_tls);
    try std.testing.expectEqual(@as(u16, 443), https_u.port);
    try std.testing.expectEqualStrings("api.example.com", https_u.host);

    const raw_req = "POST /items?q=hello%20world&page=2 HTTP/1.1\r\nHost: localhost\r\nX-Api-Key: secret123\r\nContent-Length: 4\r\n\r\nbody";
    const parsed = http.parseHttpRequest(raw_req);
    try std.testing.expectEqualStrings("POST", parsed.method);
    try std.testing.expectEqualStrings("body", parsed.body);
    try std.testing.expectEqual(@as(usize, 4), http.parseContentLength(parsed.headers_raw));

    var vm = try Vm.init(std.testing.allocator);
    defer vm.deinit();
    vm.http_path = parsed.path;
    vm.http_headers_raw = parsed.headers_raw;

    const hdrs = try host.perform(&vm, .http_req_headers, &.{});
    const key_hdr = try state.internString(&vm, "x-api-key");
    const hdr_val = collections.get(vm.dicts[hdrs.handleIndex().?], key_hdr).?;
    try std.testing.expectEqualStrings("secret123", vm.stringSlice(hdr_val).?);

    const qry = try host.perform(&vm, .http_req_query, &.{});
    const key_q = try state.internString(&vm, "q");
    const q_val = collections.get(vm.dicts[qry.handleIndex().?], key_q).?;
    try std.testing.expectEqualStrings("hello world", vm.stringSlice(q_val).?);

    const hname = try state.internString(&vm, "X-Custom");
    const hval = try state.internString(&vm, "ok");
    _ = try host.perform(&vm, .http_set_header, &.{ hname, hval });
    const jbody = try state.internString(&vm, "{\"ok\":true}");
    _ = try host.perform(&vm, .http_respond_json, &.{ Value.fromInt(201), jbody });
    try std.testing.expectEqual(@as(u16, 201), vm.http_status);
    try std.testing.expectEqualStrings("application/json; charset=utf-8", vm.http_response_content_type.?);
    try std.testing.expectEqual(@as(usize, 1), vm.http_response_headers.items.len);
}

test "ffi validates missing libraries and out-of-range handles cleanly" {
    var vm = try Vm.init(std.testing.allocator);
    defer vm.deinit();
    const missing = try state.internString(&vm, "/nonexistent/libkirana_missing_test.so");
    try std.testing.expectError(error.IoError, host.perform(&vm, .ffi_open, &.{missing}));
    try std.testing.expectError(error.InvalidIndex, host.perform(&vm, .ffi_close, &.{Value.fromInt(99)}));
}
