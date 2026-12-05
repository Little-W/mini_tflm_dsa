/* SPDX-License-Identifier: Apache-2.0 */
#include "s16_nmsis_bind.h"
#include <string.h>

int dsa_s16_bind_nmsis_depthwise(dsa_s16_request_t *result,
    const nmsis_nn_dw_conv_params *p,const nmsis_nn_per_channel_quant_params *q,
    const nmsis_nn_dims *in,const int16_t *input,
    const nmsis_nn_dims *f,const int8_t *filter,const int64_t *bias,
    const nmsis_nn_dims *out,int16_t *output,const dsa_s16_nmsis_metadata_t *m)
{
    dsa_s16_request_t r;
    if (!result || !p || !q || !in || !f || !out || !m || !m->bus_address ||
        !input || !filter || !output || !q->multiplier || !q->shift ||
        in->n<=0 || in->h<=0 || in->w<=0 || in->c<=0 ||
        out->n<=0 || out->h<=0 || out->w<=0 || out->c<=0 ||
        f->n!=1 || f->h<=0 || f->w<=0 || f->c<=0 || p->ch_mult<=0 ||
        p->stride.h<=0 || p->stride.w<=0 || p->dilation.h<=0 || p->dilation.w<=0 ||
        p->padding.h<0 || p->padding.w<0) return 0;
    memset(&r,0,sizeof(r));
    r.op=DSA_S16_DEPTHWISE;r.input_dtype=r.output_dtype=DSA_S16_DTYPE_INT16;
    r.filter_dtype=DSA_S16_DTYPE_INT8;r.bias_dtype=DSA_S16_DTYPE_INT64;
    r.batches=(uint32_t)in->n;r.output_batches=(uint32_t)out->n;
    r.input_h=(uint32_t)in->h;r.input_w=(uint32_t)in->w;r.input_c=(uint32_t)in->c;
    r.output_h=(uint32_t)out->h;r.output_w=(uint32_t)out->w;r.output_c=(uint32_t)out->c;
    r.kernel_h=(uint32_t)f->h;r.kernel_w=(uint32_t)f->w;r.filter_c=(uint32_t)f->c;
    r.depth_multiplier=(uint32_t)p->ch_mult;r.stride_h=(uint32_t)p->stride.h;r.stride_w=(uint32_t)p->stride.w;
    r.dilation_h=(uint32_t)p->dilation.h;r.dilation_w=(uint32_t)p->dilation.w;
    r.pad_top=(uint32_t)p->padding.h;r.pad_left=(uint32_t)p->padding.w;
    r.activation_min=p->activation.min;r.activation_max=p->activation.max;
    r.input_zero_point=m->input_zero_point;r.output_zero_point=m->output_zero_point;
    r.filter_zero_point=m->filter_zero_point;r.input_scale=m->input_scale;r.output_scale=m->output_scale;
    r.filter_scales=m->filter_scales;r.filter_scale_count=m->filter_scale_count;
    r.multipliers=q->multiplier;r.shifts=q->shift;r.bias_values=bias;
    r.output_host=output;
    r.input_bus=m->bus_address(m->context,input);r.output_bus=m->bus_address(m->context,output);
    r.filter_bus=m->bus_address(m->context,filter);r.bias_bus=bias?m->bus_address(m->context,bias):0;
    r.multiplier_bus=m->bus_address(m->context,q->multiplier);r.shift_bus=m->bus_address(m->context,q->shift);
    if (!r.input_bus || !r.output_bus || !r.filter_bus || !r.multiplier_bus || !r.shift_bus ||
        (bias && !r.bias_bus)) return 0;
    r.memory_little_endian=m->memory_little_endian;r.memory_coherent=m->memory_coherent;
    *result=r;return 1;
}
