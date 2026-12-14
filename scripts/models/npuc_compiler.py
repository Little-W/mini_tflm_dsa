#!/usr/bin/env python3
"""Reusable Offline NPUC v2 Compiler for the Heterogeneous RV32IM + NPU SoC.

Precomputes offline:
  1. Per-layer Unified 64 KiB SRAM partitioning (scratch_banks, ia_banks,
     ps_banks, ps_rows_cap) taking external AXI read latency into account.
  2. On-chip Scratchpad activation placement (0xF000_0000 + offset) with
     disjoint ping-pong or safe backward overlap, falling back to off-chip
     SCRATCH_ARENA only when required.
  3. Exact GEMM/Conv2D tiling & hardware register parameters (ia_reuse,
     w_reuse, row_groups, row_tail_tiles, col_groups, col_tail_tiles,
     dataflow_mode WS/IS, ps_control, ctrl).
  4. Pre-packed RHS weights (16x16 tile-packed), int32 biases, per-channel
     Q31 multipliers/shifts, and 256-entry gemmlowp-exact Softmax Q31 LUT.
  5. Pre-baked 64-bit Plan C hardware command stream + compact NpuCmdReloc
     table, appended directly into the model's constant memory blob.
"""
from __future__ import annotations

from dataclasses import dataclass
import math
import struct
from typing import List, Optional, Tuple

# Plan / binary format constants (must match npu_cmd_stream_op.h)
MAGIC_NPUC = 0x4E505543
PLAN_VERSION_V1 = 1
PLAN_VERSION_V2 = 2

FLAG_V2_UNIFIED_SRAM = 1 << 0
FLAG_V2_RHS_TILE_PACKED = 1 << 1

# Relocation target kinds (must match npu_cmd_stream_op.h)
RELOC_GRAPH_IN = 0
RELOC_GRAPH_OUT = 1
RELOC_WEIGHTS_BLOB = 2
RELOC_SCRATCH_ARENA = 3

# Layer kinds
LAYER_CONV2D = 1
LAYER_MAXPOOL2D = 2
LAYER_FC = 3
LAYER_SOFTMAX = 4
LAYER_DWCONV2D = 5
LAYER_AVGPOOL2D = 6
LAYER_CONV_ADD_FUSED = 7

# Hardware constants (must match dsa_accel.h / dsa_conv.h / dsa_vector.h / dsa_memory.h / dsa_cmd_stream.h)
SCRATCHPAD_BASE = 0xF0000000
TILE_SIZE = 16
PS_FRAME_COUNT = 16
PS_DIR_ROWS = 1024
AXI_BUS_BYTES = 8
IM2COL_CACHE_BYTES = 4096

# Command stream opcodes
DSA_CMD_OP_WRITE_REG = 0
DSA_CMD_OP_WAIT_IDLE = 1
DSA_CMD_OP_END = 2
DSA_CMD_OP_BURST_NEXT = 3

# NPU register offsets
NPU_REG_CTRL = 0x000
NPU_REG_LHS_BASE = 0x010
NPU_REG_RHS_BASE = 0x014
NPU_REG_DST_BASE = 0x018
NPU_REG_BIAS_BASE = 0x01C
NPU_REG_K = 0x020
NPU_REG_N = 0x024
NPU_REG_M = 0x028
NPU_REG_LHS_STRIDE_B = 0x02C
NPU_REG_RHS_STRIDE_B = 0x030
NPU_REG_DST_STRIDE_B = 0x034
NPU_REG_LHS_ZP = 0x038
NPU_REG_RHS_ZP = 0x03C
NPU_REG_DST_ZP = 0x040
NPU_REG_Q_MULT = 0x044
NPU_REG_Q_SHIFT = 0x048
NPU_REG_ACT_MIN = 0x04C
NPU_REG_ACT_MAX = 0x050
NPU_REG_IA_REUSE = 0x054
NPU_REG_W_REUSE = 0x058
NPU_REG_DATAFLOW = 0x05C
NPU_REG_ROW_GROUPS = 0x060
NPU_REG_ROW_TAIL_TILES = 0x064
NPU_REG_COL_GROUPS = 0x068
NPU_REG_COL_TAIL_TILES = 0x06C

NPU_REG_CONV_INPUT_BASE = 0x074
NPU_REG_CONV_INPUT_HW = 0x078
NPU_REG_CONV_CHANNELS = 0x07C
NPU_REG_CONV_GROUP_OFFSET = 0x080
NPU_REG_CONV_KERNEL_HW = 0x084
NPU_REG_CONV_OUTPUT_HW = 0x088
NPU_REG_CONV_STRIDE_HW = 0x08C
NPU_REG_CONV_DILATION_HW = 0x090
NPU_REG_CONV_PADDING_HW = 0x094
NPU_REG_CONV_INPUT_OFFSET = 0x098

NPU_REG_VECTOR_OP = 0x0B0
NPU_REG_VECTOR_LENGTH = 0x0B4
NPU_REG_VECTOR_ADD_INPUT1_MULT = 0x0CC
NPU_REG_VECTOR_ADD_INPUT2_MULT = 0x0D4

NPU_REG_IA_BANKS = 0x108
NPU_REG_SHARED_SCRATCH_BANKS = 0x118
NPU_REG_PS_CONTROL = 0x120
NPU_REG_FUSE_CTRL = 0x15C
NPU_REG_FUSE_RHS_BASE = 0x160
NPU_REG_FUSE_ZP = 0x164
NPU_REG_FUSE_OUT_MULT = 0x168
NPU_REG_FUSE_OUT_SHIFT = 0x16C

# NPU_REG_CTRL bits
NPU_CTRL_START = 1 << 0
NPU_CTRL_CFG_16BITS_IA = 1 << 1
NPU_CTRL_PER_CHANNEL = 1 << 2
NPU_CTRL_DATAFLOW_IS = 1 << 3
NPU_CTRL_IRQ_ENABLE = 1 << 4
NPU_CTRL_HW_CONV = 1 << 6
NPU_CTRL_VECTOR_ENGINE = 1 << 8
NPU_CTRL_RHS_TILE_PACKED = 1 << 10

# Vector opcodes
DSA_VECTOR_OP_DW_S8 = 0
DSA_VECTOR_OP_AVGPOOL_S8 = 1
DSA_VECTOR_OP_MAXPOOL_S8 = 2
DSA_VECTOR_OP_SOFTMAX_S8 = 10

# PS control flags
DSA_PS_CTRL_RAW = 1 << 0
DSA_PS_CTRL_FRAME = 1 << 1
DSA_PS_CTRL_SLICE_16 = 1 << 2


def ceil_div(a: int, b: int) -> int:
    return (a + b - 1) // b if a > 0 else 0


def align_up(val: int, align: int) -> int:
    return (val + align - 1) & ~(align - 1)


def u32(val: int) -> int:
    return val & 0xFFFFFFFF


def conv_pair(first: int, second: int) -> int:
    return (first & 0xFFFF) | ((second & 0xFFFF) << 16)


def cmd_encode(op: int, reg_offset: int, reg_data: int) -> int:
    return ((op & 0x3) << 62) | ((reg_offset & 0xFFF) << 32) | (reg_data & 0xFFFFFFFF)


def cmd_write_reg(reg_offset: int, reg_data: int) -> int:
    return cmd_encode(DSA_CMD_OP_WRITE_REG, reg_offset, reg_data)


def cmd_wait_idle() -> int:
    return cmd_encode(DSA_CMD_OP_WAIT_IDLE, 0, 0)


def cmd_end() -> int:
    return cmd_encode(DSA_CMD_OP_END, 0, 0)


def cmd_burst_next(count: int) -> int:
    return cmd_encode(DSA_CMD_OP_BURST_NEXT, 0, count & 0xFF)


# ---------------------------------------------------------------------------
# Bit-exact TFLM / gemmlowp quantization and Softmax LUT math
# ---------------------------------------------------------------------------

def quantize_multiplier(double_multiplier: float) -> Tuple[int, int]:
    """Bit-exact equivalent of tflite::QuantizeMultiplier."""
    if double_multiplier == 0.0:
        return 0, 0
    q, shift = math.frexp(double_multiplier)
    q_fixed = int(math.floor(q * (1 << 31) + 0.5))
    assert q_fixed <= (1 << 31)
    if q_fixed == (1 << 31):
        q_fixed //= 2
        shift += 1
    if shift < -31:
        shift = 0
        q_fixed = 0
    if shift > 30:
        shift = 30
        q_fixed = (1 << 31) - 1
    return q_fixed, shift


