/* 使用真实 dsa_accel.c 的寄存器访问接口，模拟 AXI-Lite 设备。 */
#include "dsa_accel.h"
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

static uint32_t regs[128], writes[128], reads[128], starts;
static int no_complete;

uint32_t dsa_mmio_read(uint32_t addr)
{
    uint32_t off=addr-DSA_MMIO_BASE;assert(off<sizeof(regs));++reads[off/4];return regs[off/4];
}
void dsa_mmio_write(uint32_t addr,uint32_t value)
{
    uint32_t off=addr-DSA_MMIO_BASE;assert(off<sizeof(regs));++writes[off/4];
    if(off==NPU_REG_STATUS) { regs[off/4] &= ~value;return; }
    if(off==NPU_REG_CTRL && (value & NPU_CTRL_START)) {
        ++starts;if(!no_complete) regs[NPU_REG_STATUS/4] |= NPU_STATUS_DONE;
    }
    regs[off/4]=value;
}
static void reset_device(void)
{
    memset(regs,0,sizeof(regs));memset(writes,0,sizeof(writes));memset(reads,0,sizeof(reads));
    starts=0;no_complete=0;regs[NPU_REG_ID/4]=0x4e505531u;regs[NPU_REG_CONFIG_ABI/4]=2;
    regs[NPU_REG_VECTOR_CAPS/4]=(1u<<24)|(49u<<16)|(8u<<8)|0x7fu;
    regs[NPU_REG_POOL_MAX_TAPS/4]=65535u;
}
static dsa_vector_config_t spatial(uint32_t operation)
{
    dsa_vector_config_t c;dsa_vector_config_init(&c);
    c.operation=operation;c.vector_s16=1;c.input_base=0x1000;c.output_base=0x2000;
    c.rhs_base=0x3000;c.bias_base=0x4000;c.multiplier_base=0x5000;c.shift_base=0x6000;
    c.input_h=c.input_w=c.output_h=c.output_w=1;c.input_c=2;
    c.kernel_h=c.kernel_w=1;c.activation_min=-32768;c.activation_max=32767;
    return c;
}
static unsigned write_count(void) {unsigned n=0;for(unsigned i=0;i<128;++i)n+=writes[i];return n;}
int main(void)
{
#if !defined(DSA_VECTOR_ALLOW_PROTECTED_S16) || !DSA_VECTOR_ALLOW_PROTECTED_S16
    reset_device();dsa_vector_config_t disabled=spatial(DSA_VECTOR_OP_DW_S8);
    regs[NPU_REG_VECTOR_S16_CAPS/4]=DSA_VECTOR_CAP_DW_S16;
    assert(dsa_vector_execute(&disabled)==DSA_ERR_UNSUPPORTED && write_count()==0 && starts==0);
    disabled.vector_s16=0;disabled.activation_min=-128;disabled.activation_max=127;
    assert(dsa_vector_execute(&disabled)==DSA_SUCCESS && starts==1);
    puts("FORMAL_VECTOR_S16_DISABLED_PASS");return 0;
#endif
    reset_device();dsa_vector_config_t c=spatial(DSA_VECTOR_OP_DW_S8);
    const uint32_t legacy=regs[NPU_REG_VECTOR_CAPS/4];
    assert(dsa_vector_validate(&c)==DSA_SUCCESS);
    assert(dsa_vector_execute(&c)==DSA_ERR_UNSUPPORTED && starts==0 && write_count()==0);
    assert(regs[NPU_REG_VECTOR_CAPS/4]==legacy && writes[NPU_REG_VECTOR_S16_CAPS/4]==0);
    regs[NPU_REG_VECTOR_S16_CAPS/4]=DSA_VECTOR_CAP_POOL_S16;
    assert(dsa_vector_execute(&c)==DSA_ERR_UNSUPPORTED && starts==0 && write_count()==0);
    regs[NPU_REG_VECTOR_S16_CAPS/4]=DSA_VECTOR_CAP_DW_S16;
    assert(dsa_vector_execute(&c)==DSA_SUCCESS && starts==1);
    assert(regs[NPU_REG_VECTOR_OP/4]==DSA_VECTOR_VECTOR_S16);
    assert(regs[NPU_REG_BIAS_BASE/4]==0x4000 && regs[NPU_REG_Q_MULT/4]==0x5000 && regs[NPU_REG_Q_SHIFT/4]==0x6000);
    assert(regs[NPU_REG_ACT_MIN/4]==(uint32_t)-32768 && regs[NPU_REG_ACT_MAX/4]==32767);
    assert(regs[NPU_REG_CONV_INPUT_HW/4]==0x00010001 && regs[NPU_REG_CONV_CHANNELS/4]==0x00020002);
    assert(regs[NPU_REG_CTRL/4]==(NPU_CTRL_START|NPU_CTRL_IRQ_ENABLE|NPU_CTRL_PER_CHANNEL|NPU_CTRL_VECTOR_ENGINE));
    assert(regs[NPU_REG_VECTOR_CAPS/4]==legacy && writes[NPU_REG_VECTOR_S16_CAPS/4]==0);
    reset_device();c=spatial(DSA_VECTOR_OP_DW_S8);regs[NPU_REG_VECTOR_S16_CAPS/4]=3;
    c.bias_base=0x4004;assert(dsa_vector_execute(&c)==DSA_ERR_INVALID_DIM && write_count()==0);
    c=spatial(DSA_VECTOR_OP_DW_S8);c.output_base=0x1002;assert(dsa_vector_execute(&c)==DSA_ERR_INVALID_DIM && write_count()==0);
    c=spatial(DSA_VECTOR_OP_DW_S8);c.input_base=0xfffffffeu;assert(dsa_vector_execute(&c)==DSA_ERR_INVALID_DIM && write_count()==0);
    c=spatial(DSA_VECTOR_OP_DW_S8);regs[NPU_REG_STATUS/4]=NPU_STATUS_BUSY;
    assert(dsa_vector_execute(&c)==DSA_ERR_BUSY && starts==0 && write_count()==0);
    reset_device();c=spatial(DSA_VECTOR_OP_DW_S8);regs[NPU_REG_CONFIG_ABI/4]=1;
    assert(dsa_vector_execute(&c)==DSA_ERR_UNSUPPORTED && reads[NPU_REG_VECTOR_S16_CAPS/4]==0 && write_count()==0);
    reset_device();c=spatial(DSA_VECTOR_OP_AVGPOOL_S8);regs[NPU_REG_VECTOR_S16_CAPS/4]=DSA_VECTOR_CAP_POOL_S16;
    c.input_h=20;c.input_w=15;c.kernel_h=20;c.kernel_w=15;c.output_h=c.output_w=1;c.output_base=0x8000;
    assert(dsa_vector_execute(&c)==DSA_SUCCESS && starts==1);
    assert(regs[NPU_REG_VECTOR_OP/4]==(DSA_VECTOR_VECTOR_S16|DSA_VECTOR_OP_AVGPOOL_S8));
    reset_device();c=spatial(DSA_VECTOR_OP_MAXPOOL_S8);regs[NPU_REG_VECTOR_S16_CAPS/4]=DSA_VECTOR_CAP_DW_S16;
    assert(dsa_vector_execute(&c)==DSA_ERR_UNSUPPORTED && write_count()==0);
    reset_device();c=spatial(DSA_VECTOR_OP_DW_S8);c.vector_s16=0;c.activation_min=-128;c.activation_max=127;
    assert(dsa_vector_execute(&c)==DSA_SUCCESS && reads[NPU_REG_VECTOR_S16_CAPS/4]==0 && starts==1);
    reset_device();c=spatial(DSA_VECTOR_OP_DW_S8);regs[NPU_REG_VECTOR_S16_CAPS/4]=3;no_complete=1;
    assert(dsa_vector_execute(&c)==DSA_ERR_TIMEOUT && starts==1);
    puts("FORMAL_VECTOR_MMIO_PASS");
}
