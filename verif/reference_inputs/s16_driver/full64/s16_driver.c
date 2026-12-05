/* SPDX-License-Identifier: Apache-2.0 */
#include "s16_driver.h"
#include <limits.h>
#include <math.h>
#include <string.h>

static int dim_ok(uint32_t v) { return v != 0 && v <= UINT16_MAX; }
static int native_little_endian(void)
{
    const uint16_t value=1;
    return *(const unsigned char *)&value == 1;
}
static int span_ok(uint64_t base, uint64_t bytes, uint64_t alignment)
{
    return base != 0 && bytes != 0 && (base & (alignment-1)) == 0 &&
           base < (UINT64_C(1)<<32) && bytes < (UINT64_C(1)<<32) &&
           base + bytes < (UINT64_C(1)<<32);
}
static int disjoint(uint64_t a, uint64_t a_bytes, uint64_t b, uint64_t b_bytes)
{
    return a+a_bytes <= b || b+b_bytes <= a;
}
static int valid_pool_window(const dsa_s16_request_t *r)
{
    uint64_t last_y=(uint64_t)(r->output_h-1)*r->stride_h;
    uint64_t last_x=(uint64_t)(r->output_w-1)*r->stride_w;
    return r->pad_top<r->kernel_h && r->pad_left<r->kernel_w &&
           last_y < (uint64_t)r->input_h+r->pad_top &&
           last_x < (uint64_t)r->input_w+r->pad_left;
}

