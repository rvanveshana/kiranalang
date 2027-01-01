const std = @import("std");
const Lexer = @import("kirana_lexer").Lexer;
const Parser = @import("kirana_parser").Parser;
const embedded = @import("kirana_embedded");

const sample_map_json =
    \\{
    \\  "schema_version": 1,
    \\  "name": "cortex_m4_test",
    \\  "target": "thumb-freestanding-eabi",
    \\  "cpu": "cortex_m4",
    \\  "optimize": "ReleaseSmall",
    \\  "arena_bytes": 0,
    \\  "pins": {
    \\    "LED": { "mode": "mmio", "base": "0x40020000", "set_reg": "0x18", "clear_reg": "0x18", "read_reg": "0x14", "dir_reg": "0x00", "bit": 5 },
    \\    "UNUSED_BTN": { "mode": "mmio", "base": "0x40020400", "read_reg": "0x10", "bit": 13 }
    \\  },
    \\  "uarts": {
    \\    "CONSOLE": { "mode": "mmio", "base": "0x40011000", "tx_reg": "0x04", "rx_reg": "0x04", "status_reg": "0x00", "tx_ready_mask": "0x80", "rx_ready_mask": "0x20", "baud": 115200 }
    \\  },
    \\  "i2cs": {
    \\    "SENSOR_BUS": { "mode": "mmio", "base": "0x40005400", "addr_reg": "0x08", "tx_reg": "0x10", "rx_reg": "0x10", "status_reg": "0x14", "ready_mask": "0x01" }
    \\  },
    \\  "spis": {
    \\    "UNUSED_SPI": { "mode": "mmio", "base": "0x40013000", "tx_reg": "0x0C", "rx_reg": "0x0C", "status_reg": "0x08", "ready_mask": "0x02" }
    \\  },
    \\  "delay": { "mode": "busy_wait", "cpu_hz": 16000000 }
    \\}
;

fn parseSrc(allocator: std.mem.Allocator, src: []const u8) !@import("kirana_parser").Parser {
    _ = allocator;
    _ = src;
    unreachable;
}

fn compileEmbedded(allocator: std.mem.Allocator, src: []const u8, map_json: []const u8) !struct { zig: []u8, hdr: []u8 } {
    var map_diag = embedded.board_map.BoardMapDiag{};
    var map = try embedded.board_map.parseJson(allocator, map_json, &map_diag);
    defer map.deinit();

    var scan = try Lexer.init(allocator, src);
    defer scan.deinit();
    scan.language = .en;
    const tokens = try scan.tokenize();
    var p = Parser.initWithLanguage(allocator, tokens, .en);
    var module = try p.parse();
    defer module.deinit();

    var chk_diag = embedded.checker.CheckDiag{};
    var chk = try embedded.checker.check(allocator, &module, &map, &chk_diag);
    defer chk.deinit(allocator);

    var em_diag = embedded.zig_emit.EmitDiag{};
    const zig_src = try embedded.zig_emit.emitZig(allocator, &module, &map, &chk, &em_diag);
    errdefer allocator.free(zig_src);
    const hdr_src = try embedded.zig_emit.emitCHeader(allocator, &module, &map, "sensor");
    return .{ .zig = zig_src, .hdr = hdr_src };
}

test "board_map rejects missing or unsupported schema_version and invalid bit" {
    const alloc = std.testing.allocator;
    var diag = embedded.board_map.BoardMapDiag{};
    try std.testing.expectError(error.InvalidBoardMap, embedded.board_map.parseJson(alloc, "{\"target\":\"thumb-freestanding-eabi\"}", &diag));
    try std.testing.expectError(error.InvalidBoardMap, embedded.board_map.parseJson(alloc, "{\"schema_version\":99,\"target\":\"thumb-freestanding-eabi\"}", &diag));
    try std.testing.expectError(error.InvalidBoardMap, embedded.board_map.parseJson(alloc, "{\"schema_version\":1,\"target\":\"thumb-freestanding-eabi\",\"pins\":{\"P\":{\"bit\":40}}}", &diag));
}

test "embedded checker rejects GC, dynamic collections, exceptions, and unmapped pins" {
    const alloc = std.testing.allocator;
    var map = try embedded.board_map.parseJson(alloc, sample_map_json, null);
    defer map.deinit();

    const bad_cases = [_][]const u8{
        "print(\"hi\")\n",
        "class Foo:\n    x = 1\n",
        "try:\n    x = 1\nexcept:\n    x = 2\n",
        "d = {\"a\": 1}\n",
        "def bad(x):\n    return x\n",
        "p = Pin(\"NON_EXISTENT_PIN\")\np.high()\n",
    };
    for (bad_cases) |src| {
        var scan = try Lexer.init(alloc, src);
        defer scan.deinit();
        scan.language = .en;
        const tokens = try scan.tokenize();
        var p = Parser.initWithLanguage(alloc, tokens, .en);
        var module = try p.parse();
        defer module.deinit();
        var diag = embedded.checker.CheckDiag{};
        try std.testing.expectError(error.EmbeddedCheckFailed, embedded.checker.check(alloc, &module, &map, &diag));
        try std.testing.expect(diag.message.len > 0);
    }
}

