#!/usr/bin/env python3
"""Offline Ethos-U-style NPUC compiler: compiles mnist_cnn_int8.tflite (8 ops)
into a single-op TFLite FlatBuffer containing 1 NPU_CMD_STREAM custom op.

Supports:
  - NPUC v2 (default): precomputes unified 64 KiB SRAM partitioning, tiling,
    pre-packed weights, quantization/softmax LUTs, and the full 64-bit Plan C
    hardware command stream + relocation table appended into the constant blob.
  - NPUC v1 (--version 1): legacy runtime-prepared 92-byte layer descriptors.
"""
from __future__ import annotations

import argparse
import struct
from pathlib import Path
import sys
import flatbuffers

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from npuc_compiler import (
    CompilerConfig,
    LAYER_CONV2D,
    LAYER_FC,
    LAYER_MAXPOOL2D,
    LAYER_SOFTMAX,
    LayerIR,
    MAGIC_NPUC,
    compile_graph_v2,
)

BUF_GRAPH_IN = 0
BUF_SCRATCH = 1
BUF_GRAPH_OUT = 2

# TFLite schema enum values (schema_generated.h)
TENSOR_TYPE_UINT8 = 3
TENSOR_TYPE_INT8 = 9
BUILTIN_OP_CUSTOM = 32
CUSTOM_OPTIONS_FLEXBUFFERS = 0

BUILTIN_CONV_2D = 3
BUILTIN_FULLY_CONNECTED = 9
BUILTIN_MAX_POOL_2D = 17
BUILTIN_RESHAPE = 22
BUILTIN_SOFTMAX = 25

ACT_NONE = 0
ACT_RELU = 1


class FbTable:
    def __init__(self, data: bytes, pos: int):
        self.data = data
        self.pos = pos
        self.vtable = pos - struct.unpack_from("<i", data, pos)[0]
        self.vlen = struct.unpack_from("<H", data, self.vtable)[0]

    def field(self, idx: int) -> int:
        off = 4 + idx * 2
        if off >= self.vlen:
            return 0
        foff = struct.unpack_from("<H", self.data, self.vtable + off)[0]
        return self.pos + foff if foff else 0

    def vec_len(self, idx: int) -> int:
        f = self.field(idx)
        if not f:
            return 0
        v = f + struct.unpack_from("<I", self.data, f)[0]
        return struct.unpack_from("<I", self.data, v)[0]

    def vec_elem(self, idx: int, i: int, size: int = 4) -> int:
        f = self.field(idx)
        v = f + struct.unpack_from("<I", self.data, f)[0]
        return v + 4 + i * size

    def vec_bytes(self, idx: int) -> bytes:
        f = self.field(idx)
        if not f:
            return b""
        v = f + struct.unpack_from("<I", self.data, f)[0]
        n = struct.unpack_from("<I", self.data, v)[0]
        return self.data[v + 4 : v + 4 + n]

    def vec_table(self, idx: int, i: int) -> "FbTable":
        e = self.vec_elem(idx, i, 4)
        return FbTable(self.data, e + struct.unpack_from("<I", self.data, e)[0])

    def get_u8(self, idx: int, default: int = 0) -> int:
        f = self.field(idx)
        return self.data[f] if f else default

    def get_u32(self, idx: int, default: int = 0) -> int:
        f = self.field(idx)
        return struct.unpack_from("<I", self.data, f)[0] if f else default

    def get_i32(self, idx: int, default: int = 0) -> int:
        f = self.field(idx)
        return struct.unpack_from("<i", self.data, f)[0] if f else default

    def get_f32(self, idx: int, default: float = 0.0) -> float:
        f = self.field(idx)
        return struct.unpack_from("<f", self.data, f)[0] if f else default

    def get_table(self, idx: int) -> "FbTable | None":
        f = self.field(idx)
        return FbTable(self.data, f + struct.unpack_from("<I", self.data, f)[0]) if f else None


def align_up(val: int, align: int) -> int:
    return (val + align - 1) & ~(align - 1)


