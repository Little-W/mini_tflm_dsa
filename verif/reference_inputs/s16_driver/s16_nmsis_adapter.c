/* SPDX-License-Identifier: Apache-2.0 */
#include "formal_candidate/dsa_accel.h"
#include "s16_nmsis_adapter.h"
#include <limits.h>

static int nmsis_range_valid(const dsa_s16_request_t *r,int require_q15_exact)
{
    uint64_t taps,bound;
    const int64_t maximum=(INT64_C(1)<<47)-1,minimum=-(INT64_C(1)<<47);
    if (!r) return 0;
    if (r->op!=DSA_S16_DEPTHWISE) return 1;
    if (!r->multipliers || !r->shifts || !r->output_c || r->output_c>UINT16_MAX ||
        !r->kernel_h || !r->kernel_w || r->kernel_h>UINT16_MAX || r->kernel_w>UINT16_MAX ||
        ((uintptr_t)r->multipliers & 3u) || ((uintptr_t)r->shifts & 3u) ||
        (r->bias_bus && (!r->bias_values || ((uintptr_t)r->bias_values & 7u)))) return 0;
    taps=(uint64_t)r->kernel_h*r->kernel_w;
    bound=taps*UINT64_C(32768)*128;
    if (bound>(uint64_t)maximum) return 0;
    for (uint32_t i=0;i<r->output_c;++i) {
        if (r->multipliers[i]<0 || r->shifts[i]<-31 || r->shifts[i]>7) return 0;
        /* 完整 Q31 硬件仅在乘数可精确表示为 Q15 时与 NMSIS 保持一致。 */
        if (require_q15_exact && ((r->multipliers[i]&0xffff) ||
            r->multipliers[i]>(INT32_C(32767)<<16))) return 0;
        if (r->bias_bus && (r->bias_values[i]<minimum+(int64_t)bound ||
                            r->bias_values[i]>maximum-(int64_t)bound)) return 0;
    }
    return 1;
}

int dsa_s16_nmsis_compatible(const dsa_s16_request_t *r)
{
    return nmsis_range_valid(r,1);
}

int dsa_s16_nmsis_native_range_valid(const dsa_s16_request_t *r)
{
    return nmsis_range_valid(r,0);
}

dsa_s16_result_t dsa_s16_nmsis_dispatch(const dsa_s16_request_t *r,const dsa_s16_backend_t *b)
{
    return dsa_s16_dispatch_checked(r,b,dsa_s16_nmsis_native_range_valid);
}

int dsa_s16_formal_execute(void *context,const dsa_s16_request_t *request,const dsa_s16_plan_t *plan)
{
    uint32_t status;int started=0;
    (void)context;(void)request;
    status=dsa_vector_execute_marked(&plan->vector,&started);
    if (status==DSA_SUCCESS) return DSA_S16_HW_SUCCESS;
    if (!started) return DSA_S16_HW_NOT_STARTED;
    return DSA_S16_HW_FAILED;
}
