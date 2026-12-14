/* SPDX-License-Identifier: Apache-2.0 */
#ifndef DSA_CMD_STREAM_H
#define DSA_CMD_STREAM_H

#include <stdint.h>
#include "dsa_accel.h"
#include "dsa_prepared.h"
#include "dsa_softmax.h"

#ifdef __cplusplus
extern "C" {
#endif

#define DSA_CMD_OP_WRITE_REG  0u
#define DSA_CMD_OP_WAIT_IDLE  1u
#define DSA_CMD_OP_END        2u
#define DSA_CMD_OP_BURST_NEXT 3u

#ifndef NPU_REG_FUSE_CTRL
#define NPU_REG_FUSE_CTRL      0x15cu
#define NPU_REG_FUSE_RHS_BASE  0x160u
#define NPU_REG_FUSE_ZP        0x164u
#define NPU_REG_FUSE_OUT_MULT  0x168u
#define NPU_REG_FUSE_OUT_SHIFT 0x16cu
#endif

#ifndef DSA_CMD_STREAM_TIMEOUT
#define DSA_CMD_STREAM_TIMEOUT 4000000u
#endif

static inline uint64_t dsa_cmd_encode(uint32_t op, uint32_t reg_offset,
                                      uint32_t reg_data)
{
    return (((uint64_t)(op & 0x3u)) << 62) |
           (((uint64_t)(reg_offset & 0xFFFu)) << 32) |
           (uint64_t)reg_data;
}

static inline uint64_t dsa_cmd_write_reg(uint32_t reg_offset, uint32_t reg_data)
{
    return dsa_cmd_encode(DSA_CMD_OP_WRITE_REG, reg_offset, reg_data);
}

static inline uint64_t dsa_cmd_wait_idle(void)
{
    return dsa_cmd_encode(DSA_CMD_OP_WAIT_IDLE, 0u, 0u);
}

static inline uint64_t dsa_cmd_end(void)
{
    return dsa_cmd_encode(DSA_CMD_OP_END, 0u, 0u);
}

static inline uint64_t dsa_cmd_burst_next(uint32_t count)
{
    return dsa_cmd_encode(DSA_CMD_OP_BURST_NEXT, 0u, count & 0xFFu);
}

static inline void dsa_cmd_barrier(void)
{
#if defined(__riscv)
    __asm__ volatile("fence iorw, iorw" ::: "memory");
#else
    __asm__ volatile("" ::: "memory");
#endif
}

typedef struct {
    uint64_t *cmds;
    uint32_t count;
    uint32_t capacity;
} dsa_cmd_builder_t;

static inline void dsa_cmd_builder_init(dsa_cmd_builder_t *b, uint64_t *cmds,
                                        uint32_t capacity)
{
    b->cmds = cmds;
    b->count = 0u;
    b->capacity = capacity;
}

static inline int dsa_cmd_builder_push(dsa_cmd_builder_t *b, uint64_t cmd)
{
    if (!b || !b->cmds || b->count >= b->capacity) return 0;
    b->cmds[b->count++] = cmd;
    return 1;
}

static inline int dsa_cmd_builder_emit_prepared(
    dsa_cmd_builder_t *b, const dsa_prepared_t *p,
    uint32_t input_addr, uint32_t output_addr,
    uint32_t *out_lhs_idx, uint32_t *out_conv_in_idx, uint32_t *out_dst_idx)
{
    uint32_t i;
    uint32_t burst_cmds;
    uint32_t has_mem_policy;
    if (!b || !p || p->valid != DSA_PREPARED_VALID) return 0;
    has_mem_policy = (p->memory_policy_valid && !(p->ctrl & NPU_CTRL_VECTOR_ENGINE)) ? 1u : 0u;
    burst_cmds = p->register_count + 3u + (p->spatial ? 1u : 0u) +
                 (has_mem_policy ? (1u + (p->ia_bank_count ? 1u : 0u)) : 0u);
    if (b->count + burst_cmds + 1u > b->capacity) return 0;
    if (!dsa_cmd_builder_push(b, dsa_cmd_burst_next(burst_cmds))) return 0;
    if (has_mem_policy) {
        if (p->ia_bank_count) {
            dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_IA_BANKS, p->ia_bank_count));
        }
        dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_PS_CONTROL, p->ps_control));
    }
    for (i = 0u; i < p->register_count; ++i) {
        dsa_cmd_builder_push(b, dsa_cmd_write_reg(p->registers[i].offset,
                                                  p->registers[i].value));
    }
    if (out_lhs_idx) *out_lhs_idx = b->count;
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_LHS_BASE, input_addr));
    if (out_dst_idx) *out_dst_idx = b->count;
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_DST_BASE, output_addr));
    if (p->spatial) {
        if (out_conv_in_idx) *out_conv_in_idx = b->count;
        dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_CONV_INPUT_BASE, input_addr));
    }
    /* Writing REG_CTRL with START=1 starts the layer and pauses fetcher until done. */
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_CTRL, p->ctrl));
    return 1;
}

