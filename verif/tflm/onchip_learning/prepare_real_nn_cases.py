#!/usr/bin/env python3
"""Prepare 3 standardized academic MLPerf Tiny on-chip learning benchmarks (C+TFLM+NPU).

Cases:
  4. resnet8_cifar10      : MLPerf Tiny ResNet-8 (32x32x3), CIFAR-10 5-base -> 5-novel few-shot transfer
  5. resnet8_svhn         : MLPerf Tiny ResNet-8 (32x32x3), SVHN 5-base (0..4) -> 5-novel (5..9) few-shot transfer
  6. dscnn_kws            : MLPerf Tiny DS-CNN (49x10x1 MFCC), Speech Commands v2 4-base -> 4-novel transfer

Also evaluates matched-budget academic baselines (MeZO/RGE FP32, SPSA FP32, First-Order SGD, Adam Oracle)
on the exact same frozen backbone features and train/eval splits for direct horizontal comparison.
"""
from __future__ import annotations

import argparse
import hashlib
import io
import json
import math
from pathlib import Path
import struct
import subprocess
import urllib.request
import wave
import zipfile

import numpy as np
from PIL import Image
import pyarrow.parquet as pq
from scipy.fftpack import dct
import torch
import torch.nn as nn
import torch.nn.functional as F

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
MODEL_ADDRESS = 0x00100000
BACKBONE_ADDRESS = 0x00110000
DATA_ADDRESS = 0x00140000
CONFIG_ADDRESS = 0x001E0000
OCL_MAGIC = 0x314C434F
OCL_VERSION = 1

USER_AGENT = (
    "Mozilla/5.0 (compatible; Google-Agent; "
    "+https://developers.google.com/crawling/docs/crawlers-fetchers/google-agent)"
)

SOURCES = {
    "cifar10_train": "https://huggingface.co/datasets/uoft-cs/cifar10/resolve/main/plain_text/train-00000-of-00001.parquet",
    "cifar10_test": "https://huggingface.co/datasets/uoft-cs/cifar10/resolve/main/plain_text/test-00000-of-00001.parquet",
    "svhn_test": "https://huggingface.co/datasets/ufldl-stanford/svhn/resolve/main/cropped_digits/test-00000-of-00001.parquet",
    "speech_commands_v2_mini": "http://storage.googleapis.com/download.tensorflow.org/data/mini_speech_commands.zip",
}

OFFICIAL_REFS = {
    "cifar10": "https://www.cs.toronto.edu/~kriz/cifar.html",
    "svhn": "http://ufldl.stanford.edu/housenumbers/",
    "speech_commands_v2": "https://www.tensorflow.org/datasets/catalog/speech_commands",
}


def download(url: str, path: Path) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    if not path.is_file() or path.stat().st_size < 1024:
        req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
        with urllib.request.urlopen(req, timeout=180) as resp:
            path.write_bytes(resp.read())
    return path


def compile_builder(out: Path) -> Path:
    binary = out / "model_builder"
    if binary.is_file() and binary.stat().st_mtime >= (HERE / "model_builder.cc").stat().st_mtime:
        return binary
    tflm = ROOT / "drivers/tflm/tflm/tflite-micro"
    includes = [
        f"-I{tflm}",
        f"-I{tflm / 'tensorflow/lite/micro/tools/make/downloads/flatbuffers/include'}",
    ]
    subprocess.run(
        ["g++", "-O2", "-std=c++17", *includes, str(HERE / "model_builder.cc"), "-o", str(binary)],
        cwd=ROOT,
        check=True,
    )
    return binary


def run_builder(builder: Path, args: list[str]) -> dict[str, int]:
    proc = subprocess.run([str(builder), *args], cwd=ROOT, check=True, text=True, capture_output=True)
    parsed: dict[str, int] = {}
    for line in proc.stdout.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            parsed[k.strip()] = int(v.strip())
    return parsed


def tflite_same_pad(x: torch.Tensor, kh: int, kw: int, sh: int, sw: int) -> torch.Tensor:
    _, _, h, w = x.shape
    out_h = math.ceil(h / sh)
    out_w = math.ceil(w / sw)
    pad_h = max((out_h - 1) * sh + kh - h, 0)
    pad_w = max((out_w - 1) * sw + kw - w, 0)
    top = pad_h // 2
    bottom = pad_h - top
    left = pad_w // 2
    right = pad_w - left
    if pad_h > 0 or pad_w > 0:
        return F.pad(x, (left, right, top, bottom))
    return x


class ConvBN(nn.Module):
    def __init__(self, ic: int, oc: int, kh: int, kw: int, sh: int = 1, sw: int = 1, groups: int = 1):
        super().__init__()
        self.kh, self.kw, self.sh, self.sw = kh, kw, sh, sw
        self.conv = nn.Conv2d(ic, oc, (kh, kw), stride=(sh, sw), padding=0, groups=groups, bias=False)
        self.bn = nn.BatchNorm2d(oc)

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        return self.bn(self.conv(tflite_same_pad(x, self.kh, self.kw, self.sh, self.sw)))

    def fold(self) -> tuple[np.ndarray, np.ndarray]:
        w = self.conv.weight.detach().cpu().numpy().astype(np.float64)
        gamma = self.bn.weight.detach().cpu().numpy().astype(np.float64)
        beta = self.bn.bias.detach().cpu().numpy().astype(np.float64)
        mean = self.bn.running_mean.detach().cpu().numpy().astype(np.float64)
        var = self.bn.running_var.detach().cpu().numpy().astype(np.float64)
        scale = gamma / np.sqrt(var + self.bn.eps)
        w_f = w * scale.reshape(-1, 1, 1, 1)
        b_f = beta - mean * scale
        return w_f, b_f


