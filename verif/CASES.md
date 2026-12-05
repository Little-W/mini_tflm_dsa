# 验证用例目录与说明

本页汇总 `verif/` 中按验证对象分门别类保存的用例。每个模块目录的 `cases/` 子目录保存该模块的独立测试工程；已登记的统一入口见 [cases.json](cases.json)，由 [case_manager.py](case_manager.py) 执行。

## 组织方式

- `verif/<模块>/cases/<用例>/`：模块级与系统级测试工程，包含测试台、驱动、向量、参考数据及结果记录。
- `verif/monitors/support/`：共享观察器；`verif/support/models/`：共享 RAM/DDR 模型；`verif/support/`：通用路径与参考读取工具。
- `verif/reference_inputs/`：S16、池化、快照与 FIFO 的固定参考输入。
- `verif/adapters/`：单元测试适配器；`verif/tests/`：管理工具自身的单元测试。
- 所有编译、仿真与日志输出写入 `build/verification/`。

## 运行方式

```bash
make case-list
python3 verif/case_manager.py list --group conv
python3 verif/case_manager.py run conv.npu --verilator /path/to/verilator
python3 verif/case_manager.py results --case conv.npu
```

已登记用例总数：192。
未登记的独立测试工程保留在模块 `cases/` 目录中，供入口扩展和参考对照使用。

## 按模块分组的用例目录

### arithmetic（37 项）

公共算术与重量化运算：加法、比较、并行前缀、舍入、裁剪及量化参数通路。

已登记入口：`arithmetic.pe_dsp_boundary`、`arithmetic.requant_capacity`、`arithmetic.requant_lane`、`arithmetic.requant_matrix_16`、`arithmetic.requant_matrix_2`、`arithmetic.requant_multiplier_vcs`、`arithmetic.requant_multiplier_verilator`、`arithmetic.requant_nmsis_1`、`arithmetic.requant_nmsis_16`、`arithmetic.requant_nmsis_2`、`arithmetic.requant_nmsis_3`、`arithmetic.shared_requant_manager`、`arithmetic.software_rne`

独立测试工程：`add_equal`、`add_equal_late_carry`、`compare_leaf_preservation`、`compare_preservation`、`inferred_resource_arithmetic`、`parallel_equal`、`parallel_high_carry`、`parallel_prefix_add`、`parallel_prefix_dsp`、`parallel_prefix_grouped_unknowns`、`parallel_unsigned_compare`、`requant_bound_comparison`、`requant_command_length`、`requant_compute_lane`、`requant_control_selection`、`requant_dma_arithmetic`、`requant_group_buffer_asic`、`requant_group_buffer_memory`、`requant_group_buffer_npu`、`requant_input_stage`、`requant_load_completion`、`requant_parallel_prefix`、`requant_parameter_packing`、`requant_parameter_ports`、`requant_parameter_prepare`、`requant_parameter_read`、`requant_parameter_write`、`requant_pipeline`、`requant_rne`、`requant_shift_overflow`、`requant_tail_count`、`requant_time_share`、`resource_neutral_arithmetic`、`retained_arithmetic`、`unsigned_compare`、`unsigned_compare_split`、`unsigned_sum_le`

### asic（4 项）

ASIC 存储与标准单元资源核对，包含 SRAM 功能和面积检查。

已登记入口：`asic.memory_area_unit`、`asic.partition_sources_unit`、`asic.requant_storage_unit`

独立测试工程：`asic_memory_area`、`asic_profile`、`asic_regfile`、`standard_cell_resize`

### axi（5 项）

AXI 读取仲裁、复用及共享 RAM bank 的协议测试。

已登记入口：`axi.operator_ar_interval`、`axi.operator_output_dump`

独立测试工程：`axi_block_dma_arbiter`、`axi_dual_block_dma`、`axi_inferred_shared_ram_bank`、`axi_occupancy`、`axil_read_mux`

### cache（32 项）

卷积读缓存的请求、预取、命中、回绕及背压测试。

已登记入口：`cache.operand_bridge_vcs`、`cache.operand_bridge_verilator`、`cache.operand_read_width`、`cache.pipeline`、`cache.snapshot_protocol`、`cache.windowed`

