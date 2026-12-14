#!/usr/bin/env python3
"""Generate NPUC v2 offline-compiled constant blobs & C++ headers for:
  1. ResNet-8 (CIFAR-10, 32x32x3 -> 10, F1-A Conv+Add fused residual blocks)
  2. MobileNetV1 (VWW, 96x96x3 -> 2, 48 KiB safe backward overlap + dynamic SRAM)

Matches the exact deterministic PRNG (bench_common.h) so Verilator simulation
produces 0-LSB bit-exact FNV-1a hashes:
  - ResNet-8:    0x700b354c
  - MobileNetV1: 0x7e436801
"""
from __future__ import annotations

import argparse
from pathlib import Path
import struct
import sys
from typing import List, Tuple

SCRIPT_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPT_DIR))

from npuc_compiler import (
    AddParams,
    CompilerConfig,
    LAYER_AVGPOOL2D,
    LAYER_CONV2D,
    LAYER_CONV_ADD_FUSED,
    LAYER_DWCONV2D,
    LAYER_FC,
    LAYER_SOFTMAX,
    LayerIR,
    TILE_SIZE,
    ceil_div,
    compile_graph_v2,
)


class BenchRng:
    """Bit-exact replica of bench_common.h PRNG (g_rng = 0x12345678)."""

    def __init__(self, seed: int = 0x12345678):
        self.v = seed & 0xFFFFFFFF

    def xorshift32(self) -> int:
        x = self.v
        x = (x ^ ((x << 13) & 0xFFFFFFFF)) & 0xFFFFFFFF
        x = (x ^ (x >> 17)) & 0xFFFFFFFF
        x = (x ^ ((x << 5) & 0xFFFFFFFF)) & 0xFFFFFFFF
        self.v = x
        return x

    def fill_i8(self, n: int) -> bytes:
        out = bytearray(n)
        wcount = n >> 2
        v = self.v
        pos = 0
        for _ in range(wcount):
            v = (v * 1664525 + 1013904223) & 0xFFFFFFFF
            m = v & 0x80808080
            word = (v & 0x3F3F3F3F) | m | (m >> 1)
            struct.pack_into("<I", out, pos, word)
            pos += 4
        self.v = v
        for i in range(wcount << 2, n):
            val = (self.xorshift32() & 0x7F) - 64
            out[i] = val & 0xFF
        return bytes(out)

    def fill_i32_bias(self, n: int) -> bytes:
        vals = [((self.xorshift32() & 0x3FF) - 512) for _ in range(n)]
        return struct.pack(f"<{n}i", *vals)

    def fill_quant(self, n: int) -> Tuple[Tuple[int, ...], Tuple[int, ...]]:
        mults = []
        shifts = []
        for _ in range(n):
            m_u = (0x48000000 + (self.xorshift32() & 0x1FFFFFFF)) & 0xFFFFFFFF
            m = m_u - 0x100000000 if (m_u & 0x80000000) else m_u
            s = -7 - (self.xorshift32() & 3)
            mults.append(m)
            shifts.append(s)
        return tuple(mults), tuple(shifts)


def fill_softmax_lut() -> Tuple[int, ...]:
    lut = []
    v = 0x7FFFFFFF
    for _ in range(256):
        lut.append(v)
        v = (v * 245) >> 8
    return tuple(lut)


