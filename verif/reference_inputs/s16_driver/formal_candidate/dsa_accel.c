#include "dsa_accel.h"
#include "gempact_tiling.h"
#include "dsa_schedule_impl.h"

#ifndef DSA_MATMUL_TIMEOUT
#define DSA_MATMUL_TIMEOUT 2000000u
#endif

static uint32_t ceil_div_u32(uint32_t a, uint32_t b) {
    return (b == 0u) ? 0u : ((a + b - 1u) / b);
}

static uint32_t min_u32(uint32_t a, uint32_t b) {
    return (a < b) ? a : b;
}

static uint32_t max_u32(uint32_t a, uint32_t b) {
    return (a > b) ? a : b;
}

static uint32_t floor_pow2_u32(uint32_t value) {
    uint32_t out = 1u;
    while ((out << 1) != 0u && (out << 1) <= value) {
        out <<= 1;
    }
    return out;
}

static uint32_t sat_mul_u32(uint32_t a, uint32_t b) {
    if ((a != 0u) && (b > (0xffffffffu / a))) {
        return 0xffffffffu;
    }
    return a * b;
}

static void dsa_memory_barrier(void) {
#if defined(__riscv)
    __asm__ volatile ("fence rw, rw" ::: "memory");
#else
    __asm__ volatile ("" ::: "memory");
#endif
}

#if defined(DSA_PICORV32_IRQ) && defined(__riscv) && (__riscv_xlen == 32)
#define DSA_CPU_IRQ_NPU (1u << 3)
static volatile uint32_t dsa_irq_result_valid;
static volatile uint32_t dsa_irq_matmul_active;
static volatile dsa_irq_result_t dsa_irq_result;
static dsa_irq_callback_t dsa_irq_callback;
static void *dsa_irq_context;

/* PicoRV32 maskirq atomically replaces the mask and returns its old value. */
static uint32_t dsa_irq_set_mask(uint32_t mask) {
    register uint32_t a0 __asm__("a0") = mask;
    __asm__ volatile (".word 0x0605650b" : "+r" (a0) :: "memory");
    return a0;
}

int dsa_irq_enable(dsa_irq_callback_t callback, void *context) {
    uint32_t old_mask = dsa_irq_set_mask(~0u);
    if (dsa_irq_result_valid) {
        dsa_irq_set_mask(old_mask);
        return -1;
    }
    dsa_irq_callback = callback;
    dsa_irq_context = context;
    dsa_memory_barrier();
    dsa_irq_set_mask(old_mask & ~DSA_CPU_IRQ_NPU);
    return 0;
}

void dsa_irq_disable(void) {
    uint32_t old_mask = dsa_irq_set_mask(~0u);
    dsa_irq_set_mask(old_mask | DSA_CPU_IRQ_NPU);
}

int dsa_irq_take_result(dsa_irq_result_t *result) {
    uint32_t old_mask;
    int valid;
    if (!result) return -1;
    old_mask = dsa_irq_set_mask(~0u);
    valid = (int)dsa_irq_result_valid;
    if (valid) {
        result->status = dsa_irq_result.status;
        result->wb_data = dsa_irq_result.wb_data;
        dsa_irq_result_valid = 0u;
    }
    dsa_irq_set_mask(old_mask);
    return valid;
}

void dsa_irq_handler(uint32_t pending) {
    uint32_t status;
    dsa_irq_result_t result;
    uint32_t old_mask;
    if (!(pending & DSA_CPU_IRQ_NPU)) return;
    status = dsa_reg_read(NPU_REG_STATUS);
    if (!(status & NPU_STATUS_DONE)) return;
    old_mask = dsa_irq_set_mask(~0u);
    dsa_irq_set_mask(old_mask | DSA_CPU_IRQ_NPU);
    result.status = status;
    result.wb_data = dsa_reg_read(NPU_REG_WB_DATA);
    dsa_irq_result.status = result.status;
    dsa_irq_result.wb_data = result.wb_data;
    dsa_irq_result_valid = 1u;
    dsa_irq_matmul_active = 0u;
    dsa_reg_write(NPU_REG_STATUS, NPU_STATUS_DONE);
    dsa_memory_barrier();
    if (dsa_irq_callback) dsa_irq_callback(&result, dsa_irq_context);
}
#else
int dsa_irq_enable(dsa_irq_callback_t callback, void *context) {
    (void)callback;
    (void)context;
    return -1;
}

