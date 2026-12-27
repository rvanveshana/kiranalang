pub const Snapshot = struct {
    arrays: usize,
    dicts: usize,
    closures: usize,
    cells: usize,
    instances: usize,
    exceptions: usize,
    buffers: usize,
    strings: usize,
    roots: usize,
    channels: usize,
    free_arrays: usize,
    free_dicts: usize,
    free_closures: usize,
    free_cells: usize,
    free_instances: usize,
    free_exceptions: usize,
    free_buffers: usize,
    free_strings: usize,
    pub fn begin(vm: anytype) Snapshot {
        return .{
            .arrays = vm.array_count,
            .dicts = vm.dict_count,
            .closures = vm.closure_count,
            .cells = vm.cell_count,
            .instances = vm.instance_count,
            .exceptions = vm.exception_count,
            .buffers = vm.buffer_count,
            .strings = vm.strings.items.len,
            .roots = vm.gc_roots.items.len,
            .channels = vm.channels.items.len,
            .free_arrays = vm.free_arrays.items.len,
            .free_dicts = vm.free_dicts.items.len,
            .free_closures = vm.free_closures.items.len,
            .free_cells = vm.free_cells.items.len,
            .free_instances = vm.free_instances.items.len,
            .free_exceptions = vm.free_exceptions.items.len,
            .free_buffers = vm.free_buffers.items.len,
            .free_strings = vm.free_strings.items.len,
        };
    }
    pub fn rollback(self: Snapshot, vm: anytype) void {
        for (vm.gc_roots.items[self.roots..]) |root| {
            vm.collector.removeRoot(root);
            vm.collector.discardUnpublished(root);
        }
        vm.gc_roots.items.len = self.roots;
        vm.array_count = self.arrays;
        vm.dict_count = self.dicts;
        vm.closure_count = self.closures;
        vm.cell_count = self.cells;
        vm.instance_count = self.instances;
        vm.exception_count = self.exceptions;
        vm.buffer_count = self.buffers;
        vm.strings.items.len = self.strings;
        vm.free_arrays.items.len = self.free_arrays;
        vm.free_dicts.items.len = self.free_dicts;
        vm.free_closures.items.len = self.free_closures;
        vm.free_cells.items.len = self.free_cells;
        vm.free_instances.items.len = self.free_instances;
        vm.free_exceptions.items.len = self.free_exceptions;
        vm.free_buffers.items.len = self.free_buffers;
        vm.free_strings.items.len = self.free_strings;
        for (vm.channels.items[self.channels..]) |channel| channel.release();
        vm.channels.items.len = self.channels;
    }
};
