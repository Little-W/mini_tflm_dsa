/* SPDX-License-Identifier: Apache-2.0 */
#ifndef DSA_S16_DRIVER_DRAFT_H
#define DSA_S16_DRIVER_DRAFT_H

#include <stddef.h>
#include <stdint.h>
#include "drivers/dsa_vector.h"

#ifdef __cplusplus
extern "C" {
#endif

/* 本文件是独立接口草案，当前正式设备尚未声明这些扩展能力。 */
#define DSA_S16_REG_CAPS_EXT 0x0f8u
#define DSA_S16_CAP_DEPTHWISE (1u << 0)
#define DSA_S16_CAP_POOL      (1u << 1)

typedef enum {
    DSA_S16_DEPTHWISE = 0,
    DSA_S16_AVERAGE_POOL = 1,
    DSA_S16_MAX_POOL = 2
} dsa_s16_operation_t;

typedef enum {
    DSA_S16_DTYPE_UNSPECIFIED = 0,
    DSA_S16_DTYPE_INT8 = 1,
    DSA_S16_DTYPE_INT16 = 2,
    DSA_S16_DTYPE_INT64 = 3
} dsa_s16_dtype_t;

typedef struct {
    dsa_s16_operation_t op;
    dsa_s16_dtype_t input_dtype, output_dtype, filter_dtype, bias_dtype;
    uint32_t batches, output_batches, input_h, input_w, input_c;
    uint32_t output_h, output_w, output_c, kernel_h, kernel_w, filter_c;
    uint32_t stride_h, stride_w, dilation_h, dilation_w, pad_top, pad_left;
    uint32_t depth_multiplier, bypass_cache;
    int32_t input_zero_point, filter_zero_point, output_zero_point;
    int32_t activation_min, activation_max;
    float input_scale, output_scale;
    const float *filter_scales;
    size_t filter_scale_count;
    const int32_t *multipliers, *shifts;
    const int64_t *bias_values;
    void *output_host;
    /* 以下地址是可供 DMA 使用的字节地址；bias 使用小端 INT64。
       调用者保证 host 指针与 DMA 地址指向同一数据，且执行期间数据稳定。 */
    uint64_t input_bus, filter_bus, bias_bus, output_bus, multiplier_bus, shift_bus;
    int memory_little_endian, memory_coherent;
} dsa_s16_request_t;

typedef struct {
    dsa_vector_config_t vector;
    uint32_t vector_op_word;
    uint32_t bias_element_bytes;
    uint64_t input_bytes, filter_bytes, bias_bytes, output_bytes, parameter_bytes;
} dsa_s16_plan_t;

/* 执行回调须明确区分未启动与已启动后失败。 */
#define DSA_S16_HW_SUCCESS 0
#define DSA_S16_HW_NOT_STARTED 1
#define DSA_S16_HW_RANGE_QUIESCED 2
#define DSA_S16_HW_FAILED (-1)

typedef struct {
    void *host;
    uint64_t bus,capacity;
} dsa_s16_scratch_t;

typedef struct {
    void *context;
    /* 仅对调用者已识别且支持未分配寄存器安全读取的设备置位。 */
    int recognized_device;
    int (*read_register)(void *context, uint32_t byte_address, uint32_t *value);
    /* SUCCESS 和 RANGE_QUIESCED 均须保证 DMA 已停止；未知状态返回 HW_FAILED。 */
    int (*execute_hardware)(void *context, const dsa_s16_request_t *request,
                            const dsa_s16_plan_t *plan);
    int (*execute_reference)(void *context, const dsa_s16_request_t *request);
    /* 非一致性缓存设备须完成发送前清理和成功完成后的结果失效。 */
    int (*prepare_dma)(void *context, const dsa_s16_request_t *request, const dsa_s16_plan_t *plan);
    int (*finish_dma)(void *context, const dsa_s16_request_t *request, const dsa_s16_plan_t *plan);
    /* 平台验证 CPU 指针与 DMA 地址对应同一隔离区域；失败时不保留分配。 */
    int (*allocate_scratch)(void *context,uint64_t bytes,dsa_s16_scratch_t *scratch);
    /* 成功表示缓存已处理且临时区可复用；失败时临时区保持占用。 */
    int (*release_scratch)(void *context);
    /* 成功须完成复制及正式输出所需缓存处理；失败时正式输出可能已部分改变。 */
    int (*commit_scratch)(void *context,const dsa_s16_request_t *request,
                          const dsa_s16_scratch_t *scratch,uint64_t bytes);
} dsa_s16_backend_t;

typedef enum {
    DSA_S16_REFERENCE_OK = 0,
    DSA_S16_HARDWARE_OK = 1,
    DSA_S16_REFERENCE_ERROR = -1,
    DSA_S16_HARDWARE_ERROR = -2,
    DSA_S16_ARGUMENT_ERROR = -3,
    DSA_S16_RANGE_ERROR = -4,
    DSA_S16_COMMIT_ERROR = -5,
    DSA_S16_CLEANUP_ERROR = -6,
    DSA_S16_COMMIT_ERROR_HELD = -7,
    DSA_S16_CLEANUP_AFTER_COMMIT = -8
} dsa_s16_result_t;

/* 不读取偏置或逐通道量化值；返回1时才写出完整 plan。 */
int dsa_s16_prepare(const dsa_s16_request_t *request, const dsa_s16_backend_t *backend,
                    dsa_s16_plan_t *plan);
/* 硬件状态未知时保留临时输出，由调用者确认 DMA 停止后释放。 */
dsa_s16_result_t dsa_s16_dispatch(const dsa_s16_request_t *request,
                                   const dsa_s16_backend_t *backend);
#ifdef __cplusplus
}
#endif
#endif