test "embedded backend emits zero-runtime freestanding Zig, prunes unused peripherals, and generates C header" {
    const alloc = std.testing.allocator;
    const src =
        \\def read_temp(addr: u8, reg: u8) -> u8:
        \\    bus = I2c("SENSOR_BUS")
        \\    return bus.read_reg(addr, reg)
        \\
        \\def blink_and_log(cycles: u32) -> u32:
        \\    led = Pin("LED")
        \\    uart = Uart("CONSOLE")
        \\    samples: array[u8, 8] = [0, 0, 0, 0, 0, 0, 0, 0]
        \\    led.output()
        \\    acc: u32 = 0
        \\    for i in range(8):
        \\        v: u8 = read_temp(72, 0)
        \\        samples[i] = v
        \\        acc = acc + u32(v)
        \\        led.toggle()
        \\        uart.write_byte(v)
        \\        Delay.ms(cycles)
        \\    uart.write_str("OK\r\n")
        \\    return acc
        \\
    ;
    const out = try compileEmbedded(alloc, src, sample_map_json);
    defer alloc.free(out.zig);
    defer alloc.free(out.hdr);

    // Zero desktop runtime / zero GC / zero RtVal
    try std.testing.expect(std.mem.indexOf(u8, out.zig, "RtVal") == null);
    try std.testing.expect(std.mem.indexOf(u8, out.zig, "kirana_aot_") == null);
    try std.testing.expect(std.mem.indexOf(u8, out.zig, "std.Io") == null);
    try std.testing.expect(std.mem.indexOf(u8, out.zig, "smp_allocator") == null);

    // Used peripherals emitted
    try std.testing.expect(std.mem.indexOf(u8, out.zig, "_hw_pin_LED") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.zig, "_hw_uart_CONSOLE") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.zig, "_hw_i2c_SENSOR_BUS") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.zig, "_hw_delay") != null);

    // Unused peripherals from board map compile to 0 bytes
    try std.testing.expect(std.mem.indexOf(u8, out.zig, "UNUSED_BTN") == null);
    try std.testing.expect(std.mem.indexOf(u8, out.zig, "UNUSED_SPI") == null);

    // C header verification
    try std.testing.expect(std.mem.indexOf(u8, out.hdr, "uint8_t read_temp(uint8_t addr, uint8_t reg);") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.hdr, "uint32_t blink_and_log(uint32_t cycles);") != null);
}

test "embedded backend supports C-HAL extern bindings" {
    const alloc = std.testing.allocator;
    const hal_map =
        \\{
        \\  "schema_version": 1,
        \\  "name": "c_hal_board",
        \\  "target": "riscv32-freestanding-none",
        \\  "cpu": "generic_rv32",
        \\  "pins": { "STATUS": { "mode": "c_hal", "hal_write_fn": "board_gpio_write", "hal_id": 7 } },
        \\  "delay": { "mode": "c_hal", "hal_delay_ms_fn": "board_delay_ms" }
        \\}
    ;
    const src =
        \\def pulse(ms: u32) -> void:
        \\    p = Pin("STATUS")
        \\    p.high()
        \\    Delay.ms(ms)
        \\    p.low()
        \\
    ;
    const out = try compileEmbedded(alloc, src, hal_map);
    defer alloc.free(out.zig);
    defer alloc.free(out.hdr);
    try std.testing.expect(std.mem.indexOf(u8, out.zig, "extern fn board_gpio_write(u32, u8) callconv(.c) void;") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.zig, "extern fn board_delay_ms(u32) callconv(.c) void;") != null);
}

test "board_map parses startup_sources, c_sources, c_flags, entry_symbol and len(array)" {
    const alloc = std.testing.allocator;
    const full_map =
        \\{
        \\  "schema_version": 1,
        \\  "name": "full_m4",
        \\  "target": "thumb-freestanding-eabi",
        \\  "cpu": "cortex_m4",
        \\  "linker_script": "stm32f4.ld",
        \\  "entry_symbol": "Reset_Handler",
        \\  "startup_sources": ["startup.c"],
        \\  "c_sources": ["hal.c"],
        \\  "c_flags": ["-DSTM32F4"],
        \\  "extern_symbols": [{ "name": "hal_crc8", "params": ["u8", "u8"], "ret": "u8" }]
        \\}
    ;
    var map = try embedded.board_map.parseJson(alloc, full_map, null);
    defer map.deinit();
    try std.testing.expectEqualStrings("Reset_Handler", map.entry_symbol.?);
    try std.testing.expectEqual(@as(usize, 1), map.startup_sources.len);
    try std.testing.expectEqual(@as(usize, 1), map.c_sources.len);
    try std.testing.expectEqual(@as(usize, 1), map.c_flags.len);

    const src =
        \\def classify(x: u8) -> u8:
        \\    if x == 1:
        \\        return 10
        \\    elif x == 2:
        \\        return 20
        \\    else:
        \\        return 30
        \\
        \\def checksum() -> u8:
        \\    buf: array[u8, 4] = [1, 2, 3, 4]
        \\    c: u8 = 0
        \\    for i in range(len(buf)):
        \\        c = hal_crc8(c, buf[i])
        \\    return c
        \\
    ;
    const out = try compileEmbedded(alloc, src, full_map);
    defer alloc.free(out.zig);
    defer alloc.free(out.hdr);
    try std.testing.expect(std.mem.indexOf(u8, out.zig, "@as(usize, 4)") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.zig, "extern fn hal_crc8(u8, u8) callconv(.c) u8;") != null);
}
