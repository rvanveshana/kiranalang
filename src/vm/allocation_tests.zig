const std = @import("std");
const Vm = @import("vm.zig").Vm;
const storage = @import("object_storage.zig");
const state = @import("state_helpers.zig");
const Value = @import("kirana_vm_value").Value;

fn constructObjects(allocator: std.mem.Allocator) !void {
    var vm = try Vm.init(allocator);
    defer vm.deinit();
    _ = try storage.newArray(&vm);
    _ = try storage.newDict(&vm);
    _ = try storage.newClosure(&vm, 0, 2);
    _ = try storage.newCell(&vm, Value.nil());
    _ = try storage.newInstance(&vm, 0);
    _ = try storage.newException(&vm, "RuntimeError");
    _ = try storage.newBuffer(&vm, .f32, 4);
    _ = try state.internString(&vm, "owned payload");
}

test "object construction rolls back every allocation failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, constructObjects, .{});
}

test "gc sweeps and reuses handle slots without unbounded table growth" {
    var vm = try Vm.init(std.testing.allocator);
    defer vm.deinit();
    // Anchor one live slot of each kind at index 0 to test interior slot recycling too.
    const live_arr = try Value.fromHandle(.array, try storage.newArray(&vm));
    const live_dict = try Value.fromHandle(.dictionary, try storage.newDict(&vm));
    const live_inst = try Value.fromHandle(.instance, try storage.newInstance(&vm, 0));
    const live_str = try state.internString(&vm, "anchor");
    try state.push(&vm, live_arr);
    try state.push(&vm, live_dict);
    try state.push(&vm, live_inst);
    try state.push(&vm, live_str);

    var round: usize = 0;
    while (round < 20) : (round += 1) {
        var i: usize = 0;
        while (i < 50) : (i += 1) {
            _ = try storage.newArray(&vm);
            _ = try storage.newDict(&vm);
            _ = try storage.newInstance(&vm, 0);
            var buf: [32]u8 = undefined;
            const label = std.fmt.bufPrint(&buf, "ephemeral-{d}-{d}", .{ round, i }) catch unreachable;
            _ = try state.internString(&vm, label);
        }
        try storage.refreshRoots(&vm);
        try vm.collectGarbage();
    }
    try std.testing.expect(vm.array_count <= 52);
    try std.testing.expect(vm.dict_count <= 52);
    try std.testing.expect(vm.instance_count <= 52);
    try std.testing.expect(vm.strings.items.len <= 52);
    try std.testing.expectEqualStrings("anchor", vm.stringSlice(live_str).?);
}