def compute_padding_same(in_size: int, stride: int, filter_size: int, out_size: int) -> int:
    total_pad = max(0, (out_size - 1) * stride + filter_size - in_size)
    return total_pad // 2


def parse_tflite_graph(src_tflite: Path):
    """Parse a sequential TFLite FlatBuffer into (graph_in, graph_out, layers_ir, tensors, ops_raw)."""
    raw = src_tflite.read_bytes()
    root = FbTable(raw, struct.unpack_from("<I", raw, 0)[0])

    opcodes = []
    for i in range(root.vec_len(1)):
        oc = root.vec_table(1, i)
        bc = oc.get_u8(0, 0)
        ebc = oc.get_i32(3, 0)
        opcodes.append(ebc if ebc != 0 else bc)

    buffers = []
    for i in range(root.vec_len(4)):
        buf = root.vec_table(4, i)
        buffers.append(buf.vec_bytes(0))

    sg = root.vec_table(2, 0)
    tensors = []
    for i in range(sg.vec_len(0)):
        t = sg.vec_table(0, i)
        shape = [struct.unpack_from("<i", raw, t.vec_elem(0, j, 4))[0] for j in range(t.vec_len(0))]
        buf_idx = t.get_u32(2, 0)
        qt = t.get_table(4)
        scales, zps = [], []
        if qt is not None:
            scales = [struct.unpack_from("<f", raw, qt.vec_elem(2, j, 4))[0] for j in range(qt.vec_len(2))]
            zps = [struct.unpack_from("<q", raw, qt.vec_elem(3, j, 8))[0] for j in range(qt.vec_len(3))]
        tensors.append({
            "shape": shape,
            "type": t.get_u8(1, 0),
            "data": buffers[buf_idx],
            "scales": scales,
            "zps": zps,
        })

    ops_raw = []
    for i in range(sg.vec_len(3)):
        op = sg.vec_table(3, i)
        bc = opcodes[op.get_u32(0, 0)]
        ins = [struct.unpack_from("<i", raw, op.vec_elem(1, j, 4))[0] for j in range(op.vec_len(1))]
        outs = [struct.unpack_from("<i", raw, op.vec_elem(2, j, 4))[0] for j in range(op.vec_len(2))]
        opt = op.get_table(4)
        if bc == BUILTIN_RESHAPE:
            continue
        ops_raw.append((bc, ins, outs, opt))

    layers_ir: list[LayerIR] = []
    for idx, (bc, ins, outs, opt) in enumerate(ops_raw):
        in_t = tensors[ins[0]]
        out_t = tensors[outs[0]]
        in_zp = int(in_t["zps"][0]) if in_t["zps"] else 0
        out_zp = int(out_t["zps"][0]) if out_t["zps"] else 0
        in_scale = float(in_t["scales"][0]) if in_t["scales"] else 1.0
        out_scale = float(out_t["scales"][0]) if out_t["scales"] else 1.0
        act_min, act_max = -128, 127

        if bc == BUILTIN_CONV_2D:
            filt_t = tensors[ins[1]]
            bias_t = tensors[ins[2]] if len(ins) > 2 and ins[2] >= 0 else None
            _, in_h, in_w, in_c = in_t["shape"]
            out_c, k_h, k_w, _ = filt_t["shape"]
            _, out_h, out_w, _ = out_t["shape"]
            padding = opt.get_u8(0, 0)
            stride_w = opt.get_i32(1, 1)
            stride_h = opt.get_i32(2, 1)
            fused_act = opt.get_u8(3, ACT_NONE)
            pad_top = compute_padding_same(in_h, stride_h, k_h, out_h) if padding == 0 else 0
            pad_left = compute_padding_same(in_w, stride_w, k_w, out_w) if padding == 0 else 0
            if fused_act == ACT_RELU:
                act_min = max(-128, out_zp)
            layers_ir.append(
                LayerIR(
                    idx=idx,
                    name=f"L{idx}_conv{k_h}x{k_w}_{in_c}to{out_c}",
                    kind=LAYER_CONV2D,
                    in_h=in_h,
                    in_w=in_w,
                    in_c=in_c,
                    out_h=out_h,
                    out_w=out_w,
                    out_c=out_c,
                    k_h=k_h,
                    k_w=k_w,
                    stride_h=stride_h,
                    stride_w=stride_w,
                    pad_top=pad_top,
                    pad_left=pad_left,
                    in_zp=in_zp,
                    out_zp=out_zp,
                    filter_zp=int(filt_t["zps"][0]) if filt_t["zps"] else 0,
                    act_min=act_min,
                    act_max=act_max,
                    in_scale=in_scale,
                    out_scale=out_scale,
                    per_channel=1 if len(filt_t["scales"]) > 1 else 0,
                    filter_data=filt_t["data"],
                    bias_data=bias_t["data"] if (bias_t is not None and len(bias_t["data"]) > 0) else b"",
                    filter_scales=tuple(filt_t["scales"]),
                )
            )

        elif bc == BUILTIN_MAX_POOL_2D:
            _, in_h, in_w, in_c = in_t["shape"]
            _, out_h, out_w, out_c = out_t["shape"]
            padding = opt.get_u8(0, 0)
            stride_w = opt.get_i32(1, 1)
            stride_h = opt.get_i32(2, 1)
            k_w = opt.get_i32(3, 2)
            k_h = opt.get_i32(4, 2)
            fused_act = opt.get_u8(5, ACT_NONE)
            pad_top = compute_padding_same(in_h, stride_h, k_h, out_h) if padding == 0 else 0
            pad_left = compute_padding_same(in_w, stride_w, k_w, out_w) if padding == 0 else 0
            if fused_act == ACT_RELU:
                act_min = max(-128, out_zp)
            layers_ir.append(
                LayerIR(
                    idx=idx,
                    name=f"L{idx}_maxpool{k_h}x{k_w}_{out_h}x{out_w}x{out_c}",
                    kind=LAYER_MAXPOOL2D,
                    in_h=in_h,
                    in_w=in_w,
                    in_c=in_c,
                    out_h=out_h,
                    out_w=out_w,
                    out_c=out_c,
                    k_h=k_h,
                    k_w=k_w,
                    stride_h=stride_h,
                    stride_w=stride_w,
                    pad_top=pad_top,
                    pad_left=pad_left,
                    in_zp=in_zp,
                    out_zp=out_zp,
                    act_min=act_min,
                    act_max=act_max,
                    in_scale=in_scale,
                    out_scale=out_scale,
                )
            )

        elif bc == BUILTIN_FULLY_CONNECTED:
            filt_t = tensors[ins[1]]
            bias_t = tensors[ins[2]] if len(ins) > 2 and ins[2] >= 0 else None
            out_c, depth = filt_t["shape"]
            batches = 1
            for d in in_t["shape"][:-1]:
                batches *= d
            fused_act = opt.get_u8(0, ACT_NONE)
            if fused_act == ACT_RELU:
                act_min = max(-128, out_zp)
            layers_ir.append(
                LayerIR(
                    idx=idx,
                    name=f"L{idx}_fc_{depth}to{out_c}",
                    kind=LAYER_FC,
                    in_h=batches,
                    in_w=1,
                    in_c=depth,
                    out_h=batches,
                    out_w=1,
                    out_c=out_c,
                    in_zp=in_zp,
                    out_zp=out_zp,
                    filter_zp=int(filt_t["zps"][0]) if filt_t["zps"] else 0,
                    act_min=act_min,
                    act_max=act_max,
                    in_scale=in_scale,
                    out_scale=out_scale,
                    per_channel=1 if len(filt_t["scales"]) > 1 else 0,
                    filter_data=filt_t["data"],
                    bias_data=bias_t["data"] if (bias_t is not None and len(bias_t["data"]) > 0) else b"",
                    filter_scales=tuple(filt_t["scales"]),
                )
            )

        elif bc == BUILTIN_SOFTMAX:
            in_c = in_t["shape"][-1]
            out_c = out_t["shape"][-1]
            batches = 1
            for d in in_t["shape"][:-1]:
                batches *= d
            beta = opt.get_f32(0, 1.0)
            layers_ir.append(
                LayerIR(
                    idx=idx,
                    name=f"L{idx}_softmax_{in_c}",
                    kind=LAYER_SOFTMAX,
                    in_h=batches,
                    in_w=1,
                    in_c=in_c,
                    out_h=batches,
                    out_w=1,
                    out_c=out_c,
                    in_zp=in_zp,
                    out_zp=out_zp,
                    in_scale=in_scale,
                    out_scale=out_scale,
                    beta=beta,
                )
            )
        else:
            raise ValueError(f"Unsupported op builtin code: {bc}")

    graph_in = tensors[0]
    graph_out = tensors[ops_raw[-1][2][0]]
    return graph_in, graph_out, layers_ir


