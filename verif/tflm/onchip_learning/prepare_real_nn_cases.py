#!/usr/bin/env python3
"""Prepare three standardized multi-layer neural network on-chip few-shot transfer cases."""
from __future__ import annotations

import argparse
import gzip
import hashlib
import io
import json
import struct
import subprocess
import time
import urllib.request
import zipfile
from pathlib import Path

import numpy as np
import torch
from torch import nn
from torch.nn import functional as F

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]

SOURCES = {
    "fashion_train_images": "https://github.com/zalandoresearch/fashion-mnist/raw/master/data/fashion/train-images-idx3-ubyte.gz",
    "fashion_train_labels": "https://github.com/zalandoresearch/fashion-mnist/raw/master/data/fashion/train-labels-idx1-ubyte.gz",
    "fashion_test_images": "https://github.com/zalandoresearch/fashion-mnist/raw/master/data/fashion/t10k-images-idx3-ubyte.gz",
    "fashion_test_labels": "https://github.com/zalandoresearch/fashion-mnist/raw/master/data/fashion/t10k-labels-idx1-ubyte.gz",
    "kmnist_train_images": "https://codh.rois.ac.jp/kmnist/dataset/kmnist/train-images-idx3-ubyte.gz",
    "kmnist_train_labels": "https://codh.rois.ac.jp/kmnist/dataset/kmnist/train-labels-idx1-ubyte.gz",
    "kmnist_test_images": "https://codh.rois.ac.jp/kmnist/dataset/kmnist/t10k-images-idx3-ubyte.gz",
    "kmnist_test_labels": "https://codh.rois.ac.jp/kmnist/dataset/kmnist/t10k-labels-idx1-ubyte.gz",
    "uci_har": "https://archive.ics.uci.edu/static/public/240/human+activity+recognition+using+smartphones.zip",
}

UA = "Mozilla/5.0 (compatible; Google-Agent; +https://developers.google.com/crawling/docs/crawlers-fetchers/google-agent)"
CONFIG_ADDRESS = 0x001E0000
INPUT_ADDRESS = 0x00180000
BACKBONE_ADDRESS = 0x00110000
OCL_MAGIC = 0x314C434F


def digest(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def download(url: str, path: Path) -> None:
    if path.is_file() and path.stat().st_size > 0:
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".partial")
    for attempt in range(5):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": UA})
            with urllib.request.urlopen(req, timeout=180) as resp, tmp.open("wb") as out:
                while chunk := resp.read(1024 * 1024):
                    out.write(chunk)
            tmp.replace(path)
            return
        except Exception:
            if attempt == 4:
                raise
            time.sleep(2 ** attempt)


def read_idx(path: Path, is_image: bool) -> np.ndarray:
    with gzip.open(path, "rb") as f:
        payload = f.read()
    if is_image:
        magic, count, rows, cols = struct.unpack_from(">IIII", payload)
        if magic != 2051:
            raise ValueError(f"invalid IDX image file: {path}")
        return np.frombuffer(payload, dtype=np.uint8, offset=16).reshape(count, rows, cols).copy()
    magic, count = struct.unpack_from(">II", payload)
    if magic != 2049:
        raise ValueError(f"invalid IDX label file: {path}")
    return np.frombuffer(payload, dtype=np.uint8, offset=8, count=count).copy()


def emit_segment(stream, address: int, data: bytes) -> None:
    if address % 4:
        raise ValueError(f"segment address {address:#x} must be 4-byte aligned")
    padded = data + bytes((-len(data)) % 4)
    stream.write(f"@{address // 4:08x}\n")
    for offset in range(0, len(padded), 4):
        word = int.from_bytes(padded[offset : offset + 4], "little")
        stream.write(f"{word:08x}\n")


def compile_builder(out_dir: Path, gxx: str = "g++") -> Path:
    tflm_root = ROOT / "drivers/tflm/tflm/tflite-micro"
    flatbuffers_inc = tflm_root / "tensorflow/lite/micro/tools/make/downloads/flatbuffers/include"
    if not flatbuffers_inc.is_dir():
        raise FileNotFoundError("TFLite Micro FlatBuffers headers not found")
    builder = out_dir / "model_builder"
    subprocess.run(
        [gxx, "-std=c++17", "-O2", f"-I{tflm_root}", f"-I{flatbuffers_inc}",
         str(HERE / "model_builder.cc"), "-o", str(builder)],
        check=True,
    )
    return builder