独立测试工程：`cache_bram_reset`、`cache_completion_equal`、`cache_demand_lookup`、`cache_fill_range`、`cache_fill_selection`、`cache_idle_ready`、`cache_lookup_parallel`、`cache_lookup_timing`、`cache_match_timing`、`cache_metadata_storage`、`cache_metadata_write`、`cache_offer_parallel`、`cache_parallel_control`、`cache_pipeline`、`cache_prefetch_epoch`、`cache_prefetch_payload`、`cache_preview_valid`、`cache_queued_preview`、`cache_read_result`、`cache_receive_timing`、`cache_registered_compare`、`cache_request_qualification`、`cache_response_ready`、`cache_retire_decode`、`cache_select_launch`、`cache_snapshot_lookup`、`cache_storage`、`cache_structure`、`cache_throughput`、`cache_valid_lookup`、`cache_work_match`、`windowed_cache_timing`

### capacity（2 项）

容量与规划器检查，包含 RAW_ONLY、共享 bank 寄存器及规划缓存。

已登记入口：`capacity.axil_memory`、`capacity.bus_unit`、`capacity.ia_elaboration`、`capacity.memory_policy`、`capacity.planner_cache`、`capacity.planner_unit`、`capacity.raw_only`、`capacity.rv32_bridge`、`capacity.scored_planner`、`capacity.shared_axi_schedule`、`capacity.shared_registers`、`capacity.solver_unit`、`capacity.unit_suite`

独立测试工程：`capacity`、`planner`

### compute（36 项）

矩阵计算、内核调度、偏置地址及输出流水测试。

已登记入口：`compute.core`、`compute.core_same_cycle`、`compute.dip_array`、`compute.dip_weights`、`compute.matrix_layout`、`compute.matrix_layout_reuse`

独立测试工程：`compute_core`、`compute_output_pipeline`、`compute_rtl`、`kernel_address_state`、`kernel_admission_r25`、`kernel_asic_storage`、`kernel_boundary_groups`、`kernel_cached_compare`、`kernel_candidate_compare`、`kernel_candidate_fields`、`kernel_column_pairs`、`kernel_column_reduce`、`kernel_compare_stage`、`kernel_completion`、`kernel_control_depth`、`kernel_count_paths`、`kernel_descriptor_timing`、`kernel_eligibility`、`kernel_issue_timing`、`kernel_pending_counts`、`kernel_port_selection`、`kernel_prefetch`、`kernel_request_idle`、`kernel_request_state`、`kernel_row_address`、`kernel_row_assembly`、`kernel_row_feedback`、`kernel_row_storage`、`kernel_step_factor`、`kernel_traversal_depth`、`kernel_vivado150`、`matrix_bias_address`、`matrix_bias_storage`、`matrix_frame_complete`、`matrix_layout`、`pe_dsp_boundary`

### conv（66 项）

卷积前端、描述符、DMA、模型与回归算例，含完整 NPU 卷积数值检查。

已登记入口：`conv.capability`、`conv.completion_handshake`、`conv.cosim`、`conv.dma`、`conv.dma_cross_word`、`conv.dma_drain`、`conv.dma_npu`、`conv.driver`、`conv.frontend`、`conv.frontend_model`、`conv.frontend_paths`、`conv.frontend_span`、`conv.im2col_build_entrypoints`、`conv.im2col_elaboration`、`conv.metadata`、`conv.model_vectors`、`conv.npu`、`conv.ram_inference`、`conv.rank_cancel`、`conv.rank_concurrent`、`conv.rank_pipeline`、`conv.rank_stage`、`conv.rank_stage_cancel`、`conv.rank_stage_concurrent`、`conv.rank_window_bypass_vcs`、`conv.rank_window_bypass_verilator`、`conv.read_guard`、`conv.regression`、`conv.reuse`、`conv.soc_last_beat`、`conv.soc_performance`、`conv.soc_ram`、`conv.soc_ram_images`、`conv.span_handoff`、`conv.structural_chunk_mask`、`conv.structural_epoch`