def pack_v1_from_ir(layers_ir: list[LayerIR]):
    """Legacy NPUC v1 packer (92-byte layer descriptors prepared on RV32IM)."""
    blob = bytearray()

    def append_blob(payload: bytes, align: int = 4) -> int:
        pad = align_up(len(blob), align) - len(blob)
        if pad:
            blob.extend(b"\x00" * pad)
        off = len(blob)
        blob.extend(payload)
        return off

    even_max = 0
    odd_max = 0
    for idx, layer in enumerate(layers_ir):
        if idx < len(layers_ir) - 1:
            if idx % 2 == 0:
                even_max = max(even_max, layer.out_bytes)
            else:
                odd_max = max(odd_max, layer.out_bytes)

    slot_a_off = 0
    slot_b_off = align_up(even_max, 64)
    scratch_bytes = align_up(slot_b_off + odd_max, 64)

    layer_records = bytearray()
    for idx, layer in enumerate(layers_ir):
        if idx == 0:
            in_buf_kind, in_off = BUF_GRAPH_IN, 0
        else:
            in_buf_kind = BUF_SCRATCH
            in_off = slot_a_off if ((idx - 1) % 2 == 0) else slot_b_off

        if idx == len(layers_ir) - 1:
            out_buf_kind, out_off = BUF_GRAPH_OUT, 0
        else:
            out_buf_kind = BUF_SCRATCH
            out_off = slot_a_off if (idx % 2 == 0) else slot_b_off

        filter_off = 0xFFFFFFFF
        bias_off = 0xFFFFFFFF
        scale_off = 0xFFFFFFFF
        if layer.filter_data:
            filter_off = append_blob(layer.filter_data, 4)
        if layer.bias_data:
            bias_off = append_blob(layer.bias_data, 4)
        if layer.filter_scales:
            scale_bytes = struct.pack(f"<{len(layer.filter_scales)}f", *layer.filter_scales)
            scale_off = append_blob(scale_bytes, 4)

        rec = struct.pack(
            "<IIIIIIIIHHHHHHHHHHHHiiiiifffI",
            layer.kind,
            in_buf_kind,
            in_off,
            out_buf_kind,
            out_off,
            filter_off,
            bias_off,
            scale_off,
            layer.in_h,
            layer.in_w,
            layer.in_c,
            layer.out_c,
            layer.k_h,
            layer.k_w,
            layer.out_h,
            layer.out_w,
            layer.stride_h,
            layer.stride_w,
            layer.pad_top,
            layer.pad_left,
            layer.in_zp,
            layer.out_zp,
            layer.filter_zp,
            layer.act_min,
            layer.act_max,
            layer.in_scale,
            layer.out_scale,
            layer.beta,
            layer.per_channel,
        )
        assert len(rec) == 92
        layer_records.extend(rec)

    header = struct.pack("<IIII", MAGIC_NPUC, 1, len(layers_ir), scratch_bytes)
    return bytes(blob), bytes(header + layer_records), scratch_bytes


