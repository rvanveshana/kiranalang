//! Freestanding (WASM) host builtin dispatcher for pure in-memory stdlib modules:
//! kirana.json, kirana.buffers, kirana.inspect, kirana.testing, and single-threaded shared memory.

const std = @import("std");
const config = @import("kirana_config");
const Value = @import("kirana_vm_value").Value;
const Error = @import("errors.zig").RuntimeError;
const state = @import("state_helpers.zig");
const storage = @import("object_storage.zig");
const collections = @import("kirana_vm_collections");

fn text(vm: anytype, value: Value) Error![]const u8 {
    return vm.stringSlice(value) orelse error.TypeGuardFailed;
}

pub fn invoke(vm: anytype, operand: i64) Error!void {
    if (operand < 0) return error.InvalidInstruction;
    const index: usize = @intCast(@divTrunc(operand, 256));
    const count: usize = @intCast(@mod(operand, 256));
    if (index >= config.host_builtins.len or count != config.host_builtins[index].arguments or vm.stack_top < count) return error.InvalidInstruction;
    const id: config.HostBuiltin = @fromBackingInt(@intCast(index));
    const args = vm.stack[vm.stack_top - count .. vm.stack_top];
    const result: Value = switch (id) {
        .clock_mono => Value.tryFromInt(if (vm.mono_ms_hook) |h| h() else 0) catch return error.IntegerOutOfRange,
        .clock_wall => Value.tryFromInt(if (vm.wall_ms_hook) |h| h() else 0) catch return error.IntegerOutOfRange,
        .json_encode => try @import("json_runtime.zig").encode(vm, args[0]),
        .json_decode => try @import("json_runtime.zig").decode(vm, try text(vm, args[0])),
        .path_join => blk: {
            const a = try text(vm, args[0]);
            const b = try text(vm, args[1]);
            if (a.len == 0) break :blk try state.internString(vm, b);
            if (b.len == 0) break :blk try state.internString(vm, a);
            const sep = if (a[a.len - 1] == '/' or a[a.len - 1] == '\\') "" else "/";
            const joined = std.fmt.allocPrint(vm.allocator, "{s}{s}{s}", .{ a, sep, b }) catch return error.OutOfMemory;
            defer vm.allocator.free(joined);
            break :blk try state.internString(vm, joined);
        },
        .path_basename => try state.internString(vm, std.fs.path.basename(try text(vm, args[0]))),
        .path_dirname => try state.internString(vm, std.fs.path.dirname(try text(vm, args[0])) orelse "."),
        .bytes_encode => blk: {
            const bytes = try text(vm, args[0]);
            if (!std.unicode.utf8ValidateSlice(bytes)) return error.InvalidUtf8;
            const slot = try storage.newArray(vm);
            for (bytes) |byte| try collections.append(vm.arrays[slot], Value.fromInt(byte));
            break :blk Value.fromHandle(.array, slot) catch return error.InvalidInstruction;
        },
        .bytes_decode => blk: {
            if (args[0].handleKind() != .array and args[0].handleKind() != .tuple) return error.TypeGuardFailed;
            if (storage.objectPointer(vm, args[0]) == null) return error.InvalidInstruction;
            const array = vm.arrays[args[0].handleIndex().?];
            if (array.len > 8 * 1024 * 1024) return error.StringTooLong;
            const bytes = vm.allocator.alloc(u8, array.len) catch return error.OutOfMemory;
            defer vm.allocator.free(bytes);
            for (array.items[0..array.len], 0..) |value, i| {
                if (!value.isInt() or value.asInt() < 0 or value.asInt() > 255) return error.TypeGuardFailed;
                bytes[i] = @intCast(value.asInt());
            }
            if (!std.unicode.utf8ValidateSlice(bytes)) return error.InvalidUtf8;
            break :blk try state.internString(vm, bytes);
        },
        .assert_equal => blk: {
            if (!@import("operators.zig").valuesEqual(vm, args[0], args[1], 0)) return error.AssertionFailed;
            break :blk Value.nil();
        },
        .buf_alloc => blk: {
            if (!args[1].isInt()) return error.TypeGuardFailed;
            break :blk try @import("buffer_runtime.zig").alloc(vm, try text(vm, args[0]), args[1].asInt());
        },
        .buf_from_str => try @import("buffer_runtime.zig").fromString(vm, try text(vm, args[0])),
        .buf_to_str => try @import("buffer_runtime.zig").toString(vm, args[0]),
        .buf_len => try @import("buffer_runtime.zig").length(vm, args[0]),
        .buf_dtype => try @import("buffer_runtime.zig").dtypeName(vm, args[0]),
        .buf_get => try @import("buffer_runtime.zig").get(vm, args[0], args[1]),
        .buf_set => try @import("buffer_runtime.zig").set(vm, args[0], args[1], args[2]),
        .buf_fill => try @import("buffer_runtime.zig").fill(vm, args[0], args[1]),
        .buf_slice => try @import("buffer_runtime.zig").slice(vm, args[0], args[1], args[2]),
        .buf_concat => try @import("buffer_runtime.zig").concat(vm, args[0], args[1]),
        .buf_sum => try @import("buffer_runtime.zig").sum(vm, args[0]),
        .buf_dot => try @import("buffer_runtime.zig").dot(vm, args[0], args[1]),
        .buf_set_i64_str => try @import("buffer_runtime.zig").setI64Str(vm, args[0], args[1], try text(vm, args[2])),
        .buf_get_i64_str => try @import("buffer_runtime.zig").getI64Str(vm, args[0], args[1]),
        .buf_free => try @import("buffer_runtime.zig").free(vm, args[0]),
        .fn_meta => try fnMetaDict(vm, args[0]),
        .cpu_count => Value.fromInt(1),
        .task_is_cancelled => Value.fromBool(false),
        .shared_int_create => try @import("shared_memory.zig").newInt(vm, args[0]),
        .shared_int_get => try @import("shared_memory.zig").intGet(vm, args[0]),
        .shared_int_set => try @import("shared_memory.zig").intSet(vm, args[0], args[1]),
        .shared_int_add => try @import("shared_memory.zig").intAdd(vm, args[0], args[1]),
        .shared_int_cas => try @import("shared_memory.zig").intCas(vm, args[0], args[1], args[2]),
        .shared_dict_create => try @import("shared_memory.zig").newDict(vm),
        .shared_dict_put => try @import("shared_memory.zig").dictPut(vm, args[0], try text(vm, args[1]), args[2]),
        .shared_dict_get => try @import("shared_memory.zig").dictGet(vm, args[0], try text(vm, args[1])),
        .shared_dict_has => try @import("shared_memory.zig").dictHas(vm, args[0], try text(vm, args[1])),
        .shared_dict_del => try @import("shared_memory.zig").dictDel(vm, args[0], try text(vm, args[1])),
        .shared_dict_len => try @import("shared_memory.zig").dictLen(vm, args[0]),
        .conv_int => try @import("conversions.zig").toInt(vm, args[0]),
        .conv_float => try @import("conversions.zig").toFloat(vm, args[0]),
        .conv_str => try @import("conversions.zig").toStr(vm, args[0]),
        .conv_bool => @import("conversions.zig").toBool(vm, args[0]),
        .conv_list => try @import("conversions.zig").toList(vm, args[0]),
        .conv_tuple => try @import("conversions.zig").toTuple(vm, args[0]),
        .conv_set => try @import("conversions.zig").toSet(vm, args[0]),
        .range_list => try @import("conversions.zig").rangeList(vm, args[0], args[1], args[2]),
        .has_method => hasMethod(vm, args[0], try text(vm, args[1])),
        else => (try @import("math_ops_runtime.zig").eval(vm, id, args)) orelse return error.IoError,
    };
    vm.stack_top -= count;
    try state.push(vm, result);
}