class MLPerfResNet8(nn.Module):
    """Standard MLPerf Tiny ResNet-8 (32x32x3 -> 64 -> num_classes)."""

    def __init__(self, num_classes: int):
        super().__init__()
        self.conv0 = ConvBN(3, 16, 3, 3, 1, 1)
        self.b1_c1 = ConvBN(16, 16, 3, 3, 1, 1)
        self.b1_c2 = ConvBN(16, 16, 3, 3, 1, 1)
        self.b2_c1 = ConvBN(16, 32, 3, 3, 2, 2)
        self.b2_c2 = ConvBN(32, 32, 3, 3, 1, 1)
        self.b2_sc = ConvBN(16, 32, 1, 1, 2, 2)
        self.b3_c1 = ConvBN(32, 64, 3, 3, 2, 2)
        self.b3_c2 = ConvBN(64, 64, 3, 3, 1, 1)
        self.b3_sc = ConvBN(32, 64, 1, 1, 2, 2)
        self.fc = nn.Linear(64, num_classes)

    def forward_acts(self, x: torch.Tensor) -> dict[str, torch.Tensor]:
        acts: dict[str, torch.Tensor] = {}
        c0 = F.relu(self.conv0(x))
        acts["conv0"] = c0
        b1_c1 = F.relu(self.b1_c1(c0))
        b1_c2 = self.b1_c2(b1_c1)
        b1_out = F.relu(b1_c2 + c0)
        acts["b1_c1"], acts["b1_c2"], acts["b1_out"] = b1_c1, b1_c2, b1_out
        b2_c1 = F.relu(self.b2_c1(b1_out))
        b2_c2 = self.b2_c2(b2_c1)
        b2_sc = self.b2_sc(b1_out)
        b2_out = F.relu(b2_c2 + b2_sc)
        acts["b2_c1"], acts["b2_c2"], acts["b2_sc"], acts["b2_out"] = b2_c1, b2_c2, b2_sc, b2_out
        b3_c1 = F.relu(self.b3_c1(b2_out))
        b3_c2 = self.b3_c2(b3_c1)
        b3_sc = self.b3_sc(b2_out)
        b3_out = F.relu(b3_c2 + b3_sc)
        acts["b3_c1"], acts["b3_c2"], acts["b3_sc"], acts["b3_out"] = b3_c1, b3_c2, b3_sc, b3_out
        feat = F.avg_pool2d(b3_out, kernel_size=8, stride=8).flatten(1)
        acts["features"] = feat
        return acts

    def features(self, x: torch.Tensor) -> torch.Tensor:
        return self.forward_acts(x)["features"]

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        return self.fc(self.features(x))


class MLPerfDSCNN(nn.Module):
    """Standard MLPerf Tiny DS-CNN KWS (49x10x1 -> 64 -> num_classes)."""

    def __init__(self, num_classes: int):
        super().__init__()
        self.conv0 = ConvBN(1, 64, 10, 4, 2, 2)
        self.ds1_dw = ConvBN(64, 64, 3, 3, 1, 1, groups=64)
        self.ds1_pw = ConvBN(64, 64, 1, 1, 1, 1)
        self.ds2_dw = ConvBN(64, 64, 3, 3, 1, 1, groups=64)
        self.ds2_pw = ConvBN(64, 64, 1, 1, 1, 1)
        self.ds3_dw = ConvBN(64, 64, 3, 3, 1, 1, groups=64)
        self.ds3_pw = ConvBN(64, 64, 1, 1, 1, 1)
        self.ds4_dw = ConvBN(64, 64, 3, 3, 1, 1, groups=64)
        self.ds4_pw = ConvBN(64, 64, 1, 1, 1, 1)
        self.fc = nn.Linear(64, num_classes)

    def forward_acts(self, x: torch.Tensor) -> dict[str, torch.Tensor]:
        acts: dict[str, torch.Tensor] = {}
        h = F.relu(self.conv0(x))
        acts["conv0"] = h
        for idx, (dw, pw) in enumerate(
            [(self.ds1_dw, self.ds1_pw), (self.ds2_dw, self.ds2_pw),
             (self.ds3_dw, self.ds3_pw), (self.ds4_dw, self.ds4_pw)],
            start=1,
        ):
            h = F.relu(dw(h))
            acts[f"ds{idx}_dw"] = h
            h = F.relu(pw(h))
            acts[f"ds{idx}_pw"] = h
        feat = F.avg_pool2d(h, kernel_size=(25, 5), stride=(25, 5)).flatten(1)
        acts["features"] = feat
        return acts

    def features(self, x: torch.Tensor) -> torch.Tensor:
        return self.forward_acts(x)["features"]

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        return self.fc(self.features(x))


def quantize_per_channel(w: np.ndarray, channel_axis: int) -> tuple[np.ndarray, np.ndarray]:
    axes = tuple(i for i in range(w.ndim) if i != channel_axis)
    max_abs = np.max(np.abs(w), axis=axes)
    scales = np.maximum(max_abs / 127.0, 1e-6)
    shape = [1] * w.ndim
    shape[channel_axis] = -1
    q = np.rint(w / scales.reshape(shape)).clip(-127, 127).astype(np.int8)
    return q, scales.astype(np.float64)


def calib_act_quant(tensor: torch.Tensor, relu: bool) -> tuple[float, int]:
    arr = tensor.detach().cpu().numpy().astype(np.float64)
    if relu:
        hi = max(float(np.percentile(arr, 99.95)), 1e-4)
        return hi / 255.0, -128
    lo = float(np.percentile(arr, 0.05))
    hi = float(np.percentile(arr, 99.95))
    if hi - lo < 1e-4:
        hi = lo + 1e-4
    scale = (hi - lo) / 255.0
    zp = int(np.clip(np.rint(-128.0 - lo / scale), -128, 127))
    return scale, zp