static inline int dsa_cmd_builder_emit_add_s8(
    dsa_cmd_builder_t *b, const dsa_prepared_add_s8_t *p,
    uint32_t input1_addr, uint32_t input2_addr, uint32_t output_addr,
    uint32_t *out_lhs_idx, uint32_t *out_rhs_idx, uint32_t *out_dst_idx)
{
    if (!b || !p || p->valid != DSA_PREPARED_VALID || !p->length) return 0;
    if (b->count + 21u > b->capacity) return 0;
    dsa_cmd_builder_push(b, dsa_cmd_burst_next(20u));
    if (out_lhs_idx) *out_lhs_idx = b->count;
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_LHS_BASE, input1_addr));
    if (out_rhs_idx) *out_rhs_idx = b->count;
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_RHS_BASE, input2_addr));
    if (out_dst_idx) *out_dst_idx = b->count;
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_DST_BASE, output_addr));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_BIAS_BASE, 0u));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_Q_MULT, (uint32_t)p->quantization.output_multiplier));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_Q_SHIFT, (uint32_t)p->quantization.output_shift));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_LHS_ZP, (uint32_t)p->quantization.input1_offset));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_RHS_ZP, (uint32_t)p->quantization.input2_offset));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_DST_ZP, (uint32_t)p->output_offset));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_ACT_MIN, (uint32_t)p->activation_min));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_ACT_MAX, (uint32_t)p->activation_max));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_VECTOR_OP, DSA_VECTOR_OP_ADD_S8));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_VECTOR_LENGTH, p->length));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_VECTOR_ADD_INPUT1_MULT, (uint32_t)p->quantization.input1_multiplier));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_VECTOR_ADD_INPUT1_SHIFT, (uint32_t)p->quantization.input1_shift));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_VECTOR_ADD_INPUT2_MULT, (uint32_t)p->quantization.input2_multiplier));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_VECTOR_ADD_INPUT2_SHIFT, (uint32_t)p->quantization.input2_shift));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_VECTOR_ADD_LEFT_SHIFT, (uint32_t)p->quantization.left_shift));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_CONV_INPUT_BASE, input1_addr));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(
        NPU_REG_CTRL, NPU_CTRL_START | NPU_CTRL_IRQ_ENABLE | NPU_CTRL_VECTOR_ENGINE));
    return 1;
}