def _s32(x: int) -> int:
    x &= 0xFFFFFFFF
    return x - 0x100000000 if (x & 0x80000000) else x


def _srdhm(a: int, b: int) -> int:
    """gemmlowp::SaturatingRoundingDoublingHighMul(int32_t, int32_t)."""
    if a == -0x80000000 and b == -0x80000000:
        return 0x7FFFFFFF
    ab_64 = a * b
    nudge = (1 << 30) if ab_64 >= 0 else (1 - (1 << 30))
    total = ab_64 + nudge
    # C++ signed integer division truncates toward zero
    if total >= 0:
        return total // (1 << 31)
    return -((-total) // (1 << 31))


def _rounding_divide_by_pot(x: int, exponent: int) -> int:
    """gemmlowp::RoundingDivideByPOT(int32_t, int)."""
    if exponent == 0:
        return x
    mask = (1 << exponent) - 1
    remainder = x & mask
    threshold = (mask >> 1) + (1 if x < 0 else 0)
    return (x >> exponent) + (1 if remainder > threshold else 0)


def _saturating_rounding_mul_by_pot_neg(x: int, neg_exp: int) -> int:
    return _rounding_divide_by_pot(x, neg_exp)


def _multiply_by_quantized_multiplier_gt1(x: int, quantized_multiplier: int, left_shift: int) -> int:
    return _srdhm(x * (1 << left_shift), quantized_multiplier)


def _exp_on_interval_neg_quarter_to_0(a: int) -> int:
    """gemmlowp::exp_on_interval_between_negative_one_quarter_and_0_excl (Q0.31)."""
    constant_term = 1895147668  # round(exp(-1/8) * 2^31)
    constant_1_over_3 = 715827883  # round((1/3) * 2^31)
    x = _s32(a + (1 << 28))  # a + 1/8 in Q0.31
    x2 = _srdhm(x, x)
    x3 = _srdhm(x2, x)
    x4 = _srdhm(x2, x2)
    x4_over_4 = _saturating_rounding_mul_by_pot_neg(x4, 2)
    poly = _saturating_rounding_mul_by_pot_neg(
        _s32(_srdhm(_s32(x4_over_4 + x3), constant_1_over_3) + x2), 1
    )
    return _s32(constant_term + _srdhm(constant_term, _s32(x + poly)))


def _exp_on_negative_values_q5(a: int) -> int:
    """gemmlowp::exp_on_negative_values(FixedPoint<int32_t, 5>) -> Q0.31."""
    k_frac_bits = 26  # 31 - 5
    k_one_quarter = 1 << (k_frac_bits - 2)  # 1 << 24
    mask = k_one_quarter - 1
    a_mod_q_minus_q = _s32((a & mask) - k_one_quarter)
    # Rescale<0> from Q5.26 to Q0.31 shifts left by 5
    rescaled = _s32(a_mod_q_minus_q << 5)
    result = _exp_on_interval_neg_quarter_to_0(rescaled)
    remainder = _s32(a_mod_q_minus_q - a)

    barrel = [
        (-2, 1672461947),
        (-1, 1302514674),
        (0, 790015084),
        (1, 290630308),
        (2, 39332535),
        (3, 720401),
        (4, 242),
    ]
    for exp_bit, mult in barrel:
        shift_amt = k_frac_bits + exp_bit
        if remainder & (1 << shift_amt):
            result = _srdhm(result, mult)

    if a == 0:
        return 0x7FFFFFFF
    return result


def populate_softmax_vce_table(beta: float, input_scale: float) -> List[int]:
    """Bit-exact equivalent of PreprocessSoftmaxScaling + PopulateSoftmaxVceTable."""
    k_scaled_diff_int_bits = 5
    max_real_mult = float((1 << 31) - 1)
    input_beta_real_mult = min(
        float(beta) * float(input_scale) * float(1 << (31 - k_scaled_diff_int_bits)),
        max_real_mult,
    )
    input_multiplier, input_left_shift = quantize_multiplier(input_beta_real_mult)
    # CalculateInputRadius(5, input_left_shift, total_signed_bits=31)
    max_input_rescaled = (
        1.0
        * ((1 << k_scaled_diff_int_bits) - 1)
        * (1 << (31 - k_scaled_diff_int_bits))
        / float(1 << input_left_shift)
    )
    diff_min = -int(math.floor(max_input_rescaled))

    table = []
    for distance in range(256):
        difference = -distance
        if difference < diff_min:
            table.append(0)
        else:
            scaled = _multiply_by_quantized_multiplier_gt1(
                difference, input_multiplier, input_left_shift
            )
            table.append(_exp_on_negative_values_q5(scaled))
    return table


# ---------------------------------------------------------------------------
# Weight packing (matches dsa_matrix_pack in repo/drivers/dsa_matrix.h)
# ---------------------------------------------------------------------------

def pack_rhs_weights_s8(raw_weights: bytes, rows: int, depth: int) -> bytes:
    """Pack [rows, depth] row-major int8 weights into [ceil(rows/16), ceil(depth/16), 16, 16]."""
    rt = ceil_div(rows, TILE_SIZE)
    kt = ceil_div(depth, TILE_SIZE)
    out = bytearray(rt * kt * 256)
    pos = 0
    for row_tile in range(rt):
        r_base = row_tile * TILE_SIZE
        for depth_tile in range(kt):
            d_base = depth_tile * TILE_SIZE
            for r_off in range(TILE_SIZE):
                r = r_base + r_off
                if r < rows:
                    row_start = r * depth
                    for k_off in range(TILE_SIZE):
                        d = d_base + k_off
                        out[pos] = raw_weights[row_start + d] if d < depth else 0
                        pos += 1
                else:
                    pos += TILE_SIZE
    return bytes(out)


# ---------------------------------------------------------------------------
# Compiler data structures
# ---------------------------------------------------------------------------

@dataclass
class CompilerConfig:
    ext_read_latency: int = 8
    total_sram_bytes: int = 65536
    bank_bytes: int = 8192
    enable_unified_sram: bool = True
    ia_compact: bool = False  # Matches IA_COMPACT_ENABLE=0 in SoC RTL
    rhs_tile_packed: bool = True
    ps_force_raw: bool = True
    max_oa_fifo_banks: int = 8  # Matches OUT_RING_BANKS=8 in unified 8 KiB-bank RTL

    @property
    def total_banks(self) -> int:
        return self.total_sram_bytes // self.bank_bytes

    @property
    def ia_slot_bytes(self) -> int:
        return 256 if self.ia_compact else 512


@dataclass
class AddParams:
    input1_offset: int
    input2_offset: int
    input1_multiplier: int
    input1_shift: int
    input2_multiplier: int
    input2_shift: int
    left_shift: int
    output_multiplier: int
    output_shift: int
    output_offset: int
    activation_min: int = -128
    activation_max: int = 127


@dataclass
class LayerIR:
    idx: int
    name: str
    kind: int  # LAYER_CONV2D / LAYER_MAXPOOL2D / LAYER_FC / LAYER_SOFTMAX / LAYER_DWCONV2D / LAYER_AVGPOOL2D / LAYER_CONV_ADD_FUSED
    in_h: int
    in_w: int
    in_c: int
    out_h: int
    out_w: int
    out_c: int
    k_h: int = 1
    k_w: int = 1
    stride_h: int = 1
    stride_w: int = 1
    pad_top: int = 0
    pad_left: int = 0
    in_zp: int = 0
    out_zp: int = 0
    filter_zp: int = 0
    act_min: int = -128
    act_max: int = 127
    in_scale: float = 1.0
    out_scale: float = 1.0
    beta: float = 1.0
    per_channel: int = 0
    filter_data: bytes = b""
    bias_data: bytes = b""
    filter_scales: Tuple[float, ...] = ()
    pre_packed_filter: bool = False
    pre_mults: Optional[Tuple[int, ...]] = None
    pre_shifts: Optional[Tuple[int, ...]] = None
    add_params: Optional[AddParams] = None
    softmax_lut: Optional[Tuple[int, ...]] = None
    in_loc_override: Optional[Tuple[str, int]] = None
    in2_loc_override: Optional[Tuple[str, int]] = None
    out_loc_override: Optional[Tuple[str, int]] = None
    scratch_banks_override: Optional[int] = None
    dilation_h: int = 1
    dilation_w: int = 1

    @property
    def in_bytes(self) -> int:
        if self.kind in (LAYER_FC, LAYER_SOFTMAX):
            return self.in_h * self.in_c
        return self.in_h * self.in_w * self.in_c

    @property
    def out_bytes(self) -> int:
        if self.kind in (LAYER_FC, LAYER_SOFTMAX):
            return self.in_h * self.out_c
        return self.out_h * self.out_w * self.out_c


@dataclass
class TilingPlan:
    is_mode: int  # 0=WS, 1=IS
    ia_reuse: int
    w_reuse: int
    row_groups: int
    row_tail_tiles: int
    col_groups: int
    col_tail_tiles: int
    ps_control: int
    ia_banks: int
    ps_banks: int
    scratch_banks: int
    ps_rows_cap: int
    est_cycles: int


@dataclass
class CompiledLayerSummary:
    idx: int
    name: str
    kind_name: str
    in_loc: str
    out_loc: str
    scratch_banks: int
    ia_banks: int
    ps_banks: int
    ps_rows_cap: int
    mode: str
    ia_reuse: int
    w_reuse: int
    row_groups: int
    col_groups: int
    ps_control: int
    cmd_count: int


# ---------------------------------------------------------------------------
# Unified SRAM partition & tiling solver (matches gempact_tiling.h & RTL)
# ---------------------------------------------------------------------------

def _legal_ia_banks(total_banks: int, scratch_banks: int, bank_bytes: int = 8192) -> List[int]:
    """Legal IA bank counts in RTL: with 8 KiB banks, 1 bank already fills the 128-row output ring."""
    max_ia = total_banks - scratch_banks - 1
    if bank_bytes >= 8192:
        return [1] if max_ia >= 1 else []
    return [b for b in (1, 2, 4) if b <= max_ia]


def _min_overlap_footprint(layer: LayerIR, r_reuse: int = 1, is_mode: int = 0) -> int:
    """Safe backward overlap Scratchpad footprint for spatial ops."""
    a_in, a_out = layer.in_bytes, layer.out_bytes
    if layer.kind in (LAYER_FC, LAYER_SOFTMAX):
        return a_in + a_out
    if layer.kind in (LAYER_MAXPOOL2D, LAYER_DWCONV2D, LAYER_AVGPOOL2D):
        if layer.out_h == 1 and layer.out_w == 1:
            return a_in + a_out
        halo_rows = max(1, layer.k_h - layer.pad_top)
        raw_margin = (halo_rows * layer.in_w + layer.k_w + 4) * layer.in_c + 256
        margin = ceil_div(raw_margin, layer.in_c) * layer.in_c
        return (a_in if a_out <= a_in else a_out) + margin
    if layer.kind in (LAYER_CONV2D, LAYER_CONV_ADD_FUSED):
        if is_mode:
            t_c = ceil_div(layer.out_c, TILE_SIZE)
            if ceil_div(t_c, max(1, r_reuse)) > 1:
                return a_in + a_out
            group_pix = TILE_SIZE
        else:
            group_pix = TILE_SIZE * max(1, r_reuse)
        if layer.k_h == 1 and layer.k_w == 1:
            margin = group_pix * layer.in_c + 256
        else:
            extra_rows = ceil_div(group_pix, max(1, layer.out_w)) * layer.stride_h + (layer.k_h - 1)
            margin = extra_rows * layer.in_w * layer.in_c + 256
        return (a_in if a_out <= a_in else a_out) + margin
    return a_in + a_out


def _supported_reuses(cap: int, disallow_25: bool = False) -> List[int]:
    vals = []
    v = 1
    while v <= cap and v <= 64:
        vals.append(v)
        v <<= 1
    if not disallow_25 and 25 <= cap:
        vals.append(25)
    vals.sort()
    return vals if vals else [1]


def solve_gemm_tiling(
    rows: int,
    depth: int,
    cols: int,
    per_channel: int,
    scratch_banks: int,
    cfg: CompilerConfig,
    in_onchip: bool,
    out_onchip: bool,
    is_conv: bool = False,
    in_h: int = 0,
    in_w: int = 0,
    in_c: int = 0,
    out_w: int = 0,
    k_h: int = 1,
    stride_h: int = 1,
) -> TilingPlan:
    """Solve optimal (ia_banks, ps_banks, dataflow, ia_reuse, w_reuse, ps_control)
    for a Conv2D or FC/Pointwise-GEMM layer given scratch_banks and external AXI read latency."""
    k_t = ceil_div(depth, TILE_SIZE)
    lat = cfg.ext_read_latency
    best_raw: Optional[TilingPlan] = None
    best_sliced: Optional[TilingPlan] = None

    for ia_banks in _legal_ia_banks(cfg.total_banks, scratch_banks, cfg.bank_bytes):
        ps_banks = cfg.total_banks - scratch_banks - ia_banks
        ia_bytes = ia_banks * cfg.bank_bytes
        ps_bytes = ps_banks * cfg.bank_bytes
        ps_rows_cap = ps_bytes // 64
        ia_slots = ia_bytes // cfg.ia_slot_bytes
        r_cap = min(max(1, ia_slots // 2), cfg.max_oa_fifo_banks)

        for is_mode in (0, 1):
            sr = cols if is_mode else rows
            sc = rows if is_mode else cols
            tr = ceil_div(sr, TILE_SIZE)
            tc = ceil_div(sc, TILE_SIZE)

            w_cap = min(tc, PS_FRAME_COUNT)
            r_cands = _supported_reuses(r_cap, disallow_25=bool(is_mode and per_channel))
            w_cands = _supported_reuses(w_cap, disallow_25=False)

            for r in r_cands:
                # Skip dominated R larger than needed
                if r > 1 and sr <= ((r >> 1) * TILE_SIZE):
                    continue
                rows_grp = min(sr, r * TILE_SIZE)
                row_groups = ceil_div(tr, r)
                row_tail = (tr % r) if (tr % r) else r

                for w in w_cands:
                    if w > 1 and sc <= ((w >> 1) * TILE_SIZE):
                        continue
                    col_groups = ceil_div(tc, w)
                    col_tail = (tc % w) if (tc % w) else w

                    # RAW PS payload check (DSA_PS_FORCE_RAW=1 -> 64B/row).
                    # Prefer non-sliced RAW (0x1); SLICE_16 (0x7) is strictly a last-resort fallback.
                    ps_control = DSA_PS_CTRL_RAW
                    is_sliced = False
                    sliced_pen = 0
                    if k_t > 1:
                        payload_bytes = rows_grp * w * TILE_SIZE * 4
                        if payload_bytes > ps_bytes or (rows_grp * w > PS_DIR_ROWS):
                            slice_rows = min(rows_grp, 16)
                            if slice_rows * w * TILE_SIZE * 4 > ps_bytes:
                                continue
                            ps_control = DSA_PS_CTRL_RAW | DSA_PS_CTRL_FRAME | DSA_PS_CTRL_SLICE_16
                            is_sliced = True
                            num_slices = ceil_div(rows_grp, slice_rows)
                            sliced_pen = (num_slices - 1) * row_groups * (rows_grp * w * 8 + tc * k_t * 32)

                    # Cycle cost model incorporating ext_read_latency, 4 KiB im2col cache,
                    # and hardware pipeline overheads (aligned with dsa_memory_schedule.h & RTL).
                    frames = row_groups * tc * k_t
                    # Per-group setup + per-channel param service overhead
                    param_passes = 1 if is_mode else row_groups
                    group_setup = row_groups * col_groups * 16 + (
                        (row_groups if is_mode else row_groups * ceil_div(cols, TILE_SIZE)) * 12
                        if per_channel
                        else 0
                    )

                    # Hardware im2col 4 KiB cache footprint model (for HW_CONV layers):
                    # Across the K-loop, kernel row taps are traversed sequentially, so the active
                    # working set in the 4 KiB im2col cache is out_rows_span * stride_h input rows.
                    im2col_miss_cyc = 0
                    if is_conv and in_h > 0 and in_w > 0 and in_c > 0 and out_w > 0:
                        positions = min(rows, (w if is_mode else r) * TILE_SIZE)
                        out_rows_span = ceil_div(positions, out_w)
                        in_rows_span = min(in_h, out_rows_span * stride_h)
                        im2col_footprint = in_rows_span * in_w * in_c
                        if im2col_footprint > IM2COL_CACHE_BYTES and k_t > 1:
                            overflow_frac = (im2col_footprint - IM2COL_CACHE_BYTES) / float(im2col_footprint)
                            lhs_rounds_conv = row_groups if is_mode else col_groups
                            im2col_miss_cyc = int(rows * depth * lhs_rounds_conv * overflow_frac * 0.5)

                    # Stationary 16-bit im2col shift overhead in HW_CONV IS mode (~2 cyc/frame)
                    im2col_is_shift_cyc = (frames * 2) if (is_conv and is_mode) else 0
                    array_cyc = (
                        (sr + (TILE_SIZE - 1) * row_groups) * tc * k_t
                        + frames * 16
                        + sliced_pen
                        + im2col_miss_cyc
                        + im2col_is_shift_cyc
                    )
                    requant_cyc = rows * ceil_div(cols, TILE_SIZE) * 4

                    # Operand traffic
                    lhs_rounds = row_groups if is_mode else col_groups
                    rhs_rounds = col_groups if is_mode else row_groups
                    if is_conv and in_h > 0 and in_w > 0 and in_c > 0:
                        # Hardware im2col reads 8-bit source pixels through the 4 KiB cache
                        lhs_bytes_total = in_h * in_w * in_c * lhs_rounds
                    else:
                        lhs_bytes_total = rows * depth * lhs_rounds
                    rhs_bytes_total = cols * depth * rhs_rounds
                    param_bytes = cols * 12 * param_passes

                    # Weights & params are always in external AXI RAM.
                    # WS weight_loader fetches packed 16x16 RHS tiles in 256B bursts;
                    # IS streams RHS through ia_loader (~64B effective burst).
                    if cfg.rhs_tile_packed:
                        wt_burst_bytes = 64 if is_mode else 256
                    else:
                        wt_burst_bytes = min(256, max(16, depth))
                    wt_cyc = ceil_div(rhs_bytes_total + param_bytes, AXI_BUS_BYTES) + (
                        (ceil_div(rhs_bytes_total, wt_burst_bytes) + param_passes * 3) * lat
                    )
                    # Activations: 1-cycle local SRAM if on-chip, else ext AXI latency
                    if in_onchip:
                        act_r_cyc = ceil_div(lhs_bytes_total, AXI_BUS_BYTES)
                    else:
                        act_r_cyc = ceil_div(lhs_bytes_total, AXI_BUS_BYTES) + (
                            ceil_div(lhs_bytes_total, 128) * lat
                        )
                    out_bytes = rows * cols
                    if out_onchip:
                        act_w_cyc = ceil_div(out_bytes, AXI_BUS_BYTES)
                    else:
                        act_w_cyc = ceil_div(out_bytes, AXI_BUS_BYTES) + (
                            ceil_div(out_bytes, 64) * max(1, lat // 2)
                        )

                    # Ring-buffer drain tail: vec_requant overlaps with next group's K-accumulation;
                    # only the final group's drain tail or k_t < 4 rate gap is exposed.
                    if k_t == 1:
                        stall_cyc = 0
                    else:
                        drain_gap = max(0, 4 * w * rows_grp - k_t * w * (rows_grp + 16))
                        stall_cyc = drain_gap

                    total_cyc = max(max(array_cyc, requant_cyc), wt_cyc + act_r_cyc + act_w_cyc) + stall_cyc + group_setup
                    cand = TilingPlan(
                        is_mode=is_mode,
                        ia_reuse=r,
                        w_reuse=w,
                        row_groups=row_groups,
                        row_tail_tiles=row_tail,
                        col_groups=col_groups,
                        col_tail_tiles=col_tail,
                        ps_control=ps_control,
                        ia_banks=ia_banks,
                        ps_banks=ps_banks,
                        scratch_banks=scratch_banks,
                        ps_rows_cap=ps_rows_cap,
                        est_cycles=total_cyc,
                    )
                    key = (cand.est_cycles, cand.is_mode, frames, -cand.ps_banks)
                    if not is_sliced:
                        if best_raw is None or key < (
                            best_raw.est_cycles,
                            best_raw.is_mode,
                            best_raw.row_groups * ceil_div(rows if best_raw.is_mode else cols, TILE_SIZE) * k_t,
                            -best_raw.ps_banks,
                        ):
                            best_raw = cand
                    else:
                        if best_sliced is None or key < (
                            best_sliced.est_cycles,
                            best_sliced.is_mode,
                            best_sliced.row_groups * ceil_div(rows if best_sliced.is_mode else cols, TILE_SIZE) * k_t,
                            -best_sliced.ps_banks,
                        ):
                            best_sliced = cand

    best = best_raw if best_raw is not None else best_sliced
    assert best is not None, f"No legal tiling found for ({rows}, {depth}, {cols}) with scratch_banks={scratch_banks}"
    return best


# ---------------------------------------------------------------------------
# Graph-level NPUC v2 compiler
# ---------------------------------------------------------------------------

def compile_graph_v2(
    layers: List[LayerIR],
    cfg: CompilerConfig,
) -> Tuple[bytes, bytes, List[CompiledLayerSummary], int, int, int]:
    """Compile a sequential list of LayerIR into NPUC v2 binary blobs.

    Returns:
      (const_blob, custom_options_v2, summaries, num_cmds, num_relocs, offchip_scratch_bytes)
    """
    n_layers = len(layers)
    assert n_layers >= 1

    # 1. Determine intermediate activation placement (on-chip unified SRAM vs off-chip arena)
    #    and minimal required scratch_banks across the graph.
    edge_sizes = [layers[i].out_bytes for i in range(n_layers - 1)]

    # Compute disjoint ping-pong footprint for intermediate edges
    even_max = max((align_up(edge_sizes[i], 64) for i in range(0, len(edge_sizes), 2)), default=0)
    odd_max = max((align_up(edge_sizes[i], 64) for i in range(1, len(edge_sizes), 2)), default=0)
    disjoint_total = align_up(even_max + odd_max, 64)

    max_scratch_banks = max(0, cfg.total_banks - 2)  # Leave >= 2 banks (1 IA + 1 PS)
    max_scratch_bytes = max_scratch_banks * cfg.bank_bytes

    # Decide per-edge placement:
    #   ("SRAM", offset) for on-chip unified Scratchpad (0xF000_0000 + offset)
    #   ("ARENA", offset) for off-chip SCRATCH_ARENA (needs kRelocScratchArena)
    edge_placement: List[Tuple[str, int]] = []
    offchip_scratch_bytes = 0
    layer_scratch_banks: List[int] = [0] * n_layers

    has_dag_overrides = any(
        l.in_loc_override is not None or l.out_loc_override is not None or l.in2_loc_override is not None
        for l in layers
    )
    if has_dag_overrides:
        arena_end = 0
        for i, l in enumerate(layers):
            if l.in_loc_override and l.in_loc_override[0] == "ARENA":
                arena_end = max(arena_end, l.in_loc_override[1] + l.in_bytes)
            if l.in2_loc_override and l.in2_loc_override[0] == "ARENA":
                arena_end = max(arena_end, l.in2_loc_override[1] + l.out_bytes)
            if l.out_loc_override and l.out_loc_override[0] == "ARENA":
                arena_end = max(arena_end, l.out_loc_override[1] + l.out_bytes)
            if l.scratch_banks_override is not None:
                layer_scratch_banks[i] = l.scratch_banks_override
            else:
                hw = 0
                if l.in_loc_override and l.in_loc_override[0] == "SRAM":
                    hw = max(hw, l.in_loc_override[1] + l.in_bytes)
                if l.in2_loc_override and l.in2_loc_override[0] == "SRAM":
                    hw = max(hw, l.in2_loc_override[1] + l.out_bytes)
                if l.out_loc_override and l.out_loc_override[0] == "SRAM":
                    hw = max(hw, l.out_loc_override[1] + l.out_bytes)
                layer_scratch_banks[i] = min(max_scratch_banks, ceil_div(hw, cfg.bank_bytes))
        offchip_scratch_bytes = align_up(arena_end, 64)
    elif cfg.enable_unified_sram and len(edge_sizes) > 0 and max_scratch_banks > 0:
        if disjoint_total <= max_scratch_bytes:
            # All intermediate activations fit disjointly in unified SRAM!
            slot_a = 0
            slot_b = align_up(even_max, 64)
            for i in range(len(edge_sizes)):
                off = slot_a if (i % 2 == 0) else slot_b
                edge_placement.append(("SRAM", off))
            # Per-layer required scratch_banks (minimum banks covering live in & out)
            for i in range(n_layers):
                high_water = 0
                if i > 0:
                    _, in_off = edge_placement[i - 1]
                    high_water = max(high_water, in_off + edge_sizes[i - 1])
                if i < n_layers - 1:
                    _, out_off = edge_placement[i]
                    high_water = max(high_water, out_off + edge_sizes[i])
                layer_scratch_banks[i] = min(max_scratch_banks, ceil_div(high_water, cfg.bank_bytes))
        else:
            # Per-edge greedy placement with safe backward overlap fallback, spilling to ARENA if needed
            arena_even = 0
            arena_odd = 0
            cur_sram_off = 0
            for i in range(len(edge_sizes)):
                sz = edge_sizes[i]
                prev_loc = edge_placement[i - 1] if i > 0 else None
                if prev_loc and prev_loc[0] == "SRAM":
                    prev_off = prev_loc[1]
                    prev_sz = edge_sizes[i - 1]
                    # Try disjoint in max_scratch_bytes
                    cand_off = align_up(prev_off + prev_sz, 64) if prev_off == 0 else 0
                    if cand_off + sz <= max_scratch_bytes and not (
                        cand_off < prev_off + prev_sz and prev_off < cand_off + sz
                    ):
                        edge_placement.append(("SRAM", cand_off))
                        continue
                    # Try safe backward overlap when layer[i] supports it
                    ovl = _min_overlap_footprint(layers[i])
                    if ovl <= max_scratch_bytes and prev_off >= align_up(ovl - prev_sz, 64):
                        edge_placement.append(("SRAM", 0))
                        continue
                elif sz <= max_scratch_bytes:
                    edge_placement.append(("SRAM", 0))
                    continue

                # Spill this edge to off-chip SCRATCH_ARENA
                if i % 2 == 0:
                    arena_even = max(arena_even, align_up(sz, 64))
                    edge_placement.append(("ARENA", 0))
                else:
                    arena_odd = max(arena_odd, align_up(sz, 64))
                    edge_placement.append(("ARENA", -1))  # resolved below

            arena_slot_b = align_up(arena_even, 64)
            offchip_scratch_bytes = align_up(arena_slot_b + arena_odd, 64)
            edge_placement = [
                ("ARENA", arena_slot_b) if (loc == "ARENA" and off == -1) else (loc, off)
                for (loc, off) in edge_placement
            ]
            for i in range(n_layers):
                high_water = 0
                if i > 0 and edge_placement[i - 1][0] == "SRAM":
                    high_water = max(high_water, edge_placement[i - 1][1] + edge_sizes[i - 1])
                if i < n_layers - 1 and edge_placement[i][0] == "SRAM":
                    high_water = max(high_water, edge_placement[i][1] + edge_sizes[i])
                layer_scratch_banks[i] = min(max_scratch_banks, ceil_div(high_water, cfg.bank_bytes))
    else:
        # Unified SRAM disabled: use off-chip SCRATCH_ARENA ping-pong
        slot_a = 0
        slot_b = align_up(even_max, 64)
        offchip_scratch_bytes = align_up(slot_b + odd_max, 64)
        for i in range(len(edge_sizes)):
            edge_placement.append(("ARENA", slot_a if (i % 2 == 0) else slot_b))
        layer_scratch_banks = [0] * n_layers

    # 2. Build constant blob (pre-packed weights, biases, mults, shifts, softmax LUT)
    blob = bytearray()

    def append_blob(payload: bytes, align: int = 4) -> int:
        pad = align_up(len(blob), align) - len(blob)
        if pad:
            blob.extend(b"\x00" * pad)
        off = len(blob)
        blob.extend(payload)
        return off

    # 3. Emit pre-baked 64-bit command stream & relocation table
    cmds: List[int] = []
    relocs: List[Tuple[int, int, int]] = []  # (cmd_idx, target_kind, offset)
    summaries: List[CompiledLayerSummary] = []

    def emit_reg(reg: int, val: int, reloc_kind: Optional[int] = None, reloc_off: int = 0):
        idx = len(cmds)
        cmds.append(cmd_write_reg(reg, val))
        if reloc_kind is not None:
            relocs.append((idx, reloc_kind, reloc_off))

    def resolve_loc(loc: str, off: int) -> Tuple[int, Optional[int], int, str]:
        if loc == "RELOC_IN":
            return 0, RELOC_GRAPH_IN, off, "GRAPH_IN" if off == 0 else f"GRAPH_IN+0x{off:x}"
        if loc == "RELOC_OUT":
            return 0, RELOC_GRAPH_OUT, off, "GRAPH_OUT" if off == 0 else f"GRAPH_OUT+0x{off:x}"
        if loc == "SRAM":
            return SCRATCHPAD_BASE + off, None, 0, f"SRAM+0x{off:04x}"
        if loc == "ARENA":
            return 0, RELOC_SCRATCH_ARENA, off, f"ARENA+0x{off:04x}"
        raise ValueError(f"Unknown loc kind: {loc}")

    def resolve_io(is_input: bool, layer_idx: int) -> Tuple[int, Optional[int], int, str]:
        layer_obj = layers[layer_idx]
        if is_input:
            if layer_obj.in_loc_override is not None:
                return resolve_loc(*layer_obj.in_loc_override)
            if layer_idx == 0:
                return 0, RELOC_GRAPH_IN, 0, "GRAPH_IN"
            loc, off = edge_placement[layer_idx - 1]
        else:
            if layer_obj.out_loc_override is not None:
                return resolve_loc(*layer_obj.out_loc_override)
            if layer_idx == n_layers - 1:
                return 0, RELOC_GRAPH_OUT, 0, "GRAPH_OUT"
            loc, off = edge_placement[layer_idx]
        return resolve_loc(loc, off)

    cur_scratch_banks: Optional[int] = None
    fuse_active: bool = False

    for i, layer in enumerate(layers):
        in_val, in_reloc, in_roff, in_loc = resolve_io(True, i)
        out_val, out_reloc, out_roff, out_loc = resolve_io(False, i)
        in_onchip = in_reloc is None
        out_onchip = out_reloc is None
        sc_banks = layer_scratch_banks[i]

        cmd_start = len(cmds)

        # VCE-only layers do not use IA/PS banks; avoid unnecessary scratch_banks shrinks on VCE layers.
        is_vce_layer = layer.kind in (LAYER_MAXPOOL2D, LAYER_AVGPOOL2D, LAYER_DWCONV2D, LAYER_SOFTMAX)
        if is_vce_layer and cur_scratch_banks is not None and sc_banks < cur_scratch_banks:
            sc_banks = cur_scratch_banks

        # Prefix regs folded into this layer's BURST_NEXT (previous layer's START=1 already
        # puts npu_cmd_fetcher through ST_WAIT_NPU until NPU + AXI are idle, so no WAIT_IDLE needed).
        prefix_regs: List[Tuple[int, int]] = []
        if cfg.enable_unified_sram and cur_scratch_banks != sc_banks:
            prefix_regs.append((NPU_REG_SHARED_SCRATCH_BANKS, sc_banks))
            cur_scratch_banks = sc_banks

        if fuse_active and layer.kind != LAYER_CONV_ADD_FUSED:
            prefix_regs.append((NPU_REG_FUSE_CTRL, 0))
            fuse_active = False

        if layer.kind in (LAYER_CONV2D, LAYER_CONV_ADD_FUSED):
            is_fused = layer.kind == LAYER_CONV_ADD_FUSED
            rows = layer.out_h * layer.out_w
            n_depth = layer.k_h * layer.k_w * layer.in_c
            out_c = layer.out_c

            # Contiguous pointwise 1x1 stride-1 pad-0 Conv2D bypasses HW im2col (16-bit IA)
            # and executes directly as an 8-bit GEMM (matches DSA_NN_POINTWISE_DIRECT in v1).
            is_pointwise_direct = (
                layer.k_h == 1
                and layer.k_w == 1
                and layer.stride_h == 1
                and layer.stride_w == 1
                and layer.dilation_h == 1
                and layer.dilation_w == 1
                and layer.pad_top == 0
                and layer.pad_left == 0
                and layer.out_h == layer.in_h
                and layer.out_w == layer.in_w
                and rows <= 65535
            )

            # Pack weights offline (unless already pre-packed)
            if cfg.rhs_tile_packed and not layer.pre_packed_filter:
                w_bytes = pack_rhs_weights_s8(layer.filter_data, out_c, n_depth)
            else:
                w_bytes = layer.filter_data
            filter_off = append_blob(w_bytes, 16)

            bias_off: Optional[int] = None
            if len(layer.bias_data) > 0:
                bias_off = append_blob(layer.bias_data, 16)

            # Precompute per-channel mult & shift offline (or use provided exact values)
            if layer.pre_mults is not None and layer.pre_shifts is not None:
                mults = list(layer.pre_mults)
                shifts = list(layer.pre_shifts)
            else:
                mults = []
                shifts = []
                for c in range(out_c):
                    w_scale = layer.filter_scales[c] if layer.per_channel else layer.filter_scales[0]
                    eff_scale = float(layer.in_scale) * float(w_scale) / float(layer.out_scale)
                    m, s = quantize_multiplier(eff_scale)
                    mults.append(m)
                    shifts.append(s)
            mult_off = append_blob(struct.pack(f"<{out_c}i", *mults), 16)
            shift_off = append_blob(struct.pack(f"<{out_c}i", *shifts), 16)

            plan = solve_gemm_tiling(
                rows=rows,
                depth=n_depth,
                cols=out_c,
                per_channel=1,
                scratch_banks=sc_banks,
                cfg=cfg,
                in_onchip=in_onchip,
                out_onchip=out_onchip,
                is_conv=not is_pointwise_direct,
                in_h=layer.in_h,
                in_w=layer.in_w,
                in_c=layer.in_c,
                out_w=layer.out_w,
                k_h=layer.k_h,
                stride_h=layer.stride_h,
            )

            if is_pointwise_direct:
                # 8-bit direct GEMM (26 regs, or 33 if fused with ADD_S8)
                burst_cnt = (33 if is_fused else 26) + len(prefix_regs)
                cmds.append(cmd_burst_next(burst_cnt))
                for p_reg, p_val in prefix_regs:
                    emit_reg(p_reg, p_val)
                emit_reg(NPU_REG_IA_BANKS, plan.ia_banks)
                emit_reg(NPU_REG_PS_CONTROL, plan.ps_control)
                emit_reg(NPU_REG_RHS_BASE, 0, RELOC_WEIGHTS_BLOB, filter_off)
                if bias_off is not None:
                    emit_reg(NPU_REG_BIAS_BASE, 0, RELOC_WEIGHTS_BLOB, bias_off)
                else:
                    emit_reg(NPU_REG_BIAS_BASE, 0)
                emit_reg(NPU_REG_K, rows)
                emit_reg(NPU_REG_N, n_depth)
                emit_reg(NPU_REG_M, out_c)
                emit_reg(NPU_REG_LHS_STRIDE_B, n_depth)
                emit_reg(NPU_REG_RHS_STRIDE_B, n_depth)
                emit_reg(NPU_REG_DST_STRIDE_B, out_c)
                emit_reg(NPU_REG_LHS_ZP, u32(-layer.in_zp))
                emit_reg(NPU_REG_RHS_ZP, u32(-layer.filter_zp))
                emit_reg(NPU_REG_DST_ZP, u32(layer.out_zp))
                emit_reg(NPU_REG_Q_MULT, 0, RELOC_WEIGHTS_BLOB, mult_off)
                emit_reg(NPU_REG_Q_SHIFT, 0, RELOC_WEIGHTS_BLOB, shift_off)
                emit_reg(NPU_REG_ACT_MIN, u32(layer.act_min))
                emit_reg(NPU_REG_ACT_MAX, u32(layer.act_max))
                emit_reg(NPU_REG_IA_REUSE, plan.ia_reuse)
                emit_reg(NPU_REG_W_REUSE, plan.w_reuse)
                emit_reg(NPU_REG_ROW_GROUPS, plan.row_groups)
                emit_reg(NPU_REG_ROW_TAIL_TILES, plan.row_tail_tiles)
                emit_reg(NPU_REG_COL_GROUPS, plan.col_groups)
                emit_reg(NPU_REG_COL_TAIL_TILES, plan.col_tail_tiles)
                emit_reg(NPU_REG_LHS_BASE, in_val, in_reloc, in_roff)
                emit_reg(NPU_REG_DST_BASE, out_val, out_reloc, out_roff)
            else:
                # Hardware im2col Conv2D (37 regs, or 44 if fused with ADD_S8)
                burst_cnt = (44 if is_fused else 37) + len(prefix_regs)
                cmds.append(cmd_burst_next(burst_cnt))
                for p_reg, p_val in prefix_regs:
                    emit_reg(p_reg, p_val)
                emit_reg(NPU_REG_IA_BANKS, plan.ia_banks)
                emit_reg(NPU_REG_PS_CONTROL, plan.ps_control)
                emit_reg(NPU_REG_RHS_BASE, 0, RELOC_WEIGHTS_BLOB, filter_off)
                if bias_off is not None:
                    emit_reg(NPU_REG_BIAS_BASE, 0, RELOC_WEIGHTS_BLOB, bias_off)
                else:
                    emit_reg(NPU_REG_BIAS_BASE, 0)
                emit_reg(NPU_REG_K, rows)
                emit_reg(NPU_REG_N, n_depth)
                emit_reg(NPU_REG_M, out_c)
                emit_reg(NPU_REG_LHS_STRIDE_B, ceil_div(n_depth, TILE_SIZE) * TILE_SIZE * 2)
                emit_reg(NPU_REG_RHS_STRIDE_B, n_depth)
                emit_reg(NPU_REG_DST_STRIDE_B, out_c)
                emit_reg(NPU_REG_LHS_ZP, 0)
                emit_reg(NPU_REG_RHS_ZP, 0)
                emit_reg(NPU_REG_DST_ZP, u32(layer.out_zp))
                emit_reg(NPU_REG_Q_MULT, 0, RELOC_WEIGHTS_BLOB, mult_off)
                emit_reg(NPU_REG_Q_SHIFT, 0, RELOC_WEIGHTS_BLOB, shift_off)
                emit_reg(NPU_REG_ACT_MIN, u32(layer.act_min))
                emit_reg(NPU_REG_ACT_MAX, u32(layer.act_max))
                emit_reg(NPU_REG_IA_REUSE, plan.ia_reuse)
                emit_reg(NPU_REG_W_REUSE, plan.w_reuse)
                emit_reg(NPU_REG_ROW_GROUPS, plan.row_groups)
                emit_reg(NPU_REG_ROW_TAIL_TILES, plan.row_tail_tiles)
                emit_reg(NPU_REG_COL_GROUPS, plan.col_groups)
                emit_reg(NPU_REG_COL_TAIL_TILES, plan.col_tail_tiles)
                emit_reg(NPU_REG_DATAFLOW, plan.is_mode)
                emit_reg(NPU_REG_CONV_INPUT_HW, conv_pair(layer.in_h, layer.in_w))
                emit_reg(NPU_REG_CONV_CHANNELS, conv_pair(layer.in_c, layer.in_c))
                emit_reg(NPU_REG_CONV_GROUP_OFFSET, 0)
                emit_reg(NPU_REG_CONV_KERNEL_HW, conv_pair(layer.k_h, layer.k_w))
                emit_reg(NPU_REG_CONV_OUTPUT_HW, conv_pair(layer.out_h, layer.out_w))
                emit_reg(NPU_REG_CONV_STRIDE_HW, conv_pair(layer.stride_h, layer.stride_w))
                emit_reg(NPU_REG_CONV_DILATION_HW, conv_pair(1, 1))
                emit_reg(NPU_REG_CONV_PADDING_HW, conv_pair(layer.pad_top, layer.pad_left))
                emit_reg(NPU_REG_CONV_INPUT_OFFSET, u32(-layer.in_zp))
                emit_reg(NPU_REG_LHS_BASE, in_val, in_reloc, in_roff)
                emit_reg(NPU_REG_DST_BASE, out_val, out_reloc, out_roff)
                emit_reg(NPU_REG_CONV_INPUT_BASE, in_val, in_reloc, in_roff)

            if is_fused:
                assert layer.add_params is not None
                assert layer.in2_loc_override is not None
                in2_val, in2_reloc, in2_roff, _ = resolve_loc(*layer.in2_loc_override)
                ap = layer.add_params
                fuse_ctrl = (
                    1
                    | ((ap.output_offset & 0xFF) << 8)
                    | ((ap.activation_min & 0xFF) << 16)
                    | ((ap.activation_max & 0xFF) << 24)
                )
                fuse_zp = (ap.input1_offset & 0x1FF) | ((ap.input2_offset & 0x1FF) << 16)
                s0 = (31 - ap.input1_shift - ap.left_shift) & 0x3F
                s1 = (31 - ap.input2_shift - ap.left_shift) & 0x3F
                s2 = (31 - ap.output_shift) & 0x3F
                fuse_shift = s0 | (s1 << 8) | (s2 << 16)
                emit_reg(NPU_REG_VECTOR_ADD_INPUT1_MULT, u32(ap.input1_multiplier))
                emit_reg(NPU_REG_VECTOR_ADD_INPUT2_MULT, u32(ap.input2_multiplier))
                emit_reg(NPU_REG_FUSE_RHS_BASE, in2_val, in2_reloc, in2_roff)
                emit_reg(NPU_REG_FUSE_ZP, u32(fuse_zp))
                emit_reg(NPU_REG_FUSE_OUT_MULT, u32(ap.output_multiplier))
                emit_reg(NPU_REG_FUSE_OUT_SHIFT, u32(fuse_shift))
                emit_reg(NPU_REG_FUSE_CTRL, u32(fuse_ctrl))
                fuse_active = True

            ctrl = NPU_CTRL_START | NPU_CTRL_PER_CHANNEL | NPU_CTRL_IRQ_ENABLE
            if not is_pointwise_direct:
                ctrl |= NPU_CTRL_CFG_16BITS_IA | NPU_CTRL_HW_CONV
            if plan.is_mode:
                ctrl |= NPU_CTRL_DATAFLOW_IS
            if cfg.rhs_tile_packed:
                ctrl |= NPU_CTRL_RHS_TILE_PACKED
            emit_reg(NPU_REG_CTRL, ctrl)

            summaries.append(
                CompiledLayerSummary(
                    idx=i,
                    name=layer.name,
                    kind_name="CONV_ADD" if is_fused else ("PW_GEMM" if is_pointwise_direct else "CONV2D"),
                    in_loc=in_loc,
                    out_loc=out_loc,
                    scratch_banks=sc_banks,
                    ia_banks=plan.ia_banks,
                    ps_banks=plan.ps_banks,
                    ps_rows_cap=plan.ps_rows_cap,
                    mode="IS" if plan.is_mode else "WS",
                    ia_reuse=plan.ia_reuse,
                    w_reuse=plan.w_reuse,
                    row_groups=plan.row_groups,
                    col_groups=plan.col_groups,
                    ps_control=plan.ps_control,
                    cmd_count=len(cmds) - cmd_start,
                )
            )

        elif layer.kind in (LAYER_MAXPOOL2D, LAYER_AVGPOOL2D, LAYER_DWCONV2D):
            # Exact register sequence matching dsa_prepare_spatial_s8 (24 regs)
            is_dw = layer.kind == LAYER_DWCONV2D
            if is_dw:
                vop = DSA_VECTOR_OP_DW_S8
                k_name = "DWCONV2D"
                filter_off = append_blob(layer.filter_data, 16)
                bias_off = append_blob(layer.bias_data, 16) if len(layer.bias_data) > 0 else None
                if layer.pre_mults is not None and layer.pre_shifts is not None:
                    mults = list(layer.pre_mults)
                    shifts = list(layer.pre_shifts)
                else:
                    mults = []
                    shifts = []
                    for c in range(layer.in_c):
                        w_scale = layer.filter_scales[c] if layer.per_channel else layer.filter_scales[0]
                        eff_scale = float(layer.in_scale) * float(w_scale) / float(layer.out_scale)
                        m, s = quantize_multiplier(eff_scale)
                        mults.append(m)
                        shifts.append(s)
                mult_off = append_blob(struct.pack(f"<{layer.in_c}i", *mults), 16)
                shift_off = append_blob(struct.pack(f"<{layer.in_c}i", *shifts), 16)
                dst_zp = layer.out_zp
                in_off_zp = -layer.in_zp
                ctrl_val = NPU_CTRL_START | NPU_CTRL_IRQ_ENABLE | NPU_CTRL_VECTOR_ENGINE | NPU_CTRL_PER_CHANNEL
            else:
                vop = DSA_VECTOR_OP_AVGPOOL_S8 if layer.kind == LAYER_AVGPOOL2D else DSA_VECTOR_OP_MAXPOOL_S8
                k_name = "AVGPOOL2D" if layer.kind == LAYER_AVGPOOL2D else "MAXPOOL2D"
                filter_off = None
                bias_off = None
                mult_off = None
                shift_off = None
                dst_zp = 0
                in_off_zp = 0
                ctrl_val = NPU_CTRL_START | NPU_CTRL_IRQ_ENABLE | NPU_CTRL_VECTOR_ENGINE

            cmds.append(cmd_burst_next(24 + len(prefix_regs)))
            for p_reg, p_val in prefix_regs:
                emit_reg(p_reg, p_val)
            if filter_off is not None:
                emit_reg(NPU_REG_RHS_BASE, 0, RELOC_WEIGHTS_BLOB, filter_off)
            else:
                emit_reg(NPU_REG_RHS_BASE, 0)
            if bias_off is not None:
                emit_reg(NPU_REG_BIAS_BASE, 0, RELOC_WEIGHTS_BLOB, bias_off)
            else:
                emit_reg(NPU_REG_BIAS_BASE, 0)
            if mult_off is not None:
                emit_reg(NPU_REG_Q_MULT, 0, RELOC_WEIGHTS_BLOB, mult_off)
                emit_reg(NPU_REG_Q_SHIFT, 0, RELOC_WEIGHTS_BLOB, shift_off)
            else:
                emit_reg(NPU_REG_Q_MULT, 0)
                emit_reg(NPU_REG_Q_SHIFT, 0)
            emit_reg(NPU_REG_LHS_ZP, 0)
            emit_reg(NPU_REG_RHS_ZP, 0)
            emit_reg(NPU_REG_DST_ZP, u32(dst_zp))
            emit_reg(NPU_REG_ACT_MIN, u32(layer.act_min))
            emit_reg(NPU_REG_ACT_MAX, u32(layer.act_max))
            emit_reg(NPU_REG_VECTOR_OP, vop)
            emit_reg(NPU_REG_VECTOR_LENGTH, 0)
            emit_reg(NPU_REG_CONV_INPUT_HW, conv_pair(layer.in_h, layer.in_w))
            emit_reg(NPU_REG_CONV_CHANNELS, conv_pair(layer.in_c, layer.in_c))
            emit_reg(NPU_REG_CONV_GROUP_OFFSET, 0)
            emit_reg(NPU_REG_CONV_KERNEL_HW, conv_pair(layer.k_h, layer.k_w))
            emit_reg(NPU_REG_CONV_OUTPUT_HW, conv_pair(layer.out_h, layer.out_w))
            emit_reg(NPU_REG_CONV_STRIDE_HW, conv_pair(layer.stride_h, layer.stride_w))
            emit_reg(NPU_REG_CONV_DILATION_HW, conv_pair(layer.dilation_h, layer.dilation_w))
            emit_reg(NPU_REG_CONV_PADDING_HW, conv_pair(layer.pad_top, layer.pad_left))
            emit_reg(NPU_REG_CONV_INPUT_OFFSET, u32(in_off_zp))
            emit_reg(NPU_REG_LHS_BASE, in_val, in_reloc, in_roff)
            emit_reg(NPU_REG_DST_BASE, out_val, out_reloc, out_roff)
            emit_reg(NPU_REG_CONV_INPUT_BASE, in_val, in_reloc, in_roff)
            emit_reg(NPU_REG_CTRL, ctrl_val)

            summaries.append(
                CompiledLayerSummary(
                    idx=i,
                    name=layer.name,
                    kind_name=k_name,
                    in_loc=in_loc,
                    out_loc=out_loc,
                    scratch_banks=sc_banks,
                    ia_banks=0,
                    ps_banks=0,
                    ps_rows_cap=0,
                    mode="VCE",
                    ia_reuse=0,
                    w_reuse=0,
                    row_groups=1,
                    col_groups=1,
                    ps_control=0,
                    cmd_count=len(cmds) - cmd_start,
                )
            )

        elif layer.kind == LAYER_FC:
            rows = layer.in_h
            depth = layer.in_c
            out_c = layer.out_c

            if cfg.rhs_tile_packed and not layer.pre_packed_filter:
                w_bytes = pack_rhs_weights_s8(layer.filter_data, out_c, depth)
            else:
                w_bytes = layer.filter_data
            filter_off = append_blob(w_bytes, 16)

            bias_off = None
            if len(layer.bias_data) > 0:
                bias_off = append_blob(layer.bias_data, 16)

            if layer.per_channel:
                mults = []
                shifts = []
                for c in range(out_c):
                    eff_scale = float(layer.in_scale) * float(layer.filter_scales[c]) / float(layer.out_scale)
                    m, s = quantize_multiplier(eff_scale)
                    mults.append(m)
                    shifts.append(s)
                mult_off = append_blob(struct.pack(f"<{out_c}i", *mults), 16)
                shift_off = append_blob(struct.pack(f"<{out_c}i", *shifts), 16)
                imm_mult = 0
                imm_shift = 0
            elif layer.pre_mults is not None and layer.pre_shifts is not None:
                imm_mult = layer.pre_mults[0]
                imm_shift = layer.pre_shifts[0]
                mult_off = -1
                shift_off = -1
            else:
                eff_scale = float(layer.in_scale) * float(layer.filter_scales[0]) / float(layer.out_scale)
                imm_mult, imm_shift = quantize_multiplier(eff_scale)
                mult_off = -1
                shift_off = -1

            plan = solve_gemm_tiling(
                rows=rows,
                depth=depth,
                cols=out_c,
                per_channel=layer.per_channel,
                scratch_banks=sc_banks,
                cfg=cfg,
                in_onchip=in_onchip,
                out_onchip=out_onchip,
                is_conv=False,
            )

            # Exact register sequence matching dsa_prepare_matmul_s8 (26 regs)
            cmds.append(cmd_burst_next(26 + len(prefix_regs)))
            for p_reg, p_val in prefix_regs:
                emit_reg(p_reg, p_val)
            emit_reg(NPU_REG_IA_BANKS, plan.ia_banks)
            emit_reg(NPU_REG_PS_CONTROL, plan.ps_control)
            emit_reg(NPU_REG_RHS_BASE, 0, RELOC_WEIGHTS_BLOB, filter_off)
            if bias_off is not None:
                emit_reg(NPU_REG_BIAS_BASE, 0, RELOC_WEIGHTS_BLOB, bias_off)
            else:
                emit_reg(NPU_REG_BIAS_BASE, 0)
            emit_reg(NPU_REG_K, rows)
            emit_reg(NPU_REG_N, depth)
            emit_reg(NPU_REG_M, out_c)
            emit_reg(NPU_REG_LHS_STRIDE_B, depth)
            emit_reg(NPU_REG_RHS_STRIDE_B, depth)
            emit_reg(NPU_REG_DST_STRIDE_B, out_c)
            emit_reg(NPU_REG_LHS_ZP, u32(-layer.in_zp))
            emit_reg(NPU_REG_RHS_ZP, u32(-layer.filter_zp))
            emit_reg(NPU_REG_DST_ZP, u32(layer.out_zp))
            if layer.per_channel:
                emit_reg(NPU_REG_Q_MULT, 0, RELOC_WEIGHTS_BLOB, mult_off)
                emit_reg(NPU_REG_Q_SHIFT, 0, RELOC_WEIGHTS_BLOB, shift_off)
            else:
                emit_reg(NPU_REG_Q_MULT, u32(imm_mult))
                emit_reg(NPU_REG_Q_SHIFT, u32(imm_shift))
            emit_reg(NPU_REG_ACT_MIN, u32(layer.act_min))
            emit_reg(NPU_REG_ACT_MAX, u32(layer.act_max))
            emit_reg(NPU_REG_IA_REUSE, plan.ia_reuse)
            emit_reg(NPU_REG_W_REUSE, plan.w_reuse)
            emit_reg(NPU_REG_ROW_GROUPS, plan.row_groups)
            emit_reg(NPU_REG_ROW_TAIL_TILES, plan.row_tail_tiles)
            emit_reg(NPU_REG_COL_GROUPS, plan.col_groups)
            emit_reg(NPU_REG_COL_TAIL_TILES, plan.col_tail_tiles)
            emit_reg(NPU_REG_LHS_BASE, in_val, in_reloc, in_roff)
            emit_reg(NPU_REG_DST_BASE, out_val, out_reloc, out_roff)

            ctrl = NPU_CTRL_START | NPU_CTRL_IRQ_ENABLE
            if layer.per_channel:
                ctrl |= NPU_CTRL_PER_CHANNEL
            if plan.is_mode:
                ctrl |= NPU_CTRL_DATAFLOW_IS
            if cfg.rhs_tile_packed:
                ctrl |= NPU_CTRL_RHS_TILE_PACKED
            emit_reg(NPU_REG_CTRL, ctrl)

            summaries.append(
                CompiledLayerSummary(
                    idx=i,
                    name=layer.name,
                    kind_name="FC",
                    in_loc=in_loc,
                    out_loc=out_loc,
                    scratch_banks=sc_banks,
                    ia_banks=plan.ia_banks,
                    ps_banks=plan.ps_banks,
                    ps_rows_cap=plan.ps_rows_cap,
                    mode="IS" if plan.is_mode else "WS",
                    ia_reuse=plan.ia_reuse,
                    w_reuse=plan.w_reuse,
                    row_groups=plan.row_groups,
                    col_groups=plan.col_groups,
                    ps_control=plan.ps_control,
                    cmd_count=len(cmds) - cmd_start,
                )
            )

        elif layer.kind == LAYER_SOFTMAX:
            lut = list(layer.softmax_lut) if layer.softmax_lut is not None else populate_softmax_vce_table(layer.beta, layer.in_scale)
            lut_off = append_blob(struct.pack("<256i", *lut), 4)
            encoded_len = ((layer.in_h if layer.in_h > 1 else 0) << 16) | (layer.in_c & 0xFFFF)

            cmds.append(cmd_burst_next(6 + len(prefix_regs)))
            for p_reg, p_val in prefix_regs:
                emit_reg(p_reg, p_val)
            emit_reg(NPU_REG_LHS_BASE, in_val, in_reloc, in_roff)
            emit_reg(NPU_REG_RHS_BASE, 0, RELOC_WEIGHTS_BLOB, lut_off)
            emit_reg(NPU_REG_DST_BASE, out_val, out_reloc, out_roff)
            emit_reg(NPU_REG_VECTOR_LENGTH, encoded_len)
            emit_reg(NPU_REG_VECTOR_OP, DSA_VECTOR_OP_SOFTMAX_S8)
            emit_reg(NPU_REG_CTRL, NPU_CTRL_START | NPU_CTRL_IRQ_ENABLE | NPU_CTRL_VECTOR_ENGINE)

            summaries.append(
                CompiledLayerSummary(
                    idx=i,
                    name=layer.name,
                    kind_name="SOFTMAX",
                    in_loc=in_loc,
                    out_loc=out_loc,
                    scratch_banks=sc_banks,
                    ia_banks=0,
                    ps_banks=0,
                    ps_rows_cap=0,
                    mode="VCE",
                    ia_reuse=0,
                    w_reuse=0,
                    row_groups=1,
                    col_groups=1,
                    ps_control=0,
                    cmd_count=len(cmds) - cmd_start,
                )
            )
        else:
            raise ValueError(f"Unsupported LayerIR kind: {layer.kind}")

    # Terminate command stream
    cmds.append(cmd_end())

    # 4. Append NPUC v2 Blob Header + Relocation Table + Pre-baked Command Stream
    #    directly to the model's constant blob (8-byte aligned).
    num_cmds = len(cmds)
    num_relocs = len(relocs)
    blob_hdr_size = 32
    reloc_off = blob_hdr_size
    cmd_off = align_up(reloc_off + num_relocs * 8, 8)

    blob_hdr_bytes = struct.pack(
        "<IIIIIIII",
        MAGIC_NPUC,
        PLAN_VERSION_V2,
        n_layers,
        num_cmds,
        num_relocs,
        reloc_off,
        cmd_off,
        offchip_scratch_bytes,
    )
    assert len(blob_hdr_bytes) == blob_hdr_size

    reloc_bytes = bytearray()
    for cmd_idx, target_kind, offset in relocs:
        reloc_bytes.extend(struct.pack("<HBBI", cmd_idx, target_kind, 0, offset))
    assert len(reloc_bytes) == num_relocs * 8

    cmd_bytes = struct.pack(f"<{num_cmds}Q", *cmds)

    v2_payload = bytearray()
    v2_payload.extend(blob_hdr_bytes)
    v2_payload.extend(reloc_bytes)
    if len(v2_payload) < cmd_off:
        v2_payload.extend(b"\x00" * (cmd_off - len(v2_payload)))
    v2_payload.extend(cmd_bytes)

    blob_header_off = append_blob(bytes(v2_payload), align=8)

    flags = 0
    if cfg.enable_unified_sram:
        flags |= FLAG_V2_UNIFIED_SRAM
    if cfg.rhs_tile_packed:
        flags |= FLAG_V2_RHS_TILE_PACKED

    custom_options = struct.pack(
        "<IIIIIIII",
        MAGIC_NPUC,
        PLAN_VERSION_V2,
        n_layers,
        offchip_scratch_bytes,
        blob_header_off,
        num_cmds,
        num_relocs,
        flags,
    )
    assert len(custom_options) == 32

    return bytes(blob), custom_options, summaries, num_cmds, num_relocs, offchip_scratch_bytes
