# 输入、权重与偏置加载器

本章依据 `rtl/npu/loaders` 当前源文件和 `npu_matrix_engine` 中的实例连接编写。`SIZE` 表示矩阵块边长，`REG_WIDTH` 表示配置与地址位宽，`COUNT_WIDTH` 表示遍历计数位宽；具体值由实例参数决定。三个加载器共用外部块 DMA，各自生成读取描述符并接收返回数据。各分册架构图展示主要数据与控制方向。

## 分册目录

各功能分册介绍模块组成、行为、时序和架构图；端口分册逐项列出方向、位宽、数组维度及具体作用。

| 分册 | 功能与时序 | 完整端口表 |
|---|---|---|
| 输入激活加载器 | [ia.md](loaders/ia.md) | [ia-ports.md](loaders/ia-ports.md) |
| 权重加载器 | [kernel.md](loaders/kernel.md) | [kernel-ports.md](loaders/kernel-ports.md) |
| 偏置加载器 | [bias.md](loaders/bias.md) | [bias-ports.md](loaders/bias-ports.md) |

## 模块索引

### 输入激活加载器

- [ia_ordered_coordinate](loaders/ia-ports.md#ia_ordered_coordinate)
- [ia_ordered_coordinate_equal](loaders/ia-ports.md#ia_ordered_coordinate_equal)
- [ia_ordered_coordinate_same](loaders/ia-ports.md#ia_ordered_coordinate_same)
- [ia_ordered_coordinate_update](loaders/ia-ports.md#ia_ordered_coordinate_update)
- [ia_address_add](loaders/ia-ports.md#ia_address_add)
- [ia_buffer_wrapper](loaders/ia-ports.md#ia_buffer_wrapper)
- [ia_burst_decrement](loaders/ia-ports.md#ia_burst_decrement)
- [ia_completion_select](loaders/ia-ports.md#ia_completion_select)
- [ia_data_ready_select](loaders/ia-ports.md#ia_data_ready_select)
- [ia_loader](loaders/ia-ports.md#ia_loader)
- [ia_loader_cache_mgr](loaders/ia-ports.md#ia_loader_cache_mgr)
- [ia_loader_ctrl](loaders/ia-ports.md#ia_loader_ctrl)
- [ia_row_step_register](loaders/ia-ports.md#ia_row_step_register)

### 权重加载器

- [kernel_count_compare](loaders/kernel-ports.md#kernel_count_compare)
- [kernel_count_increment](loaders/kernel-ports.md#kernel_count_increment)
- [kernel_count_next_reaches](loaders/kernel-ports.md#kernel_count_next_reaches)
- [kernel_traversal_count](loaders/kernel-ports.md#kernel_traversal_count)
- [kernel_burst_encode](loaders/kernel-ports.md#kernel_burst_encode)
- [kernel_candidate_equal](loaders/kernel-ports.md#kernel_candidate_equal)
- [kernel_column_position](loaders/kernel-ports.md#kernel_column_position)
- [kernel_column_select4](loaders/kernel-ports.md#kernel_column_select4)
- [kernel_completion_check](loaders/kernel-ports.md#kernel_completion_check)
- [kernel_group_step](loaders/kernel-ports.md#kernel_group_step)
- [kernel_loader](loaders/kernel-ports.md#kernel_loader)
- [kernel_loader_buffer](loaders/kernel-ports.md#kernel_loader_buffer)
- [kernel_loader_ctrl](loaders/kernel-ports.md#kernel_loader_ctrl)
- [kernel_request_idle](loaders/kernel-ports.md#kernel_request_idle)

### 偏置加载器

- [bias_bank_readiness](loaders/bias-ports.md#bias_bank_readiness)
- [bias_loader](loaders/bias-ports.md#bias_loader)
- [bias_loader_buffer](loaders/bias-ports.md#bias_loader_buffer)
- [bias_loader_ctrl](loaders/bias-ports.md#bias_loader_ctrl)
- [bias_read_enable_select](loaders/bias-ports.md#bias_read_enable_select)
- [bias_request_end_compare](loaders/bias-ports.md#bias_request_end_compare)
- [bias_resident_qualify](loaders/bias-ports.md#bias_resident_qualify)
- [bias_scalar_word_match](loaders/bias-ports.md#bias_scalar_word_match)