static inline int dsa_cmd_builder_emit_softmax(
    dsa_cmd_builder_t *b, const dsa_softmax_plan_t *plan, uint32_t num_rows,
    uint32_t input_addr, uint32_t output_addr,
    uint32_t *out_lhs_idx, uint32_t *out_dst_idx)
{
    uint32_t encoded_length;
    if (!b || !plan || plan->valid != 0x534d5831u || !num_rows || num_rows > 65535u)
        return 0;
    if (b->count + 7u > b->capacity) return 0;
    encoded_length = ((num_rows > 1u ? num_rows : 0u) << 16) | plan->depth;
    dsa_cmd_builder_push(b, dsa_cmd_burst_next(6u));
    if (out_lhs_idx) *out_lhs_idx = b->count;
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_LHS_BASE, input_addr));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_RHS_BASE, plan->exp_lut_base));
    if (out_dst_idx) *out_dst_idx = b->count;
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_DST_BASE, output_addr));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_VECTOR_LENGTH, encoded_length));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_VECTOR_OP, DSA_SOFTMAX_OPCODE));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(
        NPU_REG_CTRL, NPU_CTRL_START | NPU_CTRL_IRQ_ENABLE | NPU_CTRL_VECTOR_ENGINE));
    return 1;
}

static inline int dsa_cmd_builder_emit_fuse_disable(dsa_cmd_builder_t *b)
{
    if (!b || b->count + 1u > b->capacity) return 0;
    return dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_FUSE_CTRL, 0u));
}

static inline int dsa_cmd_builder_emit_conv_add_fused(
    dsa_cmd_builder_t *b, const dsa_prepared_t *p_conv,
    const dsa_prepared_add_s8_t *p_add,
    uint32_t input_addr, uint32_t rhs_addr, uint32_t output_addr,
    uint32_t *out_lhs_idx, uint32_t *out_conv_in_idx, uint32_t *out_dst_idx)
{
    uint32_t i;
    uint32_t burst_cmds;
    uint32_t has_mem_policy;
    uint32_t fuse_ctrl, fuse_zp, fuse_shift;
    uint32_t s0, s1, s2;
    if (!b || !p_conv || p_conv->valid != DSA_PREPARED_VALID ||
        !p_add || p_add->valid != DSA_PREPARED_VALID) return 0;
    has_mem_policy = (p_conv->memory_policy_valid && !(p_conv->ctrl & NPU_CTRL_VECTOR_ENGINE)) ? 1u : 0u;
    burst_cmds = p_conv->register_count + 10u + (p_conv->spatial ? 1u : 0u) +
                 (has_mem_policy ? (1u + (p_conv->ia_bank_count ? 1u : 0u)) : 0u);
    if (b->count + burst_cmds + 1u > b->capacity) return 0;
    if (!dsa_cmd_builder_push(b, dsa_cmd_burst_next(burst_cmds))) return 0;
    if (has_mem_policy) {
        if (p_conv->ia_bank_count) {
            dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_IA_BANKS, p_conv->ia_bank_count));
        }
        dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_PS_CONTROL, p_conv->ps_control));
    }
    for (i = 0u; i < p_conv->register_count; ++i) {
        dsa_cmd_builder_push(b, dsa_cmd_write_reg(p_conv->registers[i].offset,
                                                  p_conv->registers[i].value));
    }
    if (out_lhs_idx) *out_lhs_idx = b->count;
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_LHS_BASE, input_addr));
    if (out_dst_idx) *out_dst_idx = b->count;
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_DST_BASE, output_addr));
    if (p_conv->spatial) {
        if (out_conv_in_idx) *out_conv_in_idx = b->count;
        dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_CONV_INPUT_BASE, input_addr));
    }
    fuse_ctrl = 1u |
                (((uint32_t)(uint8_t)p_add->output_offset) << 8) |
                (((uint32_t)(uint8_t)p_add->activation_min) << 16) |
                (((uint32_t)(uint8_t)p_add->activation_max) << 24);
    fuse_zp = (((uint32_t)p_add->quantization.input1_offset) & 0x1FFu) |
              ((((uint32_t)p_add->quantization.input2_offset) & 0x1FFu) << 16);
    s0 = (uint32_t)(31 - p_add->quantization.input1_shift - p_add->quantization.left_shift) & 0x3Fu;
    s1 = (uint32_t)(31 - p_add->quantization.input2_shift - p_add->quantization.left_shift) & 0x3Fu;
    s2 = (uint32_t)(31 - p_add->quantization.output_shift) & 0x3Fu;
    fuse_shift = s0 | (s1 << 8) | (s2 << 16);
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_VECTOR_ADD_INPUT1_MULT, (uint32_t)p_add->quantization.input1_multiplier));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_VECTOR_ADD_INPUT2_MULT, (uint32_t)p_add->quantization.input2_multiplier));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_FUSE_RHS_BASE, rhs_addr));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_FUSE_ZP, fuse_zp));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_FUSE_OUT_MULT, (uint32_t)p_add->quantization.output_multiplier));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_FUSE_OUT_SHIFT, fuse_shift));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_FUSE_CTRL, fuse_ctrl));
    dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_CTRL, p_conv->ctrl));
    return 1;
}

