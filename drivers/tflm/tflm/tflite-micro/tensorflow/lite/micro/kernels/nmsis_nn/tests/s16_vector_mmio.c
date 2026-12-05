/* SPDX-License-Identifier: Apache-2.0 */
#include "dsa_accel.h"
#include <assert.h>
#include <stdint.h>
#include <string.h>

static uint32_t regs[128], reads[128], starts;
static int timeout, acquired, releases, prepares, finishes, finish_error, map_error;
static int16_t input[4], output[2];
static int8_t filter[2];
static int64_t bias[2];
static int32_t multipliers[2] = {0x40000000, 0x40000000}, shifts[2];

uint32_t dsa_mmio_read(uint32_t address) {
    uint32_t index = (address-DSA_MMIO_BASE)/4; assert(index < 128); ++reads[index]; return regs[index];
}
void dsa_mmio_write(uint32_t address, uint32_t value) {
    uint32_t index = (address-DSA_MMIO_BASE)/4; assert(index < 128);
    if (index == NPU_REG_STATUS/4) { regs[index] &= ~value; return; }
    if (index == NPU_REG_CTRL/4 && (value & NPU_CTRL_START)) {
        ++starts;
        if (!timeout) regs[NPU_REG_STATUS/4] |= NPU_STATUS_DONE;
    }
    regs[index] = value;
}
static int acquire(void *unused) { (void)unused; if (acquired) return -1; acquired=1; return 0; }
static void release(void *unused) { (void)unused; acquired=0; ++releases; }
static int map(void *unused, const void *p, size_t bytes, int write, uint32_t *address) {
    (void)unused; (void)bytes; (void)write;
    if (map_error) return -1;
    if (p==input) *address=0x1000; else if (p==output) *address=0x2000;
    else if (p==filter) *address=0x3000; else if (p==bias) *address=0x4000;
    else if (p==multipliers) *address=0x5000; else if (p==shifts) *address=0x6000;
    else return -1;
    return 0;
}
static int prepare(void *unused) { (void)unused; ++prepares; return 0; }
static int finish(void *unused) { (void)unused; ++finishes; return finish_error ? -1 : 0; }

int main(void) {
    dsa_vector_s16_platform_t platform = {0,acquire,release,map,prepare,finish};
    dsa_vector_s16_buffers_t b = {input,filter,bias,multipliers,shifts,output};
    dsa_vector_config_t c; int started;
    memset(regs,0,sizeof(regs));
    regs[NPU_REG_ID/4]=0x4e505531u; regs[NPU_REG_CONFIG_ABI/4]=2;
    regs[NPU_REG_VECTOR_CAPS/4]=(1u<<24)|(49u<<16)|(8u<<8)|0x7fu;
    regs[NPU_REG_POOL_MAX_TAPS/4]=256;
    regs[NPU_REG_VECTOR_S16_STATUS/4]=DSA_VECTOR_S16_STATUS_VALID|DSA_VECTOR_S16_STATUS_DRAINED;
    dsa_vector_config_init(&c); c.operation=DSA_VECTOR_OP_DW_S8; c.vector_s16=1;
    c.input_h=c.input_w=c.output_h=c.output_w=c.kernel_h=c.kernel_w=1;
    c.input_c=2; c.activation_min=-32768; c.activation_max=32767;
    assert(dsa_vector_s16_set_platform(&platform));
    assert(dsa_vector_s16_try(&c,&b,&started)==DSA_ERR_UNSUPPORTED && !started && !acquired);
    assert(reads[NPU_REG_VECTOR_S16_CAPS/4]==0 && starts==0);
    regs[NPU_REG_VECTOR_CAPS/4] |= DSA_VECTOR_CAP_EXTENDED;
    regs[NPU_REG_VECTOR_S16_CAPS/4]=DSA_VECTOR_CAP_DW_S16|DSA_VECTOR_CAP_POOL_S16;
    assert(dsa_vector_s16_try(&c,&b,&started)==DSA_SUCCESS && started && !acquired && finishes==1);
    assert(starts==1 && regs[NPU_REG_VECTOR_OP/4]==DSA_VECTOR_VECTOR_S16);
    shifts[0]=8;
    assert(dsa_vector_s16_try(&c,&b,&started)==DSA_ERR_UNSUPPORTED && !started && starts==1 && !acquired);
    shifts[0]=0;
    for (unsigned op=DSA_VECTOR_OP_AVGPOOL_S8; op<=DSA_VECTOR_OP_MAXPOOL_S8; ++op) {
        c.operation=op;
        assert(dsa_vector_s16_try(&c,&b,&started)==DSA_ERR_UNSUPPORTED && !started && starts==1 && !acquired);
    }
    c.input_h=2; c.operation=DSA_VECTOR_OP_AVGPOOL_S8;
    assert(dsa_vector_s16_try(&c,&b,&started)==DSA_SUCCESS && started && !acquired);
    c.operation=DSA_VECTOR_OP_MAXPOOL_S8;
    assert(dsa_vector_s16_try(&c,&b,&started)==DSA_SUCCESS && started && !acquired);
    map_error=1;
    assert(dsa_vector_s16_try(&c,&b,&started)==DSA_ERR_UNSUPPORTED && !started && !acquired);
    map_error=0; finish_error=1;
    assert(dsa_vector_s16_try(&c,&b,&started)==DSA_ERR_UNSUPPORTED && started && acquired);
    dsa_vector_s16_release(); finish_error=0;
    regs[NPU_REG_VECTOR_S16_STATUS/4] |= DSA_VECTOR_S16_STATUS_RANGE_ERROR;
    assert(dsa_vector_s16_try(&c,&b,&started)==DSA_ERR_INVALID_DIM && started && acquired);
    dsa_vector_s16_release();
    regs[NPU_REG_VECTOR_S16_STATUS/4] &= ~DSA_VECTOR_S16_STATUS_RANGE_ERROR;
    timeout=1;
    assert(dsa_vector_s16_try(&c,&b,&started)==DSA_ERR_TIMEOUT && started && acquired);
    assert(!dsa_vector_s16_set_platform(0));
    dsa_vector_s16_release();
    assert(!acquired && releases==11 && prepares==6 && finishes==4);
    return 0;
}
