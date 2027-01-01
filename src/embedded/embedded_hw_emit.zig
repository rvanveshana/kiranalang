//! Hardware peripheral MMIO / C-HAL Zig code emitter for `--embedded`.
//! Emits helpers ONLY for hardware bindings recorded as referenced by `embedded_checker`.

const std = @import("std");
const board_map = @import("board_map.zig");
const checker = @import("embedded_checker.zig");

pub fn writeSanitizedIdent(allocator: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), prefix: []const u8, logical: []const u8) !void {
    try out.appendSlice(allocator, prefix);
    for (logical) |ch| {
        const c: u8 = if (std.ascii.isAlphanumeric(ch)) ch else '_';
        try out.append(allocator, c);
    }
}

fn writeFmt(allocator: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), comptime fmt: []const u8, args: anytype) !void {
    const s = try std.fmt.allocPrint(allocator, fmt, args);
    defer allocator.free(s);
    try out.appendSlice(allocator, s);
}

fn emitExternOnce(
    allocator: std.mem.Allocator,
    out: *std.ArrayListUnmanaged(u8),
    declared: *std.StringHashMapUnmanaged(void),
    name: []const u8,
    decl: []const u8,
) !void {
    if (name.len == 0 or declared.contains(name)) return;
    try declared.put(allocator, name, {});
    try out.appendSlice(allocator, decl);
}

