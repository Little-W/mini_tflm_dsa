#ifndef DSA_ACCEL_H
#define DSA_ACCEL_H

#include <stdint.h>
#include "dsa_matrix.h"
#include "dsa_conv.h"
#include "dsa_vector.h"

/* ========== AXI-Lite MMIO 基地址 ========== */
/* axi_soc maps the accelerator window at 0x1000_0000 in soc_top.sv. */
#define DSA_MMIO_BASE 0x10000000u

/* ========== NPU AXI-Lite 寄存器地址（字节偏移） ========== */
#define NPU_REG_CTRL         0x000u
#define NPU_REG_STATUS       0x004u
#define NPU_REG_WB_DATA      0x008u
#define NPU_REG_LHS_BASE     0x010u
#define NPU_REG_RHS_BASE     0x014u
#define NPU_REG_DST_BASE     0x018u
#define NPU_REG_BIAS_BASE    0x01Cu
#define NPU_REG_K            0x020u
#define NPU_REG_N            0x024u
#define NPU_REG_M            0x028u
#define NPU_REG_LHS_STRIDE_B 0x02Cu
#define NPU_REG_RHS_STRIDE_B 0x030u
#define NPU_REG_DST_STRIDE_B 0x034u
#define NPU_REG_LHS_ZP       0x038u
#define NPU_REG_RHS_ZP       0x03Cu
#define NPU_REG_DST_ZP       0x040u
#define NPU_REG_Q_MULT       0x044u
#define NPU_REG_Q_SHIFT      0x048u
#define NPU_REG_ACT_MIN      0x04Cu
#define NPU_REG_ACT_MAX      0x050u
#define NPU_REG_ZO_CTRL      0x140u
#define NPU_REG_ZO_SEED      0x144u
#define NPU_REG_ZO_SCALAR    0x148u
#define NPU_REG_ZO_CLZ_STAT   0x14Cu
#define NPU_REG_CMD_BASE_ADDR 0x150u
#define NPU_REG_CMD_CTRL      0x154u
#define NPU_REG_CMD_STATUS    0x158u
#define NPU_REG_IA_REUSE     0x054u
#define NPU_REG_W_REUSE      0x058u
#define NPU_REG_DATAFLOW     0x05Cu
#define NPU_REG_ROW_GROUPS        0x060u
#define NPU_REG_ROW_TAIL_TILES    0x064u
#define NPU_REG_COL_GROUPS        0x068u
#define NPU_REG_COL_TAIL_TILES    0x06Cu
#define NPU_REG_CONFIG_ABI    0x070u
#define NPU_REG_ID           0x0FCu

#define NPU_CTRL_START          (1u << 0)
#define NPU_CTRL_CFG_16BITS_IA  (1u << 1)
#define NPU_CTRL_PER_CHANNEL    (1u << 2)
#define NPU_CTRL_DATAFLOW_IS    (1u << 3)
#define NPU_CTRL_IRQ_ENABLE     (1u << 4)
#define NPU_CTRL_CFG_16X8       (1u << 5)

#define NPU_STATUS_DONE      (1u << 2)
#define NPU_STATUS_BUSY      (1u << 1)
#define NPU_STATUS_ERR_SHIFT 3u
#define NPU_STATUS_ERR_MASK  (3u << NPU_STATUS_ERR_SHIFT)

#define NPU_CMD_CTRL_START       (1u << 0)
#define NPU_CMD_CTRL_IRQ_ENABLE  (1u << 1)
#define NPU_CMD_CTRL_COUNT_SHIFT 16u

#define NPU_CMD_STATUS_READY     (1u << 0)
#define NPU_CMD_STATUS_BUSY      (1u << 1)
#define NPU_CMD_STATUS_DONE      (1u << 2)
#define NPU_CMD_STATUS_ERR_SHIFT 3u
#define NPU_CMD_STATUS_ERR_MASK  (3u << NPU_CMD_STATUS_ERR_SHIFT)
#define NPU_CMD_STATUS_PRESENT   (1u << 5)