独立测试工程：`conv_cosim`、`conv_descriptor_timing`、`conv_dma`、`conv_driver`、`conv_extent_depth`、`conv_frontend`、`conv_guard`、`conv_guard_page_merge`、`conv_models`、`conv_portable`、`conv_ram_inference`、`conv_regression`、`conv_replacement`、`conv_reuse`、`conv_soc_perf`、`conv_soc_ram`、`conv_stream_structure`、`descriptor_admission_late`、`descriptor_context_equivalence`、`descriptor_group_context`、`descriptor_output_admission`、`descriptor_position_context`、`descriptor_request_merge`、`descriptor_word_span`、`frontend_address_arithmetic`、`frontend_address_paths`、`frontend_arithmetic`、`frontend_byte_select`、`frontend_control_depth`、`frontend_control_paths`、`frontend_cost1_paths`、`frontend_decode_boundaries`、`frontend_delta_select`、`frontend_depth_timing`、`frontend_descriptor_bounds`、`frontend_descriptor_pipeline`、`frontend_div3`、`frontend_epoch_paths`、`frontend_group_feedback`、`frontend_group_range`、`frontend_group_step`、`frontend_ia_depth`、`frontend_incoming_depth`、`frontend_index_shift`、`frontend_lookahead`、`frontend_pending_select`、`frontend_pipeline`、`frontend_release_adder`、`frontend_release_prepare`、`frontend_release_shift`、`frontend_retire_prefix`、`frontend_retirement_groups`、`frontend_row_wrap`、`frontend_rtl_structure`、`frontend_runtime_coordinates`、`frontend_s8_offset`、`frontend_shape_register`、`frontend_state_selection`、`frontend_stream_depth`、`frontend_tile_input_depth`、`frontend_unused_groups`、`frontend_vivado150`、`frontend_window_timing`、`im2col_cache_config`、`reuse_shape_width`、`span_page_clip`

### dma（33 项）

DMA 中止、窗口合并、线性访问、跨页保护及响应顺序测试。

已登记入口：`dma.abort`、`dma.abort_boundary`、`dma.abort_reuse`、`dma.bias_integrity`、`dma.legacy`、`dma.linear_4k`、`dma.linear_context`、`dma.linear_write_4k`、`dma.page_guard`、`dma.page_guard_full`、`dma.read_arbiter`、`dma.read_permission`、`dma.shared`、`dma.window_coalesce`、`dma.window_coalesce_compare_vcs`、`dma.window_coalesce_compare_verilator`、`dma.window_ordered`、`dma.window_queue`

独立测试工程：`dma_abort`、`dma_abort_boundary`、`dma_byte_layout`、`dma_completion_share`、`dma_context_storage`、`dma_direct_offer`、`dma_finish_compare`、`dma_first_address`、`dma_follow_address`、`dma_follow_count`、`dma_image_admission`、`dma_parallel_length`、`dma_read_length`、`dma_read_length_depth`、`dma_read_permission`、`dma_read_ready`、`dma_register_buffer`、`dma_registered_error`、`dma_registered_issue`、`dma_resource_ready`、`dma_response_tag`、`dma_return_admission`、`dma_return_finish`、`dma_segment_address`、`dma_segment_depth`、`dma_simulation_compare`、`dma_source_layout`、`dma_unpack_simd`、`linear_column_groups`、`linear_dma_burst_length`、`linear_dma_pipeline`、`linear_dma_row_finish`、`linear_dma_write_selection`

### environment（11 项）

系统级环境测试，包含预读格式、预测器、请求选择及输出合并。

已登记入口：`environment.benchmark_helpers`、`environment.case_manager`、`environment.conv_output_paths`、`environment.diagnostic_review`、`environment.frontend_paths`、`environment.matrix_layout_paths`、`environment.rtl_observers`、`environment.rtl_observers_unit`、`environment.vector_reference`

独立测试工程：`lookahead_format`、`operand_flush_stage`、`predictor_block_round`、`predictor_borrow`、`public_accelerator_fairness`、`registered_vector_add`、`request_address_select`、`request_write_timing`、`softmax_output_depth`、`timing_examples`、`ws_output_coalesce`

### fpga（7 项）

FPGA 映射、DSP/ALU4、Vivado 板级时钟及 OpenSTA 分析。

已登记入口：`fpga.abc9_leaves`、`fpga.direct_connections`、`fpga.function_resources`

