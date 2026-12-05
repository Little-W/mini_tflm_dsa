/* SPDX-License-Identifier: Apache-2.0 */
#ifndef DSA_S16_NMSIS_BIND_H
#define DSA_S16_NMSIS_BIND_H
#include "s16_driver.h"
#include "riscv_nn_types.h"
#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    float input_scale,output_scale;
    const float *filter_scales;
    size_t filter_scale_count;
    /* 调用者须检查所有权重量化零点；仅全部为零时填写零。 */
    int32_t input_zero_point,output_zero_point,filter_zero_point;
    int memory_little_endian,memory_coherent;
    void *context;
    uint64_t (*bus_address)(void *context,const void *host_address);
} dsa_s16_nmsis_metadata_t;

/* 使用 TFLM 包装层已有的 NMSIS 参数构建请求，失败时保持输出不变。 */
int dsa_s16_bind_nmsis_depthwise(dsa_s16_request_t *request,
    const nmsis_nn_dw_conv_params *params,const nmsis_nn_per_channel_quant_params *quant,
    const nmsis_nn_dims *input_dims,const int16_t *input,
    const nmsis_nn_dims *filter_dims,const int8_t *filter,const int64_t *bias,
    const nmsis_nn_dims *output_dims,int16_t *output,const dsa_s16_nmsis_metadata_t *metadata);
#ifdef __cplusplus
}
#endif
#endif