void dsa_irq_disable(void) { }

int dsa_irq_take_result(dsa_irq_result_t *result) {
    return result ? 0 : -1;
}
#endif

static inline uint32_t eval_reuse_time(uint32_t x_int, uint32_t y_int,
                                uint32_t z_int, uint32_t a,
                                uint32_t b) {
    uint32_t xyz;
    uint32_t total_blocks;
    uint32_t mem_t0;
    uint32_t comp_t0;
    uint32_t p;
    uint32_t l;
    uint32_t term;
    uint32_t factor1;
    uint32_t b_reuse;
    uint32_t mem_t1;
    uint32_t comp_factor;
    uint32_t comp_save;
    uint32_t comp_t1;

    if ((x_int == 0u) || (y_int == 0u) || (z_int == 0u) ||
        (a == 0u) || (b == 0u)) {
        return 0xffffffffu;
    }

    xyz = sat_mul_u32(sat_mul_u32(x_int, y_int), z_int);
    total_blocks = sat_mul_u32(2u, xyz);
    mem_t0 = sat_mul_u32(64u, total_blocks);
    comp_t0 = sat_mul_u32(47u, xyz);
    (void)mem_t0;

    p = ceil_div_u32(x_int, a);
    l = ceil_div_u32(y_int, b);
    term = sat_mul_u32(sat_mul_u32(p, l), z_int);

    factor1 = sat_mul_u32(2u, sat_mul_u32(a, b)) - (a + b);
    b_reuse = sat_mul_u32(term, factor1);
    if (b_reuse > total_blocks) {
        b_reuse = total_blocks;
    }
    mem_t1 = sat_mul_u32(64u, total_blocks - b_reuse);

    comp_factor = sat_mul_u32(a - 1u, sat_mul_u32(31u, b) - 15u);
    comp_save = sat_mul_u32(term, comp_factor);
    comp_save += sat_mul_u32(sat_mul_u32(15u, a - 1u), (l > 0u) ? (l - 1u) : 0u);
    comp_t1 = (comp_t0 > comp_save) ? (comp_t0 - comp_save) : 0u;

    return max_u32(mem_t1, comp_t1);
}

static void dsa_matmul_legalize_reuse(uint32_t K, uint32_t M,
                                      uint32_t ia_cache_blocks,
                                      dsa_dataflow_mode_t dataflow_mode,
                                      uint32_t *ia_reuse_num,
                                      uint32_t *w_reuse_num) {
    uint32_t stream_m;
    uint32_t stream_k;
    uint32_t output_row_tiles;
    uint32_t output_col_tiles;
    uint32_t ia_limit;
    uint32_t w_limit;

    if ((ia_reuse_num == 0) || (w_reuse_num == 0)) {
        return;
    }

    if (ia_cache_blocks == 0u) {
        ia_cache_blocks = DSA_IA_CACHE_BLOCKS;
    }

    stream_k = (dataflow_mode == DSA_DATAFLOW_IS) ? M : K;
    stream_m = (dataflow_mode == DSA_DATAFLOW_IS) ? K : M;
    output_row_tiles = max_u32(1u, ceil_div_u32(stream_k, DSA_TILE_SIZE));
    output_col_tiles = max_u32(1u, ceil_div_u32(stream_m, DSA_TILE_SIZE));
    ia_limit = (ia_cache_blocks < 2u) ? 1u : (ia_cache_blocks / 2u);
    ia_limit = floor_pow2_u32(min_u32(output_row_tiles, max_u32(1u, ia_limit)));
    w_limit = max_u32(1u, DSA_PS_FRAME_COUNT);
    w_limit = floor_pow2_u32(min_u32(output_col_tiles, w_limit));
    if (dataflow_mode == DSA_DATAFLOW_IS) {
        ia_limit = min_u32(ia_limit, w_limit);
    }

    if (*ia_reuse_num != 0u) {
        *ia_reuse_num = floor_pow2_u32(min_u32(*ia_reuse_num, ia_limit));
    }
    if (*w_reuse_num != 0u) {
        *w_reuse_num = floor_pow2_u32(min_u32(*w_reuse_num, w_limit));
    }
    if ((dataflow_mode == DSA_DATAFLOW_IS) &&
        (*ia_reuse_num != 0u) && (*w_reuse_num != 0u) &&
        (*w_reuse_num < *ia_reuse_num) &&
        (output_col_tiles >= *ia_reuse_num)) {
        *w_reuse_num = *ia_reuse_num;
    }
}