def build_single_op_tflite(graph_in, graph_out, blob: bytes, custom_options: bytes, desc: str) -> bytes:
    """Build a valid TFLite v3 FlatBuffer with 1 NPU_CMD_STREAM custom op."""
    b = flatbuffers.Builder(len(blob) + len(custom_options) + 4096)

    def make_quant(scales, zps):
        sc_vec = None
        if scales:
            b.StartVector(4, len(scales), 4)
            for s in reversed(scales):
                b.PrependFloat32(s)
            sc_vec = b.EndVector()
        zp_vec = None
        if zps:
            b.StartVector(8, len(zps), 8)
            for z in reversed(zps):
                b.PrependInt64(z)
            zp_vec = b.EndVector()
        b.StartObject(6)
        if sc_vec is not None:
            b.PrependUOffsetTRelativeSlot(2, sc_vec, 0)
        if zp_vec is not None:
            b.PrependUOffsetTRelativeSlot(3, zp_vec, 0)
        return b.EndObject()

    def make_tensor(shape, ttype, buf_idx, name, quant_off=0):
        name_off = b.CreateString(name)
        b.StartVector(4, len(shape), 4)
        for d in reversed(shape):
            b.PrependInt32(d)
        shape_vec = b.EndVector()
        b.StartObject(8)
        b.PrependUOffsetTRelativeSlot(0, shape_vec, 0)
        b.PrependUint8Slot(1, ttype, 0)
        b.PrependUint32Slot(2, buf_idx, 0)
        b.PrependUOffsetTRelativeSlot(3, name_off, 0)
        if quant_off:
            b.PrependUOffsetTRelativeSlot(4, quant_off, 0)
        return b.EndObject()

    def make_buffer(payload: bytes, align: int = 4):
        if payload:
            if align > 4:
                b.StartVector(1, len(payload), align)
                b.head = b.head - len(payload)
                b.Bytes[b.head : b.head + len(payload)] = payload
                data_off = b.EndVector()
            else:
                data_off = b.CreateByteVector(payload)
        else:
            data_off = 0
        b.StartObject(1)
        if data_off:
            b.PrependUOffsetTRelativeSlot(0, data_off, 0)
        return b.EndObject()

    # Buffers: 0=empty, 1=input(empty), 2=const_blob, 3=output(empty)
    buf_offs = [make_buffer(b""), make_buffer(b""), make_buffer(blob, align=16), make_buffer(b"")]
    b.StartVector(4, len(buf_offs), 4)
    for off in reversed(buf_offs):
        b.PrependUOffsetTRelative(off)
    buffers_vec = b.EndVector()

    cc_off = b.CreateString("NPU_CMD_STREAM")
    b.StartObject(4)
    b.PrependUint8Slot(0, BUILTIN_OP_CUSTOM, 0)
    b.PrependUOffsetTRelativeSlot(1, cc_off, 0)
    b.PrependInt32Slot(2, 1, 1)
    b.PrependInt32Slot(3, BUILTIN_OP_CUSTOM, 0)
    opcode_off = b.EndObject()
    b.StartVector(4, 1, 4)
    b.PrependUOffsetTRelative(opcode_off)
    opcodes_vec = b.EndVector()

    q_in = make_quant(graph_in["scales"], graph_in["zps"])
    q_out = make_quant(graph_out["scales"], graph_out["zps"])
    t0 = make_tensor(graph_in["shape"], TENSOR_TYPE_INT8, 1, "input", q_in)
    t1 = make_tensor([len(blob)], TENSOR_TYPE_UINT8, 2, "npu_const_blob", 0)
    t2 = make_tensor(graph_out["shape"], TENSOR_TYPE_INT8, 3, "output", q_out)
    b.StartVector(4, 3, 4)
    for t in (t2, t1, t0):
        b.PrependUOffsetTRelative(t)
    tensors_vec = b.EndVector()

    b.StartVector(4, 2, 4)
    b.PrependInt32(1)
    b.PrependInt32(0)
    op_ins = b.EndVector()

    b.StartVector(4, 1, 4)
    b.PrependInt32(2)
    op_outs = b.EndVector()

    copt_vec = b.CreateByteVector(custom_options)
    b.StartObject(8)
    b.PrependUint32Slot(0, 0, 0)
    b.PrependUOffsetTRelativeSlot(1, op_ins, 0)
    b.PrependUOffsetTRelativeSlot(2, op_outs, 0)
    b.PrependUOffsetTRelativeSlot(5, copt_vec, 0)
    b.PrependUint8Slot(6, CUSTOM_OPTIONS_FLEXBUFFERS, 0)
    op_off = b.EndObject()

    b.StartVector(4, 1, 4)
    b.PrependUOffsetTRelative(op_off)
    ops_vec = b.EndVector()

    b.StartVector(4, 1, 4)
    b.PrependInt32(0)
    sg_ins = b.EndVector()

    b.StartVector(4, 1, 4)
    b.PrependInt32(2)
    sg_outs = b.EndVector()

    sg_name = b.CreateString("main")
    b.StartObject(5)
    b.PrependUOffsetTRelativeSlot(0, tensors_vec, 0)
    b.PrependUOffsetTRelativeSlot(1, sg_ins, 0)
    b.PrependUOffsetTRelativeSlot(2, sg_outs, 0)
    b.PrependUOffsetTRelativeSlot(3, ops_vec, 0)
    b.PrependUOffsetTRelativeSlot(4, sg_name, 0)
    sg_off = b.EndObject()

    b.StartVector(4, 1, 4)
    b.PrependUOffsetTRelative(sg_off)
    sgs_vec = b.EndVector()

    desc_off = b.CreateString(desc)
    b.StartObject(6)
    b.PrependUint32Slot(0, 3, 0)
    b.PrependUOffsetTRelativeSlot(1, opcodes_vec, 0)
    b.PrependUOffsetTRelativeSlot(2, sgs_vec, 0)
    b.PrependUOffsetTRelativeSlot(3, desc_off, 0)
    b.PrependUOffsetTRelativeSlot(4, buffers_vec, 0)
    model_off = b.EndObject()

    b.Finish(model_off, file_identifier=b"TFL3")
    return bytes(b.Output())