#define NPU_ZO_PERTURB_ENABLE (1u << 0)
#define NPU_ZO_MODE_SHIFT     1u
#define NPU_ZO_MODE_MASK      (3u << NPU_ZO_MODE_SHIFT)
#define NPU_ZO_MODE_NORMAL    (0u << NPU_ZO_MODE_SHIFT)
#define NPU_ZO_MODE_EMA       (1u << NPU_ZO_MODE_SHIFT)
#define NPU_ZO_MODE_UPDATE    (2u << NPU_ZO_MODE_SHIFT)
#define NPU_ZO_SEED_LOAD      (1u << 3)
#define NPU_ZO_RWH_ENABLE     (1u << 4)
#define NPU_ZO_SR_ENABLE      (1u << 5)
#define NPU_ZO_EMA_NODECAY    (1u << 6)
#define NPU_ZO_CLS_ENABLE     (1u << 7)
#define NPU_ZO_TARGET_CLS(c)  (((uint32_t)(c) & 0xFu) << 8)
#define NPU_ZO_NUM_CLASSES(n) (((uint32_t)(n) & 0xFu) << 12)
#define NPU_ZO_H_IDX(h)       (((uint32_t)(h) & 0x3Fu) << 16)
#define NPU_ZO_COORD_ENABLE   (1u << 22)
#define NPU_ZO_MU_SEL_SHIFT   23u
#define NPU_ZO_MU_SEL_4       (0u << NPU_ZO_MU_SEL_SHIFT)
#define NPU_ZO_MU_SEL_2       (1u << NPU_ZO_MU_SEL_SHIFT)

#ifndef DSA_TILE_SIZE
#define DSA_TILE_SIZE 16u
#endif

#ifndef DSA_IA_CACHE_BLOCKS
#define DSA_IA_CACHE_BLOCKS 4u
#endif

/* Sector payload pool, not total BRAM bytes; 0 = legacy raw PS RAM. */
#ifndef DSA_PS_POOL_BYTES
#define DSA_PS_POOL_BYTES 0u
#endif

#ifndef DSA_PS_FRAME_COUNT
#define DSA_PS_FRAME_COUNT DSA_TILE_SIZE
#endif

/* Optional platform/host-test hooks, with identical register programming. */
#ifdef DSA_MMIO_CUSTOM
void dsa_mmio_write(uint32_t addr, uint32_t data);
uint32_t dsa_mmio_read(uint32_t addr);
#else
static inline void dsa_mmio_write(uint32_t addr, uint32_t data)
{
    *(volatile uint32_t *)(uintptr_t)addr = data;
}

static inline uint32_t dsa_mmio_read(uint32_t addr)
{
    return *(volatile uint32_t *)(uintptr_t)addr;
}

#endif

static inline void dsa_reg_write(uint32_t byte_offset, uint32_t data)
{
    dsa_mmio_write(DSA_MMIO_BASE + byte_offset, data);
}

static inline uint32_t dsa_reg_read(uint32_t byte_offset)
{
    return dsa_mmio_read(DSA_MMIO_BASE + byte_offset);
}

/* ========== 配置字位域定义 ========== */
#define CFG_OUT_W_S4   0x0u
#define CFG_OUT_W_S8   0x1u
#define CFG_OUT_W_S16  0x2u
#define CFG_OUT_W_S32  0x3u
#define CFG_OUT_W_S64  0x4u

#define CFG_BIAS_W_S8  (0x0u << 3)
#define CFG_BIAS_W_S16 (0x1u << 3)
#define CFG_BIAS_W_S32 (0x2u << 3)
#define CFG_BIAS_W_S64 (0x3u << 3)

#define CFG_B_W_S4  (0x0u << 5)
#define CFG_B_W_S8  (0x1u << 5)
#define CFG_B_W_S16 (0x2u << 5)

#define CFG_A_W_S4  (0x0u << 7)
#define CFG_A_W_S8  (0x1u << 7)
#define CFG_A_W_S16 (0x2u << 7)

#define CFG_PER_TENSOR  (0x0u << 9)
#define CFG_PER_CHANNEL (0x1u << 9)

/* ========== 返回状态码 ========== */
#define DSA_SUCCESS         0x00000000u
#define DSA_ERR_NULL_PTR    0x00000002u
#define DSA_ERR_INVALID_DIM 0x00000003u
#define DSA_ERR_IRQ_BUSY    0x80000002u
#define DSA_ERR_IRQ_UNSUPPORTED 0x80000003u

/* PicoRV32 NPU interrupt completion, one outstanding completion at a time.
 * Serialize all NPU accesses across tasks. Disable this interrupt before using
 * any synchronous polling driver, and consume its result before re-enabling.
 * The callback runs in interrupt context and must not submit NPU work or call
 * these APIs; its result pointer is valid only for the duration of the call.
 * Each completion masks IRQ 3 until explicitly enabled again.
 * When submitting a task through registers, set NPU_CTRL_IRQ_ENABLE in CTRL.
 * Keep IRQ enabled until the outstanding operation completes; the caller owns
 * the NPU until its completion is consumed. Protect that ownership across
 * tasks with the platform's lock. No IRQ API is callable from the callback.
 * Define DSA_PICORV32_IRQ when compiling dsa_accel.c for a platform that
 * connects IRQ 3 and uses the PicoRV32 q-register IRQ mode.
 * enable returns 0 on success and -1 when a result remains unconsumed or the
 * target is unsupported. take_result returns 1, 0, or -1 for a null pointer.
 */