void dsa_matmul_select_reuse(uint32_t K, uint32_t N, uint32_t M,
                             uint32_t ia_cache_blocks,
                             dsa_dataflow_mode_t dataflow_mode,
                             uint32_t *ia_reuse_num,
                             uint32_t *w_reuse_num) {

    uint32_t stream_cols;
    uint32_t stream_rows;
    uint32_t output_row_tiles;
    uint32_t output_col_tiles;
    uint32_t ia_limit;
    uint32_t w_limit;

    if ((ia_reuse_num == 0) || (w_reuse_num == 0)) {
        return;
    }

    if ((K == 0u) || (N == 0u) || (M == 0u)) {
        *ia_reuse_num = 1u;
        *w_reuse_num = 1u;
        return;
    }

    if (ia_cache_blocks == 0u) {
        ia_cache_blocks = DSA_IA_CACHE_BLOCKS;
    }

    stream_rows = (dataflow_mode == DSA_DATAFLOW_IS) ? M : K;
    stream_cols = (dataflow_mode == DSA_DATAFLOW_IS) ? K : M;
    output_row_tiles = max_u32(1u, ceil_div_u32(stream_rows, DSA_TILE_SIZE));
    output_col_tiles = max_u32(1u, ceil_div_u32(stream_cols, DSA_TILE_SIZE));
    ia_limit = (ia_cache_blocks < 2u) ? 1u : (ia_cache_blocks / 2u);
    ia_limit = floor_pow2_u32(min_u32(output_row_tiles, max_u32(1u, ia_limit)));
    w_limit = max_u32(1u, DSA_PS_FRAME_COUNT);
    w_limit = floor_pow2_u32(min_u32(output_col_tiles, w_limit));
    if (dataflow_mode == DSA_DATAFLOW_IS) {
        ia_limit = min_u32(ia_limit, w_limit);
    }

    (void)N;
    *ia_reuse_num = ia_limit;
    *w_reuse_num = w_limit;
    dsa_matmul_legalize_reuse(K, M, ia_cache_blocks, dataflow_mode,
                              ia_reuse_num, w_reuse_num);

}

uint32_t dsa_build_cfg_word(const dsa_matmul_config_t *config) {
    uint32_t cfg = 0;
    cfg |= ((uint32_t)config->out_dtype & 0x7u);
    cfg |= (((uint32_t)config->bias_dtype & 0x3u) << 3);
    cfg |= (((uint32_t)config->rhs_dtype & 0x3u) << 5);
    cfg |= (((uint32_t)config->lhs_dtype & 0x3u) << 7);
    cfg |= (((uint32_t)config->quant_mode & 0x1u) << 9);
    return cfg;
}

void dsa_matmul_config_init(dsa_matmul_config_t *config) {
    unsigned int i;
    unsigned char *bytes;

    if (config == 0) {
        return;
    }

    bytes = (unsigned char *)config;
    for (i = 0; i < sizeof(*config); i++) {
        bytes[i] = 0;
    }

    config->lhs_dtype = DSA_DTYPE_S8;
    config->rhs_dtype = DSA_DTYPE_S8;
    config->bias_dtype = DSA_DTYPE_S32;
    config->out_dtype = DSA_DTYPE_S8;
    config->dataflow_mode = DSA_DATAFLOW_AUTO;
    config->quant_mode = DSA_QUANT_PER_TENSOR;
    config->act_min = -128;
    config->act_max = 127;
}