def run_builder(builder: Path, args: list[str]) -> dict[str, int]:
    proc = subprocess.run([str(builder), *args], check=True, text=True, capture_output=True)
    result = {}
    for line in proc.stdout.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            result[k.strip()] = int(v.strip())
    return result


def quantize_per_channel(weight_np: np.ndarray, channel_axis: int) -> tuple[np.ndarray, np.ndarray]:
    n_ch = weight_np.shape[channel_axis]
    scales = np.zeros(n_ch, dtype=np.float64)
    q = np.zeros_like(weight_np, dtype=np.int8)
    for c in range(n_ch):
        sl = [slice(None)] * weight_np.ndim
        sl[channel_axis] = c
        w_c = weight_np[tuple(sl)]
        s = max(float(np.max(np.abs(w_c))) / 127.0, 1e-7)
        scales[c] = s
        q[tuple(sl)] = np.rint(w_c / s).clip(-127, 127).astype(np.int8)
    return q, scales


def encode_samples(features_i8: np.ndarray, labels: np.ndarray) -> bytes:
    buf = bytearray()
    for feat, lbl in zip(features_i8, labels):
        buf.extend(feat.astype(np.int8, copy=False).tobytes(order="C"))
        buf.append(int(lbl))
    return bytes(buf)


def split_balanced(x: np.ndarray, y: np.ndarray, class_count: int,
                   train_per_class: int, eval_per_class: int, seed: int):
    rng = np.random.default_rng(seed)
    tr_idx, ev_idx = [], []
    for c in range(class_count):
        idxs = np.flatnonzero(y == c)
        rng.shuffle(idxs)
        if len(idxs) < train_per_class + eval_per_class:
            raise ValueError(f"class {c} has {len(idxs)} samples, needs {train_per_class + eval_per_class}")
        tr_idx.extend(int(i) for i in idxs[:train_per_class])
        ev_idx.extend(int(i) for i in idxs[train_per_class : train_per_class + eval_per_class])
    return x[tr_idx], y[tr_idx], x[ev_idx], y[ev_idx]


def prep_images_16x16(imgs: np.ndarray) -> torch.Tensor:
    x = torch.from_numpy(imgs).unsqueeze(1).float().div_(255.0)
    x = F.interpolate(x, size=(16, 16), mode="bilinear", align_corners=False)
    x = x.mul_(2.0).sub_(1.0)
    return torch.round(x * 127.0).clamp(-127, 127).div_(127.0)


def linear_probe_oracle(feat_tr: np.ndarray, y_tr: np.ndarray,
                        feat_ev: np.ndarray, y_ev: np.ndarray,
                        in_dim: int, class_count: int) -> float:
    torch.manual_seed(20261209)
    head = nn.Linear(in_dim, class_count)
    opt = torch.optim.Adam(head.parameters(), lr=0.05)
    xt = torch.from_numpy(feat_tr.astype(np.float32))
    yt = torch.from_numpy(y_tr.astype(np.int64))
    xe = torch.from_numpy(feat_ev.astype(np.float32))
    ye = torch.from_numpy(y_ev.astype(np.int64))
    for _ in range(300):
        opt.zero_grad(set_to_none=True)
        F.cross_entropy(head(xt), yt).backward()
        opt.step()
    with torch.no_grad():
        return float((head(xe).argmax(1) == ye).float().mean().item() * 100.0)