独立测试工程：`fpga_alu4_mapping`、`fpga_dsp_alu4`、`fpga_integration`、`fpga_mapping`、`fpga_mapping_cleanup`、`opensta_analysis`、`vivado_board_clock`

### ia（49 项）

输入缓存的加载、坐标、紧凑存储、复用及写入测试。

已登记入口：`ia.compact_capabilities`、`ia.compact_gemm`、`ia.compact_isolation`、`ia.coordinate_verilator`、`ia.shared`

独立测试工程：`ia_arbiter_request`、`ia_cache_selection`、`ia_column_depth`、`ia_compact`、`ia_compact_benchmark`、`ia_comparison_preservation`、`ia_completion_depth`、`ia_control_output_depth`、`ia_coordinate_groups`、`ia_data_ready_select`、`ia_extent_bram`、`ia_frame_rows`、`ia_lookup_capture`、`ia_masked_write_data`、`ia_optimization`、`ia_packed_add`、`ia_read_pipeline`、`ia_request_bounds`、`ia_request_lut`、`ia_request_stage`、`ia_reuse_admission`、`ia_row_step`、`ia_shared`、`ia_shared_write_stage`、`ia_slot_stage`、`ia_source_layout`、`ia_state_outputs`、`ia_step_product`、`ia_tag_storage`、`ia_tile_count`、`ia_timing`、`ia_write_admission`、`ia_write_extent`、`ia_write_layout`、`ia_write_nonempty`、`ia_write_output_depth`、`prefetch_coordinate`、`prefetch_coordinate_qualification`、`prefetch_dsp`、`prefetch_horizontal_carry`、`prefetch_wrap_depth`、`shared_ia_pairing`、`shared_ia_ps`、`shared_ram_access_depth`、`shared_ram_collision`、`shared_ram_final_enable`、`shared_read_write_qualification`、`shared_request_gate`、`shared_role_ram`

### performance（4 项）

算子性能测量支撑、调度参考、上传性能与时序算子回归。

已登记入口：`performance.axi64_compare`、`performance.cleanup_unit`、`performance.gemmini_generator`、`performance.gemmini_generator_default`、`performance.inputs_unit`、`performance.layer_unit`、`performance.operator_prepare`、`performance.operators`、`performance.quantization`、`performance.schedule`、`performance.storage_unit`、`performance.unit_suite`

独立测试工程：`gemmini_comparison`、`performance_analysis`、`timing_operator_regression`、`uploaded_performance`

### ps（55 项）

部分和缓存、编解码、FIFO、容量与帧管理测试。

已登记入口：`ps.bound`、`ps.bound_models`、`ps.buffer_replay`、`ps.capacity_formal`、`ps.capacity_limits`、`ps.capacity_runner_unit`、`ps.codec`、`ps.fifo_area_compare_vcs`、`ps.fifo_area_compare_verilator`、`ps.frame_store`、`ps.frame_store_force_raw`、`ps.literal_bound`、`ps.packed_shared`、`ps.raw_store`、`ps.raw_store_large`、`ps.shared_geometry`、`ps.shared_input_banks`、`ps.shared_npu`、`ps.shared_npu_generate`、`ps.shared_npu_generation_unit`、`ps.shared_npu_reuse`、`ps.soc_models`、`ps.soc_summary`、`ps.window_scheduler`、`ps.writeback_cyclic`

独立测试工程：`fifo_bank_depth`、`fifo_byte_rotation`、`fifo_coalesced_row`、`fifo_count_storage`、`fifo_last_beat`、`fifo_read_qualification`、`fifo_ready_threshold`、`fifo_release_selection`、`fifo_row_predicate`、`fifo_s16_pressure`、`fifo_tile_arithmetic`、`fifo_write_blocked`、`fifo_write_pointer`、`frame_address`、`frame_address_depth`、`frame_address_segments`、`frame_configuration_depth`、`frame_issue_completion`、`frame_row_tiles`、`oa_fifo_selection`、`oa_fifo_timing`、`oa_group_step`、`oa_initial_reuse`、`oa_writer`、`oa_writer_address`、`oa_writer_geometry`、`oa_writer_group_step`、`oa_writer_pipeline`、`oa_writer_ranges`、`oa_writer_row_count`、`ps_access_qualification`、`ps_allocation_registration`、`ps_bound`、`ps_buffer`、`ps_capacity_arithmetic`、`ps_capacity_limits`、`ps_capacity_shared`、`ps_capture_length`、`ps_channels`、`ps_column_tiles`、`ps_compression`、`ps_frame_capacity_select`、`ps_frame_ready`、`ps_frame_selection`、`ps_length_comparison`、`ps_prefetch_qualification`、`ps_raw_address`、`ps_raw_store`、`ps_read_selection`、`ps_replay_sync`、`ps_request_capacity`、`ps_request_ranges`、`ps_request_ready`、`ps_shared_read_control`、`ps_stream_capture`