def export_conv_layer(param_dir: Path, name: str, layer: ConvBN, in_scale: float, depthwise: bool = False) -> None:
    w_f, b_f = layer.fold()
    if depthwise:
        # PyTorch DW [C, 1, KH, KW] -> TFLite [1, KH, KW, C]
        w_t = np.transpose(w_f, (1, 2, 3, 0))
        w_q, scales = quantize_per_channel(w_t, channel_axis=3)
    else:
        # PyTorch Conv [OC, IC, KH, KW] -> TFLite [OC, KH, KW, IC]
        w_t = np.transpose(w_f, (0, 2, 3, 1))
        w_q, scales = quantize_per_channel(w_t, channel_axis=0)
    b_q = np.rint(b_f / (in_scale * scales)).clip(-(2**31), 2**31 - 1).astype("<i4")
    (param_dir / f"{name}_w.i8").write_bytes(w_q.tobytes(order="C"))
    (param_dir / f"{name}_b.i32").write_bytes(b_q.tobytes(order="C"))
    (param_dir / f"{name}_s.txt").write_text("\n".join(f"{s:.10g}" for s in scales) + "\n")


def load_parquet_images(path: Path, img_col: str) -> tuple[np.ndarray, np.ndarray]:
    table = pq.read_table(path)
    imgs_col = table[img_col].to_pylist()
    labels = np.array(table["label"].to_pylist(), dtype=np.int64)
    arr = np.empty((len(imgs_col), 32, 32, 3), dtype=np.uint8)
    for i, item in enumerate(imgs_col):
        raw_bytes = item["bytes"] if isinstance(item, dict) else item
        im = Image.open(io.BytesIO(raw_bytes)).convert("RGB")
        if im.size != (32, 32):
            im = im.resize((32, 32), Image.Resampling.BILINEAR)
        arr[i] = np.asarray(im, dtype=np.uint8)
    return arr, labels


