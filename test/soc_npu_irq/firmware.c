#include <stdint.h>
#include "dsa_accel.h"

extern uint32_t set_irq_mask(uint32_t);
volatile uint32_t irq_count, irq_status[8], irq_data[8], irq_after[8];
static int8_t expected[256];

#ifdef PRODUCTION_IRQ
static void callback(const dsa_irq_result_t *r, void *context)
{
    uint32_t n = irq_count;
    if (n < 8) {
        irq_status[n] = r->status;
        irq_data[n] = r->wb_data;
        irq_after[n] = dsa_reg_read(NPU_REG_STATUS);
        if (context != (void *)0x1234) irq_after[n] |= 4;
    }
    irq_count = n + 1;
}
#else
void irq_handler(void)
{
    uint32_t n = irq_count;
    if (n < 4) {
        irq_status[n] = dsa_reg_read(NPU_REG_STATUS);
        irq_data[n] = dsa_reg_read(NPU_REG_WB_DATA);
        dsa_reg_write(NPU_REG_STATUS, NPU_STATUS_DONE);
        irq_after[n] = dsa_reg_read(NPU_REG_STATUS);
    }
    irq_count = n + 1;
}
#endif

static void delay(void) { for (volatile int i = 0; i < 1000; ++i) {} }
static int wait_done(void) {
    for (int i = 0; i < 100000; ++i)
        if (dsa_reg_read(NPU_REG_STATUS) & NPU_STATUS_DONE) return 1;
    return 0;
}
static int wait_irq(uint32_t n) {
    for (int i = 0; i < 100000; ++i) if (irq_count >= n) return 1;
    return 0;
}
static void make_expected(void) {
    volatile int8_t *a = (volatile int8_t *)0x10000;
    volatile int8_t *b = (volatile int8_t *)0x20000;
    volatile int32_t *bias = (volatile int32_t *)0x30000;
    for (int p = 0; p < 16; p++) for (int c = 0; c < 16; c++) {
        int acc = bias[c];
        for (int q = 0; q < 16; q++) acc += a[p*16+q] * b[c*16+q];
        int v = acc / 32, r = acc % 32;
        if (r < 0) { r += 32; v--; }
        if (r > 16 || (r == 16 && (v & 1))) v++;
        expected[p*16+c] = v;
    }
}
static int verify(void) {
    volatile int8_t *out = (volatile int8_t *)0x40000;
    for (int i=0; i<256; i++)
        if (out[i] != expected[i]) return 0x10000 | ((uint8_t)out[i] << 8) | (uint8_t)expected[i];
    return 0;
}
int main(void)
{
    volatile int8_t *a = (volatile int8_t *)0x10000;
    volatile int8_t *b = (volatile int8_t *)0x20000;
    volatile int32_t *bias = (volatile int32_t *)0x30000;
    for (int i = 0; i < 256; i++) { a[i] = (i*7+3)%13-6; b[i] = (i*5+1)%11-5; }
    for (int i = 0; i < 16; i++) bias[i] = i*3-9;
    make_expected();
    dsa_reg_write(NPU_REG_LHS_BASE, 0x10000); dsa_reg_write(NPU_REG_RHS_BASE, 0x20000);
    dsa_reg_write(NPU_REG_BIAS_BASE, 0x30000); dsa_reg_write(NPU_REG_DST_BASE, 0x40000);
    dsa_reg_write(NPU_REG_K, 16); dsa_reg_write(NPU_REG_N, 16); dsa_reg_write(NPU_REG_M, 16);
    dsa_reg_write(NPU_REG_LHS_STRIDE_B, 16); dsa_reg_write(NPU_REG_RHS_STRIDE_B, 16);
    dsa_reg_write(NPU_REG_DST_STRIDE_B, 16);
    dsa_reg_write(NPU_REG_Q_MULT, 0x40000000); dsa_reg_write(NPU_REG_Q_SHIFT, (uint32_t)-4);
    dsa_reg_write(NPU_REG_ACT_MIN, (uint32_t)-128); dsa_reg_write(NPU_REG_ACT_MAX, 127);
    dsa_reg_write(0x108, 2); dsa_reg_write(0x120, 1);
    dsa_reg_write(NPU_REG_IA_REUSE, 1); dsa_reg_write(NPU_REG_W_REUSE, 1);
    dsa_reg_write(NPU_REG_ROW_GROUPS, 1); dsa_reg_write(NPU_REG_ROW_TAIL_TILES, 1);
    dsa_reg_write(NPU_REG_COL_GROUPS, 1); dsa_reg_write(NPU_REG_COL_TAIL_TILES, 1);
    dsa_reg_write(NPU_REG_CTRL, NPU_CTRL_IRQ_ENABLE | NPU_CTRL_START);
    if (!wait_done()) return 1;
    delay(); if (irq_count) return 2; { int e = verify(); if (e) return e; }
#ifdef PRODUCTION_IRQ
    if (dsa_irq_take_result(0) != -1 || dsa_irq_enable(callback, (void *)0x1234)) return 9;
#else
    set_irq_mask(~8u);
#endif
    if (!wait_irq(1)) return 3;
    delay(); if (irq_count != 1 || (irq_status[0] & 0x1c) != 4 || irq_data[0] || (irq_after[0] & 4)) return 4;
#ifdef PRODUCTION_IRQ
    dsa_irq_result_t result;
    if (dsa_irq_enable(callback, (void *)0x1234) != -1 || dsa_irq_take_result(&result) != 1 ||
        (result.status & 0x1c) != 4 || result.wb_data || dsa_irq_take_result(&result) != 0 ||
        dsa_irq_enable(callback, (void *)0x1234)) return 10;
#endif
    dsa_reg_write(NPU_REG_CTRL, NPU_CTRL_START);
    if (!wait_done()) return 5;
    delay(); if (irq_count != 1) return 6; { int e = verify(); if (e) return e; }
    dsa_reg_write(NPU_REG_CTRL, NPU_CTRL_IRQ_ENABLE);
    if (!wait_irq(2)) return 7;
    delay(); if (irq_count != 2 || (irq_status[1] & 0x1c) != 4 || irq_data[1] || (irq_after[1] & 4)) return 8;
#ifdef PRODUCTION_IRQ
    if (dsa_irq_take_result(&result) != 1 || (result.status & 0x1c) != 4 || result.wb_data ||
        dsa_irq_take_result(&result) != 0) return 11;
    if (dsa_irq_enable(callback, (void *)0x1234)) return 12;
#endif
    dsa_reg_write(NPU_REG_CTRL, NPU_CTRL_IRQ_ENABLE | NPU_CTRL_START);
    if (!wait_irq(3)) return 13;
    delay(); if (irq_count != 3 || (irq_status[2] & 0x1c) != 4 || irq_data[2] ||
                 (irq_after[2] & 4)) return 14;
    { int e = verify(); if (e) return e; }
#ifdef PRODUCTION_IRQ
    if (dsa_irq_take_result(&result) != 1 || (result.status & 0x1c) != 4 || result.wb_data) return 15;
    dsa_irq_disable();
    dsa_matmul_config_t cfg;
    dsa_matmul_config_init(&cfg);
    cfg.lhs_ptr=0x10000; cfg.rhs_ptr=0x20000; cfg.bias_ptr=0x30000; cfg.dst_ptr=0x40000;
    cfg.K=16; cfg.N=16; cfg.M=16;
    cfg.lhs_row_stride=16; cfg.rhs_row_stride=16; cfg.dst_row_stride=16;
    cfg.dst_mult=0x40000000; cfg.dst_shift=-4; cfg.dataflow_mode=DSA_DATAFLOW_WS;
    if (dsa_matmul_start_irq(0, callback, (void *)0x1234) != DSA_ERR_NULL_PTR) return 16;
    for (uint32_t n=4; n<=5; n++) {
        if (dsa_matmul_start_irq(&cfg, callback, (void *)0x1234) != DSA_SUCCESS) return 17;
        if (dsa_matmul_execute(&cfg) != DSA_ERR_IRQ_BUSY) return 18;
        if (!wait_irq(n)) return 19;
        delay(); if (irq_count != n || (irq_status[n-1] & 0x1c) != 4 || irq_data[n-1] ||
                     (irq_after[n-1] & 4)) return 20;
        { int e = verify(); if (e) return e; }
        if (dsa_matmul_start_irq(&cfg, callback, (void *)0x1234) != DSA_ERR_IRQ_BUSY) return 21;
        if (dsa_irq_take_result(&result) != 1 || (result.status & 0x1c) != 4 || result.wb_data) return 22;
    }
    if (dsa_irq_enable(callback, (void *)0x1234)) return 23;
    dsa_reg_write(NPU_REG_CTRL, (1u << 8) | (1u << 6) | NPU_CTRL_IRQ_ENABLE | NPU_CTRL_START);
    if (!wait_irq(6)) return 24;
    delay();
    if (irq_count != 6 || (irq_status[5] & 0x1c) != 0x0c || irq_data[5] != 1 ||
        (irq_after[5] & NPU_STATUS_DONE)) return 25;
    if (dsa_irq_take_result(&result) != 1 || (result.status & 0x1c) != 0x0c || result.wb_data != 1 ||
        dsa_irq_take_result(&result) != 0) return 26;
    dsa_irq_disable();
    for (int i=0; i<256; i++) ((volatile int8_t *)0x40000)[i] = 0x55;
    if (dsa_matmul_execute(&cfg) != DSA_SUCCESS) return 27;
    { int e = verify(); if (e) return e; }
    delay();
    if (irq_count != 6 || (dsa_reg_read(NPU_REG_STATUS) & NPU_STATUS_DONE)) return 28;
#endif
    return 0;
}
