comptime {
    _ = @import("compiler_vm_core_tests.zig");
    _ = @import("compiler_vm_language_tests.zig");
    _ = @import("compiler_vm_control_flow_tests.zig");
    _ = @import("compiler_vm_values_tests.zig");
    _ = @import("compiler_vm_collections_tests.zig");
    _ = @import("compiler_vm_runtime_tests.zig");
    _ = @import("module_pipeline_tests.zig");
    _ = @import("phase0_tests.zig");
    _ = @import("phase1_tests.zig");
}