def same_pad(in_dim: int, out_dim: int, k_dim: int, stride: int) -> int:
    need = (out_dim - 1) * stride + k_dim
    return ((need - in_dim) // 2) if need > in_dim else 0


def packed_bytes(oc: int, depth: int) -> int:
    return ceil_div(oc, TILE_SIZE) * ceil_div(depth, TILE_SIZE) * 256


def resnet8_add_params(relu: bool) -> AddParams:
    return AddParams(
        input1_offset=11,
        input2_offset=-7,
        input1_multiplier=0x58000000,
        input1_shift=-1,
        input2_multiplier=0x62000000,
        input2_shift=-2,
        left_shift=20,
        output_multiplier=0x50000000,
        output_shift=-20,
        output_offset=-128 if relu else 0,
        activation_min=-128,
        activation_max=127,
    )


def build_resnet8_layers() -> Tuple[bytes, List[LayerIR]]:
    rng = BenchRng()
    input_bytes = rng.fill_i8(32 * 32 * 3)
    sm_lut = fill_softmax_lut()

    def make_conv(
        idx: int,
        name: str,
        ih: int,
        iw: int,
        ic: int,
        oh: int,
        ow: int,
        oc: int,
        kh: int,
        kw: int,
        sh: int,
        sw: int,
        relu: bool,
        in_loc: Tuple[str, int],
        out_loc: Tuple[str, int],
        fused_in2: Tuple[str, int] | None = None,
    ) -> LayerIR:
        depth = kh * kw * ic
        w = rng.fill_i8(packed_bytes(oc, depth))
        b = rng.fill_i32_bias(oc)
        m, s = rng.fill_quant(oc)
        return LayerIR(
            idx=idx,
            name=name,
            kind=LAYER_CONV_ADD_FUSED if fused_in2 is not None else LAYER_CONV2D,
            in_h=ih,
            in_w=iw,
            in_c=ic,
            out_h=oh,
            out_w=ow,
            out_c=oc,
            k_h=kh,
            k_w=kw,
            stride_h=sh,
            stride_w=sw,
            pad_top=same_pad(ih, oh, kh, sh),
            pad_left=same_pad(iw, ow, kw, sw),
            in_zp=-17,
            out_zp=-128 if relu else -5,
            filter_zp=0,
            act_min=-128,
            act_max=127,
            per_channel=1,
            filter_data=w,
            bias_data=b,
            pre_packed_filter=True,
            pre_mults=m,
            pre_shifts=s,
            add_params=resnet8_add_params(True) if fused_in2 is not None else None,
            in_loc_override=in_loc,
            in2_loc_override=fused_in2,
            out_loc_override=out_loc,
        )

    # SRAM offsets matching Stage1 (2x16K = 32K -> scratch_banks=4),
    # Stage2 (3x8K = 24K -> scratch_banks=3), Stage3+Head (3x4K = 12K -> scratch_banks=2)
    s1_b0 = ("SRAM", 0x0000)
    s1_b1 = ("SRAM", 0x4000)
    s2_b0 = ("SRAM", 0x0000)
    s2_b2 = ("SRAM", 0x2000)
    s2_b1 = ("SRAM", 0x4000)
    s3_b0 = ("SRAM", 0x0000)
    s3_b2 = ("SRAM", 0x1000)
    s3_b1 = ("SRAM", 0x2000)

    layers = [
        # Stage 1
        make_conv(0, "conv0", 32, 32, 3, 32, 32, 16, 3, 3, 1, 1, True, ("RELOC_IN", 0), s1_b0),
        make_conv(1, "conv1", 32, 32, 16, 32, 32, 16, 3, 3, 1, 1, True, s1_b0, s1_b1),
        make_conv(2, "conv2_add0", 32, 32, 16, 32, 32, 16, 3, 3, 1, 1, False, s1_b1, s1_b1, fused_in2=s1_b0),
        # Stage 2 (note PRNG order in bench_resnet8_sram_sweep.cc: conv3, conv4, conv5!)
        make_conv(3, "conv3", 32, 32, 16, 16, 16, 32, 3, 3, 2, 2, True, s1_b1, s2_b0),
        make_conv(4, "conv4_add1", 16, 16, 32, 16, 16, 32, 3, 3, 1, 1, False, s2_b0, s2_b1, fused_in2=s2_b2),
        make_conv(5, "conv5_skip", 32, 32, 16, 16, 16, 32, 1, 1, 2, 2, False, s1_b1, s2_b2),
        # Stage 3 (PRNG order: conv6, conv7, conv8)
        make_conv(6, "conv6", 16, 16, 32, 8, 8, 64, 3, 3, 2, 2, True, s2_b1, s3_b0),
        make_conv(7, "conv7_add2", 8, 8, 64, 8, 8, 64, 3, 3, 1, 1, False, s3_b0, s3_b1, fused_in2=s3_b2),
        make_conv(8, "conv8_skip", 16, 16, 32, 8, 8, 64, 1, 1, 2, 2, False, s2_b1, s3_b2),
    ]
    # Reorder execution of conv4_add1 / conv5_skip and conv7_add2 / conv8_skip so skip runs before fused add!
    # Wait: keep PRNG order above, now reorder execution list!
    layers[4], layers[5] = layers[5], layers[4]
    layers[7], layers[8] = layers[8], layers[7]
    for i, l in enumerate(layers):
        l.idx = i

    # Head: AvgPool -> FC -> Softmax
    fc_w = rng.fill_i8(packed_bytes(10, 64))
    fc_b = rng.fill_i32_bias(10)

    layers.append(
        LayerIR(
            idx=9,
            name="avgpool",
            kind=LAYER_AVGPOOL2D,
            in_h=8,
            in_w=8,
            in_c=64,
            out_h=1,
            out_w=1,
            out_c=64,
            k_h=8,
            k_w=8,
            stride_h=8,
            stride_w=8,
            in_loc_override=s3_b1,
            out_loc_override=s3_b0,
        )
    )
    layers.append(
        LayerIR(
            idx=10,
            name="fc",
            kind=LAYER_FC,
            in_h=1,
            in_w=1,
            in_c=64,
            out_h=1,
            out_w=1,
            out_c=10,
            in_zp=-128,
            out_zp=-5,
            filter_zp=0,
            per_channel=0,
            filter_data=fc_w,
            bias_data=fc_b,
            pre_packed_filter=True,
            pre_mults=(0x55000000,),
            pre_shifts=(-8,),
            in_loc_override=s3_b0,
            out_loc_override=s3_b1,
        )
    )
    layers.append(
        LayerIR(
            idx=11,
            name="softmax",
            kind=LAYER_SOFTMAX,
            in_h=1,
            in_w=1,
            in_c=10,
            out_h=1,
            out_w=1,
            out_c=10,
            softmax_lut=sm_lut,
            in_loc_override=s3_b1,
            out_loc_override=("RELOC_OUT", 0),
        )
    )
    return input_bytes, layers


def build_mobilenetv1_layers() -> Tuple[bytes, List[LayerIR]]:
    rng = BenchRng()
    input_bytes = rng.fill_i8(96 * 96 * 3)
    sm_lut = fill_softmax_lut()

    specs = [
        ("L0_Conv3x3s2", "CONV", 96, 96, 3, 48, 48, 8, 3, 3, 2, 2),
        ("L1_DW3x3", "DW", 48, 48, 8, 48, 48, 8, 3, 3, 1, 1),
        ("L2_Conv1x1", "CONV", 48, 48, 8, 48, 48, 16, 1, 1, 1, 1),
        ("L3_DW3x3s2", "DW", 48, 48, 16, 24, 24, 16, 3, 3, 2, 2),
        ("L4_Conv1x1", "CONV", 24, 24, 16, 24, 24, 32, 1, 1, 1, 1),
        ("L5_DW3x3", "DW", 24, 24, 32, 24, 24, 32, 3, 3, 1, 1),
        ("L6_Conv1x1", "CONV", 24, 24, 32, 24, 24, 32, 1, 1, 1, 1),
        ("L7_DW3x3s2", "DW", 24, 24, 32, 12, 12, 32, 3, 3, 2, 2),
        ("L8_Conv1x1", "CONV", 12, 12, 32, 12, 12, 64, 1, 1, 1, 1),
        ("L9_DW3x3", "DW", 12, 12, 64, 12, 12, 64, 3, 3, 1, 1),
        ("L10_Conv1x1", "CONV", 12, 12, 64, 12, 12, 64, 1, 1, 1, 1),
        ("L11_DW3x3s2", "DW", 12, 12, 64, 6, 6, 64, 3, 3, 2, 2),
        ("L12_Conv1x1", "CONV", 6, 6, 64, 6, 6, 128, 1, 1, 1, 1),
        ("L13_DW3x3", "DW", 6, 6, 128, 6, 6, 128, 3, 3, 1, 1),
        ("L14_Conv1x1", "CONV", 6, 6, 128, 6, 6, 128, 1, 1, 1, 1),
        ("L15_DW3x3", "DW", 6, 6, 128, 6, 6, 128, 3, 3, 1, 1),
        ("L16_Conv1x1", "CONV", 6, 6, 128, 6, 6, 128, 1, 1, 1, 1),
        ("L17_DW3x3", "DW", 6, 6, 128, 6, 6, 128, 3, 3, 1, 1),
        ("L18_Conv1x1", "CONV", 6, 6, 128, 6, 6, 128, 1, 1, 1, 1),
        ("L19_DW3x3", "DW", 6, 6, 128, 6, 6, 128, 3, 3, 1, 1),
        ("L20_Conv1x1", "CONV", 6, 6, 128, 6, 6, 128, 1, 1, 1, 1),
        ("L21_DW3x3", "DW", 6, 6, 128, 6, 6, 128, 3, 3, 1, 1),
        ("L22_Conv1x1", "CONV", 6, 6, 128, 6, 6, 128, 1, 1, 1, 1),
        ("L23_DW3x3s2", "DW", 6, 6, 128, 3, 3, 128, 3, 3, 2, 2),
        ("L24_Conv1x1", "CONV", 3, 3, 128, 3, 3, 256, 1, 1, 1, 1),
        ("L25_DW3x3", "DW", 3, 3, 256, 3, 3, 256, 3, 3, 1, 1),
        ("L26_Conv1x1", "CONV", 3, 3, 256, 3, 3, 256, 1, 1, 1, 1),
        ("L27_AvgPool3x3", "POOL", 3, 3, 256, 1, 1, 256, 3, 3, 3, 3),
        ("L28_Reshape", "RESHAPE", 1, 1, 256, 1, 1, 256, 1, 1, 1, 1),
        ("L29_FC", "FC", 1, 1, 256, 1, 1, 2, 1, 1, 1, 1),
        ("L30_Softmax", "SOFTMAX", 1, 1, 2, 1, 1, 2, 1, 1, 1, 1),
    ]

    slot_a = 0x0000
    slot_b_48k = 0x6000
    slot_b_32k = 0x4000

    layers: List[LayerIR] = []
    cur_in: Tuple[str, int] = ("RELOC_IN", 0)
    for i, (name, kind_s, ih, iw, ic, oh, ow, oc, kh, kw, sh, sw) in enumerate(specs):
        if kind_s == "RESHAPE":
            continue

        if i == 0:
            out_loc = ("SRAM", 0x0000)
        elif i == 1:
            out_loc = ("SRAM", 0x7800)
        elif i == 2:
            out_loc = ("SRAM", 0x0000)  # Safe backward overlap (48 KiB)
        elif i == 3:
            out_loc = ("SRAM", 0x9000)
        elif i == 4:
            out_loc = ("SRAM", slot_a)
        elif i == 5:
            out_loc = ("SRAM", slot_b_48k)
        elif i == 6:
            out_loc = ("SRAM", slot_a)
        elif i == 7:
            out_loc = ("SRAM", slot_b_48k)
        elif i == 8:
            out_loc = ("SRAM", slot_a)
        elif kind_s == "SOFTMAX":
            out_loc = ("RELOC_OUT", 0)
        else:
            sb = slot_b_32k if i >= 8 else slot_b_48k
            out_loc = ("SRAM", sb if cur_in[1] == slot_a else slot_a)

        # Keep scratch_banks=6 during L0..L8, then auto-shrink to <=4 (32K/24K/16K) for L9..L30!
        sc_ovr = 6 if i <= 7 else None

        if kind_s == "CONV":
            depth = kh * kw * ic
            w = rng.fill_i8(packed_bytes(oc, depth))
            b = rng.fill_i32_bias(oc)
            m, s = rng.fill_quant(oc)
            layers.append(
                LayerIR(
                    idx=len(layers),
                    name=name,
                    kind=LAYER_CONV2D,
                    in_h=ih,
                    in_w=iw,
                    in_c=ic,
                    out_h=oh,
                    out_w=ow,
                    out_c=oc,
                    k_h=kh,
                    k_w=kw,
                    stride_h=sh,
                    stride_w=sw,
                    pad_top=same_pad(ih, oh, kh, sh),
                    pad_left=same_pad(iw, ow, kw, sw),
                    in_zp=-17,
                    out_zp=-128,
                    filter_zp=0,
                    per_channel=1,
                    filter_data=w,
                    bias_data=b,
                    pre_packed_filter=True,
                    pre_mults=m,
                    pre_shifts=s,
                    in_loc_override=cur_in,
                    out_loc_override=out_loc,
                    scratch_banks_override=sc_ovr,
                )
            )
        elif kind_s == "DW":
            w = rng.fill_i8(kh * kw * ic)
            b = rng.fill_i32_bias(ic)
            m, s = rng.fill_quant(ic)
            layers.append(
                LayerIR(
                    idx=len(layers),
                    name=name,
                    kind=LAYER_DWCONV2D,
                    in_h=ih,
                    in_w=iw,
                    in_c=ic,
                    out_h=oh,
                    out_w=ow,
                    out_c=oc,
                    k_h=kh,
                    k_w=kw,
                    stride_h=sh,
                    stride_w=sw,
                    pad_top=same_pad(ih, oh, kh, sh),
                    pad_left=same_pad(iw, ow, kw, sw),
                    in_zp=-128,
                    out_zp=-128,
                    per_channel=1,
                    filter_data=w,
                    bias_data=b,
                    pre_packed_filter=True,
                    pre_mults=m,
                    pre_shifts=s,
                    in_loc_override=cur_in,
                    out_loc_override=out_loc,
                    scratch_banks_override=sc_ovr,
                )
            )
        elif kind_s == "POOL":
            layers.append(
                LayerIR(
                    idx=len(layers),
                    name=name,
                    kind=LAYER_AVGPOOL2D,
                    in_h=ih,
                    in_w=iw,
                    in_c=ic,
                    out_h=oh,
                    out_w=ow,
                    out_c=oc,
                    k_h=kh,
                    k_w=kw,
                    stride_h=sh,
                    stride_w=sw,
                    in_loc_override=cur_in,
                    out_loc_override=out_loc,
                )
            )
        elif kind_s == "FC":
            w = rng.fill_i8(packed_bytes(oc, ic))
            b = rng.fill_i32_bias(oc)
            layers.append(
                LayerIR(
                    idx=len(layers),
                    name=name,
                    kind=LAYER_FC,
                    in_h=1,
                    in_w=1,
                    in_c=ic,
                    out_h=1,
                    out_w=1,
                    out_c=oc,
                    in_zp=-128,
                    out_zp=-5,
                    filter_zp=0,
                    per_channel=0,
                    filter_data=w,
                    bias_data=b,
                    pre_packed_filter=True,
                    pre_mults=(0x55000000,),
                    pre_shifts=(-8,),
                    in_loc_override=cur_in,
                    out_loc_override=out_loc,
                )
            )
        elif kind_s == "SOFTMAX":
            layers.append(
                LayerIR(
                    idx=len(layers),
                    name=name,
                    kind=LAYER_SOFTMAX,
                    in_h=1,
                    in_w=1,
                    in_c=ic,
                    out_h=1,
                    out_w=1,
                    out_c=oc,
                    softmax_lut=sm_lut,
                    in_loc_override=cur_in,
                    out_loc_override=out_loc,
                )
            )
        cur_in = out_loc

    return input_bytes, layers


def format_c_array(name: str, data: bytes, align: int = 16) -> str:
    lines = [f"alignas({align}) static const uint8_t {name}[{len(data)}] = {{"]
    for i in range(0, len(data), 16):
        chunk = ", ".join(f"0x{b:02x}" for b in data[i : i + 16])
        lines.append(f"  {chunk},")
    lines.append("};")
    return "\n".join(lines)


def emit_model_header(
    out_path: Path,
    model_name: str,
    input_bytes: bytes,
    out_bytes: int,
    expected_hash: int,
    blob: bytes,
    custom_opt: bytes,
) -> None:
    hdr = "\n".join(
        [
            "#ifndef MODEL_V2_DATA_H",
            "#define MODEL_V2_DATA_H",
            "#include <stdint.h>",
            "",
            f"static constexpr const char* kModelName = \"{model_name}\";",
            f"static constexpr uint32_t kInputBytes = {len(input_bytes)}u;",
            f"static constexpr uint32_t kOutputBytes = {out_bytes}u;",
            f"static constexpr uint32_t kExpectedHash = 0x{expected_hash:08x}u;",
            "",
            format_c_array("g_model_input", input_bytes, 16),
            "",
            format_c_array("g_model_custom_opt", custom_opt, 16),
            "",
            format_c_array("g_model_const_blob", blob, 16),
            "",
            "#endif",
            "",
        ]
    )
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(hdr)


def main() -> int:
    ap = argparse.ArgumentParser(description="Compile ResNet-8 & MobileNetV1 into NPUC v2 blobs.")
    ap.add_argument("--out-dir", type=Path, required=True)
    ap.add_argument("--ext-read-latency", type=int, default=8)
    args = ap.parse_args()

    cfg = CompilerConfig(ext_read_latency=args.ext_read_latency)

    models = [
        ("resnet8_v2", 10, 0x700B354C, build_resnet8_layers),
        ("mobilenetv1_v2", 2, 0x7E436801, build_mobilenetv1_layers),
    ]
    for name, out_bytes, exp_hash, builder in models:
        inp, layers = builder()
        blob, opt, sums, n_cmds, n_relocs, off_scratch = compile_graph_v2(layers, cfg)
        hdr_path = args.out_dir / f"{name}_data.h"
        emit_model_header(hdr_path, name, inp, out_bytes, exp_hash, blob, opt)
        print(
            f"[NPUC v2] {name}: layers={len(layers)} cmds={n_cmds} ({n_cmds*8} B) "
            f"relocs={n_relocs} ({n_relocs*8} B) blob={len(blob)} B offchip_scratch={off_scratch} B"
        )
        for s in sums:
            print(
                f"  L{s.idx:02d} {s.name:18s} {s.kind_name:9s} "
                f"{s.in_loc:11s} -> {s.out_loc:11s} "
                f"sc={s.scratch_banks} ia={s.ia_banks} ps={s.ps_banks} "
                f"mode={s.mode:3s} R={s.ia_reuse} W={s.w_reuse} cmds={s.cmd_count}"
            )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