typedef struct {
    uint32_t status;
    uint32_t wb_data;
} dsa_irq_result_t;
typedef void (*dsa_irq_callback_t)(const dsa_irq_result_t *result, void *context);
int dsa_irq_enable(dsa_irq_callback_t callback, void *context);
void dsa_irq_disable(void);
int dsa_irq_take_result(dsa_irq_result_t *result);

/* ========== 数据类型枚举 ========== */
typedef enum {
    DSA_DTYPE_S4 = 0,
    DSA_DTYPE_S8,
    DSA_DTYPE_S16,
    DSA_DTYPE_S32,
    DSA_DTYPE_S64
} dsa_dtype_t;

typedef enum {
    DSA_QUANT_PER_TENSOR = 0,
    DSA_QUANT_PER_CHANNEL = 1
} dsa_quant_mode_t;

typedef enum {
    DSA_DATAFLOW_WS = 0,
    DSA_DATAFLOW_IS = 1,
    DSA_DATAFLOW_AUTO = 2
} dsa_dataflow_mode_t;

/* ========== 矩阵乘法配置结构 ========== */
typedef struct {
    uint32_t lhs_ptr;
    uint32_t rhs_ptr;
    uint32_t dst_ptr;
    uint32_t bias_ptr;

    uint32_t K;
    uint32_t N;
    uint32_t M;

    uint32_t lhs_row_stride;
    uint32_t rhs_row_stride;
    uint32_t dst_row_stride;

    dsa_dtype_t lhs_dtype;
    dsa_dtype_t rhs_dtype;
    dsa_dtype_t bias_dtype;
    dsa_dtype_t out_dtype;
    dsa_dataflow_mode_t dataflow_mode;

    dsa_quant_mode_t quant_mode;
    int32_t lhs_offset;
    int32_t rhs_offset;
    int32_t dst_offset;

    int32_t dst_mult;
    int32_t dst_shift;

    uint32_t dst_mult_ptr;
    uint32_t dst_shift_ptr;

    int32_t act_min;
    int32_t act_max;

    uint32_t ia_reuse_num;
    uint32_t w_reuse_num;
    uint32_t lhs_tile_packed, rhs_tile_packed;
} dsa_matmul_config_t;

/* ========== 高层API ========== */
/* Pure schedule selection; use dsa_matrix_query once during preparation. */
uint32_t dsa_matmul_plan(const dsa_matmul_config_t *config,
    const dsa_matrix_limits_t *limits, dsa_schedule_t *schedule);
/* On a PicoRV32 IRQ build, reject polling while IRQ 3 is enabled or an IRQ
 * completion is outstanding. Other synchronous NPU APIs require the caller to
 * disable IRQ 3 and serialize access across tasks. */
uint32_t dsa_matmul_execute(const dsa_matmul_config_t *config);
/* Start a matrix operation and return immediately. Completion is reported by
 * the callback and dsa_irq_take_result; decode errors from result.status using
 * NPU_STATUS_ERR_MASK and NPU_STATUS_ERR_SHIFT. Return DSA_SUCCESS if started.
 * Serialize this call with every other NPU user for the full operation. A
 * busy device, pending DONE, enabled IRQ, or unconsumed result returns
 * DSA_ERR_IRQ_BUSY without acknowledging or replacing that completion. */
uint32_t dsa_matmul_start_irq(const dsa_matmul_config_t *config,
                              dsa_irq_callback_t callback, void *context);
uint32_t dsa_build_cfg_word(const dsa_matmul_config_t *config);
void dsa_matmul_config_init(dsa_matmul_config_t *config);
void dsa_matmul_select_reuse(uint32_t K, uint32_t N, uint32_t M,
                             uint32_t ia_cache_blocks,
                             dsa_dataflow_mode_t dataflow_mode,
                             uint32_t *ia_reuse_num,
                             uint32_t *w_reuse_num);


/* ORCA-QZO v3.2 (SC-BCGE+) single-coordinate perturbation helpers. */
static inline uint32_t dsa_zo_build_coord_ctrl(
    uint32_t coord_idx,
    uint32_t num_classes,
    uint32_t mu_sel,
    uint32_t extra_flags)
{
    return NPU_ZO_PERTURB_ENABLE |
           NPU_ZO_COORD_ENABLE |
           (mu_sel ? NPU_ZO_MU_SEL_2 : NPU_ZO_MU_SEL_4) |
           NPU_ZO_H_IDX(coord_idx) |
           NPU_ZO_NUM_CLASSES(num_classes) |
           extra_flags;
}

static inline int32_t dsa_zo_reflect_sign(int32_t w, int32_t z_sign, int32_t mu)
{
    if (z_sign >= 0) {
        return ((w + mu) > 127) ? -1 : 1;
    }
    return ((w - mu) < -127) ? 1 : -1;
}

#endif /* DSA_ACCEL_H */