static uint32_t configure_mmio_registers(const dsa_matmul_config_t *config,
                                         uint32_t *dataflow_mode)
{
    dsa_schedule_t schedule;
    dsa_matrix_limits_t limits;
    gempact_tiling_t tiling;
    uint32_t status;

    if (!config->lhs_ptr || !config->rhs_ptr || !config->dst_ptr)
        return DSA_ERR_NULL_PTR;
    if (config->quant_mode==DSA_QUANT_PER_CHANNEL &&
        (!config->dst_mult_ptr || !config->dst_shift_ptr)) return DSA_ERR_NULL_PTR;
    dsa_matrix_query(&limits);
    status=dsa_matmul_plan(config,&limits,&schedule);
    if (status!=DSA_SUCCESS) return status;
    tiling=schedule.tiling;
    *dataflow_mode=schedule.dataflow_mode;
    if (schedule.memory_policy_valid) {
        if (schedule.ia_bank_count) dsa_reg_write(NPU_REG_IA_BANKS,schedule.ia_bank_count);
        dsa_reg_write(NPU_REG_PS_CONTROL,schedule.ps_control);
    }

    dsa_reg_write(NPU_REG_LHS_BASE, config->lhs_ptr);
    dsa_reg_write(NPU_REG_RHS_BASE, config->rhs_ptr);
    dsa_reg_write(NPU_REG_DST_BASE, config->dst_ptr);
    dsa_reg_write(NPU_REG_BIAS_BASE, config->bias_ptr);

    dsa_reg_write(NPU_REG_K, config->K);
    dsa_reg_write(NPU_REG_N, config->N);
    dsa_reg_write(NPU_REG_M, config->M);

    dsa_reg_write(NPU_REG_LHS_STRIDE_B, config->lhs_row_stride);
    dsa_reg_write(NPU_REG_RHS_STRIDE_B, config->rhs_row_stride);
    dsa_reg_write(NPU_REG_DST_STRIDE_B, config->dst_row_stride);

    dsa_reg_write(NPU_REG_LHS_ZP, (uint32_t)config->lhs_offset);
    dsa_reg_write(NPU_REG_RHS_ZP, (uint32_t)config->rhs_offset);
    dsa_reg_write(NPU_REG_DST_ZP, (uint32_t)config->dst_offset);

    if (config->quant_mode == DSA_QUANT_PER_TENSOR) {
        dsa_reg_write(NPU_REG_Q_MULT, (uint32_t)config->dst_mult);
        dsa_reg_write(NPU_REG_Q_SHIFT, (uint32_t)config->dst_shift);
    } else {
        dsa_reg_write(NPU_REG_Q_MULT, config->dst_mult_ptr);
        dsa_reg_write(NPU_REG_Q_SHIFT, config->dst_shift_ptr);
    }

    dsa_reg_write(NPU_REG_ACT_MIN, (uint32_t)config->act_min);
    dsa_reg_write(NPU_REG_ACT_MAX, (uint32_t)config->act_max);
    dsa_reg_write(NPU_REG_IA_REUSE, tiling.ia_reuse);
    dsa_reg_write(NPU_REG_W_REUSE, tiling.w_reuse);
    dsa_reg_write(NPU_REG_ROW_GROUPS, tiling.row_groups);
    dsa_reg_write(NPU_REG_ROW_TAIL_TILES, tiling.row_tail_tiles);
    dsa_reg_write(NPU_REG_COL_GROUPS, tiling.col_groups);
    dsa_reg_write(NPU_REG_COL_TAIL_TILES, tiling.col_tail_tiles);

    return DSA_SUCCESS;
}

static uint32_t dsa_matmul_ctrl(const dsa_matmul_config_t *config,
                                uint32_t dataflow_mode) {
    uint32_t ctrl = NPU_CTRL_START | NPU_CTRL_IRQ_ENABLE;
    if (config->lhs_dtype == DSA_DTYPE_S16) {
        ctrl |= NPU_CTRL_CFG_16BITS_IA;
    }
    if (config->quant_mode == DSA_QUANT_PER_CHANNEL) {
        ctrl |= NPU_CTRL_PER_CHANNEL;
    }
    if (dataflow_mode == DSA_DATAFLOW_IS) {
        ctrl |= NPU_CTRL_DATAFLOW_IS;
    }
    if ((config->lhs_dtype == DSA_DTYPE_S16) &&
        (config->rhs_dtype == DSA_DTYPE_S8) &&
        (config->bias_dtype == DSA_DTYPE_S32) &&
        (config->out_dtype == DSA_DTYPE_S16)) {
        ctrl |= NPU_CTRL_CFG_16X8;
    }
    if (config->lhs_tile_packed) ctrl |= NPU_CTRL_LHS_TILE_PACKED;
    if (config->rhs_tile_packed) ctrl |= NPU_CTRL_RHS_TILE_PACKED;
    return ctrl;
}

