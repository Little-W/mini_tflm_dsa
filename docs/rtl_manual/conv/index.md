# 卷积模块文档索引

[返回卷积总览](../conv.md)

各分组沿用 RTL 源文件所在目录；每项链接到对应模块的功能、时序与逐信号接口。

## im2col 原理示意

- [输入图像与展开矩阵的索引示例](conv_im2col_frontend.md#输入图像与展开矩阵)
- [p、q 解码与 NHWC 字节地址](conv_im2col_geometry.md#坐标与地址计算)
- [缓存字、填充与分块输出](conv_im2col_stream.md#缓存字填充与分块输出)

## `rtl/npu/conv`

- [`registered_multiplier_s32`](registered_multiplier_s32.md)

## `rtl/npu/conv/axi_read`

- [`conv_axi_read_guard`](conv_axi_read_guard.md)
- [`conv_axi_read_mux`](conv_axi_read_mux.md)
- [`conv_axi_span_reader`](conv_axi_span_reader.md)

## `rtl/npu/conv/im2col`

- [`conv_im2col_frontend`](conv_im2col_frontend.md)

## `rtl/npu/conv/im2col/descriptor`

- [`conv_im2col_descriptor`](conv_im2col_descriptor.md)

## `rtl/npu/conv/im2col/descriptor/address`

- [`conv_descriptor_addresses`](conv_descriptor_addresses.md)
- [`conv_descriptor_read_state`](conv_descriptor_read_state.md)
- [`conv_descriptor_word_span`](conv_descriptor_word_span.md)
- [`conv_descriptor_word_status`](conv_descriptor_word_status.md)

## `rtl/npu/conv/im2col/descriptor/admission`

- [`conv_descriptor_output_accept`](conv_descriptor_output_accept.md)
- [`conv_descriptor_phase_context`](conv_descriptor_phase_context.md)
- [`conv_descriptor_run_admission`](conv_descriptor_run_admission.md)
- [`conv_descriptor_static_ready`](conv_descriptor_static_ready.md)
- [`conv_im2col_admission`](conv_im2col_admission.md)
- [`conv_im2col_descriptor_state`](conv_im2col_descriptor_state.md)

## `rtl/npu/conv/im2col/descriptor/commit`

- [`conv_descriptor_add`](conv_descriptor_add.md)
- [`conv_descriptor_address_add`](conv_descriptor_address_add.md)
- [`conv_descriptor_commit`](conv_descriptor_commit.md)
- [`conv_descriptor_group_steps`](conv_descriptor_group_steps.md)
- [`conv_descriptor_padding_select`](conv_descriptor_padding_select.md)
- [`conv_descriptor_prepared_address`](conv_descriptor_prepared_address.md)
- [`conv_kernel_step_equal`](conv_kernel_step_equal.md)

## `rtl/npu/conv/im2col/descriptor/range`

- [`conv_descriptor_position`](conv_descriptor_position.md)
- [`conv_descriptor_qualify`](conv_descriptor_qualify.md)
- [`conv_descriptor_window_target`](conv_descriptor_window_target.md)

## `rtl/npu/conv/im2col/descriptor/range/bounds`

- [`conv_descriptor_bounds`](conv_descriptor_bounds.md)
- [`conv_descriptor_extent`](conv_descriptor_extent.md)
- [`conv_descriptor_group_fits`](conv_descriptor_group_fits.md)
- [`conv_descriptor_row_range_result`](conv_descriptor_row_range_result.md)

## `rtl/npu/conv/im2col/geometry`

- [`conv_group_base_address`](conv_group_base_address.md)
- [`conv_history_row_increment`](conv_history_row_increment.md)
- [`conv_history_wrap_select`](conv_history_wrap_select.md)
- [`conv_im2col_geometry`](conv_im2col_geometry.md)
- [`conv_im2col_wrap_state`](conv_im2col_wrap_state.md)
- [`conv_im2col_wrap_update_select`](conv_im2col_wrap_update_select.md)
- [`conv_output_width_nonzero`](conv_output_width_nonzero.md)
- [`conv_word_address_match`](conv_word_address_match.md)

## `rtl/npu/conv/im2col/geometry/coordinate_range`

- [`conv_coordinate_range`](conv_coordinate_range.md)
- [`conv_coordinate_range_result`](conv_coordinate_range_result.md)

## `rtl/npu/conv/im2col/geometry/stream_epoch`

- [`conv_stream_epoch_carry_bit`](conv_stream_epoch_carry_bit.md)
- [`conv_stream_epoch_increment`](conv_stream_epoch_increment.md)
- [`conv_stream_epoch_low_carry`](conv_stream_epoch_low_carry.md)
- [`conv_stream_epoch_sum`](conv_stream_epoch_sum.md)

## `rtl/npu/conv/im2col/shared`

- [`conv_coordinate_step`](conv_coordinate_step.md)
- [`conv_full_address_add`](conv_full_address_add.md)

## `rtl/npu/conv/im2col/stream`

- [`conv_im2col_stream`](conv_im2col_stream.md)

## `rtl/npu/conv/tile_path`

- [`conv_ia_tile_path`](conv_ia_tile_path.md)
- [`conv_ia_write_adapter`](conv_ia_write_adapter.md)

## `rtl/npu/conv/vector`

- [`vector_config_check`](vector_config_check.md)
- [`vector_engine`](vector_engine.md)
- [`vector_pe`](vector_pe.md)
- [`vector_reduce_alu`](vector_reduce_alu.md)
- [`vector_round_shift`](vector_round_shift.md)
- [`vector_scalar_multiplier`](vector_scalar_multiplier.md)

## `rtl/npu/conv/vector/activation`

- [`vector_activation_clamp`](vector_activation_clamp.md)
- [`vector_activation_stage`](vector_activation_stage.md)

## `rtl/npu/conv/vector/softmax`

- [`vector_softmax`](vector_softmax.md)
- [`vector_softmax_accumulator`](vector_softmax_accumulator.md)

## `rtl/npu/conv/vector/writeback`

- [`vector_banked_writeback`](vector_banked_writeback.md)
- [`vector_writeback`](vector_writeback.md)
