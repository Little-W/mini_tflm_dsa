// 验证完整 INT64 路径的临时输出、寄存器提交及失败处理。
extern "C" {
#include "formal_candidate/dsa_accel.h"
}
#include "s16_nmsis_adapter.h"
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <initializer_list>

struct fixture {
    uint32_t regs[128]{};
    int16_t output[2]{111,222},scratch[4]{};
    uint64_t scratch_bus=0x7000,scratch_capacity=sizeof(scratch);
    int allocate_calls=0,release_calls=0,reference_calls=0,commit_calls=0,starts=0,status_reads=0;
    int scratch_held=0,alloc_fail=0,pre_fail=0,post_fail=0,commit_fail=0,release_fail=0;
    int mode=0; // 0成功，1范围错误，2超时，3并发故障，4排空未知，5状态无效，6并发中止
};
static fixture *active;
extern "C" uint32_t dsa_mmio_read(uint32_t address) {
    unsigned i=(address-DSA_MMIO_BASE)/4;assert(i<128);
    if(i==NPU_REG_VECTOR_S16_STATUS/4) ++active->status_reads;
    return active->regs[i];
}
extern "C" void dsa_mmio_write(uint32_t address,uint32_t value) {
    fixture& c=*active;unsigned i=(address-DSA_MMIO_BASE)/4;assert(i<128);
    if(i==NPU_REG_STATUS/4) {c.regs[i]&=~value;return;}
    c.regs[i]=value;
    if(i==NPU_REG_CTRL/4 && (value&NPU_CTRL_START)) {
        assert(c.scratch_held && c.regs[NPU_REG_DST_BASE/4]==c.scratch_bus);
        assert(c.output[0]==111 && c.output[1]==222);
        ++c.starts;c.scratch[0]=314;c.regs[NPU_REG_VECTOR_S16_STATUS/4]=0;
        if(c.mode==0) c.scratch[1]=-5;
        if(c.mode!=2) {
            c.regs[NPU_REG_STATUS/4]|=NPU_STATUS_DONE;
            if(c.mode!=0) {
                c.regs[NPU_REG_STATUS/4]|=3u<<3;
                if(c.mode!=5) c.regs[NPU_REG_VECTOR_S16_STATUS/4]=DSA_VECTOR_S16_STATUS_VALID | DSA_VECTOR_S16_STATUS_RANGE |
                    (c.mode==4?0u:DSA_VECTOR_S16_STATUS_DRAINED) | (c.mode==3?DSA_VECTOR_S16_STATUS_FAULT:0u) |
                    (c.mode==6?DSA_VECTOR_S16_STATUS_ABORT:0u);
            }
        }
    }
}
static int read_register(void*,uint32_t address,uint32_t* value) {*value=dsa_mmio_read(DSA_MMIO_BASE+address);return 0;}
static int execute(void* opaque,const dsa_s16_request_t* r,const dsa_s16_plan_t* p) {
    (void)opaque;return dsa_s16_formal_execute(nullptr,r,p);
}
static int reference(void* opaque,const dsa_s16_request_t*) {
    auto& c=*static_cast<fixture*>(opaque);++c.reference_calls;c.output[0]=-10;c.output[1]=-20;return 0;
}
static int allocate(void* opaque,uint64_t,dsa_s16_scratch_t* s) {
    auto& c=*static_cast<fixture*>(opaque);++c.allocate_calls;
    if(c.alloc_fail) return -1;
    assert(!c.scratch_held);c.scratch_held=1;
    *s={c.scratch,c.scratch_bus,c.scratch_capacity};return 0;
}
static int release(void* opaque) {auto& c=*static_cast<fixture*>(opaque);assert(c.scratch_held);++c.release_calls;
    if(c.release_fail) return -1;c.scratch_held=0;return 0;}