uint32_t dsa_matmul_start_irq(const dsa_matmul_config_t *config,
                              dsa_irq_callback_t callback, void *context) {
#if defined(DSA_PICORV32_IRQ) && defined(__riscv) && (__riscv_xlen == 32)
    uint32_t status, dataflow_mode, old_mask;
    if (!config) return DSA_ERR_NULL_PTR;
    old_mask = dsa_irq_set_mask(~0u);
    if (dsa_irq_matmul_active || dsa_irq_result_valid ||
        !(old_mask & DSA_CPU_IRQ_NPU)) {
        dsa_irq_set_mask(old_mask);
        return DSA_ERR_IRQ_BUSY;
    }
    dsa_irq_set_mask(old_mask);
    status = dsa_reg_read(NPU_REG_STATUS);
    if (status & (NPU_STATUS_BUSY | NPU_STATUS_DONE)) return DSA_ERR_IRQ_BUSY;
    status = configure_mmio_registers(config, &dataflow_mode);
    if (status != DSA_SUCCESS) return status;
    dsa_irq_matmul_active = 1u;
    if (dsa_irq_enable(callback, context) != 0) {
        dsa_irq_matmul_active = 0u;
        return DSA_ERR_IRQ_BUSY;
    }
    dsa_memory_barrier();
    dsa_reg_write(NPU_REG_CTRL, dsa_matmul_ctrl(config, dataflow_mode));
    return DSA_SUCCESS;
#else
    (void)config;
    (void)callback;
    (void)context;
    return DSA_ERR_IRQ_UNSUPPORTED;
#endif
}

uint32_t dsa_matmul_execute(const dsa_matmul_config_t *config)
{
    uint32_t status,ctrl,cfg_word,result,dataflow_mode;
    uint32_t timeout=DSA_MATMUL_TIMEOUT;
    if (!config) return DSA_ERR_NULL_PTR;
#if defined(DSA_PICORV32_IRQ) && defined(__riscv) && (__riscv_xlen == 32)
    {
        uint32_t old_mask = dsa_irq_set_mask(~0u);
        uint32_t conflict = !(old_mask & DSA_CPU_IRQ_NPU) ||
                            dsa_irq_matmul_active || dsa_irq_result_valid;
        dsa_irq_set_mask(old_mask);
        if (conflict) return DSA_ERR_IRQ_BUSY;
    }
#endif
    status=configure_mmio_registers(config,&dataflow_mode);
    if (status!=DSA_SUCCESS) return status;

    cfg_word = dsa_build_cfg_word(config);
    (void)cfg_word;

    dsa_reg_write(NPU_REG_STATUS, NPU_STATUS_DONE);
    ctrl = dsa_matmul_ctrl(config, dataflow_mode);
    dsa_memory_barrier();
    dsa_reg_write(NPU_REG_CTRL, ctrl);

    do {
        status = dsa_reg_read(NPU_REG_STATUS);
        if (status & NPU_STATUS_DONE) {
            break;
        }
    } while (--timeout != 0u);

    if (timeout == 0u) {
        dsa_reg_write(NPU_REG_STATUS, NPU_STATUS_DONE);
        return 0x80000001u;
    }

    if (status & NPU_STATUS_ERR_MASK) {
        dsa_reg_write(NPU_REG_STATUS, NPU_STATUS_DONE);
        return (status & NPU_STATUS_ERR_MASK) >> NPU_STATUS_ERR_SHIFT;
    }

    dsa_memory_barrier();
    result = dsa_reg_read(NPU_REG_WB_DATA);
    dsa_reg_write(NPU_REG_STATUS, NPU_STATUS_DONE);
    dsa_memory_barrier();
    return result;
}

/* Shared explicit Conv MMIO protocol for both existing driver frontends. */
#include "dsa_conv_impl.h"
#include "dsa_vector_impl.h"

#include "dsa_prepared_impl.h"
