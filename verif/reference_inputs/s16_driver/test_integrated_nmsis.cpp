// 使用真实向量驱动的寄存器函数和 NMSIS 软件内核检验包装选择。
extern "C" {
#include "formal_candidate/dsa_accel.h"
}
#include "s16_nmsis_adapter.h"
#include "s16_nmsis_bind.h"
#include "riscv_nnfunctions.h"
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstring>

static uint32_t regs[128],starts,reference_calls,ext_reads;
static int guard_held,mutation_blocked,deny_guard;
static int64_t* guarded_bias;
static int attempt_bias_write() {
    if(guard_held) {++mutation_blocked;return 0;}
    ++*guarded_bias;return 1;
}
static int16_t input_data[2],output_data[2];
static int8_t filter_data[2];
struct memory_map {const void *input,*output,*filter,*bias,*mult,*shift,*fail;};
static uint64_t bus_address(void* opaque,const void* p) {
    const auto& m=*static_cast<memory_map*>(opaque);
    if(p==m.fail) return 0;
    if(p==m.input) return 0x1000;if(p==m.output) return 0x2000;if(p==m.filter) return 0x3000;
    if(p==m.bias) return 0x4000;if(p==m.mult) return 0x5000;if(p==m.shift) return 0x6000;
    return 0;
}