static inline int dsa_cmd_builder_finish(dsa_cmd_builder_t *b)
{
    return dsa_cmd_builder_push(b, dsa_cmd_end());
}

static inline void dsa_cmd_patch_data(uint64_t *cmds, uint32_t idx, uint32_t reg_data)
{
    cmds[idx] = (cmds[idx] & 0xFFFFFFFF00000000ull) | (uint64_t)reg_data;
}

/* Dynamically repartition unified 64 KiB SRAM (0..6 top banks to Scratchpad; remainder to IA/PS). */
static inline int dsa_cmd_builder_emit_sram_scratch_banks(
    dsa_cmd_builder_t *b,
    uint32_t scratch_banks,
    uint32_t ia_banks,
    int emit_wait_idle)
{
    uint32_t need = (emit_wait_idle ? 1u : 0u) + 1u + (ia_banks ? 1u : 0u);
    if (!b || b->count + need > b->capacity) return 0;
    if (emit_wait_idle && !dsa_cmd_builder_push(b, dsa_cmd_wait_idle())) return 0;
    if (!dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_SHARED_SCRATCH_BANKS, scratch_banks))) return 0;
    if (ia_banks && !dsa_cmd_builder_push(b, dsa_cmd_write_reg(NPU_REG_IA_BANKS, ia_banks))) return 0;
    return 1;
}

static inline int dsa_cmd_stream_supported(void)
{
    return (dsa_reg_read(NPU_REG_CMD_STATUS) & NPU_CMD_STATUS_PRESENT) != 0u;
}

static inline uint32_t dsa_cmd_stream_execute(const uint64_t *cmds, uint32_t count)
{
    const uintptr_t base = (uintptr_t)cmds;
    uint32_t status;
    uint32_t timeout = DSA_CMD_STREAM_TIMEOUT;
    if (!cmds || !count || count > 65535u || (base & 7u)) {
        return DSA_ERR_INVALID_DIM;
    }
    if (dsa_reg_read(NPU_REG_CMD_STATUS) & NPU_CMD_STATUS_BUSY) {
        return DSA_ERR_BUSY;
    }
    dsa_reg_write(NPU_REG_CMD_BASE_ADDR, (uint32_t)base);
    dsa_reg_write(NPU_REG_CMD_STATUS, NPU_CMD_STATUS_DONE);
    dsa_cmd_barrier();
    dsa_reg_write(NPU_REG_CMD_CTRL,
                  NPU_CMD_CTRL_START | (count << NPU_CMD_CTRL_COUNT_SHIFT));
    do {
        status = dsa_reg_read(NPU_REG_CMD_STATUS);
        if (status & NPU_CMD_STATUS_DONE) break;
    } while (--timeout != 0u);
    if (!timeout) return DSA_ERR_TIMEOUT;
    dsa_cmd_barrier();
    dsa_reg_write(NPU_REG_CMD_STATUS, NPU_CMD_STATUS_DONE);
    dsa_cmd_barrier();
    return (status & NPU_CMD_STATUS_ERR_MASK) >> NPU_CMD_STATUS_ERR_SHIFT;
}

#ifdef __cplusplus
}
#endif
#endif