static int prepare_dma(void* opaque,const dsa_s16_request_t*,const dsa_s16_plan_t*) {return static_cast<fixture*>(opaque)->pre_fail?-1:0;}
static int finish_dma(void* opaque,const dsa_s16_request_t*,const dsa_s16_plan_t*) {return static_cast<fixture*>(opaque)->post_fail?-1:0;}
static int commit(void* opaque,const dsa_s16_request_t* r,const dsa_s16_scratch_t* s,uint64_t bytes) {
    auto& c=*static_cast<fixture*>(opaque);++c.commit_calls;
    assert(c.scratch_held && r->output_host==c.output && bytes==sizeof(c.output));
    if(c.commit_fail) {c.output[0]=static_cast<const int16_t*>(s->host)[0];return -1;}
    std::memcpy(r->output_host,s->host,(size_t)bytes);return 0;
}
static dsa_s16_request_t request(fixture& c) {
    static const int32_t mult[]={1073741824,1073741824},shifts[]={0,0};
    static const int64_t bias[]={0,0};static const float scale[]={0.5f};
    dsa_s16_request_t r{};r.op=DSA_S16_DEPTHWISE;r.input_dtype=r.output_dtype=DSA_S16_DTYPE_INT16;
    r.filter_dtype=DSA_S16_DTYPE_INT8;r.bias_dtype=DSA_S16_DTYPE_INT64;
    r.batches=r.output_batches=r.input_h=r.input_w=r.output_h=r.output_w=r.kernel_h=r.kernel_w=1;
    r.input_c=r.output_c=r.filter_c=2;r.stride_h=r.stride_w=r.dilation_h=r.dilation_w=r.depth_multiplier=1;
    r.activation_min=-32768;r.activation_max=32767;r.input_scale=r.output_scale=0.5f;
    r.filter_scales=scale;r.filter_scale_count=1;r.multipliers=mult;r.shifts=shifts;r.bias_values=bias;
    r.input_bus=0x1000;r.output_bus=0x2000;r.filter_bus=0x3000;r.bias_bus=0x4000;
    r.multiplier_bus=0x5000;r.shift_bus=0x6000;r.output_host=c.output;r.memory_little_endian=r.memory_coherent=1;
    return r;
}
static void setup(fixture& c) {
    c=fixture{};active=&c;c.regs[NPU_REG_ID/4]=0x4e505531;c.regs[NPU_REG_CONFIG_ABI/4]=2;
    c.regs[NPU_REG_VECTOR_CAPS/4]=(1u<<24)|(49u<<16)|(8u<<8)|0x7f;
    c.regs[NPU_REG_VECTOR_S16_CAPS/4]=DSA_VECTOR_CAP_DW_S16;
}
int main() {
    fixture c;setup(c);auto r=request(c);
    dsa_s16_backend_t b{&c,1,read_register,execute,reference,prepare_dma,finish_dma,allocate,release,commit};
    assert(dsa_s16_nmsis_dispatch(&r,&b)==DSA_S16_HARDWARE_OK);
    assert(c.output[0]==314 && c.output[1]==-5 && c.starts==1 && c.commit_calls==1 && !c.scratch_held);
    {
        static const int64_t cancellation_bias[]={INT64_C(140737488355329),0};
        setup(c);r=request(c);r.bias_values=cancellation_bias;
        assert(dsa_s16_nmsis_dispatch(&r,&b)==DSA_S16_HARDWARE_OK && c.starts==1);
    }
    setup(c);r=request(c);c.mode=1;
    static const int64_t extreme_bias[]={INT64_MIN,INT64_MAX};r.bias_values=extreme_bias;
#if defined(DSA_S16_VALIDATED_STATUS_114) && DSA_S16_VALIDATED_STATUS_114
    assert(dsa_s16_nmsis_dispatch(&r,&b)==DSA_S16_RANGE_ERROR);
    assert(c.output[0]==111 && c.output[1]==222 && c.starts==1 && c.reference_calls==0 && c.commit_calls==0 && !c.scratch_held && c.status_reads==1);
    assert(c.regs[NPU_REG_VECTOR_S16_STATUS/4]==(DSA_VECTOR_S16_STATUS_VALID|DSA_VECTOR_S16_STATUS_RANGE|DSA_VECTOR_S16_STATUS_DRAINED));
#else
    assert(dsa_s16_nmsis_dispatch(&r,&b)==DSA_S16_HARDWARE_ERROR);
    assert(c.output[0]==111 && c.output[1]==222 && c.starts==1 && c.reference_calls==0 && c.scratch_held && c.status_reads==0);
    release(&c);
#endif
    setup(c);r=request(c);c.mode=2;
    assert(dsa_s16_nmsis_dispatch(&r,&b)==DSA_S16_HARDWARE_ERROR);
    assert(c.output[0]==111 && c.output[1]==222 && c.starts==1 && c.reference_calls==0 && c.scratch_held);
    release(&c); // 测试平台先确认 DMA 停止。
    setup(c);r=request(c);c.commit_fail=1;
    assert(dsa_s16_nmsis_dispatch(&r,&b)==DSA_S16_COMMIT_ERROR);
    assert(c.output[0]==314 && c.output[1]==222 && c.reference_calls==0 && !c.scratch_held);
    setup(c);r=request(c);r.memory_coherent=0;c.pre_fail=1;
    assert(dsa_s16_nmsis_dispatch(&r,&b)==DSA_S16_REFERENCE_OK && c.starts==0 && c.reference_calls==1 && !c.scratch_held);
    setup(c);r=request(c);r.memory_coherent=0;c.post_fail=1;
    assert(dsa_s16_nmsis_dispatch(&r,&b)==DSA_S16_HARDWARE_ERROR && c.output[0]==111 && c.scratch_held && c.reference_calls==0);
    release(&c);
    const uint64_t overlaps[]={0x1000,0x2000,0x3000,0x4000,0x5000,0x6000,0xfffffffeu,0x7001};
    for(uint64_t address:overlaps) {
        setup(c);r=request(c);c.scratch_bus=address;
        assert(dsa_s16_nmsis_dispatch(&r,&b)==DSA_S16_REFERENCE_OK && c.starts==0 && c.reference_calls==1 && !c.scratch_held);
    }
    setup(c);r=request(c);c.scratch_capacity=2;
    assert(dsa_s16_nmsis_dispatch(&r,&b)==DSA_S16_REFERENCE_OK && c.starts==0 && !c.scratch_held);
    setup(c);r=request(c);r.output_host=c.scratch;
    assert(dsa_s16_nmsis_dispatch(&r,&b)==DSA_S16_REFERENCE_OK && c.starts==0 && !c.scratch_held);
    setup(c);r=request(c);c.alloc_fail=1;
    assert(dsa_s16_nmsis_dispatch(&r,&b)==DSA_S16_REFERENCE_OK && c.starts==0 && c.reference_calls==1);
    setup(c);r=request(c);r.batches=r.output_batches=2;
    assert(dsa_s16_nmsis_dispatch(&r,&b)==DSA_S16_REFERENCE_OK && c.starts==0 && c.allocate_calls==0);
    setup(c);r=request(c);c.regs[NPU_REG_VECTOR_S16_CAPS/4]=0;
    assert(dsa_s16_nmsis_dispatch(&r,&b)==DSA_S16_REFERENCE_OK && c.starts==0 && c.allocate_calls==0);
    setup(c);r=request(c);c.mode=1;c.release_fail=1;
#if defined(DSA_S16_VALIDATED_STATUS_114) && DSA_S16_VALIDATED_STATUS_114
    assert(dsa_s16_nmsis_dispatch(&r,&b)==DSA_S16_CLEANUP_ERROR && c.scratch_held && c.output[0]==111 && c.reference_calls==0);
#else
    assert(dsa_s16_nmsis_dispatch(&r,&b)==DSA_S16_HARDWARE_ERROR && c.scratch_held && c.status_reads==0);
#endif
    c.release_fail=0;release(&c);
    for(int mode: {3,4,5,6}) {
        setup(c);r=request(c);c.mode=mode;
        c.regs[NPU_REG_VECTOR_S16_STATUS/4]=DSA_VECTOR_S16_STATUS_VALID|DSA_VECTOR_S16_STATUS_RANGE|DSA_VECTOR_S16_STATUS_DRAINED;
        assert(dsa_s16_nmsis_dispatch(&r,&b)==DSA_S16_HARDWARE_ERROR && c.scratch_held && c.output[0]==111 && c.reference_calls==0);
        release(&c);
    }
    setup(c);r=request(c);c.commit_fail=1;c.release_fail=1;
    assert(dsa_s16_nmsis_dispatch(&r,&b)==DSA_S16_COMMIT_ERROR_HELD && c.scratch_held && c.output[0]==314 && c.reference_calls==0);
    c.release_fail=0;release(&c);
    setup(c);r=request(c);c.release_fail=1;
    assert(dsa_s16_nmsis_dispatch(&r,&b)==DSA_S16_CLEANUP_AFTER_COMMIT && c.scratch_held && c.output[0]==314 && c.output[1]==-5);
    c.release_fail=0;release(&c);
    std::puts("S16_FULL64_STAGED_PASS");
}
