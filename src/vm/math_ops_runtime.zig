//! Pure numeric, bitwise, and floating-point math intrinsics shared by native VM and WASM.

const std = @import("std");
const builtin = @import("builtin");
const Value = @import("kirana_vm_value").Value;
const Error = @import("errors.zig").RuntimeError;
const config = @import("kirana_config");
const state = @import("state_helpers.zig");
const storage = @import("object_storage.zig");
const collections = @import("kirana_vm_collections");

var rng_state: if (builtin.os.tag == .freestanding) u64 else std.atomic.Value(u64) = if (builtin.os.tag == .freestanding) 0x9e3779b97f4a7c15 else .init(0x9e3779b97f4a7c15);

fn asFloat(v: Value) Error!f64 {
    if (v.isFloat()) return v.asFloat();
    if (v.isInt()) return @floatFromInt(v.asInt());
    return error.TypeGuardFailed;
}

fn floatToValueInt(f: f64) Error!Value {
    if (!std.math.isFinite(f)) return error.IntegerOutOfRange;
    const min_f: f64 = @floatFromInt(Value.min_int);
    const max_f: f64 = @floatFromInt(Value.max_int);
    if (f < min_f or f > max_f) return error.IntegerOutOfRange;
    return Value.tryFromInt(@intFromFloat(f)) catch return error.IntegerOutOfRange;
}

var rng_seeded: if (builtin.os.tag == .freestanding) bool else std.atomic.Value(bool) = if (builtin.os.tag == .freestanding) true else .init(false);

fn requireInt(v: Value) Error!i64 {
    if (v.isInt()) return v.asInt();
    return error.TypeGuardFailed;
}

pub fn eval(vm: anytype, id: config.HostBuiltin, args: []const Value) Error!?Value {
    return switch (id) {
        .op_floordiv => blk: {
            if (args[0].isInt() and args[1].isInt()) {
                const a = args[0].asInt();
                const b = args[1].asInt();
                if (b == 0) return error.DivisionByZero;
                break :blk Value.tryFromInt(@divFloor(a, b)) catch return error.IntegerOutOfRange;
            }
            const a = try asFloat(args[0]);
            const b = try asFloat(args[1]);
            if (b == 0.0) return error.DivisionByZero;
            break :blk Value.fromFloat(@floor(a / b));
        },
        .op_pow => blk: {
            if (args[0].isInt() and args[1].isInt() and args[1].asInt() >= 0) {
                const base = args[0].asInt();
                var exp: u64 = @intCast(args[1].asInt());
                var acc: i64 = 1;
                var cur: i64 = base;
                while (exp > 0) : (exp >>= 1) {
                    if ((exp & 1) == 1) {
                        const res = @mulWithOverflow(acc, cur);
                        if (res[1] != 0 or res[0] < Value.min_int or res[0] > Value.max_int) break :blk Value.fromFloat(std.math.pow(f64, @floatFromInt(base), @floatFromInt(args[1].asInt())));
                        acc = res[0];
                    }
                    if (exp > 1) {
                        const sq = @mulWithOverflow(cur, cur);
                        if (sq[1] != 0) break :blk Value.fromFloat(std.math.pow(f64, @floatFromInt(base), @floatFromInt(args[1].asInt())));
                        cur = sq[0];
                    }
                }
                break :blk Value.tryFromInt(acc) catch Value.fromFloat(std.math.pow(f64, @floatFromInt(base), @floatFromInt(args[1].asInt())));
            }
            break :blk Value.fromFloat(std.math.pow(f64, try asFloat(args[0]), try asFloat(args[1])));
        },
        .op_bit_and => Value.tryFromInt((try requireInt(args[0])) & (try requireInt(args[1]))) catch return error.IntegerOutOfRange,
        .op_bit_or => Value.tryFromInt((try requireInt(args[0])) | (try requireInt(args[1]))) catch return error.IntegerOutOfRange,
        .op_bit_xor => Value.tryFromInt((try requireInt(args[0])) ^ (try requireInt(args[1]))) catch return error.IntegerOutOfRange,
        .op_bit_shl => blk: {
            const a = try requireInt(args[0]);
            const b = try requireInt(args[1]);
            if (b < 0 or b >= 48) return error.IntegerOutOfRange;
            break :blk Value.tryFromInt(a << @intCast(b)) catch return error.IntegerOutOfRange;
        },
        .op_bit_shr => blk: {
            const a = try requireInt(args[0]);
            const b = try requireInt(args[1]);
            if (b < 0 or b >= 63) return error.IntegerOutOfRange;
            break :blk Value.tryFromInt(a >> @intCast(b)) catch return error.IntegerOutOfRange;
        },
        .op_bit_not => Value.tryFromInt(~(try requireInt(args[0]))) catch return error.IntegerOutOfRange,
        .math_sqrt => Value.fromFloat(@sqrt(try asFloat(args[0]))),
        .math_sin => Value.fromFloat(@sin(try asFloat(args[0]))),
        .math_cos => Value.fromFloat(@cos(try asFloat(args[0]))),
        .math_tan => Value.fromFloat(@tan(try asFloat(args[0]))),
        .math_atan2 => Value.fromFloat(std.math.atan2(try asFloat(args[0]), try asFloat(args[1]))),
        .math_log => Value.fromFloat(@log(try asFloat(args[0]))),
        .math_exp => Value.fromFloat(@exp(try asFloat(args[0]))),
        .math_floor => try floatToValueInt(@floor(try asFloat(args[0]))),
        .math_ceil => try floatToValueInt(@ceil(try asFloat(args[0]))),
        .math_round => try floatToValueInt(@round(try asFloat(args[0]))),
        .math_isnan => Value.fromBool(std.math.isNan(try asFloat(args[0]))),
        .math_isinf => Value.fromBool(std.math.isInf(try asFloat(args[0]))),
        .math_random => blk: {
            if (builtin.os.tag != .freestanding and !rng_seeded.swap(true, .acq_rel)) {
                if (vm.host_io) |io| {
                    const now_ns: u64 = @bitCast(@as(i64, @truncate(std.Io.Clock.now(.real, io).nanoseconds)));
                    _ = rng_state.fetchXor(now_ns ^ 0x9e3779b97f4a7c15, .acq_rel);
                }
            }
            var x: u64 = if (builtin.os.tag == .freestanding) blk2: {
                rng_state +%= 0x9e3779b97f4a7c15;
                break :blk2 rng_state;
            } else rng_state.fetchAdd(0x9e3779b97f4a7c15, .acq_rel);
            x = (x ^ (x >> 30)) *% 0xbf58476d1ce4e5b9;
            x = (x ^ (x >> 27)) *% 0x94d049bb133111eb;
            x = x ^ (x >> 31);
            const f: f64 = @as(f64, @floatFromInt(x >> 11)) * (1.0 / 9007199254740992.0);
            break :blk Value.fromFloat(f);
        },
        .is_missing_arg => Value.fromBool(args[0].isMissingArg()),
        .sys_platform => blk: {
            const p = switch (builtin.os.tag) {
                .windows => "windows",
                .linux => "linux",
                .macos => "macos",
                .freestanding => "wasm",
                else => @tagName(builtin.os.tag),
            };
            break :blk try state.internString(vm, p);
        },
        .sys_arch => try state.internString(vm, @tagName(builtin.cpu.arch)),
        .sys_argv => blk: {
            const slot = try storage.newArray(vm);
            for (vm.script_args) |arg| {
                try collections.append(vm.arrays[slot], try state.internString(vm, arg));
            }
            break :blk Value.fromHandle(.array, slot) catch return error.InvalidInstruction;
        },
        else => null,
    };
}