fn hasMethod(vm: anytype, target: Value, name: []const u8) Value {
    if (target.handleKind() != .instance) return Value.fromBool(false);
    const slot = target.handleIndex() orelse return Value.fromBool(false);
    if (slot >= vm.instance_count) return Value.fromBool(false);
    const chunk = vm.active_chunk orelse return Value.fromBool(false);
    const class_index = vm.instances[slot].class_index;
    return Value.fromBool(@import("kirana_bytecode").lookupMethod(chunk.classes.items, chunk.methods.items, class_index, name) != null);
}

fn fnMetaDict(vm: anytype, target: Value) Error!Value {
    const chunk = vm.active_chunk orelse return error.InvalidInstruction;
    const fn_index: usize = switch (target.handleKind() orelse return error.TypeGuardFailed) {
        .function => target.handleIndex() orelse return error.InvalidFunction,
        .closure => blk: {
            const cslot = target.handleIndex() orelse return error.InvalidFunction;
            if (cslot >= vm.closure_count or !vm.collector.isManaged(@ptrCast(vm.closures[cslot]))) return error.InvalidFunction;
            break :blk vm.closures[cslot].function_index;
        },
        else => return error.TypeGuardFailed,
    };
    if (fn_index >= chunk.functions.items.len) return error.InvalidFunction;
    const info = chunk.functions.items[fn_index];
    const params_slot = try storage.newArray(vm);
    const types_slot = try storage.newDict(vm);
    var i: usize = 0;
    while (i < info.arity and i < 64) : (i += 1) {
        const pname = stripPrefix(info.param_names[i]);
        const name_val = try state.internString(vm, pname);
        try collections.append(vm.arrays[params_slot], name_val);
        try collections.put(vm.dicts[types_slot], name_val, try state.internString(vm, info.param_types[i]));
    }
    const dict_slot = try storage.newDict(vm);
    try collections.put(vm.dicts[dict_slot], try state.internString(vm, "name"), try state.internString(vm, stripPrefix(info.name)));
    try collections.put(vm.dicts[dict_slot], try state.internString(vm, "arity"), Value.fromInt(@intCast(info.arity)));
    try collections.put(vm.dicts[dict_slot], try state.internString(vm, "fixed_count"), Value.fromInt(@intCast(info.fixed_count)));
    try collections.put(vm.dicts[dict_slot], try state.internString(vm, "params"), Value.fromHandle(.array, params_slot) catch return error.InvalidInstruction);
    try collections.put(vm.dicts[dict_slot], try state.internString(vm, "param_types"), Value.fromHandle(.dictionary, types_slot) catch return error.InvalidInstruction);
    try collections.put(vm.dicts[dict_slot], try state.internString(vm, "return_type"), try state.internString(vm, info.return_type));
    try collections.put(vm.dicts[dict_slot], try state.internString(vm, "has_varargs"), Value.fromBool(info.varargs_index != null));
    try collections.put(vm.dicts[dict_slot], try state.internString(vm, "has_kwargs"), Value.fromBool(info.kwargs_index != null));
    return Value.fromHandle(.dictionary, dict_slot) catch return error.InvalidInstruction;
}

fn stripPrefix(name: []const u8) []const u8 {
    if (std.mem.startsWith(u8, name, "@m")) {
        if (std.mem.indexOfScalar(u8, name, ':')) |colon| return name[colon + 1 ..];
    }
    return name;
}
