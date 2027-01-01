# KiranaLang Embedded Examples (`--embedded`)

These examples demonstrate how KiranaLang compiles a strict zero-GC, zero-heap subset to bare-metal ARM Cortex-M4 and RISC-V 32 binaries with **zero unused code in the output**.

## 1. Complete Standalone Flashable Firmware (`full_firmware/`)

Builds a complete ARM Cortex-M4 firmware image (`.bin`, `.hex`, and `.elf`) with vector table, startup code (`startup_m4.c`), linker script (`stm32f4_minimal.ld`), and C-HAL (`board_hal.c`), exercising `Pin`, `Uart`, `I2c`, `Spi`, `Pwm`, `Adc`, `Delay`, `array[u8, 8]`, `len()`, and `extern_symbols`:

```bash
# Flashable raw binary (.bin)
kirana build --embedded --map examples/embedded/full_firmware/board.map.json \
  examples/embedded/full_firmware/firmware.krn -o dist/firmware.bin

# Flashable Intel HEX (.hex)
kirana build --embedded --map examples/embedded/full_firmware/board.map.json \
  examples/embedded/full_firmware/firmware.krn -o dist/firmware.hex

# Linked ELF image (.elf) for GDB / OpenOCD / probe-rs
kirana build --embedded --map examples/embedded/full_firmware/board.map.json \
  examples/embedded/full_firmware/firmware.krn -o dist/firmware.elf
```

`board_hal.c` includes an intentionally large `unused_heavy_protocol_stub()` function, and `board.map.json` includes an `UNUSED_RELAY` pin — both compile to **0 bytes** in `firmware.bin` thanks to comptime pruning and `--gc-sections`.

## 2. Portable Object & Static Library (`blink_sensor.krn`)

The exact same `.krn` source compiles for both ARM Cortex-M4 and RISC-V 32 by swapping `--map`:

```bash
# ARM Cortex-M4 static library (.a) + generated C header (.h)
kirana build --embedded --static-lib --map examples/embedded/cortex_m4.map.json \
  examples/embedded/blink_sensor.krn -o dist/libblink_m4.a

# RISC-V 32 bare-metal object (.o)
kirana build --embedded --map examples/embedded/riscv32.map.json \
  examples/embedded/blink_sensor.krn -o dist/blink_rv32.o
```