def write_case_bundle(
    case_dir: Path,
    *,
    name: str,
    case_id: int,
    description: str,
    architecture: str,
    source_urls: dict[str, str],
    backbone_path: Path,
    head_path: Path,
    weight_offset: int,
    train_x_i8: np.ndarray,
    train_y: np.ndarray,
    eval_x_i8: np.ndarray,
    eval_y: np.ndarray,
    input_bytes: int,
    feature_bytes: int,
    class_count: int,
    steps: int,
    batch_size: int,
    neg_lr_q8: int,
    seed_base: int,
    extra_meta: dict,
) -> dict:
    head_bytes = head_path.read_bytes()
    backbone_bytes = backbone_path.read_bytes()
    head_address = ((0x00100000 + weight_offset + 63) // 64) * 64 - weight_offset
    if head_address + len(head_bytes) > BACKBONE_ADDRESS:
        raise ValueError(f"head model ({len(head_bytes)} B) overlaps backbone at {BACKBONE_ADDRESS:#x}")
    if BACKBONE_ADDRESS + len(backbone_bytes) > INPUT_ADDRESS:
        raise ValueError(f"backbone model ({len(backbone_bytes)} B) overlaps input buffer")

    train_bin = encode_samples(train_x_i8, train_y)
    eval_bin = encode_samples(eval_x_i8, eval_y)
    (case_dir / "train.bin").write_bytes(train_bin)
    (case_dir / "eval.bin").write_bytes(eval_bin)

    weight_bytes = feature_bytes * class_count
    config_words = [
        OCL_MAGIC,
        1,
        case_id,
        int(len(train_y)),
        int(len(eval_y)),
        steps,
        batch_size,
        weight_bytes,
        neg_lr_q8 & 0xFFFFFFFF,
        seed_base & 0xFFFFFFFF,
        head_address,
        BACKBONE_ADDRESS,
        input_bytes,
        feature_bytes,
        class_count,
        0,
    ]
    config_bytes = struct.pack("<16I", *config_words)
    memory_path = case_dir / "data.mem"
    with memory_path.open("w", encoding="ascii") as stream:
        emit_segment(stream, head_address, head_bytes)
        emit_segment(stream, BACKBONE_ADDRESS, backbone_bytes)
        emit_segment(stream, INPUT_ADDRESS, train_bin + eval_bin)
        emit_segment(stream, CONFIG_ADDRESS, config_bytes)

    meta = {
        "name": name,
        "case_id": case_id,
        "suite": "real_nn",
        "description": description,
        "architecture": architecture,
        "source_urls": source_urls,
        "train_per_class": int(len(train_y) // class_count),
        "evaluation_per_class": int(len(eval_y) // class_count),
        "class_count": class_count,
        "input_bytes": input_bytes,
        "feature_bytes": feature_bytes,
        "weight_bytes": weight_bytes,
        "train_samples": int(len(train_y)),
        "evaluation_samples": int(len(eval_y)),
        "model_path": str(head_path),
        "backbone_path": str(backbone_path),
        "model_bytes": len(head_bytes),
        "backbone_bytes": len(backbone_bytes),
        "model_address": head_address,
        "backbone_address": BACKBONE_ADDRESS,
        "input_address": INPUT_ADDRESS,
        "config_address": CONFIG_ADDRESS,
        "memory_image": str(memory_path),
        "memory_image_sha256": digest(memory_path),
        "fine_tuning_steps": steps,
        "batch_size": batch_size,
        "learning_rate_q8": neg_lr_q8,
        "expected_update_commands": steps * 5,
        **extra_meta,
    }
    (case_dir / "metadata.json").write_text(json.dumps(meta, indent=2) + "\n")
    return meta


class FashionCNN(nn.Module):
    def __init__(self, num_classes: int = 5):
        super().__init__()
        self.conv1 = nn.Conv2d(1, 4, kernel_size=3, stride=2, padding=0)
        self.pool = nn.AvgPool2d(2, 2)
        self.fc = nn.Linear(64, num_classes)

    def conv1_act(self, x):
        return F.relu(self.conv1(F.pad(x, (0, 1, 0, 1))))

    def features(self, x):
        h = self.pool(self.conv1_act(x))
        return h.permute(0, 2, 3, 1).contiguous().view(x.size(0), -1)

    def forward(self, x):
        return self.fc(self.features(x))


class KmnistDSCNN(nn.Module):
    def __init__(self, num_classes: int = 5):
        super().__init__()
        self.conv1 = nn.Conv2d(1, 4, kernel_size=3, stride=2, padding=0)
        self.dw = nn.Conv2d(4, 4, kernel_size=3, stride=1, padding=1, groups=4)
        self.pool = nn.AvgPool2d(2, 2)
        self.fc = nn.Linear(64, num_classes)

    def conv1_act(self, x):
        return F.relu(self.conv1(F.pad(x, (0, 1, 0, 1))))

    def dw_act(self, x):
        return F.relu(self.dw(self.conv1_act(x)))

    def features(self, x):
        h = self.pool(self.dw_act(x))
        return h.permute(0, 2, 3, 1).contiguous().view(x.size(0), -1)

    def forward(self, x):
        return self.fc(self.features(x))


class UciHarMLP(nn.Module):
    def __init__(self, num_classes: int = 3):
        super().__init__()
        self.fc1 = nn.Linear(64, 64)
        self.fc2 = nn.Linear(64, num_classes)

    def features(self, x):
        return F.relu(self.fc1(x))

    def forward(self, x):
        return self.fc2(self.features(x))


def build_fashion_cnn(raw: Path, out: Path, builder: Path) -> dict:
    case_dir = out / "fashion_cnn"
    case_dir.mkdir(parents=True, exist_ok=True)
    tr_x = prep_images_16x16(read_idx(raw / "fashion-train-images.gz", True))
    tr_y = torch.from_numpy(read_idx(raw / "fashion-train-labels.gz", False).astype(np.int64))
    te_x = prep_images_16x16(read_idx(raw / "fashion-test-images.gz", True))
    te_y = torch.from_numpy(read_idx(raw / "fashion-test-labels.gz", False).astype(np.int64))

    # Pretrain backbone on 5 base classes (0..4)
    bx, by = tr_x[tr_y < 5], tr_y[tr_y < 5]
    torch.manual_seed(20261209)
    model = FashionCNN(num_classes=5)
    opt = torch.optim.Adam(model.parameters(), lr=0.01)
    gen = torch.Generator().manual_seed(20261209)
    for _ in range(10):
        perm = torch.randperm(len(bx), generator=gen)
        for i in range(0, len(bx), 256):
            idx = perm[i : i + 256]
            opt.zero_grad(set_to_none=True)
            F.cross_entropy(model(bx[idx]), by[idx]).backward()
            opt.step()

    with torch.no_grad():
        base_acc = float((model(te_x[te_y < 5]).argmax(1) == te_y[te_y < 5]).float().mean().item())
        conv1_max = float(model.conv1_act(bx[:4096]).max().item())
        conv1_out_scale = max(conv1_max / 255.0, 1e-4)
        conv1_out_zp = -128

    input_scale = 1.0 / 127.0
    c1_w_np = model.conv1.weight.detach().cpu().permute(0, 2, 3, 1).numpy().astype(np.float64)
    c1_b_np = model.conv1.bias.detach().cpu().numpy().astype(np.float64)
    c1_w_q, c1_scales = quantize_per_channel(c1_w_np, channel_axis=0)
    c1_b_q = np.rint(c1_b_np / (input_scale * c1_scales)).clip(-(2**31), 2**31 - 1).astype("<i4")

    c1_w_p, c1_b_p, c1_s_p = case_dir / "conv1_w.i8", case_dir / "conv1_b.i32", case_dir / "conv1_scales.txt"
    c1_w_p.write_bytes(c1_w_q.tobytes(order="C"))
    c1_b_p.write_bytes(c1_b_q.tobytes(order="C"))
    c1_s_p.write_text("\n".join(f"{s:.10g}" for s in c1_scales) + "\n")

    backbone_path = case_dir / "fashion_cnn_backbone.tflite"
    run_builder(builder, [
        "cnn_backbone", str(backbone_path), str(c1_w_p), str(c1_b_p), str(c1_s_p),
        f"{input_scale:.10g}", f"{conv1_out_scale:.10g}", str(conv1_out_zp),
    ])

    # Zero-initialized 5-class novel head (320 bytes)
    head_w_scale = 1.0 / 32.0
    head_w_q = np.zeros((5, 64), dtype=np.int8)
    head_b_q = np.zeros((5,), dtype="<i4")
    fc_w_p, fc_b_p = case_dir / "head_w.i8", case_dir / "head_b.i32"
    fc_w_p.write_bytes(head_w_q.tobytes(order="C"))
    fc_b_p.write_bytes(head_b_q.tobytes(order="C"))

    head_path = case_dir / "fashion_cnn_head.tflite"
    head_info = run_builder(builder, [
        "head", str(head_path), str(fc_w_p), str(fc_b_p),
        f"{head_w_scale:.10g}", "64", "5",
        f"{conv1_out_scale:.10g}", str(conv1_out_zp), f"{1.0/16.0:.10g}",
    ])

    # Novel classes (5..9) from test split (zero synthetic corruption)
    novel_mask = te_y >= 5
    nx = te_x[novel_mask]
    nx_i8 = np.rint(nx.squeeze(1).numpy() * 127.0).clip(-127, 127).astype(np.int8).reshape(-1, 256)
    ny = (te_y[novel_mask] - 5).numpy().astype(np.uint8)
    tr_s_x, tr_s_y, ev_s_x, ev_s_y = split_balanced(
        nx_i8, ny, class_count=5, train_per_class=20, eval_per_class=24, seed=40101,
    )
    with torch.no_grad():
        f_tr = model.features(torch.from_numpy(tr_s_x.reshape(-1, 1, 16, 16).astype(np.float32) / 127.0)).numpy()
        f_ev = model.features(torch.from_numpy(ev_s_x.reshape(-1, 1, 16, 16).astype(np.float32) / 127.0)).numpy()
    oracle_acc = linear_probe_oracle(f_tr, tr_s_y, f_ev, ev_s_y, 64, 5)

    return write_case_bundle(
        case_dir,
        name="fashion_cnn",
        case_id=4,
        description="Fashion-MNIST 16x16 2D CNN 5-base -> 5-novel few-shot on-chip transfer",
        architecture="Conv2D(1->4,3x3,s2,ReLU) -> AvgPool2D(2x2) -> Reshape(64) -> FC(64->5) -> Softmax",
        source_urls={k: SOURCES[k] for k in SOURCES if k.startswith("fashion_")},
        backbone_path=backbone_path,
        head_path=head_path,
        weight_offset=head_info["TFLITE_WEIGHT_OFFSET"],
        train_x_i8=tr_s_x,
        train_y=tr_s_y,
        eval_x_i8=ev_s_x,
        eval_y=ev_s_y,
        input_bytes=256,
        feature_bytes=64,
        class_count=5,
        steps=30,
        batch_size=10,
        neg_lr_q8=-512,
        seed_base=0xA5A54001,
        extra_meta={
            "source_base_test_accuracy_percent": base_acc * 100.0,
            "linear_probe_oracle_accuracy_percent": oracle_acc,
        },
    )


def build_kmnist_dscnn(raw: Path, out: Path, builder: Path) -> dict:
    case_dir = out / "kmnist_dscnn"
    case_dir.mkdir(parents=True, exist_ok=True)
    tr_x = prep_images_16x16(read_idx(raw / "kmnist-train-images.gz", True))
    tr_y = torch.from_numpy(read_idx(raw / "kmnist-train-labels.gz", False).astype(np.int64))
    te_x = prep_images_16x16(read_idx(raw / "kmnist-test-images.gz", True))
    te_y = torch.from_numpy(read_idx(raw / "kmnist-test-labels.gz", False).astype(np.int64))

    bx, by = tr_x[tr_y < 5], tr_y[tr_y < 5]
    torch.manual_seed(20261209)
    model = KmnistDSCNN(num_classes=5)
    opt = torch.optim.Adam(model.parameters(), lr=0.01)
    gen = torch.Generator().manual_seed(20261209)
    for _ in range(10):
        perm = torch.randperm(len(bx), generator=gen)
        for i in range(0, len(bx), 256):
            idx = perm[i : i + 256]
            opt.zero_grad(set_to_none=True)
            F.cross_entropy(model(bx[idx]), by[idx]).backward()
            opt.step()

    with torch.no_grad():
        base_acc = float((model(te_x[te_y < 5]).argmax(1) == te_y[te_y < 5]).float().mean().item())
        c1_max = float(model.conv1_act(bx[:4096]).max().item())
        dw_max = float(model.dw_act(bx[:4096]).max().item())
        c1_out_scale = max(c1_max / 255.0, 1e-4)
        dw_out_scale = max(dw_max / 255.0, 1e-4)
        act_zp = -128

    input_scale = 1.0 / 127.0
    c1_w_np = model.conv1.weight.detach().cpu().permute(0, 2, 3, 1).numpy().astype(np.float64)
    c1_b_np = model.conv1.bias.detach().cpu().numpy().astype(np.float64)
    c1_w_q, c1_scales = quantize_per_channel(c1_w_np, channel_axis=0)
    c1_b_q = np.rint(c1_b_np / (input_scale * c1_scales)).clip(-(2**31), 2**31 - 1).astype("<i4")

    dw_w_np = model.dw.weight.detach().cpu().permute(1, 2, 3, 0).numpy().astype(np.float64)
    dw_b_np = model.dw.bias.detach().cpu().numpy().astype(np.float64)
    dw_w_q, dw_scales = quantize_per_channel(dw_w_np, channel_axis=3)
    dw_b_q = np.rint(dw_b_np / (c1_out_scale * dw_scales)).clip(-(2**31), 2**31 - 1).astype("<i4")

    c1_w_p, c1_b_p, c1_s_p = case_dir / "conv1_w.i8", case_dir / "conv1_b.i32", case_dir / "conv1_scales.txt"
    dw_w_p, dw_b_p, dw_s_p = case_dir / "dw_w.i8", case_dir / "dw_b.i32", case_dir / "dw_scales.txt"
    c1_w_p.write_bytes(c1_w_q.tobytes(order="C"))
    c1_b_p.write_bytes(c1_b_q.tobytes(order="C"))
    c1_s_p.write_text("\n".join(f"{s:.10g}" for s in c1_scales) + "\n")
    dw_w_p.write_bytes(dw_w_q.tobytes(order="C"))
    dw_b_p.write_bytes(dw_b_q.tobytes(order="C"))
    dw_s_p.write_text("\n".join(f"{s:.10g}" for s in dw_scales) + "\n")

    backbone_path = case_dir / "kmnist_dscnn_backbone.tflite"
    run_builder(builder, [
        "dscnn_backbone", str(backbone_path),
        str(c1_w_p), str(c1_b_p), str(c1_s_p),
        str(dw_w_p), str(dw_b_p), str(dw_s_p),
        f"{input_scale:.10g}", f"{c1_out_scale:.10g}", str(act_zp),
        f"{dw_out_scale:.10g}", str(act_zp),
    ])

    head_w_scale = 1.0 / 256.0
    head_w_q = np.zeros((5, 64), dtype=np.int8)
    head_b_q = np.zeros((5,), dtype="<i4")
    fc_w_p, fc_b_p = case_dir / "head_w.i8", case_dir / "head_b.i32"
    fc_w_p.write_bytes(head_w_q.tobytes(order="C"))
    fc_b_p.write_bytes(head_b_q.tobytes(order="C"))

    head_path = case_dir / "kmnist_dscnn_head.tflite"
    head_info = run_builder(builder, [
        "head", str(head_path), str(fc_w_p), str(fc_b_p),
        f"{head_w_scale:.10g}", "64", "5",
        f"{dw_out_scale:.10g}", str(act_zp), f"{1.0/16.0:.10g}",
    ])

    novel_mask = te_y >= 5
    nx = te_x[novel_mask]
    nx_i8 = np.rint(nx.squeeze(1).numpy() * 127.0).clip(-127, 127).astype(np.int8).reshape(-1, 256)
    ny = (te_y[novel_mask] - 5).numpy().astype(np.uint8)
    tr_s_x, tr_s_y, ev_s_x, ev_s_y = split_balanced(
        nx_i8, ny, class_count=5, train_per_class=20, eval_per_class=24, seed=50101,
    )
    with torch.no_grad():
        f_tr = model.features(torch.from_numpy(tr_s_x.reshape(-1, 1, 16, 16).astype(np.float32) / 127.0)).numpy()
        f_ev = model.features(torch.from_numpy(ev_s_x.reshape(-1, 1, 16, 16).astype(np.float32) / 127.0)).numpy()
    oracle_acc = linear_probe_oracle(f_tr, tr_s_y, f_ev, ev_s_y, 64, 5)

    return write_case_bundle(
        case_dir,
        name="kmnist_dscnn",
        case_id=5,
        description="KMNIST 16x16 Depthwise-Separable CNN 5-base -> 5-novel few-shot on-chip transfer",
        architecture="Conv2D(1->4,3x3,s2,ReLU) -> DepthwiseConv2D(3x3,ReLU) -> AvgPool2D(2x2) -> Reshape(64) -> FC(64->5) -> Softmax",
        source_urls={k: SOURCES[k] for k in SOURCES if k.startswith("kmnist_")},
        backbone_path=backbone_path,
        head_path=head_path,
        weight_offset=head_info["TFLITE_WEIGHT_OFFSET"],
        train_x_i8=tr_s_x,
        train_y=tr_s_y,
        eval_x_i8=ev_s_x,
        eval_y=ev_s_y,
        input_bytes=256,
        feature_bytes=64,
        class_count=5,
        steps=40,
        batch_size=10,
        neg_lr_q8=-1024,
        seed_base=0xA5A55001,
        extra_meta={
            "source_base_test_accuracy_percent": base_acc * 100.0,
            "linear_probe_oracle_accuracy_percent": oracle_acc,
        },
    )


def build_uci_har_mlp(raw: Path, out: Path, builder: Path) -> dict:
    case_dir = out / "uci_har_mlp"
    case_dir.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(raw / "uci-har.zip") as outer:
        inner_bytes = outer.read("UCI HAR Dataset.zip")
    with zipfile.ZipFile(io.BytesIO(inner_bytes)) as zf:
        x_tr = np.loadtxt(io.BytesIO(zf.read("UCI HAR Dataset/train/X_train.txt")), dtype=np.float32)
        y_tr = np.loadtxt(io.BytesIO(zf.read("UCI HAR Dataset/train/y_train.txt")), dtype=np.int64) - 1
        x_te = np.loadtxt(io.BytesIO(zf.read("UCI HAR Dataset/test/X_test.txt")), dtype=np.float32)
        y_te = np.loadtxt(io.BytesIO(zf.read("UCI HAR Dataset/test/y_test.txt")), dtype=np.int64) - 1
        s_te = np.loadtxt(io.BytesIO(zf.read("UCI HAR Dataset/test/subject_test.txt")), dtype=np.int64)

    grand_mean = x_tr.mean(axis=0)
    between = np.zeros(x_tr.shape[1], dtype=np.float64)
    within = np.zeros(x_tr.shape[1], dtype=np.float64)
    for c in range(6):
        xc = x_tr[y_tr == c]
        between += len(xc) * (xc.mean(axis=0) - grand_mean) ** 2
        within += np.sum((xc - xc.mean(axis=0)) ** 2, axis=0)
    top64 = np.argsort(between / (within + 1e-8))[-64:][::-1]

    x_tr_q = np.clip(np.rint(x_tr[:, top64] * 127.0), -127, 127).astype(np.int8)
    x_te_q = np.clip(np.rint(x_te[:, top64] * 127.0), -127, 127).astype(np.int8)

    # Pretrain MLP backbone on 3 dynamic locomotion activities (0,1,2)
    bm = y_tr < 3
    tx = torch.from_numpy(x_tr_q[bm].astype(np.float32) / 127.0)
    ty = torch.from_numpy(y_tr[bm])

    torch.manual_seed(20261209)
    model = UciHarMLP(num_classes=3)
    opt = torch.optim.Adam(model.parameters(), lr=0.01)
    gen = torch.Generator().manual_seed(20261209)
    for _ in range(30):
        perm = torch.randperm(len(tx), generator=gen)
        for i in range(0, len(tx), 128):
            idx = perm[i : i + 128]
            opt.zero_grad(set_to_none=True)
            F.cross_entropy(model(tx[idx]), ty[idx]).backward()
            opt.step()

    with torch.no_grad():
        base_mask_te = y_te < 3
        base_acc = float((model(torch.from_numpy(x_te_q[base_mask_te].astype(np.float32) / 127.0)).argmax(1) == torch.from_numpy(y_te[base_mask_te])).float().mean().item())
        h_max = float(model.features(tx).max().item())
        fc1_out_scale = max(h_max / 255.0, 1e-4)
        fc1_out_zp = -128

    input_scale = 1.0 / 127.0
    fc1_w_np = model.fc1.weight.detach().cpu().numpy().astype(np.float64)
    fc1_b_np = model.fc1.bias.detach().cpu().numpy().astype(np.float64)
    fc1_w_scale = max(float(np.max(np.abs(fc1_w_np))) / 127.0, 1e-6)
    fc1_w_q = np.rint(fc1_w_np / fc1_w_scale).clip(-127, 127).astype(np.int8)
    fc1_b_q = np.rint(fc1_b_np / (input_scale * fc1_w_scale)).clip(-(2**31), 2**31 - 1).astype("<i4")

    fc1_w_p, fc1_b_p = case_dir / "fc1_w.i8", case_dir / "fc1_b.i32"
    fc1_w_p.write_bytes(fc1_w_q.tobytes(order="C"))
    fc1_b_p.write_bytes(fc1_b_q.tobytes(order="C"))

    backbone_path = case_dir / "uci_har_mlp_backbone.tflite"
    run_builder(builder, [
        "mlp_backbone", str(backbone_path), str(fc1_w_p), str(fc1_b_p),
        f"{input_scale:.10g}", f"{fc1_w_scale:.10g}",
        f"{fc1_out_scale:.10g}", str(fc1_out_zp), "64", "64",
    ])

    # Zero-initialized 3-class novel postural head (192 bytes = 3 * 64, 64-byte aligned)
    head_w_scale = 1.0 / 64.0
    head_w_q = np.zeros((3, 64), dtype=np.int8)
    head_b_q = np.zeros((3,), dtype="<i4")
    fc2_w_p, fc2_b_p = case_dir / "head_w.i8", case_dir / "head_b.i32"
    fc2_w_p.write_bytes(head_w_q.tobytes(order="C"))
    fc2_b_p.write_bytes(head_b_q.tobytes(order="C"))

    head_path = case_dir / "uci_har_mlp_head.tflite"
    head_info = run_builder(builder, [
        "head", str(head_path), str(fc2_w_p), str(fc2_b_p),
        f"{head_w_scale:.10g}", "64", "3",
        f"{fc1_out_scale:.10g}", str(fc1_out_zp), f"{1.0/16.0:.10g}",
    ])

    # Held-out test subject 2, 3 novel postural activities (Sitting=3, Standing=4, Laying=5)
    nm = (s_te == 2) & (y_te >= 3)
    tr_s_x, tr_s_y, ev_s_x, ev_s_y = split_balanced(
        x_te_q[nm], (y_te[nm] - 3).astype(np.uint8),
        class_count=3, train_per_class=20, eval_per_class=24, seed=60101,
    )
    with torch.no_grad():
        f_tr = model.features(torch.from_numpy(tr_s_x.astype(np.float32) / 127.0)).numpy()
        f_ev = model.features(torch.from_numpy(ev_s_x.astype(np.float32) / 127.0)).numpy()
    oracle_acc = linear_probe_oracle(f_tr, tr_s_y, f_ev, ev_s_y, 64, 3)

    return write_case_bundle(
        case_dir,
        name="uci_har_mlp",
        case_id=6,
        description="UCI HAR wearable IMU 2-layer MLP cross-subject novel-posture transfer (held-out subject 2, 3-base -> 3-novel)",
        architecture="FC(64->64,ReLU) -> FC(64->3) -> Softmax",
        source_urls={"uci_har": SOURCES["uci_har"]},
        backbone_path=backbone_path,
        head_path=head_path,
        weight_offset=head_info["TFLITE_WEIGHT_OFFSET"],
        train_x_i8=tr_s_x,
        train_y=tr_s_y,
        eval_x_i8=ev_s_x,
        eval_y=ev_s_y,
        input_bytes=64,
        feature_bytes=64,
        class_count=3,
        steps=20,
        batch_size=6,
        neg_lr_q8=-512,
        seed_base=0xA5A56001,
        extra_meta={
            "source_base_test_accuracy_percent": base_acc * 100.0,
            "linear_probe_oracle_accuracy_percent": oracle_acc,
            "target_subject_id": 2,
        },
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--raw", type=Path, required=True)
    parser.add_argument("--gxx", default="g++")
    args = parser.parse_args()
    out, raw = args.out.resolve(), args.raw.resolve()
    out.mkdir(parents=True, exist_ok=True)
    raw.mkdir(parents=True, exist_ok=True)
    torch.set_num_threads(4)

    file_map = {
        "fashion_train_images": raw / "fashion-train-images.gz",
        "fashion_train_labels": raw / "fashion-train-labels.gz",
        "fashion_test_images": raw / "fashion-test-images.gz",
        "fashion_test_labels": raw / "fashion-test-labels.gz",
        "kmnist_train_images": raw / "kmnist-train-images.gz",
        "kmnist_train_labels": raw / "kmnist-train-labels.gz",
        "kmnist_test_images": raw / "kmnist-test-images.gz",
        "kmnist_test_labels": raw / "kmnist-test-labels.gz",
        "uci_har": raw / "uci-har.zip",
    }
    for key, dst in file_map.items():
        download(SOURCES[key], dst)

    builder = compile_builder(out, args.gxx)
    cases = [
        build_fashion_cnn(raw, out, builder),
        build_kmnist_dscnn(raw, out, builder),
        build_uci_har_mlp(raw, out, builder),
    ]
    manifest = {"datasets": cases}
    (out / "real_nn_datasets.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(json.dumps(manifest, indent=2))


if __name__ == "__main__":
    main()
