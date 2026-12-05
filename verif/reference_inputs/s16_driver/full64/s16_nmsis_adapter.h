/* SPDX-License-Identifier: Apache-2.0 */
#ifndef DSA_S16_NMSIS_ADAPTER_H
#define DSA_S16_NMSIS_ADAPTER_H
#include "s16_driver.h"
#ifdef __cplusplus
extern "C" {
#endif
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