pub fn emitHardwareHelpers(
    allocator: std.mem.Allocator,
    out: *std.ArrayListUnmanaged(u8),
    map: *const board_map.BoardMap,
    check_res: *const checker.CheckResult,
    declared: *std.StringHashMapUnmanaged(void),
) !void {
    const any_mmio = check_res.used_pins.count() > 0 or
        check_res.used_uarts.count() > 0 or
        check_res.used_i2cs.count() > 0 or
        check_res.used_spis.count() > 0 or
        check_res.used_pwms.count() > 0 or
        check_res.used_adcs.count() > 0;
    if (any_mmio) {
        try out.appendSlice(allocator,
            \\inline fn mmioWrite32(comptime addr: usize, val: u32) void {
            \\    if (comptime (addr % 4 == 0)) {
            \\        @as(*volatile u32, @ptrFromInt(addr)).* = val;
            \\    } else if (comptime (addr % 2 == 0)) {
            \\        @as(*volatile u16, @ptrFromInt(addr)).* = @truncate(val);
            \\    } else {
            \\        @as(*volatile u8, @ptrFromInt(addr)).* = @truncate(val);
            \\    }
            \\}
            \\inline fn mmioRead32(comptime addr: usize) u32 {
            \\    if (comptime (addr % 4 == 0)) return @as(*volatile u32, @ptrFromInt(addr)).*;
            \\    if (comptime (addr % 2 == 0)) return @as(u32, @as(*volatile u16, @ptrFromInt(addr)).*);
            \\    return @as(u32, @as(*volatile u8, @ptrFromInt(addr)).*);
            \\}
            \\
        );
    }

    for (map.pins) |p| {
        if (!check_res.used_pins.contains(p.name)) continue;
        if (p.mode == .c_hal) {
            if (p.hal_write_fn.len > 0) {
                const d = try std.fmt.allocPrint(allocator, "extern fn {s}(u32, u8) callconv(.c) void;\n", .{p.hal_write_fn});
                defer allocator.free(d);
                try emitExternOnce(allocator, out, declared, p.hal_write_fn, d);
            }
            if (p.hal_read_fn.len > 0) {
                const d = try std.fmt.allocPrint(allocator, "extern fn {s}(u32) callconv(.c) u8;\n", .{p.hal_read_fn});
                defer allocator.free(d);
                try emitExternOnce(allocator, out, declared, p.hal_read_fn, d);
            }
        }
        try out.appendSlice(allocator, "const ");
        try writeSanitizedIdent(allocator, out, "_hw_pin_", p.name);
        try out.appendSlice(allocator, " = struct {\n");
        const mask: u32 = @as(u32, 1) << p.bit;
        if (p.mode == .mmio) {
            const hi_addr = p.base + (if (p.active_low) p.clear_reg else p.set_reg);
            const lo_addr = p.base + (if (p.active_low) p.set_reg else p.clear_reg);
            try writeFmt(allocator, out, "    inline fn high() void {{ mmioWrite32(0x{x}, 0x{x}); }}\n", .{ hi_addr, mask });
            try writeFmt(allocator, out, "    inline fn low() void {{ mmioWrite32(0x{x}, 0x{x}); }}\n", .{ lo_addr, mask });
            try out.appendSlice(allocator, "    inline fn write(v: bool) void { if (v) high() else low(); }\n");
            try writeFmt(allocator, out, "    inline fn read() bool {{ return ((mmioRead32(0x{x}) & 0x{x}) != 0) != {s}; }}\n", .{ p.base + p.read_reg, mask, if (p.active_low) "true" else "false" });
            try out.appendSlice(allocator, "    inline fn toggle() void { if (read()) low() else high(); }\n");
            try writeFmt(allocator, out, "    inline fn output() void {{ mmioWrite32(0x{x}, mmioRead32(0x{x}) | 0x{x}); }}\n", .{ p.base + p.dir_reg, p.base + p.dir_reg, mask });
            try writeFmt(allocator, out, "    inline fn input() void {{ mmioWrite32(0x{x}, mmioRead32(0x{x}) & ~@as(u32, 0x{x})); }}\n", .{ p.base + p.dir_reg, p.base + p.dir_reg, mask });
        } else {
            const hi_v: u8 = if (p.active_low) 0 else 1;
            const lo_v: u8 = if (p.active_low) 1 else 0;
            if (p.hal_write_fn.len > 0) {
                try writeFmt(allocator, out, "    inline fn high() void {{ {s}({d}, {d}); }}\n", .{ p.hal_write_fn, p.hal_id, hi_v });
                try writeFmt(allocator, out, "    inline fn low() void {{ {s}({d}, {d}); }}\n", .{ p.hal_write_fn, p.hal_id, lo_v });
                try out.appendSlice(allocator, "    inline fn write(v: bool) void { if (v) high() else low(); }\n");
            }
            if (p.hal_read_fn.len > 0) {
                try writeFmt(allocator, out, "    inline fn read() bool {{ return ({s}({d}) != 0) != {s}; }}\n", .{ p.hal_read_fn, p.hal_id, if (p.active_low) "true" else "false" });
                try out.appendSlice(allocator, "    inline fn toggle() void { if (read()) low() else high(); }\n");
            }
        }
        try out.appendSlice(allocator, "};\n");
    }

    for (map.uarts) |u| {
        if (!check_res.used_uarts.contains(u.name)) continue;
        if (u.mode == .c_hal) {
            if (u.hal_write_byte_fn.len > 0) {
                const d = try std.fmt.allocPrint(allocator, "extern fn {s}(u32, u8) callconv(.c) void;\n", .{u.hal_write_byte_fn});
                defer allocator.free(d);
                try emitExternOnce(allocator, out, declared, u.hal_write_byte_fn, d);
            }
            if (u.hal_read_byte_fn.len > 0) {
                const d = try std.fmt.allocPrint(allocator, "extern fn {s}(u32) callconv(.c) u8;\n", .{u.hal_read_byte_fn});
                defer allocator.free(d);
                try emitExternOnce(allocator, out, declared, u.hal_read_byte_fn, d);
            }
        }
        try out.appendSlice(allocator, "const ");
        try writeSanitizedIdent(allocator, out, "_hw_uart_", u.name);
        try out.appendSlice(allocator, " = struct {\n");
        if (u.mode == .mmio) {
            try writeFmt(allocator, out, "    inline fn write_byte(b: u8) void {{ while ((mmioRead32(0x{x}) & 0x{x}) == 0) {{}} mmioWrite32(0x{x}, @as(u32, b)); }}\n", .{ u.base + u.status_reg, u.tx_ready_mask, u.base + u.tx_reg });
            try writeFmt(allocator, out, "    inline fn read_byte() u8 {{ while ((mmioRead32(0x{x}) & 0x{x}) == 0) {{}} return @truncate(mmioRead32(0x{x})); }}\n", .{ u.base + u.status_reg, u.rx_ready_mask, u.base + u.rx_reg });
        } else {
            if (u.hal_write_byte_fn.len > 0) try writeFmt(allocator, out, "    inline fn write_byte(b: u8) void {{ {s}({d}, b); }}\n", .{ u.hal_write_byte_fn, u.hal_id });
            if (u.hal_read_byte_fn.len > 0) try writeFmt(allocator, out, "    inline fn read_byte() u8 {{ return {s}({d}); }}\n", .{ u.hal_read_byte_fn, u.hal_id });
        }
        try out.appendSlice(allocator, "    inline fn write_str(s: []const u8) void { for (s) |b| write_byte(b); }\n};\n");
    }

    for (map.i2cs) |b| {
        if (!check_res.used_i2cs.contains(b.name)) continue;
        if (b.mode == .c_hal) {
            if (b.hal_write_fn.len > 0) {
                const d = try std.fmt.allocPrint(allocator, "extern fn {s}(u32, u8, u8, u8) callconv(.c) i32;\n", .{b.hal_write_fn});
                defer allocator.free(d);
                try emitExternOnce(allocator, out, declared, b.hal_write_fn, d);
            }
            if (b.hal_read_fn.len > 0) {
                const d = try std.fmt.allocPrint(allocator, "extern fn {s}(u32, u8, u8) callconv(.c) u8;\n", .{b.hal_read_fn});
                defer allocator.free(d);
                try emitExternOnce(allocator, out, declared, b.hal_read_fn, d);
            }
        }
        try out.appendSlice(allocator, "const ");
        try writeSanitizedIdent(allocator, out, "_hw_i2c_", b.name);
        try out.appendSlice(allocator, " = struct {\n");
        if (b.mode == .mmio) {
            try writeFmt(allocator, out, "    inline fn write_reg(addr: u8, reg: u8, val: u8) void {{ mmioWrite32(0x{x}, addr); mmioWrite32(0x{x}, reg); while ((mmioRead32(0x{x}) & 0x{x}) == 0) {{}} mmioWrite32(0x{x}, val); }}\n", .{ b.base + b.addr_reg, b.base + b.tx_reg, b.base + b.status_reg, b.ready_mask, b.base + b.tx_reg });
            try writeFmt(allocator, out, "    inline fn read_reg(addr: u8, reg: u8) u8 {{ mmioWrite32(0x{x}, addr); mmioWrite32(0x{x}, reg); while ((mmioRead32(0x{x}) & 0x{x}) == 0) {{}} return @truncate(mmioRead32(0x{x})); }}\n", .{ b.base + b.addr_reg, b.base + b.tx_reg, b.base + b.status_reg, b.ready_mask, b.base + b.rx_reg });
        } else {
            if (b.hal_write_fn.len > 0) try writeFmt(allocator, out, "    inline fn write_reg(addr: u8, reg: u8, val: u8) void {{ _ = {s}({d}, addr, reg, val); }}\n", .{ b.hal_write_fn, b.hal_id });
            if (b.hal_read_fn.len > 0) try writeFmt(allocator, out, "    inline fn read_reg(addr: u8, reg: u8) u8 {{ return {s}({d}, addr, reg); }}\n", .{ b.hal_read_fn, b.hal_id });
        }
        try out.appendSlice(allocator, "};\n");
    }

    for (map.spis) |s| {
        if (!check_res.used_spis.contains(s.name)) continue;
        if (s.mode == .c_hal and s.hal_transfer_fn.len > 0) {
            const d = try std.fmt.allocPrint(allocator, "extern fn {s}(u32, u8) callconv(.c) u8;\n", .{s.hal_transfer_fn});
            defer allocator.free(d);
            try emitExternOnce(allocator, out, declared, s.hal_transfer_fn, d);
        }
        try out.appendSlice(allocator, "const ");
        try writeSanitizedIdent(allocator, out, "_hw_spi_", s.name);
        try out.appendSlice(allocator, " = struct {\n");
        if (s.mode == .mmio) {
            try writeFmt(allocator, out, "    inline fn transfer(byte: u8) u8 {{ while ((mmioRead32(0x{x}) & 0x{x}) == 0) {{}} mmioWrite32(0x{x}, byte); while ((mmioRead32(0x{x}) & 0x{x}) == 0) {{}} return @truncate(mmioRead32(0x{x})); }}\n", .{ s.base + s.status_reg, s.ready_mask, s.base + s.tx_reg, s.base + s.status_reg, s.ready_mask, s.base + s.rx_reg });
        } else {
            try writeFmt(allocator, out, "    inline fn transfer(byte: u8) u8 {{ return {s}({d}, byte); }}\n", .{ s.hal_transfer_fn, s.hal_id });
        }
        try out.appendSlice(allocator, "};\n");
    }

    for (map.pwms) |pw| {
        if (!check_res.used_pwms.contains(pw.name)) continue;
        if (pw.mode == .c_hal and pw.hal_set_duty_fn.len > 0) {
            const d = try std.fmt.allocPrint(allocator, "extern fn {s}(u32, u32) callconv(.c) void;\n", .{pw.hal_set_duty_fn});
            defer allocator.free(d);
            try emitExternOnce(allocator, out, declared, pw.hal_set_duty_fn, d);
        }
        try out.appendSlice(allocator, "const ");
        try writeSanitizedIdent(allocator, out, "_hw_pwm_", pw.name);
        try out.appendSlice(allocator, " = struct {\n");
        if (pw.mode == .mmio) {
            try writeFmt(allocator, out, "    inline fn set_duty(v: u32) void {{ mmioWrite32(0x{x}, v); }}\n", .{pw.base + pw.duty_reg});
        } else {
            try writeFmt(allocator, out, "    inline fn set_duty(v: u32) void {{ {s}({d}, v); }}\n", .{ pw.hal_set_duty_fn, pw.hal_id });
        }
        try out.appendSlice(allocator, "};\n");
    }

    for (map.adcs) |ad| {
        if (!check_res.used_adcs.contains(ad.name)) continue;
        if (ad.mode == .c_hal and ad.hal_read_fn.len > 0) {
            const d = try std.fmt.allocPrint(allocator, "extern fn {s}(u32) callconv(.c) u16;\n", .{ad.hal_read_fn});
            defer allocator.free(d);
            try emitExternOnce(allocator, out, declared, ad.hal_read_fn, d);
        }
        try out.appendSlice(allocator, "const ");
        try writeSanitizedIdent(allocator, out, "_hw_adc_", ad.name);
        try out.appendSlice(allocator, " = struct {\n");
        if (ad.mode == .mmio) {
            try writeFmt(allocator, out, "    inline fn read() u16 {{ while ((mmioRead32(0x{x}) & 0x{x}) == 0) {{}} return @truncate(mmioRead32(0x{x})); }}\n", .{ ad.base + ad.status_reg, ad.ready_mask, ad.base + ad.data_reg });
        } else {
            try writeFmt(allocator, out, "    inline fn read() u16 {{ return {s}({d}); }}\n", .{ ad.hal_read_fn, ad.hal_id });
        }
        try out.appendSlice(allocator, "};\n");
    }

    if (check_res.uses_delay_ms or check_res.uses_delay_us) {
        if (map.delay.mode == .c_hal) {
            if (check_res.uses_delay_ms and map.delay.hal_delay_ms_fn.len > 0) {
                const d = try std.fmt.allocPrint(allocator, "extern fn {s}(u32) callconv(.c) void;\n", .{map.delay.hal_delay_ms_fn});
                defer allocator.free(d);
                try emitExternOnce(allocator, out, declared, map.delay.hal_delay_ms_fn, d);
            }
            if (check_res.uses_delay_us and map.delay.hal_delay_us_fn.len > 0) {
                const d = try std.fmt.allocPrint(allocator, "extern fn {s}(u32) callconv(.c) void;\n", .{map.delay.hal_delay_us_fn});
                defer allocator.free(d);
                try emitExternOnce(allocator, out, declared, map.delay.hal_delay_us_fn, d);
            }
        }
        try out.appendSlice(allocator, "const _hw_delay = struct {\n");
        if (check_res.uses_delay_ms) {
            if (map.delay.mode == .c_hal and map.delay.hal_delay_ms_fn.len > 0) {
                try writeFmt(allocator, out, "    inline fn ms(v: u32) void {{ {s}(v); }}\n", .{map.delay.hal_delay_ms_fn});
            } else {
                const loops_per_ms = @max(@as(u64, 1), map.delay.cpu_hz / 4000);
                try writeFmt(allocator, out, "    inline fn ms(v: u32) void {{ var i: u32 = 0; while (i < v) : (i += 1) {{ var j: u32 = 0; while (j < {d}) : (j += 1) {{ asm volatile (\"\" ::: .{{ .memory = true }}); }} }} }}\n", .{loops_per_ms});
            }
        }
        if (check_res.uses_delay_us) {
            if (map.delay.mode == .c_hal and map.delay.hal_delay_us_fn.len > 0) {
                try writeFmt(allocator, out, "    inline fn us(v: u32) void {{ {s}(v); }}\n", .{map.delay.hal_delay_us_fn});
            } else {
                const loops_per_us = @max(@as(u64, 1), map.delay.cpu_hz / 4_000_000);
                try writeFmt(allocator, out, "    inline fn us(v: u32) void {{ var i: u32 = 0; while (i < v) : (i += 1) {{ var j: u32 = 0; while (j < {d}) : (j += 1) {{ asm volatile (\"\" ::: .{{ .memory = true }}); }} }} }}\n", .{loops_per_us});
            }
        }
        try out.appendSlice(allocator, "};\n");
    }
    try out.appendSlice(allocator, "\n");
}