def compute_mfcc_49x10(pcm: np.ndarray, sr: int = 16000) -> np.ndarray:
    """Compute MLPerf Tiny KWS-style 49x10 MFCC from 1-second 16kHz PCM."""
    if len(pcm) < sr:
        pcm = np.pad(pcm, (0, sr - len(pcm)))
    else:
        pcm = pcm[:sr]
    frame_len, frame_step, n_fft, n_mels, n_mfcc = 640, 320, 1024, 40, 10
    n_frames = 49
    window = np.hanning(frame_len).astype(np.float32)
    frames = np.zeros((n_frames, frame_len), dtype=np.float32)
    for t in range(n_frames):
        s = t * frame_step
        seg = pcm[s : s + frame_len]
        frames[t, : len(seg)] = seg
    frames *= window
    mag_spec = np.abs(np.fft.rfft(frames, n=n_fft)) ** 2
    # Mel filterbank (20 Hz to 4000 Hz)
    def hz_to_mel(hz): return 2595.0 * np.log10(1.0 + hz / 700.0)
    def mel_to_hz(m): return 700.0 * (10.0 ** (m / 2595.0) - 1.0)
    mel_pts = np.linspace(hz_to_mel(20.0), hz_to_mel(4000.0), n_mels + 2)
    bins = np.floor((n_fft + 1) * mel_to_hz(mel_pts) / sr).astype(int)
    fbank = np.zeros((n_mels, n_fft // 2 + 1), dtype=np.float32)
    for m in range(1, n_mels + 1):
        l, c, r = bins[m - 1], bins[m], bins[m + 1]
        if c > l:
            fbank[m - 1, l:c] = (np.arange(l, c) - l) / float(c - l)
        if r > c:
            fbank[m - 1, c:r] = (r - np.arange(c, r)) / float(r - c)
    mel_e = np.maximum(mag_spec @ fbank.T, 1e-6)
    mfcc = dct(np.log(mel_e), type=2, axis=1, norm="ortho")[:, :n_mfcc]
    return mfcc.astype(np.float32)


def load_speech_commands_mfcc(zip_path: Path, words: list[str], max_per_word: int = 800) -> tuple[np.ndarray, np.ndarray]:
    xs, ys = [], []
    word_to_id = {w: i for i, w in enumerate(words)}
    counts = {w: 0 for w in words}
    with zipfile.ZipFile(zip_path) as zf:
        names = sorted(zf.namelist())
        for name in names:
            if not name.endswith(".wav") or "__MACOSX" in name or Path(name).name.startswith("._"):
                continue
            parts = name.split("/")
            if len(parts) < 2:
                continue
            w = parts[-2]
            if w not in word_to_id or counts[w] >= max_per_word:
                continue
            with wave.open(io.BytesIO(zf.read(name)), "rb") as wf:
                raw = wf.readframes(wf.getnframes())
                pcm = np.frombuffer(raw, dtype=np.int16).astype(np.float32) / 32768.0
            xs.append(compute_mfcc_49x10(pcm))
            ys.append(word_to_id[w])
            counts[w] += 1
    return np.stack(xs, axis=0), np.array(ys, dtype=np.int64)


def split_balanced(
    x: np.ndarray, y: np.ndarray, class_count: int, train_per_class: int, eval_per_class: int, seed: int
) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
    rng = np.random.default_rng(seed)
    tr_x, tr_y, ev_x, ev_y = [], [], [], []
    for c in range(class_count):
        idx = np.flatnonzero(y == c)
        rng.shuffle(idx)
        need = train_per_class + eval_per_class
        if len(idx) < need:
            raise ValueError(f"class {c} has only {len(idx)} samples, need {need}")
        tr_x.append(x[idx[:train_per_class]])
        tr_y.append(np.full(train_per_class, c, dtype=np.uint8))
        ev_x.append(x[idx[train_per_class:need]])
        ev_y.append(np.full(eval_per_class, c, dtype=np.uint8))
    return (
        np.concatenate(tr_x, axis=0),
        np.concatenate(tr_y, axis=0),
        np.concatenate(ev_x, axis=0),
        np.concatenate(ev_y, axis=0),
    )


def evaluate_academic_baselines(
    f_tr: np.ndarray,
    y_tr: np.ndarray,
    f_ev: np.ndarray,
    y_ev: np.ndarray,
    in_dim: int,
    num_classes: int,
    steps: int,
    batch_size: int,
    seed: int = 20261209,
) -> dict[str, float]:
    """Evaluate matched-budget FP32 ZO (MeZO/RGE, SPSA) & FO (SGD, Adam Oracle) baselines on same features."""
    x_tr_t = torch.from_numpy(f_tr.astype(np.float32))
    y_tr_t = torch.from_numpy(y_tr.astype(np.int64))
    x_ev_t = torch.from_numpy(f_ev.astype(np.float32))
    y_ev_t = torch.from_numpy(y_ev.astype(np.int64))

    def batch_indices(step: int) -> np.ndarray:
        spc = len(y_tr) // num_classes
        mult = batch_size // num_classes
        idxs = []
        for m in range(mult):
            for c in range(num_classes):
                idxs.append(c * spc + ((step * mult + m) % spc))
        return np.array(idxs, dtype=np.int64)

    # 1. Adam Linear-Probe Oracle (200 steps, full-batch, FP32 BP upper bound with weight decay)
    torch.manual_seed(seed)
    head = nn.Linear(in_dim, num_classes)
    nn.init.zeros_(head.weight)
    nn.init.zeros_(head.bias)
    opt = torch.optim.AdamW(head.parameters(), lr=0.05, weight_decay=0.1)
    for _ in range(200):
        opt.zero_grad(set_to_none=True)
        F.cross_entropy(head(x_tr_t), y_tr_t).backward()
        opt.step()
    with torch.no_grad():
        oracle_acc = float((head(x_ev_t).argmax(1) == y_ev_t).float().mean().item()) * 100.0

    # 2. First-Order SGD (same steps & mini-batch schedule, tuned lr in {0.05, 0.1, 0.2})
    best_sgd = 0.0
    for lr in (0.05, 0.1, 0.2):
        head = nn.Linear(in_dim, num_classes, bias=False)
        nn.init.zeros_(head.weight)
        opt = torch.optim.SGD(head.parameters(), lr=lr, momentum=0.875)
        for st in range(steps):
            bi = batch_indices(st)
            opt.zero_grad(set_to_none=True)
            F.cross_entropy(head(x_tr_t[bi]), y_tr_t[bi]).backward()
            opt.step()
        with torch.no_grad():
            acc = float((head(x_ev_t).argmax(1) == y_ev_t).float().mean().item()) * 100.0
            best_sgd = max(best_sgd, acc)

    # 3. MeZO / RGE (FP32, Malladi et al. NeurIPS 2023): 2 antithetic pairs (= 4 forward queries/step, matched budget)
    best_mezo = 0.0
    for lr in (0.02, 0.05, 0.1):
        rng = np.random.default_rng(seed)
        w = np.zeros((num_classes, in_dim), dtype=np.float32)
        eps = 1e-2
        for st in range(steps):
            bi = batch_indices(st)
            xb, yb = f_tr[bi].astype(np.float32), y_tr[bi].astype(np.int64)
            g_est = np.zeros_like(w)
            for _ in range(2):  # 2 pairs = 4 forward queries/step (exact same query budget as LCV-QZO-Int)
                z = rng.standard_normal(w.shape).astype(np.float32)
                lp = float(F.cross_entropy(torch.from_numpy(xb @ (w + eps * z).T), torch.from_numpy(yb)).item())
                lm = float(F.cross_entropy(torch.from_numpy(xb @ (w - eps * z).T), torch.from_numpy(yb)).item())
                g_est += ((lp - lm) / (2.0 * eps)) * z
            w -= lr * (g_est / 2.0)
        acc = float((np.argmax(f_ev @ w.T, axis=1) == y_ev).mean()) * 100.0
        best_mezo = max(best_mezo, acc)

    # 4. SPSA (FP32, Spall 1992): Rademacher +-1 perturbation, 2 pairs (= 4 forward queries/step)
    best_spsa = 0.0
    for lr in (0.02, 0.05, 0.1):
        rng = np.random.default_rng(seed + 1)
        w = np.zeros((num_classes, in_dim), dtype=np.float32)
        eps = 1e-2
        for st in range(steps):
            bi = batch_indices(st)
            xb, yb = f_tr[bi].astype(np.float32), y_tr[bi].astype(np.int64)
            g_est = np.zeros_like(w)
            for _ in range(2):
                z = rng.choice([-1.0, 1.0], size=w.shape).astype(np.float32)
                lp = float(F.cross_entropy(torch.from_numpy(xb @ (w + eps * z).T), torch.from_numpy(yb)).item())
                lm = float(F.cross_entropy(torch.from_numpy(xb @ (w - eps * z).T), torch.from_numpy(yb)).item())
                g_est += ((lp - lm) / (2.0 * eps)) * z
            w -= lr * (g_est / 2.0)
        acc = float((np.argmax(f_ev @ w.T, axis=1) == y_ev).mean()) * 100.0
        best_spsa = max(best_spsa, acc)

    return {
        "linear_probe_oracle_accuracy_percent": oracle_acc,
        "fo_sgd_same_steps_accuracy_percent": best_sgd,
        "mezo_rge_fp32_accuracy_percent": best_mezo,
        "spsa_fp32_accuracy_percent": best_spsa,
    }


def write_memory_image(path: Path, sections: list[tuple[int, bytes]]) -> str:
    words: dict[int, int] = {}
    for base, payload in sections:
        if base & 3:
            raise ValueError(f"section address must be word-aligned: {base:#x}")
        padded = payload + b"\x00" * ((-len(payload)) & 3)
        for off in range(0, len(padded), 4):
            words[(base + off) >> 2] = int.from_bytes(padded[off : off + 4], "little")
    lines: list[str] = []
    previous: int | None = None
    for idx in sorted(words):
        if previous is None or idx != previous + 1:
            lines.append(f"@{idx:08x}")
        lines.append(f"{words[idx]:08x}")
        previous = idx
    text = "\n".join(lines) + "\n"
    path.write_text(text)
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def aligned_model_address(weight_offset: int) -> int:
    return MODEL_ADDRESS + ((-weight_offset) & 63)


def pack_records(x_i8: np.ndarray, y_u8: np.ndarray) -> bytes:
    out = bytearray()
    for sample, label in zip(x_i8, y_u8):
        out.extend(sample.astype(np.int8).tobytes())
        out.append(int(label))
    return bytes(out)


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
    model_addr = aligned_model_address(weight_offset)
    head_bytes = head_path.read_bytes()
    bb_bytes = backbone_path.read_bytes()
    if model_addr + len(head_bytes) > BACKBONE_ADDRESS:
        raise ValueError(f"head model too large for {name}")
    if BACKBONE_ADDRESS + len(bb_bytes) > DATA_ADDRESS:
        raise ValueError(f"backbone model too large for {name}: {len(bb_bytes)} B")
    payload = pack_records(train_x_i8, train_y) + pack_records(eval_x_i8, eval_y)
    if DATA_ADDRESS + len(payload) > CONFIG_ADDRESS:
        raise ValueError(f"dataset payload too large for {name}: {len(payload)} B")

    weight_bytes = feature_bytes * class_count
    config = struct.pack(
        "<16I",
        OCL_MAGIC,
        OCL_VERSION,
        case_id,
        len(train_y),
        len(eval_y),
        steps,
        batch_size,
        weight_bytes,
        neg_lr_q8 & 0xFFFFFFFF,
        seed_base,
        model_addr,
        BACKBONE_ADDRESS,
        input_bytes,
        feature_bytes,
        class_count,
        DATA_ADDRESS,
    )
    mem_path = case_dir / "data.mem"
    sha = write_memory_image(
        mem_path,
        [
            (model_addr, head_bytes),
            (BACKBONE_ADDRESS, bb_bytes),
            (DATA_ADDRESS, payload),
            (CONFIG_ADDRESS, config),
        ],
    )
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
        "backbone_bytes": len(bb_bytes),
        "model_address": model_addr,
        "backbone_address": BACKBONE_ADDRESS,
        "input_address": DATA_ADDRESS,
        "config_address": CONFIG_ADDRESS,
        "memory_image": str(mem_path),
        "memory_image_sha256": sha,
        "fine_tuning_steps": steps,
        "batch_size": batch_size,
        "learning_rate_q8": neg_lr_q8,
        "expected_update_commands": steps * 5,
    }
    meta.update(extra_meta)
    (case_dir / 'meta.json').write_text(json.dumps(meta, indent=2) + '\n')
    return meta


def train_resnet8(x_nhwc_u8: np.ndarray, y: np.ndarray, num_classes: int, epochs: int, seed: int, random_hflip: bool = True) -> MLPerfResNet8:
    torch.manual_seed(seed)
    x = torch.from_numpy(x_nhwc_u8.astype(np.float32) / 127.5 - 1.0).permute(0, 3, 1, 2).contiguous()
    yt = torch.from_numpy(y.astype(np.int64))
    model = MLPerfResNet8(num_classes=num_classes)
    opt = torch.optim.AdamW(model.parameters(), lr=5e-3, weight_decay=1e-4)
    sched = torch.optim.lr_scheduler.CosineAnnealingLR(opt, T_max=epochs)
    gen = torch.Generator().manual_seed(seed)
    model.train()
    for _ in range(epochs):
        perm = torch.randperm(len(x), generator=gen)
        for i in range(0, len(x), 256):
            idx = perm[i : i + 256]
            xb = x[idx]
            if random_hflip:
                flip_mask = torch.rand(len(xb), generator=gen) < 0.5
                xb = torch.where(flip_mask.view(-1, 1, 1, 1), torch.flip(xb, dims=[3]), xb)
            opt.zero_grad(set_to_none=True)
            F.cross_entropy(model(xb), yt[idx]).backward()
            opt.step()
        sched.step()
    model.eval()
    return model


def export_resnet8_backbone(model: MLPerfResNet8, calib_x_nhwc_u8: np.ndarray, case_dir: Path, builder: Path) -> tuple[Path, float, int]:
    pdir = case_dir / "bb_params"
    pdir.mkdir(parents=True, exist_ok=True)
    input_scale = 1.0 / 127.0
    x_cal = torch.from_numpy(calib_x_nhwc_u8.astype(np.float32) / 127.5 - 1.0).permute(0, 3, 1, 2).contiguous()
    with torch.no_grad():
        acts = model.forward_acts(x_cal)
    qmap: dict[str, tuple[float, int]] = {"input": (input_scale, 0)}
    for k, is_relu in [
        ("conv0", True), ("b1_c1", True), ("b1_c2", False), ("b1_out", True),
        ("b2_c1", True), ("b2_c2", False), ("b2_sc", False), ("b2_out", True),
        ("b3_c1", True), ("b3_c2", False), ("b3_sc", False), ("b3_out", True),
    ]:
        qmap[k] = calib_act_quant(acts[k], relu=is_relu)

    (pdir / "scales.txt").write_text("\n".join(f"{k} {s:.10g} {z}" for k, (s, z) in qmap.items()) + "\n")
    export_conv_layer(pdir, "conv0", model.conv0, qmap["input"][0])
    export_conv_layer(pdir, "b1_c1", model.b1_c1, qmap["conv0"][0])
    export_conv_layer(pdir, "b1_c2", model.b1_c2, qmap["b1_c1"][0])
    export_conv_layer(pdir, "b2_c1", model.b2_c1, qmap["b1_out"][0])
    export_conv_layer(pdir, "b2_c2", model.b2_c2, qmap["b2_c1"][0])
    export_conv_layer(pdir, "b2_sc", model.b2_sc, qmap["b1_out"][0])
    export_conv_layer(pdir, "b3_c1", model.b3_c1, qmap["b2_out"][0])
    export_conv_layer(pdir, "b3_c2", model.b3_c2, qmap["b3_c1"][0])
    export_conv_layer(pdir, "b3_sc", model.b3_sc, qmap["b2_out"][0])

    bb_path = case_dir / "resnet8_backbone.tflite"
    run_builder(builder, ["resnet8_backbone", str(bb_path), str(pdir)])
    return bb_path, qmap["b3_out"][0], qmap["b3_out"][1]


def build_resnet8_cifar10(
    c10_tr_x: np.ndarray, c10_tr_y: np.ndarray, c10_te_x: np.ndarray, c10_te_y: np.ndarray,
    out: Path, builder: Path,
) -> dict:
    case_dir = out / "resnet8_cifar10"
    case_dir.mkdir(parents=True, exist_ok=True)
    bm_tr = c10_tr_y < 5
    bm_te = c10_te_y < 5
    sub_x, sub_y, _, _ = split_balanced(c10_tr_x[bm_tr], c10_tr_y[bm_tr], 5, train_per_class=2000, eval_per_class=0, seed=20261209)
    model = train_resnet8(sub_x, sub_y, num_classes=5, epochs=8, seed=20261209)
    with torch.no_grad():
        b_te_x, b_te_y = c10_te_x[bm_te], c10_te_y[bm_te]
        correct = 0
        for i in range(0, len(b_te_x), 512):
            xb = torch.from_numpy(b_te_x[i:i+512].astype(np.float32) / 127.5 - 1.0).permute(0, 3, 1, 2)
            correct += int((model(xb).argmax(1).numpy() == b_te_y[i:i+512]).sum())
        base_acc = correct * 100.0 / len(b_te_x)

    bb_path, feat_scale, feat_zp = export_resnet8_backbone(model, c10_tr_x[bm_tr][:1024], case_dir, builder)

    head_w_scale = 1.0 / 32.0
    fc_w_p, fc_b_p = case_dir / "head_w.i8", case_dir / "head_b.i32"
    fc_w_p.write_bytes(np.zeros((5, 64), dtype=np.int8).tobytes())
    fc_b_p.write_bytes(np.zeros((5,), dtype="<i4").tobytes())
    head_path = case_dir / "resnet8_cifar10_head.tflite"
    head_info = run_builder(builder, [
        "head", str(head_path), str(fc_w_p), str(fc_b_p),
        f"{head_w_scale:.10g}", "64", "5", f"{feat_scale:.10g}", str(feat_zp), f"{1.0/16.0:.10g}",
    ])

    nm = c10_te_y >= 5
    nx_u8 = c10_te_x[nm]
    nx_i8 = np.rint(nx_u8.astype(np.float32) * (127.0 / 127.5) - 127.0).clip(-127, 127).astype(np.int8).reshape(-1, 3072)
    ny = (c10_te_y[nm] - 5).astype(np.uint8)
    tr_x, tr_y, ev_x, ev_y = split_balanced(nx_i8, ny, 5, train_per_class=12, eval_per_class=16, seed=40201)
    with torch.no_grad():
        f_tr = model.features(torch.from_numpy(tr_x.reshape(-1, 32, 32, 3).astype(np.float32) / 127.0).permute(0, 3, 1, 2)).numpy()
        f_ev = model.features(torch.from_numpy(ev_x.reshape(-1, 32, 32, 3).astype(np.float32) / 127.0).permute(0, 3, 1, 2)).numpy()
    baselines = evaluate_academic_baselines(f_tr, tr_y, f_ev, ev_y, 64, 5, steps=60, batch_size=10)
    baselines["source_base_test_accuracy_percent"] = base_acc

    return write_case_bundle(
        case_dir,
        name="resnet8_cifar10",
        case_id=4,
        description="MLPerf Tiny ResNet-8 (32x32x3) CIFAR-10 5-base -> 5-novel few-shot on-chip transfer",
        architecture="ResNet-8 (Conv3x3->3xResBlock[16,32,64]->AvgPool8x8) + FC(64->5) -> Softmax",
        source_urls={"cifar10_official": OFFICIAL_REFS["cifar10"], "cifar10_mirror": SOURCES["cifar10_test"]},
        backbone_path=bb_path,
        head_path=head_path,
        weight_offset=head_info["TFLITE_WEIGHT_OFFSET"],
        train_x_i8=tr_x,
        train_y=tr_y,
        eval_x_i8=ev_x,
        eval_y=ev_y,
        input_bytes=3072,
        feature_bytes=64,
        class_count=5,
        steps=60,
        batch_size=10,
        neg_lr_q8=-1536,
        seed_base=0xA5A54001,
        extra_meta=baselines,
    )


def build_resnet8_svhn(
    svhn_x: np.ndarray, svhn_y: np.ndarray,
    out: Path, builder: Path,
) -> dict:
    case_dir = out / "resnet8_svhn"
    case_dir.mkdir(parents=True, exist_ok=True)
    bm = svhn_y < 5
    b_tr_x, b_tr_y, b_te_x, b_te_y = split_balanced(
        svhn_x[bm], svhn_y[bm], 5, train_per_class=1400, eval_per_class=300, seed=20261210
    )
    model = train_resnet8(b_tr_x, b_tr_y, num_classes=5, epochs=10, seed=20261210, random_hflip=False)
    with torch.no_grad():
        correct = 0
        for i in range(0, len(b_te_x), 256):
            xb = torch.from_numpy(b_te_x[i:i+256].astype(np.float32) / 127.5 - 1.0).permute(0, 3, 1, 2)
            correct += int((model(xb).argmax(1).numpy() == b_te_y[i:i+256]).sum())
        base_acc = correct * 100.0 / len(b_te_x)

    bb_path, feat_scale, feat_zp = export_resnet8_backbone(model, b_tr_x[:1024], case_dir, builder)

    head_w_scale = 1.0 / 64.0
    fc_w_p, fc_b_p = case_dir / "head_w.i8", case_dir / "head_b.i32"
    fc_w_p.write_bytes(np.zeros((5, 64), dtype=np.int8).tobytes())
    fc_b_p.write_bytes(np.zeros((5,), dtype="<i4").tobytes())
    head_path = case_dir / "resnet8_svhn_head.tflite"
    head_info = run_builder(builder, [
        "head", str(head_path), str(fc_w_p), str(fc_b_p),
        f"{head_w_scale:.10g}", "64", "5", f"{feat_scale:.10g}", str(feat_zp), f"{1.0/16.0:.10g}",
    ])

    nm = svhn_y >= 5
    nx_u8 = svhn_x[nm]
    nx_i8 = np.rint(nx_u8.astype(np.float32) * (127.0 / 127.5) - 127.0).clip(-127, 127).astype(np.int8).reshape(-1, 3072)
    ny = (svhn_y[nm] - 5).astype(np.uint8)
    tr_x, tr_y, ev_x, ev_y = split_balanced(nx_i8, ny, 5, train_per_class=12, eval_per_class=16, seed=50201)
    with torch.no_grad():
        f_tr = model.features(torch.from_numpy(tr_x.reshape(-1, 32, 32, 3).astype(np.float32) / 127.0).permute(0, 3, 1, 2)).numpy()
        f_ev = model.features(torch.from_numpy(ev_x.reshape(-1, 32, 32, 3).astype(np.float32) / 127.0).permute(0, 3, 1, 2)).numpy()
    baselines = evaluate_academic_baselines(f_tr, tr_y, f_ev, ev_y, 64, 5, steps=60, batch_size=10)
    baselines["source_base_test_accuracy_percent"] = base_acc

    return write_case_bundle(
        case_dir,
        name="resnet8_svhn",
        case_id=5,
        description="MLPerf Tiny ResNet-8 (32x32x3) SVHN 5-base (0..4) -> 5-novel (5..9) few-shot on-chip transfer",
        architecture="ResNet-8 (Conv3x3->3xResBlock[16,32,64]->AvgPool8x8) + FC(64->5) -> Softmax",
        source_urls={
            "svhn_official": OFFICIAL_REFS["svhn"],
            "svhn_mirror": SOURCES["svhn_test"],
        },
        backbone_path=bb_path,
        head_path=head_path,
        weight_offset=head_info["TFLITE_WEIGHT_OFFSET"],
        train_x_i8=tr_x,
        train_y=tr_y,
        eval_x_i8=ev_x,
        eval_y=ev_y,
        input_bytes=3072,
        feature_bytes=64,
        class_count=5,
        steps=60,
        batch_size=10,
        neg_lr_q8=-2048,
        seed_base=0xA5A55001,
        extra_meta=baselines,
    )


def build_dscnn_kws(raw: Path, out: Path, builder: Path) -> dict:
    case_dir = out / "dscnn_kws"
    case_dir.mkdir(parents=True, exist_ok=True)
    zip_path = download(SOURCES["speech_commands_v2_mini"], raw / "mini_speech_commands.zip")
    base_words = ["down", "go", "left", "no"]
    novel_words = ["right", "stop", "up", "yes"]
    bx_raw, by_raw = load_speech_commands_mfcc(zip_path, base_words, max_per_word=800)
    nx_raw, ny_raw = load_speech_commands_mfcc(zip_path, novel_words, max_per_word=400)

    # Normalize MFCC globally using base-set statistics and symmetric INT8 scale
    mean = float(bx_raw.mean())
    std = max(float(bx_raw.std()), 1e-4)
    scale_div = 4.0 * std
    bx_norm = np.clip((bx_raw - mean) / scale_div, -1.0, 1.0)
    nx_norm = np.clip((nx_raw - mean) / scale_div, -1.0, 1.0)

    rng = np.random.default_rng(20261211)
    perm = rng.permutation(len(bx_norm))
    split = int(0.85 * len(perm))
    tr_idx, te_idx = perm[:split], perm[split:]

    torch.manual_seed(20261211)
    model = MLPerfDSCNN(num_classes=4)
    opt = torch.optim.AdamW(model.parameters(), lr=3e-3, weight_decay=1e-4)
    sched = torch.optim.lr_scheduler.CosineAnnealingLR(opt, T_max=15)
    xt_tr = torch.from_numpy(bx_norm[tr_idx]).unsqueeze(1).contiguous()
    yt_tr = torch.from_numpy(by_raw[tr_idx])
    gen = torch.Generator().manual_seed(20261211)
    model.train()
    for _ in range(15):
        p = torch.randperm(len(xt_tr), generator=gen)
        for i in range(0, len(xt_tr), 128):
            idx = p[i : i + 128]
            opt.zero_grad(set_to_none=True)
            F.cross_entropy(model(xt_tr[idx]), yt_tr[idx]).backward()
            opt.step()
        sched.step()
    model.eval()

    with torch.no_grad():
        xt_te = torch.from_numpy(bx_norm[te_idx]).unsqueeze(1).contiguous()
        base_acc = float((model(xt_te).argmax(1).numpy() == by_raw[te_idx]).mean()) * 100.0
        acts = model.forward_acts(xt_tr[:512])

    pdir = case_dir / "bb_params"
    pdir.mkdir(parents=True, exist_ok=True)
    input_scale = 1.0 / 127.0
    qmap: dict[str, tuple[float, int]] = {"input": (input_scale, 0)}
    for k in ["conv0", "ds1_dw", "ds1_pw", "ds2_dw", "ds2_pw", "ds3_dw", "ds3_pw", "ds4_dw", "ds4_pw"]:
        qmap[k] = calib_act_quant(acts[k], relu=True)
    (pdir / "scales.txt").write_text("\n".join(f"{k} {s:.10g} {z}" for k, (s, z) in qmap.items()) + "\n")
    export_conv_layer(pdir, "conv0", model.conv0, qmap["input"][0])
    prev = "conv0"
    for idx, (dw, pw) in enumerate(
        [(model.ds1_dw, model.ds1_pw), (model.ds2_dw, model.ds2_pw),
         (model.ds3_dw, model.ds3_pw), (model.ds4_dw, model.ds4_pw)],
        start=1,
    ):
        export_conv_layer(pdir, f"ds{idx}_dw", dw, qmap[prev][0], depthwise=True)
        export_conv_layer(pdir, f"ds{idx}_pw", pw, qmap[f"ds{idx}_dw"][0], depthwise=False)
        prev = f"ds{idx}_pw"

    bb_path = case_dir / "dscnn_kws_backbone.tflite"
    run_builder(builder, ["dscnn_kws_backbone", str(bb_path), str(pdir)])
    feat_scale, feat_zp = qmap["ds4_pw"]

    head_w_scale = 1.0 / 24.0
    fc_w_p, fc_b_p = case_dir / "head_w.i8", case_dir / "head_b.i32"
    fc_w_p.write_bytes(np.zeros((4, 64), dtype=np.int8).tobytes())
    fc_b_p.write_bytes(np.zeros((4,), dtype="<i4").tobytes())
    head_path = case_dir / "dscnn_kws_head.tflite"
    head_info = run_builder(builder, [
        "head", str(head_path), str(fc_w_p), str(fc_b_p),
        f"{head_w_scale:.10g}", "64", "4", f"{feat_scale:.10g}", str(feat_zp), f"{1.0/16.0:.10g}",
    ])

    nx_i8 = np.rint(nx_norm * 127.0).clip(-127, 127).astype(np.int8).reshape(-1, 490)
    tr_x, tr_y, ev_x, ev_y = split_balanced(nx_i8, ny_raw.astype(np.uint8), 4, train_per_class=16, eval_per_class=20, seed=60201)
    with torch.no_grad():
        f_tr = model.features(torch.from_numpy(tr_x.reshape(-1, 1, 49, 10).astype(np.float32) / 127.0)).numpy()
        f_ev = model.features(torch.from_numpy(ev_x.reshape(-1, 1, 49, 10).astype(np.float32) / 127.0)).numpy()
    baselines = evaluate_academic_baselines(f_tr, tr_y, f_ev, ev_y, 64, 4, steps=60, batch_size=8)
    baselines["source_base_test_accuracy_percent"] = base_acc

    return write_case_bundle(
        case_dir,
        name="dscnn_kws",
        case_id=6,
        description="MLPerf Tiny DS-CNN (49x10x1 MFCC) Google Speech Commands v2 4-base -> 4-novel keyword personalization",
        architecture="DS-CNN (Conv10x4_s2->4x[DW3x3+PW1x1,64ch]->AvgPool25x5) + FC(64->4) -> Softmax",
        source_urls={
            "speech_commands_v2_official": OFFICIAL_REFS["speech_commands_v2"],
            "speech_commands_v2_mini": SOURCES["speech_commands_v2_mini"],
        },
        backbone_path=bb_path,
        head_path=head_path,
        weight_offset=head_info["TFLITE_WEIGHT_OFFSET"],
        train_x_i8=tr_x,
        train_y=tr_y,
        eval_x_i8=ev_x,
        eval_y=ev_y,
        input_bytes=490,
        feature_bytes=64,
        class_count=4,
        steps=60,
        batch_size=8,
        neg_lr_q8=-4096,
        seed_base=0xA5A56001,
        extra_meta=baselines,
    )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--raw", type=Path, required=True)
    parser.add_argument("--only", nargs="+", default=None,
                        choices=("resnet8_cifar10", "resnet8_svhn", "dscnn_kws"))
    parser.add_argument("--force", action="store_true")
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    args.raw.mkdir(parents=True, exist_ok=True)
    builder = compile_builder(args.out)
    targets = set(args.only) if args.only else {"resnet8_cifar10", "resnet8_svhn", "dscnn_kws"}

    c10_loaded = None
    svhn_loaded = None
    def ensure_c10():
        nonlocal c10_loaded
        if c10_loaded is None:
            c10_tr_p = download(SOURCES["cifar10_train"], args.raw / "cifar10_train.parquet")
            c10_te_p = download(SOURCES["cifar10_test"], args.raw / "cifar10_test.parquet")
            c10_loaded = (*load_parquet_images(c10_tr_p, "img"), *load_parquet_images(c10_te_p, "img"))
        return c10_loaded

    def ensure_svhn():
        nonlocal svhn_loaded
        if svhn_loaded is None:
            svhn_te_p = download(SOURCES["svhn_test"], args.raw / "svhn_test.parquet")
            svhn_loaded = load_parquet_images(svhn_te_p, "image")
        return svhn_loaded

    all_names = ("resnet8_cifar10", "resnet8_svhn", "dscnn_kws")
    datasets = []
    for name in all_names:
        meta_path = args.out / name / "meta.json"
        if name in targets and (args.force or not meta_path.is_file()):
            if name == "resnet8_cifar10":
                c10_tr_x, c10_tr_y, c10_te_x, c10_te_y = ensure_c10()
                meta = build_resnet8_cifar10(c10_tr_x, c10_tr_y, c10_te_x, c10_te_y, args.out, builder)
            elif name == "resnet8_svhn":
                svhn_te_x, svhn_te_y = ensure_svhn()
                meta = build_resnet8_svhn(svhn_te_x, svhn_te_y, args.out, builder)
            else:
                meta = build_dscnn_kws(args.raw, args.out, builder)
            datasets.append(meta)
        elif meta_path.is_file():
            datasets.append(json.loads(meta_path.read_text()))

    manifest = {"datasets": datasets}
    (args.out / "real_nn_datasets.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(json.dumps(manifest, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
