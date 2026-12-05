/* SPDX-License-Identifier: Apache-2.0 */
#include "formal_candidate/dsa_accel.h"
#include "s16_nmsis_adapter.h"

dsa_s16_result_t dsa_s16_nmsis_dispatch(const dsa_s16_request_t *r,const dsa_s16_backend_t *b)
{
    return dsa_s16_dispatch(r,b);
}

int dsa_s16_formal_execute(void *context,const dsa_s16_request_t *request,const dsa_s16_plan_t *plan)
{
    uint32_t status;int started=0;
    (void)context;(void)request;
    status=dsa_vector_execute_marked(&plan->vector,&started);
    if (status==DSA_SUCCESS) return DSA_S16_HW_SUCCESS;
    if (!started) return DSA_S16_HW_NOT_STARTED;
#if defined(DSA_S16_VALIDATED_STATUS_114) && DSA_S16_VALIDATED_STATUS_114
    /* 仅在状态字段及其保持、排空和错误优先级已通过系统验证后启用。 */
    if (status==3u) {
        const uint32_t bits=dsa_reg_read(NPU_REG_VECTOR_S16_STATUS);
        const uint32_t required=DSA_VECTOR_S16_STATUS_VALID | DSA_VECTOR_S16_STATUS_RANGE |
                                DSA_VECTOR_S16_STATUS_DRAINED;
        if ((bits & (required | DSA_VECTOR_S16_STATUS_FAULT | DSA_VECTOR_S16_STATUS_ABORT))==required)
            return DSA_S16_HW_RANGE_QUIESCED;
    }
#endif
    return DSA_S16_HW_FAILED;
}
