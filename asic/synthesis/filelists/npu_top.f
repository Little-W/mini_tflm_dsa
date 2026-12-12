../../rtl/npu/conv/conv_im2col_pkg.sv
../../rtl/npu/conv/conv_im2col_frontend_pkg.sv
../../rtl/npu/conv/vector_engine_pkg.sv
../../rtl/npu/conv/vector_engine_control_pkg.sv
../../rtl/npu/writeback/requant_pkg.sv
../../rtl/npu/conv/registered_multiplier_s32.sv
../../rtl/npu/conv/axi_read/conv_axi_read_guard.sv
../../rtl/npu/conv/axi_read/conv_axi_read_datapath.sv
../../rtl/npu/conv/vector/vector_datapath.sv
../../rtl/npu/conv/vector/vector_control.sv
../../rtl/npu/conv/vector/vector_address.sv
../../rtl/npu/conv/vector/vector_operand_store.sv
../../rtl/npu/conv/vector/s16_spatial_pool.sv
../../rtl/npu/conv/vector/s16_dw_datapath.sv
../../rtl/npu/conv/vector/vector_engine.sv
../../rtl/npu/conv/vector/vector_subsystem.sv
../../rtl/npu/conv/im2col/conv_im2col_common_ops.sv
../../rtl/npu/conv/im2col/conv_im2col_control.sv
../../rtl/npu/conv/im2col/conv_im2col_descriptor_stages.sv
../../rtl/npu/conv/im2col/conv_im2col_descriptor.sv
../../rtl/npu/conv/im2col/conv_im2col_geometry.sv
../../rtl/npu/conv/im2col/conv_im2col_request.sv
../../rtl/npu/conv/im2col/conv_im2col_prefetch.sv
../../rtl/npu/conv/im2col/conv_im2col_stream_groups.sv
../../rtl/npu/conv/im2col/stream/conv_descriptor_group_context.sv
../../rtl/npu/conv/im2col/stream/group_ranges/conv_im2col_group_ranges.sv
../../rtl/npu/conv/im2col/stream/conv_im2col_stream.sv
../../rtl/npu/conv/im2col/conv_im2col_frontend.sv
../../rtl/npu/dma/operand_read_cache.sv
../../rtl/npu/dma/cache/conv_sdp_ram.sv
../../rtl/npu/dma/cache/conv_cache_metadata.sv
../../rtl/npu/dma/cache/conv_cache_prefetch.sv
../../rtl/npu/dma/cache/conv_cache_request_path.sv
../../rtl/npu/dma/cache/conv_windowed_cache.sv
../../rtl/npu/dma/window/conv_window_queue.sv
../../rtl/npu/dma/block/axi_linear_block_dma.sv
../../rtl/npu/dma/block/axi_dual_block_dma.sv
../../rtl/npu/dma/block/axi_block_dma_arbiter.sv
+incdir+../../include
+incdir+../../rtl
+incdir+../../rtl/common
+incdir+../../rtl/npu
+incdir+../../rtl/npu/buffers
+incdir+../../rtl/npu/compute
+incdir+../../rtl/npu/control
+incdir+../../rtl/npu/dma
+incdir+../../rtl/npu/loaders
+incdir+../../rtl/npu/top
+incdir+../../rtl/npu/writeback
+incdir+../../rtl/npu/ps_compact

../../rtl/common/memory/regfile.v
../../rtl/common/compare/add_equal.sv
../../rtl/common/arithmetic/parallel_prefix_add.sv
../../rtl/common/compare/unsigned_sum_le.sv
../../rtl/common/arithmetic/borrow_select_subtract.sv
../../rtl/common/logic/all_reduce.sv
../../rtl/common/arithmetic/conditional_increment.sv
../../rtl/common/logic/onehot_mux.sv
../../rtl/common/compare/unsigned_compare.sv
../../rtl/common/logic/zero_reduce.sv
../../rtl/common/logic/onehot_check.sv

../../rtl/npu/compute/ws_systolic_cell.sv
../../rtl/npu/compute/ws_systolic_array.sv
../../rtl/npu/ps_compact/ps_frame_store.sv
../../rtl/npu/buffers/ia_ps_shared_ram.sv
../../rtl/npu/buffers/ia_ps_channel_ram.sv
../../rtl/npu/buffers/vector_shared_store.sv
../../rtl/npu/buffers/ps_buffer.sv
../../rtl/npu/buffers/partial_sum/ps_buffer_wide_fifo.sv
../../rtl/npu/compute/compute_core.sv


../../rtl/npu/loaders/bias/bias_loader_ctrl.sv
../../rtl/npu/loaders/bias/bias_loader_buffer.sv
../../rtl/npu/loaders/bias/bias_loader.sv
../../rtl/npu/loaders/ia/ia_loader_cache_mgr.sv
../../rtl/npu/loaders/ia/ia_loader_ctrl.sv
../../rtl/npu/loaders/ia/ia_loader.sv
../../rtl/npu/loaders/kernel/kernel_loader_ctrl.sv
../../rtl/npu/loaders/kernel/kernel_loader_buffer.sv
../../rtl/npu/loaders/kernel/kernel_loader.sv

../../rtl/npu/writeback/requant/vec_requant.sv
../../rtl/npu/writeback/bridge/ps_result_ring_bridge.sv
../../rtl/npu/writeback/packer/requant_to_oa_packer.sv
../../rtl/npu/writeback/requant/requant_shift_pipeline.sv
../../rtl/npu/writeback/requant/requant_compute_lane.sv
../../rtl/npu/writeback/requant/requant_shared_multiplier.sv
../../rtl/npu/writeback/writer/oa_writer.sv

../../rtl/npu/control/npu_controller.sv
../../rtl/npu/control/ps_window_scheduler.sv
../../rtl/npu/top/frame_address_prepare.sv
../../rtl/npu/top/npu_task_configuration.sv
../../rtl/npu/top/npu_output_pipeline.sv
../../rtl/npu/top/npu_matrix_engine.sv
../../rtl/npu/top/npu_operand_cache_bridge.sv
../../rtl/npu/top/npu_top.sv
../../rtl/common/compare/parallel_unsigned_compare.sv
../../rtl/common/compare/parallel_equal.sv
../../rtl/common/compare/parallel_unsigned_compare_leaf.sv
../../rtl/common/compare/add_equal_bit.sv
../../rtl/common/compare/add_equal_reduce.sv
../../rtl/common/arithmetic/parallel_prefix_high_group.sv
../../rtl/common/arithmetic/parallel_prefix_native_sums.sv
../../rtl/common/arithmetic/parallel_prefix_native_differences.sv
../../rtl/common/arithmetic/increment_equal_pair.sv
../../rtl/common/logic/onehot_mux_group.sv
../../rtl/common/compare/parallel_unsigned_compare_merge.sv
../../rtl/npu/zo/zo_lfsr.sv
../../rtl/npu/zo/zo_clz24.sv






