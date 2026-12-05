// 使用可控设备和仓库 TFLM 算子检查能力查询、软件回退和参数边界。
#include "s16_driver.h"
#include <cassert>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <limits>
#include <vector>

#include "tensorflow/lite/kernels/internal/reference/integer_ops/depthwise_conv.h"
#include "tensorflow/lite/kernels/internal/reference/integer_ops/pooling.h"

struct test_context {
    uint32_t legacy=(1u<<24)|(49u<<16)|(8u<<8)|0x7fu, ext=3, pool_taps=65535;
    int reads=0, hw_calls=0, sw_calls=0, hw_error=0, fail_address=-1;
    int cache_prepare=0, cache_finish=0, cache_prepare_error=0, cache_finish_error=0;
    int protected_buffers=0, acquire_count=0, release_count=0, deny_acquire=0;
    std::vector<int16_t> input, output;
    std::vector<int8_t> filter;
};
static int read_register(void* opaque,uint32_t address,uint32_t* value) {
    auto& c=*static_cast<test_context*>(opaque); ++c.reads;
    if (static_cast<int>(address)==c.fail_address) return -1;
    if(address==NPU_REG_VECTOR_CAPS) *value=c.legacy;
    else if(address==DSA_S16_REG_CAPS_EXT) *value=c.ext;
    else if(address==NPU_REG_POOL_MAX_TAPS) *value=c.pool_taps;
    else return -1;
    return 0;
}
static int reference(void* opaque,const dsa_s16_request_t* r) {
    auto& c=*static_cast<test_context*>(opaque); ++c.sw_calls;
    const int32_t in_dims[]={static_cast<int32_t>(r->batches),static_cast<int32_t>(r->input_h),static_cast<int32_t>(r->input_w),static_cast<int32_t>(r->input_c)};
    const int32_t out_dims[]={static_cast<int32_t>(r->output_batches),static_cast<int32_t>(r->output_h),static_cast<int32_t>(r->output_w),static_cast<int32_t>(r->output_c)};
    tflite::RuntimeShape in(4,in_dims),out(4,out_dims);
    c.output.resize(static_cast<size_t>(r->output_batches)*r->output_h*r->output_w*r->output_c);
    if(r->op==DSA_S16_DEPTHWISE) {
        const int32_t filter_dims[]={1,static_cast<int32_t>(r->kernel_h),static_cast<int32_t>(r->kernel_w),static_cast<int32_t>(r->output_c)};
        const int32_t bias_dims[]={static_cast<int32_t>(r->output_c)};
        tflite::DepthwiseParams p{}; p.stride_height=r->stride_h;p.stride_width=r->stride_w;
        p.dilation_height_factor=r->dilation_h;p.dilation_width_factor=r->dilation_w;
        p.padding_values.height=r->pad_top;p.padding_values.width=r->pad_left;
        p.depth_multiplier=r->depth_multiplier;p.quantized_activation_min=r->activation_min;p.quantized_activation_max=r->activation_max;
        tflite::reference_integer_ops::DepthwiseConvPerChannel(p,r->multipliers,r->shifts,in,c.input.data(),
            tflite::RuntimeShape(4,filter_dims),c.filter.data(),tflite::RuntimeShape(1,bias_dims),
            r->bias_bus?r->bias_values:nullptr,out,c.output.data());
    } else {
        tflite::PoolParams p{}; p.stride_height=r->stride_h;p.stride_width=r->stride_w;
        p.filter_height=r->kernel_h;p.filter_width=r->kernel_w;
        p.padding_values.height=r->pad_top;p.padding_values.width=r->pad_left;
        p.quantized_activation_min=r->activation_min;p.quantized_activation_max=r->activation_max;
        if(r->op==DSA_S16_AVERAGE_POOL) {
            if(!tflite::reference_integer_ops::AveragePool(p,in,c.input.data(),out,c.output.data())) return -1;
        } else tflite::reference_integer_ops::MaxPool(p,in,c.input.data(),out,c.output.data());
    }
    return 0;
}
/* 此函数仅模拟设备调用，不声称执行真实硬件。 */
static int hardware(void* opaque,const dsa_s16_request_t* r,const dsa_s16_plan_t* p) {
    auto& c=*static_cast<test_context*>(opaque); ++c.hw_calls;
    assert(c.protected_buffers);
    assert(p->vector.vector_s16==1 && (p->vector_op_word & DSA_VECTOR_VECTOR_S16));
    assert(p->bias_element_bytes==((r->op==DSA_S16_DEPTHWISE && r->bias_bus)?8u:0u));
    if(r->op!=DSA_S16_DEPTHWISE)
        assert(p->vector.bias_base==0 && p->vector.rhs_base==0 && p->vector.multiplier_base==0 && p->vector.shift_base==0);
    if(c.hw_error) return -1;
    const int old=c.sw_calls; int rc=reference(opaque,r); c.sw_calls=old; return rc;
}
static int acquire_buffers(void* opaque,const dsa_s16_request_t*) {
    auto& c=*static_cast<test_context*>(opaque);++c.acquire_count;
    if(c.deny_acquire) return -1;
    assert(!c.protected_buffers);c.protected_buffers=1;return 0;
}
static void release_buffers(void* opaque) {
    auto& c=*static_cast<test_context*>(opaque);assert(c.protected_buffers);
    c.protected_buffers=0;++c.release_count;
}
static int prepare_dma(void* opaque,const dsa_s16_request_t*,const dsa_s16_plan_t*) {
    auto& c=*static_cast<test_context*>(opaque); ++c.cache_prepare;return c.cache_prepare_error ? -1 : 0;
}
static int finish_dma(void* opaque,const dsa_s16_request_t*,const dsa_s16_plan_t*) {
    auto& c=*static_cast<test_context*>(opaque); ++c.cache_finish;return c.cache_finish_error ? -1 : 0;
}
static dsa_s16_request_t request(test_context& c) {
    static const float filter_scale[]={0.25f};
    static const int32_t multiplier[]={1073741824,1073741824},shift[]={0,0};
    static const int64_t bias[]={10000,-10000};
    dsa_s16_request_t r{}; r.op=DSA_S16_DEPTHWISE;r.batches=r.output_batches=1;
    r.input_dtype=r.output_dtype=DSA_S16_DTYPE_INT16;
    r.filter_dtype=DSA_S16_DTYPE_INT8;r.bias_dtype=DSA_S16_DTYPE_INT64;
    r.input_h=1;r.input_w=2;r.input_c=2;r.output_h=1;r.output_w=2;r.output_c=2;
    r.kernel_h=r.kernel_w=1;r.filter_c=2;r.stride_h=r.stride_w=r.dilation_h=r.dilation_w=1;
    r.depth_multiplier=1;r.activation_min=-32768;r.activation_max=32767;
    r.input_scale=r.output_scale=0.5f;r.filter_scales=filter_scale;r.filter_scale_count=1;
    r.multipliers=multiplier;r.shifts=shift;r.bias_values=bias;r.memory_little_endian=1;r.memory_coherent=1;
    r.input_bus=0x1000;r.output_bus=0x2000;r.filter_bus=0x3000;r.bias_bus=0x4000;
    r.multiplier_bus=0x5000;r.shift_bus=0x6000;
    c.input={-32768,32767,12000,-12000};c.filter={127,-128};
    return r;
}
static void unchanged_fallback(const dsa_s16_request_t& r,const dsa_s16_backend_t& b) {
    dsa_s16_plan_t p;std::memset(&p,0xa5,sizeof(p));dsa_s16_plan_t before=p;
    assert(dsa_s16_prepare(&r,&b,&p)==0);assert(std::memcmp(&p,&before,sizeof(p))==0);
}
int main() {
    test_context c;dsa_s16_backend_t b{&c,1,read_register,hardware,reference,nullptr,nullptr,acquire_buffers,release_buffers};
    auto r=request(c);const uint32_t original_caps=c.legacy;
    assert(dsa_s16_dispatch(&r,&b)==DSA_S16_HARDWARE_OK && c.hw_calls==1 && c.sw_calls==0);
    assert((c.output==std::vector<int16_t>{-32768,-32768,32767,32767}) && c.legacy==original_caps);
    c.ext=0;assert(dsa_s16_dispatch(&r,&b)==DSA_S16_REFERENCE_OK && c.sw_calls==1 && c.hw_calls==1);
    assert((c.output==std::vector<int16_t>{-32768,-32768,32767,32767}));
    c.ext=DSA_S16_CAP_POOL;unchanged_fallback(r,b);
    c.ext=3;c.hw_error=1;const int previous_sw=c.sw_calls;
    assert(dsa_s16_dispatch(&r,&b)==DSA_S16_HARDWARE_ERROR && c.sw_calls==previous_sw && c.protected_buffers);
    release_buffers(&c);c.hw_error=0;
    auto noncoherent=r;noncoherent.memory_coherent=0;unchanged_fallback(noncoherent,b);
    b.prepare_dma=prepare_dma;b.finish_dma=finish_dma;
    assert(dsa_s16_dispatch(&noncoherent,&b)==DSA_S16_HARDWARE_OK && c.cache_prepare==1 && c.cache_finish==1);
    c.cache_prepare_error=1;const int hw_before_cache=c.hw_calls;
    assert(dsa_s16_dispatch(&noncoherent,&b)==DSA_S16_REFERENCE_OK && c.hw_calls==hw_before_cache);
    c.cache_prepare_error=0;c.cache_finish_error=1;const int sw_before_cache=c.sw_calls;
    assert(dsa_s16_dispatch(&noncoherent,&b)==DSA_S16_HARDWARE_ERROR && c.sw_calls==sw_before_cache && c.protected_buffers);
    release_buffers(&c);c.cache_finish_error=0;
    c.deny_acquire=1;const int before_denied=c.hw_calls;
    assert(dsa_s16_dispatch(&r,&b)==DSA_S16_REFERENCE_OK && c.hw_calls==before_denied && !c.protected_buffers);
    c.deny_acquire=0;
    b.acquire_buffers=nullptr;assert(dsa_s16_dispatch(&r,&b)==DSA_S16_REFERENCE_OK && c.hw_calls==before_denied);
    b.acquire_buffers=acquire_buffers;
    auto t=r;t.depth_multiplier=2;unchanged_fallback(t,b);
    t=r;t.batches=2;unchanged_fallback(t,b);
    t=r;t.input_zero_point=1;unchanged_fallback(t,b);
    t=r;t.output_zero_point=-1;unchanged_fallback(t,b);
    t=r;t.filter_zero_point=1;unchanged_fallback(t,b);
    t=r;t.bias_bus+=4;unchanged_fallback(t,b);
    t=r;t.input_bus|=1;unchanged_fallback(t,b);
    t=r;t.output_bus=t.input_bus;unchanged_fallback(t,b);
    t=r;t.input_bus=0xfffffffeu;unchanged_fallback(t,b);
    t=r;t.memory_little_endian=0;unchanged_fallback(t,b);
    t=r;t.input_dtype=DSA_S16_DTYPE_INT8;unchanged_fallback(t,b);
    t=r;t.output_dtype=DSA_S16_DTYPE_INT8;unchanged_fallback(t,b);
    t=r;t.filter_dtype=DSA_S16_DTYPE_INT16;unchanged_fallback(t,b);
    t=r;t.bias_dtype=DSA_S16_DTYPE_INT16;unchanged_fallback(t,b);
    t=r;t.filter_scale_count=3;unchanged_fallback(t,b);
    t=r;t.filter_scale_count=0;unchanged_fallback(t,b);
    t=r;t.output_scale=std::numeric_limits<float>::infinity();unchanged_fallback(t,b);
    int32_t invalid_shift[]={31,0};t=r;t.shifts=invalid_shift;unchanged_fallback(t,b);
    int32_t negative_mult[]={-1,0};t=r;t.multipliers=negative_mult;unchanged_fallback(t,b);
    int64_t extreme_bias[]={INT64_MIN,0};t=r;t.bias_values=extreme_bias;unchanged_fallback(t,b);
    c.fail_address=DSA_S16_REG_CAPS_EXT;unchanged_fallback(r,b);c.fail_address=-1;
    b.recognized_device=0;const int reads=c.reads;unchanged_fallback(r,b);assert(c.reads==reads);b.recognized_device=1;
    c.legacy=(2u<<24)|0x7f;unchanged_fallback(r,b);c.legacy=original_caps;
    {
        static const int32_t q[]={1073741824,1073741824},s[]={0,0};
        t=r;t.input_c=1;t.output_c=t.filter_c=2;t.depth_multiplier=2;t.bias_bus=0;t.bias_values=nullptr;
        t.multipliers=q;t.shifts=s;c.input={12000,-12000};c.filter={3,-2};
        const int hw_before=c.hw_calls;
        assert(dsa_s16_dispatch(&t,&b)==DSA_S16_REFERENCE_OK && c.hw_calls==hw_before);
        assert((c.output==std::vector<int16_t>{18000,-12000,-18000,12000}));
    }
    {
        t=r;t.batches=t.output_batches=2;
        c.input={-32768,32767,12000,-12000,0,0,0,0};c.filter={127,-128};
        const int hw_before=c.hw_calls;
        assert(dsa_s16_dispatch(&t,&b)==DSA_S16_REFERENCE_OK && c.hw_calls==hw_before);
        assert((c.output==std::vector<int16_t>{-32768,-32768,32767,32767,5000,-5000,5000,-5000}));
    }
    {
        static const int32_t q[]={1073741824,1073741824},s[]={-31,-31};
        static const int64_t extreme[]={INT64_MIN,INT64_MAX};
        t=r;t.input_w=t.output_w=1;t.multipliers=q;t.shifts=s;t.bias_values=extreme;
        c.input={0,0};c.filter={0,0};
        const int hw_before=c.hw_calls;
        assert(dsa_s16_dispatch(&t,&b)==DSA_S16_REFERENCE_OK && c.hw_calls==hw_before);
        assert((c.output==std::vector<int16_t>{-32768,32767}));
    }
    r=request(c);r.op=DSA_S16_AVERAGE_POOL;r.input_c=r.output_c=1;r.input_w=5;r.output_w=4;
    r.kernel_w=2;r.filter_c=0;r.input_zero_point=r.output_zero_point=7;c.input={0,1,2,-1,-2};
    assert(dsa_s16_dispatch(&r,&b)==DSA_S16_HARDWARE_OK);
    assert((c.output==std::vector<int16_t>{0,2,0,-2}));
    c.ext=DSA_S16_CAP_DEPTHWISE;assert(dsa_s16_dispatch(&r,&b)==DSA_S16_REFERENCE_OK);
    assert((c.output==std::vector<int16_t>{0,2,0,-2}));c.ext=3;
    t=r;t.output_scale=0.500002f;unchanged_fallback(t,b);
    t=r;t.output_zero_point=8;unchanged_fallback(t,b);
    t=r;t.pad_left=2;unchanged_fallback(t,b);
    t=r;t.dilation_w=2;unchanged_fallback(t,b);
    c.pool_taps=1;unchanged_fallback(r,b);c.pool_taps=65535;
    r.op=DSA_S16_MAX_POOL;c.input={-32768,-32767,-1,-2,-3};
    assert(dsa_s16_dispatch(&r,&b)==DSA_S16_HARDWARE_OK);
    assert((c.output==std::vector<int16_t>{-32767,-1,-1,-2}));
    {
        t=r;t.op=DSA_S16_AVERAGE_POOL;t.batches=t.output_batches=2;t.input_w=t.kernel_w=2;t.output_w=1;
        c.input={0,1,1,2};const int previous_hardware=c.hw_calls;
        assert(dsa_s16_dispatch(&t,&b)==DSA_S16_REFERENCE_OK && c.hw_calls==previous_hardware);
        assert((c.output==std::vector<int16_t>{0,2}));
        t.input_bus=0xfffffffeu;const int old_reads=c.reads;unchanged_fallback(t,b);assert(c.reads==old_reads);
    }
    r.op=DSA_S16_AVERAGE_POOL;r.input_w=r.kernel_w=65535;r.output_w=1;
    r.input_bus=0x10000;r.output_bus=0x40000;c.input.assign(65535,-32768);
    assert(dsa_s16_dispatch(&r,&b)==DSA_S16_HARDWARE_OK && c.output[0]==-32768);
    c.input.assign(65535,32767);
    assert(dsa_s16_dispatch(&r,&b)==DSA_S16_HARDWARE_OK && c.output[0]==32767);
    std::puts("S16_DRIVER_DRAFT_PASS");
}
