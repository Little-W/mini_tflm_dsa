# 卷积模块文档索引

[返回卷积总览](../conv.md)

各分组沿用 RTL 源文件所在目录结构；核心主模块保持独立页面，同类小型子模块已按功能域归并至对应汇总页，点击各项即可通过锚点直达该模块的功能、时序与逐信号接口说明。

## im2col 原理示意

- [输入图像与展开矩阵的索引示例](conv_im2col_frontend.md#输入图像与展开矩阵)
- [p、q 解码与 NHWC 字节地址](conv_im2col_geometry.md#坐标与地址计算)
- [缓存字、填充与分块输出](conv_im2col_stream.md#缓存字填充与分块输出)

## `rtl/npu/conv`

- [`registered_multiplier_s32`](vector_submodules.md#registered_multiplier_s32)

## `rtl/npu/conv/axi_read`

- [`conv_axi_read_guard`](axi_read.md#conv_axi_read_guard)
- [`conv_axi_read_mux`](axi_read.md#conv_axi_read_mux)
- [`conv_axi_span_reader`](axi_read.md#conv_axi_span_reader)

## `rtl/npu/conv/im2col`

- [`conv_im2col_frontend`](conv_im2col_frontend.md)

## `rtl/npu/conv/im2col/descriptor`

- [`conv_im2col_descriptor`](conv_im2col_descriptor.md)

## `rtl/npu/conv/im2col/descriptor/address`

- [`conv_descriptor_addresses`](descriptor_address.md#conv_descriptor_addresses)
- [`conv_descriptor_read_state`](descriptor_address.md#conv_descriptor_read_state)
- [`conv_descriptor_word_span`](descriptor_address.md#conv_descriptor_word_span)
- [`conv_descriptor_word_status`](descriptor_address.md#conv_descriptor_word_status)

## `rtl/npu/conv/im2col/descriptor/admission`

- [`conv_descriptor_output_accept`](descriptor_admission.md#conv_descriptor_output_accept)
- [`conv_descriptor_phase_context`](descriptor_admission.md#conv_descriptor_phase_context)
- [`conv_descriptor_run_admission`](descriptor_admission.md#conv_descriptor_run_admission)
- [`conv_descriptor_static_ready`](descriptor_admission.md#conv_descriptor_static_ready)
- [`conv_im2col_admission`](descriptor_admission.md#conv_im2col_admission)
- [`conv_im2col_descriptor_state`](descriptor_admission.md#conv_im2col_descriptor_state)

## `rtl/npu/conv/im2col/descriptor/commit`

- [`conv_descriptor_add`](descriptor_commit.md#conv_descriptor_add)
- [`conv_descriptor_address_add`](descriptor_commit.md#conv_descriptor_address_add)
- [`conv_descriptor_commit`](descriptor_commit.md#conv_descriptor_commit)
- [`conv_descriptor_group_steps`](descriptor_commit.md#conv_descriptor_group_steps)
- [`conv_descriptor_padding_select`](descriptor_commit.md#conv_descriptor_padding_select)
- [`conv_descriptor_prepared_address`](descriptor_commit.md#conv_descriptor_prepared_address)
- [`conv_kernel_step_equal`](descriptor_commit.md#conv_kernel_step_equal)

## `rtl/npu/conv/im2col/descriptor/range`

- [`conv_descriptor_position`](descriptor_range.md#conv_descriptor_position)
- [`conv_descriptor_qualify`](descriptor_range.md#conv_descriptor_qualify)
- [`conv_descriptor_window_target`](descriptor_range.md#conv_descriptor_window_target)

## `rtl/npu/conv/im2col/descriptor/range/bounds`

- [`conv_descriptor_bounds`](descriptor_range.md#conv_descriptor_bounds)
- [`conv_descriptor_extent`](descriptor_range.md#conv_descriptor_extent)
- [`conv_descriptor_group_fits`](descriptor_range.md#conv_descriptor_group_fits)
- [`conv_descriptor_row_range_result`](descriptor_range.md#conv_descriptor_row_range_result)

## `rtl/npu/conv/im2col/geometry`

- [`conv_group_base_address`](geometry_helpers.md#conv_group_base_address)
- [`conv_history_row_increment`](geometry_helpers.md#conv_history_row_increment)
- [`conv_history_wrap_select`](geometry_helpers.md#conv_history_wrap_select)
- [`conv_im2col_geometry`](conv_im2col_geometry.md)
- [`conv_im2col_wrap_state`](geometry_helpers.md#conv_im2col_wrap_state)
- [`conv_im2col_wrap_update_select`](geometry_helpers.md#conv_im2col_wrap_update_select)
- [`conv_output_width_nonzero`](geometry_helpers.md#conv_output_width_nonzero)
- [`conv_word_address_match`](geometry_helpers.md#conv_word_address_match)

## `rtl/npu/conv/im2col/geometry/coordinate_range`

- [`conv_coordinate_range`](geometry_helpers.md#conv_coordinate_range)
- [`conv_coordinate_range_result`](geometry_helpers.md#conv_coordinate_range_result)

## `rtl/npu/conv/im2col/geometry/stream_epoch`

- [`conv_stream_epoch_carry_bit`](stream_epoch.md#conv_stream_epoch_carry_bit)
- [`conv_stream_epoch_increment`](stream_epoch.md#conv_stream_epoch_increment)
- [`conv_stream_epoch_low_carry`](stream_epoch.md#conv_stream_epoch_low_carry)
- [`conv_stream_epoch_sum`](stream_epoch.md#conv_stream_epoch_sum)

## `rtl/npu/conv/im2col/shared`

- [`conv_coordinate_step`](geometry_helpers.md#conv_coordinate_step)
- [`conv_full_address_add`](geometry_helpers.md#conv_full_address_add)

## `rtl/npu/conv/im2col/stream`

- [`conv_im2col_stream`](conv_im2col_stream.md)

## `rtl/npu/conv/tile_path`

- [`conv_ia_tile_path`](tile_path.md#conv_ia_tile_path)
- [`conv_ia_write_adapter`](tile_path.md#conv_ia_write_adapter)

## `rtl/npu/conv/vector`

- [`vector_config_check`](vector_submodules.md#vector_config_check)
- [`vector_engine`](vector_submodules.md#vector_engine)
- [`vector_pe`](vector_submodules.md#vector_pe)
- [`vector_reduce_alu`](vector_submodules.md#vector_reduce_alu)
- [`vector_round_shift`](vector_submodules.md#vector_round_shift)
- [`vector_scalar_multiplier`](vector_submodules.md#vector_scalar_multiplier)

## `rtl/npu/conv/vector/activation`

- [`vector_activation_clamp`](vector_submodules.md#vector_activation_clamp)
- [`vector_activation_stage`](vector_submodules.md#vector_activation_stage)

## `rtl/npu/conv/vector/softmax`

- [`vector_softmax`](vector_submodules.md#vector_softmax)
- [`vector_softmax_accumulator`](vector_submodules.md#vector_softmax_accumulator)

## `rtl/npu/conv/vector/writeback`

- [`vector_banked_writeback`](vector_submodules.md#vector_banked_writeback)
- [`vector_writeback`](vector_submodules.md#vector_writeback)