int dsa_s16_prepare(const dsa_s16_request_t *r, const dsa_s16_backend_t *b,
                    dsa_s16_plan_t *result)
{
    dsa_s16_plan_t p;
    uint32_t legacy_caps, ext_caps, pool_limit=0, needed;
    uint64_t taps, input_bytes, output_bytes, filter_bytes=0, parameter_bytes=0, bias_bytes=0;
    if (!r || !b || !result || !b->recognized_device || !b->read_register) return 0;
    if (!r->memory_coherent && (!b->prepare_dma || !b->finish_dma)) return 0;
    if (r->op!=DSA_S16_DEPTHWISE && r->op!=DSA_S16_AVERAGE_POOL && r->op!=DSA_S16_MAX_POOL) return 0;
    if (r->input_dtype!=DSA_S16_DTYPE_INT16 || r->output_dtype!=DSA_S16_DTYPE_INT16) return 0;
    if (!dim_ok(r->input_h) || !dim_ok(r->input_w) || !dim_ok(r->input_c) ||
        !dim_ok(r->output_h) || !dim_ok(r->output_w) || !dim_ok(r->output_c) ||
        !dim_ok(r->kernel_h) || !dim_ok(r->kernel_w) || !dim_ok(r->stride_h) ||
        !dim_ok(r->stride_w) || !dim_ok(r->dilation_h) || !dim_ok(r->dilation_w) ||
        r->batches!=1 || r->output_batches!=1 || r->pad_top>UINT16_MAX || r->pad_left>UINT16_MAX ||
        r->activation_min<INT16_MIN || r->activation_max>INT16_MAX || r->activation_min>r->activation_max ||
        !isfinite(r->input_scale) || !isfinite(r->output_scale) || r->input_scale<=0 || r->output_scale<=0 ||
        !r->memory_little_endian || !native_little_endian() || r->bypass_cache>1) return 0;
    taps=(uint64_t)r->kernel_h*r->kernel_w;
    input_bytes=(uint64_t)r->input_h*r->input_w*r->input_c*2;
    output_bytes=(uint64_t)r->output_h*r->output_w*r->output_c*2;
    if (!span_ok(r->input_bus,input_bytes,2) || !span_ok(r->output_bus,output_bytes,2) ||
        !disjoint(r->input_bus,input_bytes,r->output_bus,output_bytes)) return 0;
    if (b->read_register(b->context,NPU_REG_VECTOR_CAPS,&legacy_caps)!=0 ||
        (legacy_caps>>24)!=DSA_VECTOR_CAP_VERSION ||
        b->read_register(b->context,DSA_S16_REG_CAPS_EXT,&ext_caps)!=0) return 0;
    needed=r->op==DSA_S16_DEPTHWISE ? DSA_S16_CAP_DEPTHWISE : DSA_S16_CAP_POOL;
    if (!(ext_caps & needed)) return 0;
    if (r->op==DSA_S16_DEPTHWISE) {
        if (!(legacy_caps & DSA_VECTOR_CAP_DW_S8) || taps > ((legacy_caps>>16)&0xffu) ||
            r->depth_multiplier!=1 || r->input_c!=r->output_c || r->filter_c!=r->output_c ||
            r->filter_dtype!=DSA_S16_DTYPE_INT8 || (r->bias_bus && r->bias_dtype!=DSA_S16_DTYPE_INT64) ||
            r->input_zero_point!=0 || r->filter_zero_point!=0 || r->output_zero_point!=0 ||
            !r->multipliers || !r->shifts || !r->filter_scales ||
            ((uintptr_t)r->multipliers & 3u) || ((uintptr_t)r->shifts & 3u) || ((uintptr_t)r->filter_scales & 3u) ||
            (r->filter_scale_count!=1 && r->filter_scale_count!=r->output_c)) return 0;
        filter_bytes=taps*r->output_c; parameter_bytes=(uint64_t)r->output_c*4;
        if (!span_ok(r->filter_bus,filter_bytes,1) || !span_ok(r->multiplier_bus,parameter_bytes,4) ||
            !span_ok(r->shift_bus,parameter_bytes,4) ||
            !disjoint(r->filter_bus,filter_bytes,r->output_bus,output_bytes) ||
            !disjoint(r->multiplier_bus,parameter_bytes,r->output_bus,output_bytes) ||
            !disjoint(r->shift_bus,parameter_bytes,r->output_bus,output_bytes)) return 0;
        if (r->bias_bus) {
            bias_bytes=(uint64_t)r->output_c*8;
            if (!r->bias_values || ((uintptr_t)r->bias_values & 7u) || !span_ok(r->bias_bus,bias_bytes,8) ||
                !disjoint(r->bias_bus,bias_bytes,r->output_bus,output_bytes)) return 0;
        }
    } else {
        if (!(legacy_caps & DSA_VECTOR_CAP_POOL_S8) || r->input_c!=r->output_c ||
            r->input_zero_point<INT16_MIN || r->input_zero_point>INT16_MAX ||
            r->input_zero_point!=r->output_zero_point ||
            fabs((double)r->input_scale-(double)r->output_scale)>1.0e-6 ||
            r->dilation_h!=1 || r->dilation_w!=1 || !valid_pool_window(r) ||
            b->read_register(b->context,NPU_REG_POOL_MAX_TAPS,&pool_limit)!=0 ||
            pool_limit==0 || taps>pool_limit || taps>UINT16_MAX) return 0;
    }
    memset(&p,0,sizeof(p));
    p.vector.operation=r->op==DSA_S16_DEPTHWISE ? DSA_VECTOR_OP_DW_S8 :
        r->op==DSA_S16_AVERAGE_POOL ? DSA_VECTOR_OP_AVGPOOL_S8 : DSA_VECTOR_OP_MAXPOOL_S8;
    p.vector.vector_s16=1;
    p.vector_op_word=p.vector.operation | DSA_VECTOR_VECTOR_S16;
    p.vector.input_base=(uint32_t)r->input_bus; p.vector.output_base=(uint32_t)r->output_bus;
    if (r->op==DSA_S16_DEPTHWISE) {
        p.vector.rhs_base=(uint32_t)r->filter_bus; p.vector.bias_base=(uint32_t)r->bias_bus;
        p.vector.multiplier_base=(uint32_t)r->multiplier_bus; p.vector.shift_base=(uint32_t)r->shift_bus;
    }
    p.vector.input_h=r->input_h; p.vector.input_w=r->input_w; p.vector.input_c=r->input_c;
    p.vector.output_h=r->output_h; p.vector.output_w=r->output_w;
    p.vector.kernel_h=r->kernel_h; p.vector.kernel_w=r->kernel_w;
    p.vector.stride_h=r->stride_h; p.vector.stride_w=r->stride_w;
    p.vector.dilation_h=r->dilation_h; p.vector.dilation_w=r->dilation_w;
    p.vector.pad_top=r->pad_top; p.vector.pad_left=r->pad_left;
    p.vector.activation_min=r->activation_min; p.vector.activation_max=r->activation_max;
    p.vector.bypass_cache=r->bypass_cache;
    p.bias_element_bytes=bias_bytes ? 8u : 0u;
    p.input_bytes=input_bytes; p.filter_bytes=filter_bytes; p.bias_bytes=bias_bytes;
    p.output_bytes=output_bytes; p.parameter_bytes=parameter_bytes;
    *result=p;
    return 1;
}