### shared（39 项）

共享存储与通用支撑：IA/PS 共享 RAM、参考模块、依赖模型及路径工具。

已登记入口：`shared.ia_ps`、`shared.ia_ps_structure`、`shared.reference_sources`

独立测试工程：`common`、`common_area_opt`、`common_prefix_tree`、`config_onehot`、`dep_modules`、`dip_array`、`future_request`、`guard_read_qualification`、`is_bias_group_depth`、`is_output_coalesce`、`loader_subtrees`、`lut_dependencies`、`models`、`monitors`、`output_bias_advance`、`output_block_storage`、`output_capacity_depth`、`output_configuration`、`output_group_depth`、`output_reservation`、`output_timing`、`packed_extent`、`pipeline_overlap`、`reference_sources`、`regfile`、`retained_logic`、`row_wrap_depth`、`rtl_boolean_control`、`rtl_layout`、`rtl_state_cleanup`、`select_add`、`select_add_simd`、`storage_group_comparisons`、`stream_group_context`、`stream_hierarchy`、`write_page_address`、`write_page_compare`、`writeback_bus`、`writeback_cyclic`

### tflm（8 项）

TFLM 模型固件、NMSIS 运行时、Pico 算术及预配置模型测试。

已登记入口：`tflm.makefile_paths`、`tflm.memory_image`、`tflm.nmsis_runtime`、`tflm.prepared_dispatch`、`tflm.prepared_dispatch_ws`、`tflm.prepared_lifecycle`、`tflm.recheck_readonly`、`tflm.report_validation`、`tflm.reshape_allocator`、`tflm.reshape_kernel`、`tflm.s16_dispatch`、`tflm.softmax_dispatch`、`tflm.softmax_reference`、`tflm.window_checks`

独立测试工程：`model_benchmark`、`nmsis_runtime`、`pico_div_arithmetic`、`pico_memory_address`、`pico_operand_paths`、`pico_pc_arithmetic`、`pico_response`、`prepared_dispatch`

### top（43 项）

SoC 与 NPU 顶层测试：任务接收、准入、故障、中断及内存模型。

独立测试工程：`clock_start_request`、`controller_ps_ready`、`cpu_frontend`、`npu_abort_state`、`npu_admission`、`npu_admission_r22`、`npu_admission_r23`、`npu_control_timing`、`npu_fault_fanin`、`npu_registered_fault`、`npu_task_accept`、`npu_top`、`scheduler_candidate_exists`、`scheduler_column_depth`、`scheduler_command_outputs`、`scheduler_completion`、`scheduler_config_timing`、`scheduler_control`、`scheduler_cursor`、`scheduler_metadata`、`scheduler_opened_boundary`、`scheduler_prediction_depth`、`scheduler_pressure_state`、`scheduler_row_depth`、`scheduler_scan_selection`、`scheduler_shared_rows`、`soc_control_commit`、`soc_interconnect_depth`、`soc_interconnect_transactions`、`soc_interconnect_writes`、`soc_npu_irq`、`soc_pingpong`、`soc_pingpong_storage`、`soc_ram_bound`、`soc_ram_command`、`soc_ram_next_addr`、`soc_ram_page`、`soc_ram_prefix_groups`、`soc_read_selection`、`soc_rtl_optimization`、`soc_write_metadata`、`soc_write_ready`、`task_configuration`

### vector（121 项）

向量引擎测试：偏置、权重、窗口、池化、激活、舍入及写回。

