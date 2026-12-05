/* SPDX-License-Identifier: Apache-2.0 */
#ifndef DSA_S16_NMSIS_ADAPTER_H
#define DSA_S16_NMSIS_ADAPTER_H
#include "s16_driver.h"
#ifdef __cplusplus
extern "C" {
#endif
/* 以下检查读取偏置和量化数组；调用前须取得相应缓冲区的排他保护。 */
/* 检查完整 Q31 运算是否与当前 NMSIS INT16 路径一致。 */
int dsa_s16_nmsis_compatible(const dsa_s16_request_t *request);
/* 用于具备完整 NMSIS Q15 数值规则的硬件；仍须检查设备能力和其他配置。 */
int dsa_s16_nmsis_native_range_valid(const dsa_s16_request_t *request);
/* DW_S16 能力位表示硬件实现完整 NMSIS 数值规则；不适用时调用现有软件函数。 */
dsa_s16_result_t dsa_s16_nmsis_dispatch(const dsa_s16_request_t *request,
                                         const dsa_s16_backend_t *backend);
/* 将本目录的执行计划交给隔离副本中的正式向量驱动。 */
int dsa_s16_formal_execute(void *context,const dsa_s16_request_t *request,
                           const dsa_s16_plan_t *plan);
#ifdef __cplusplus
}
#endif
#endif
