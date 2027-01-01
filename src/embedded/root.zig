//! Isolated KiranaLang `--embedded` microcontroller compiler subsystem.
//! Kept strictly separate from the desktop VM/AOT runtime.

pub const board_map = @import("board_map.zig");
pub const checker = @import("embedded_checker.zig");
pub const zig_emit = @import("embedded_zig.zig");
pub const build_driver = @import("embedded_build.zig");