已登记入口：`vector.cosim`、`vector.driver`、`vector.engine`、`vector.pe`、`vector.pool_reciprocal`、`vector.registers`、`vector.resource_types`、`vector.s16_accum_32bit`、`vector.s16_engine`、`vector.s16_parameter_guard`、`vector.s16_pool_unit`、`vector.s16_real_top`、`vector.s16_sources`、`vector.s16_vectors`、`vector.softmax_reference`、`vector.tflm_add`、`vector.tflm_add_prepared`、`vector.window_error`、`vector.window_error_shared_quant`

独立测试工程：`bias_bank_end`、`bias_bank_readiness`、`bias_cache_data`、`bias_control_depth`、`bias_frame_issue`、`bias_group_address`、`bias_group_index`、`bias_loader_range`、`bias_loader_reuse`、`bias_loader_sources`、`bias_mode_zero`、`bias_presence_ready`、`bias_range_arithmetic`、`bias_range_carry`、`bias_range_split`、`bias_read_depth`、`bias_read_qualification`、`bias_registered_residency`、`bias_residency_timing`、`bias_row_distance`、`bias_row_final_select`、`bias_scalar_word_match`、`bias_shared_arithmetic`、`bias_sram_storage`、`bias_vivado150`、`bias_zero_selection`、`s16_column_metadata`、`s16_output_selection`、`s16_top_status`、`vector_acc_read`、`vector_activation_clamp`、`vector_activation_stage`、`vector_activation_timing`、`vector_address_dsp`、`vector_arithmetic_depth`、`vector_arithmetic_domains`、`vector_banked_writeback`、`vector_bias_write`、`vector_boolean_logic`、`vector_checked_ranges`、`vector_config_ranges`、`vector_configuration_offer`、`vector_control_bounds`、`vector_control_datapath`、`vector_control_flags`、`vector_coordinate_bounds`、`vector_coordinate_update`、`vector_direct_subtracts`、`vector_dma_address`、`vector_engine`、`vector_engine_partition`、`vector_error_status`、`vector_extremum`、`vector_input_banks`、`vector_input_read`、`vector_input_rotation`、`vector_interval_bound`、`vector_medium_arithmetic`、`vector_narrow_compare`、`vector_offset_clamp`、`vector_offset_prefix3`、`vector_operand_store`、`vector_parallel_add`、`vector_parameter_row_end`、`vector_params`、`vector_pe_accumulator`、`vector_pe_b_select`、`vector_pe_dsp`、`vector_pe_result_select`、`vector_pool_receive`、`vector_pool_reciprocal`、`vector_position_pipeline`、`vector_quant_owner`、`vector_read_address_phase`、`vector_read_address_select`、`vector_reduce_dsp`、`vector_register_storage`、`vector_remaining_count`、`vector_request_boundary`、`vector_request_timing`、`vector_reservation`、`vector_result_sources`、`vector_round_carry`、`vector_round_pipeline`、`vector_round_prefix`、`vector_rounding_area`、`vector_scalar`、`vector_scalar_dsp_pair`、`vector_selected_adders`、`vector_selected_subtracts`、`vector_shared_epoch`、`vector_shared_mac`、`vector_shared_quant`、`vector_shared_store`、`vector_softmax`、`vector_softmax_normalize`、`vector_softmax_qualifier`、`vector_source_selection`、`vector_storage_qualification`、`vector_weight_pipeline`、`vector_weight_prefetch`、`vector_weight_qualification`、`vector_weight_rows`、`vector_window_bank_map`、`vector_window_completion`、`vector_window_control`、`vector_window_count`、`vector_window_supply`、`vector_window_write_bounds`、`vector_write_address`、`vector_writeback`、`vector_writeback_area`、`vector_writeback_index`、`vector_writeback_rotation`、`weight_prefetch`、`weight_switch`、`window_descriptor_stage`、`window_dma_grant`、`window_nonempty`、`window_queue`、`window_queue_prepare`

## 统计

- 独立测试工程目录：552 项，分布于 17 个模块。
- 已登记统一入口：192 项。
- 共享观察器、参考模型、参考输入及工具均位于 `verif/` 的共享目录，`test/` 已移除。