def write_c_array(tflite_bytes: bytes, out_h: Path, out_cc: Path):
    out_h.write_text(
        "#ifndef MNIST_CNN_CMD_STREAM_MODEL_DATA_H_\n"
        "#define MNIST_CNN_CMD_STREAM_MODEL_DATA_H_\n\n"
        "extern const unsigned char g_mnist_cnn_cmd_stream_model_data[];\n"
        "extern const int g_mnist_cnn_cmd_stream_model_data_len;\n\n"
        "#endif  // MNIST_CNN_CMD_STREAM_MODEL_DATA_H_\n"
    )
    lines = [
        '#include "mnist_cnn/mnist_cnn_cmd_stream_model_data.h"\n\n',
        "alignas(16) const unsigned char g_mnist_cnn_cmd_stream_model_data[] = {\n",
    ]
    for i in range(0, len(tflite_bytes), 12):
        chunk = tflite_bytes[i : i + 12]
        lines.append("  " + ", ".join(f"0x{x:02x}" for x in chunk) + ",\n")
    lines.append("};\n")
    lines.append(
        f"const int g_mnist_cnn_cmd_stream_model_data_len = {len(tflite_bytes)};\n"
    )
    out_cc.write_text("".join(lines))


def main():
    ap = argparse.ArgumentParser(
        description="Offline Ethos-U-style NPUC compiler for mnist_cnn_int8.tflite"
    )
    ap.add_argument("--version", type=int, choices=(1, 2), default=2, help="NPUC format version (default: 2)")
    ap.add_argument("--ext-read-latency", type=int, default=8, help="External AXI RAM read latency in cycles")
    ap.add_argument("--total-sram-bytes", type=int, default=65536, help="Total unified on-chip SRAM bytes")
    ap.add_argument("--bank-bytes", type=int, default=8192, help="Unified SRAM bank granularity in bytes")
    ap.add_argument(
        "--enable-unified-sram",
        dest="enable_unified_sram",
        action="store_true",
        default=True,
        help="Enable unified 64 KiB SRAM Scratchpad/IA/PS dynamic partitioning (default: enabled)",
    )
    ap.add_argument(
        "--disable-unified-sram",
        dest="enable_unified_sram",
        action="store_false",
        help="Disable unified SRAM Scratchpad placement (spill activations to off-chip arena)",
    )
    args = ap.parse_args()

    repo = Path(__file__).resolve().parents[2]
    model_dir = repo / "drivers/tflm/models/mnist_cnn"
    src = model_dir / "mnist_cnn_int8.tflite"
    out_tflite = model_dir / "mnist_cnn_cmd_stream.tflite"

    graph_in, graph_out, layers_ir = parse_tflite_graph(src)

    if args.version == 1:
        blob, copt, scratch_bytes = pack_v1_from_ir(layers_ir)
        packed = build_single_op_tflite(
            graph_in, graph_out, blob, copt, "Plan C v1 single-op NPU_CMD_STREAM MNIST CNN"
        )
        out_tflite.write_bytes(packed)
        write_c_array(
            packed,
            model_dir / "mnist_cnn_cmd_stream_model_data.h",
            model_dir / "mnist_cnn_cmd_stream_model_data.cc",
        )
        print(
            f"[OK] NPUC v1 packed {src.name} ({src.stat().st_size}B) -> {out_tflite.name} "
            f"({len(packed)}B): layers={len(layers_ir)}, const_blob={len(blob)}B, "
            f"custom_options={len(copt)}B, scratch={scratch_bytes}B"
        )
        return

    cfg = CompilerConfig(
        ext_read_latency=args.ext_read_latency,
        total_sram_bytes=args.total_sram_bytes,
        bank_bytes=args.bank_bytes,
        enable_unified_sram=args.enable_unified_sram,
    )
    blob, copt, summaries, num_cmds, num_relocs, offchip_scratch = compile_graph_v2(layers_ir, cfg)
    packed = build_single_op_tflite(
        graph_in, graph_out, blob, copt, "Plan C v2 precompiled NPU_CMD_STREAM MNIST CNN"
    )
    out_tflite.write_bytes(packed)
    write_c_array(
        packed,
        model_dir / "mnist_cnn_cmd_stream_model_data.h",
        model_dir / "mnist_cnn_cmd_stream_model_data.cc",
    )

    print(
        f"[OK] NPUC v2 compiled {src.name} ({src.stat().st_size}B) -> {out_tflite.name} ({len(packed)}B)"
    )
    print(
        f"     ext_read_latency={cfg.ext_read_latency} cyc, unified_sram={cfg.enable_unified_sram}, "
        f"sram={cfg.total_sram_bytes}B ({cfg.total_banks}x{cfg.bank_bytes}B)"
    )
    print(
        f"     layers={len(summaries)}, prebaked_cmds={num_cmds} ({num_cmds * 8}B), "
        f"relocs={num_relocs} ({num_relocs * 8}B), const_blob={len(blob)}B, "
        f"custom_options={len(copt)}B, offchip_scratch={offchip_scratch}B"
    )
    print(
        "     Idx | Layer                     | In          -> Out         | "
        "Scr/IA/PS (PS_rows) | Flow R/W G_r/G_c | ps_ctrl | Cmds"
    )
    for s in summaries:
        print(
            f"     {s.idx:3d} | {s.name:<25s} | {s.in_loc:<11s} -> {s.out_loc:<11s} | "
            f"{s.scratch_banks:2d} /{s.ia_banks:2d} /{s.ps_banks:2d} ({s.ps_rows_cap:4d})    | "
            f"{s.mode:<4s} {s.ia_reuse:2d}/{s.w_reuse:<2d} {s.row_groups:2d}/{s.col_groups:<2d}   | "
            f"0x{s.ps_control:02x}    | {s.cmd_count:4d}"
        )


if __name__ == "__main__":
    main()