extern "C" uint32_t dsa_mmio_read(uint32_t address) {
    unsigned index=(address-DSA_MMIO_BASE)/4;assert(index<128);
    if(index==NPU_REG_VECTOR_S16_CAPS/4) ++ext_reads;
    return regs[index];
}
extern "C" void dsa_mmio_write(uint32_t address,uint32_t value) {
    const unsigned index=(address-DSA_MMIO_BASE)/4;assert(index<128);
    if(index==NPU_REG_STATUS/4) {regs[index]&=~value;return;}
    regs[index]=value;
    if(index==NPU_REG_CTRL/4 && (value&NPU_CTRL_START)) {
        assert(guard_held && !attempt_bias_write());++starts;regs[NPU_REG_STATUS/4]|=NPU_STATUS_DONE;
    }
}
static int read_caps(void*,uint32_t address,uint32_t* result) {
    *result=dsa_mmio_read(DSA_MMIO_BASE+address);return 0;
}
static int nmsis_reference(void*,const dsa_s16_request_t* r) {
    assert(!guard_held);++reference_calls;
    nmsis_nn_context ctx{};nmsis_nn_dw_conv_params p{};
    p.ch_mult=static_cast<int>(r->depth_multiplier);p.stride.h=r->stride_h;p.stride.w=r->stride_w;
    p.dilation.h=r->dilation_h;p.dilation.w=r->dilation_w;p.activation.min=r->activation_min;p.activation.max=r->activation_max;
    nmsis_nn_dims in{static_cast<int32_t>(r->batches),static_cast<int32_t>(r->input_h),static_cast<int32_t>(r->input_w),static_cast<int32_t>(r->input_c)};
    nmsis_nn_dims filter{1,static_cast<int32_t>(r->kernel_h),static_cast<int32_t>(r->kernel_w),static_cast<int32_t>(r->filter_c)};
    nmsis_nn_dims out{static_cast<int32_t>(r->output_batches),static_cast<int32_t>(r->output_h),static_cast<int32_t>(r->output_w),static_cast<int32_t>(r->output_c)};
    nmsis_nn_per_channel_quant_params q{const_cast<int32_t*>(r->multipliers),const_cast<int32_t*>(r->shifts)};
    return riscv_depthwise_conv_s16(&ctx,&p,&q,&in,input_data,&filter,filter_data,&out,
                                    r->bias_values,&out,output_data)==RISCV_NMSIS_NN_SUCCESS ? 0 : -1;
}
static int acquire_buffers(void*,const dsa_s16_request_t*) {
    if(deny_guard) return -1;
    assert(!guard_held);guard_held=1;return 0;
}
static void release_buffers(void*) {assert(guard_held);guard_held=0;}
int main() {
    int32_t mult[]={1073774592,1073741824},shift[]={-17,-17};int64_t bias[]={INT64_C(4295098368),0};float scale[]={0.5f};
    guarded_bias=bias;
    nmsis_nn_dims dims{1,1,1,1};nmsis_nn_dw_conv_params params{};
    params.ch_mult=1;params.stride.h=params.stride.w=params.dilation.h=params.dilation.w=1;
    params.activation.min=-32768;params.activation.max=32767;
    nmsis_nn_per_channel_quant_params quant{mult,shift};
    memory_map map{input_data,output_data,filter_data,bias,mult,shift,nullptr};
    dsa_s16_nmsis_metadata_t meta{};meta.input_scale=meta.output_scale=0.5f;
    meta.filter_scales=scale;meta.filter_scale_count=1;meta.memory_little_endian=meta.memory_coherent=1;
    meta.context=&map;meta.bus_address=bus_address;
    dsa_s16_request_t r{};
    assert(dsa_s16_bind_nmsis_depthwise(&r,&params,&quant,&dims,input_data,&dims,filter_data,bias,&dims,output_data,&meta));
    map.fail=bias;dsa_s16_request_t unchanged=r;
    assert(!dsa_s16_bind_nmsis_depthwise(&r,&params,&quant,&dims,input_data,&dims,filter_data,bias,&dims,output_data,&meta));
    assert(std::memcmp(&r,&unchanged,sizeof(r))==0);map.fail=nullptr;
    dsa_s16_backend_t b{nullptr,1,read_caps,dsa_s16_formal_execute,nmsis_reference,nullptr,nullptr,acquire_buffers,release_buffers};
    regs[NPU_REG_ID/4]=0x4e505531;regs[NPU_REG_CONFIG_ABI/4]=2;
    regs[NPU_REG_VECTOR_CAPS/4]=(1u<<24)|(49u<<16)|(8u<<8)|0x7f;
    regs[NPU_REG_VECTOR_S16_CAPS/4]=0;
    assert(!dsa_s16_nmsis_compatible(&r));
    assert(dsa_s16_nmsis_native_range_valid(&r));
    assert(dsa_s16_nmsis_dispatch(&r,&b)==DSA_S16_REFERENCE_OK);
    assert(output_data[0]==16384 && reference_calls==1 && starts==0 && ext_reads>0);
    regs[NPU_REG_VECTOR_S16_CAPS/4]=DSA_VECTOR_CAP_DW_S16;
    assert(dsa_s16_nmsis_dispatch(&r,&b)==DSA_S16_HARDWARE_OK);
    assert(starts==1 && reference_calls==1);
    mult[0]=1073741824;
    assert(dsa_s16_nmsis_compatible(&r));
    mult[0]=INT32_MAX;assert(dsa_s16_nmsis_native_range_valid(&r));
    assert(!dsa_s16_nmsis_compatible(&r));mult[0]=1073741824;
    shift[0]=8;assert(!dsa_s16_nmsis_native_range_valid(&r));shift[0]=-32;
    assert(!dsa_s16_nmsis_native_range_valid(&r));shift[0]=-17;
    bias[0]=(INT64_C(1)<<47)-(INT64_C(32768)*128)-1;
    assert(dsa_s16_nmsis_native_range_valid(&r));++bias[0];
    assert(!dsa_s16_nmsis_native_range_valid(&r));
    bias[0]=-(INT64_C(1)<<47)+(INT64_C(32768)*128);
    assert(dsa_s16_nmsis_native_range_valid(&r));--bias[0];
    assert(!dsa_s16_nmsis_native_range_valid(&r));bias[0]=INT64_C(4295098368);
    alignas(8) unsigned char unaligned[24]{};
    auto unsafe=r;unsafe.bias_values=reinterpret_cast<const int64_t*>(unaligned+1);
    assert(!dsa_s16_nmsis_native_range_valid(&unsafe));
    unsafe=r;unsafe.multipliers=reinterpret_cast<const int32_t*>(unaligned+1);
    assert(!dsa_s16_nmsis_native_range_valid(&unsafe));
    assert(dsa_s16_nmsis_dispatch(&r,&b)==DSA_S16_HARDWARE_OK);
    assert(starts==2 && reference_calls==1 && mutation_blocked==2 && !guard_held && regs[NPU_REG_VECTOR_OP/4]==DSA_VECTOR_VECTOR_S16);
    regs[NPU_REG_VECTOR_S16_CAPS/4]=0;
    assert(dsa_s16_nmsis_dispatch(&r,&b)==DSA_S16_REFERENCE_OK && starts==2 && reference_calls==2);
    regs[NPU_REG_VECTOR_S16_CAPS/4]=DSA_VECTOR_CAP_DW_S16;regs[NPU_REG_STATUS/4]=NPU_STATUS_BUSY;
    assert(dsa_s16_nmsis_dispatch(&r,&b)==DSA_S16_REFERENCE_OK && starts==2 && reference_calls==3);
    regs[NPU_REG_STATUS/4]=0;deny_guard=1;
    assert(dsa_s16_nmsis_dispatch(&r,&b)==DSA_S16_REFERENCE_OK && starts==2 && reference_calls==4 && !guard_held);
    deny_guard=0;regs[NPU_REG_WB_DATA/4]=DSA_ERR_BUSY;
    assert(dsa_s16_nmsis_dispatch(&r,&b)==DSA_S16_HARDWARE_ERROR && starts==3 && reference_calls==4 && guard_held);
    /* 模拟平台已确认设备停止后才释放缓冲区保护。 */
    release_buffers(nullptr);regs[NPU_REG_WB_DATA/4]=0;
    {
        auto two_channels=r;two_channels.input_c=two_channels.output_c=two_channels.filter_c=2;
        bias[1]=(INT64_C(1)<<47)-(INT64_C(32768)*128);
        const uint32_t starts_before=starts,refs_before=reference_calls,reads_before=ext_reads;
        assert(dsa_s16_nmsis_dispatch(&two_channels,&b)==DSA_S16_REFERENCE_OK);
        assert(starts==starts_before && ext_reads==reads_before && reference_calls==refs_before+1 && !guard_held);
        assert(output_data[1]==32767);
    }
    std::puts("INTEGRATED_NMSIS_DRIVER_PASS");
}