static int scratch_valid(const dsa_s16_request_t *r,const dsa_s16_plan_t *p,const dsa_s16_scratch_t *s)
{
    uintptr_t out=(uintptr_t)r->output_host,tmp=(uintptr_t)s->host;
    if (!out || !tmp || (out&1u) || (tmp&1u) || s->capacity<p->output_bytes ||
        p->output_bytes>UINTPTR_MAX-out || p->output_bytes>UINTPTR_MAX-tmp ||
        !(tmp+p->output_bytes<=out || out+p->output_bytes<=tmp) ||
        !span_ok(s->bus,p->output_bytes,2) ||
        !disjoint(s->bus,p->output_bytes,r->output_bus,p->output_bytes) ||
        !disjoint(s->bus,p->output_bytes,r->input_bus,p->input_bytes)) return 0;
    if (r->op==DSA_S16_DEPTHWISE &&
        (!disjoint(s->bus,p->output_bytes,r->filter_bus,p->filter_bytes) ||
         !disjoint(s->bus,p->output_bytes,r->multiplier_bus,p->parameter_bytes) ||
         !disjoint(s->bus,p->output_bytes,r->shift_bus,p->parameter_bytes) ||
         (p->bias_bytes && !disjoint(s->bus,p->output_bytes,r->bias_bus,p->bias_bytes)))) return 0;
    return 1;
}

dsa_s16_result_t dsa_s16_dispatch(const dsa_s16_request_t *original, const dsa_s16_backend_t *b)
{
    dsa_s16_plan_t p;
    dsa_s16_scratch_t scratch={0};
    dsa_s16_request_t saved;
    const dsa_s16_request_t *r;
    int hardware_status;
    if (!original || !b || !b->execute_reference) return DSA_S16_ARGUMENT_ERROR;
    saved=*original;r=&saved;
    if (!b->execute_hardware || !b->allocate_scratch || !b->release_scratch || !b->commit_scratch ||
        r->batches!=1 || r->output_batches!=1 || !dsa_s16_prepare(r,b,&p))
        return b->execute_reference(b->context,r)==0 ? DSA_S16_REFERENCE_OK : DSA_S16_REFERENCE_ERROR;
    if (b->allocate_scratch(b->context,p.output_bytes,&scratch)!=0)
        return b->execute_reference(b->context,r)==0 ? DSA_S16_REFERENCE_OK : DSA_S16_REFERENCE_ERROR;
    if (!scratch_valid(r,&p,&scratch)) {
        if (b->release_scratch(b->context)!=0) return DSA_S16_CLEANUP_ERROR;
        return b->execute_reference(b->context,r)==0 ? DSA_S16_REFERENCE_OK : DSA_S16_REFERENCE_ERROR;
    }
    p.vector.output_base=(uint32_t)scratch.bus;
    if (!r->memory_coherent && b->prepare_dma(b->context,r,&p)!=0) {
        if (b->release_scratch(b->context)!=0) return DSA_S16_CLEANUP_ERROR;
        return b->execute_reference(b->context,r)==0 ? DSA_S16_REFERENCE_OK : DSA_S16_REFERENCE_ERROR;
    }
    hardware_status=b->execute_hardware(b->context,r,&p);
    if (hardware_status==DSA_S16_HW_NOT_STARTED) {
        if (b->release_scratch(b->context)!=0) return DSA_S16_CLEANUP_ERROR;
        return b->execute_reference(b->context,r)==0 ? DSA_S16_REFERENCE_OK : DSA_S16_REFERENCE_ERROR;
    }
    if (hardware_status==DSA_S16_HW_RANGE_QUIESCED) {
        if (b->release_scratch(b->context)!=0) return DSA_S16_CLEANUP_ERROR;
        return DSA_S16_RANGE_ERROR;
    }
    if (hardware_status!=DSA_S16_HW_SUCCESS) return DSA_S16_HARDWARE_ERROR;
    if (!r->memory_coherent && b->finish_dma(b->context,r,&p)!=0) return DSA_S16_HARDWARE_ERROR;
    if (b->commit_scratch(b->context,r,&scratch,p.output_bytes)!=0) {
        if (b->release_scratch(b->context)!=0) return DSA_S16_COMMIT_ERROR_HELD;
        return DSA_S16_COMMIT_ERROR;
    }
    if (b->release_scratch(b->context)!=0) return DSA_S16_CLEANUP_AFTER_COMMIT;
    return DSA_S16_HARDWARE_OK;
}
