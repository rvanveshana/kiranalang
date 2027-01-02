comptime {
    _ = @import("compiler_vm_core_tests.zig");
    _ = @import("compiler_vm_language_tests.zig");
    _ = @import("compiler_vm_control_flow_tests.zig");
    _ = @import("compiler_vm_values_tests.zig");
    _ = @import("compiler_vm_collections_tests.zig");
    _ = @import("compiler_vm_runtime_tests.zig");
    _ = @import("module_pipeline_tests.zig");
    _ = @import("resilience_and_verifier_tests.zig");
    _ = @import("diagnostics_and_pipeline_tests.zig");
}
