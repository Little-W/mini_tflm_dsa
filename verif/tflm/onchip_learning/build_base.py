#!/usr/bin/env python3
"""Train an MNIST source classifier and export its INT8 TFLite model."""
from __future__ import annotations

import argparse
import http.client
import gzip
import hashlib
import json
import re
import struct
import subprocess
import time
import urllib.request
from pathlib import Path

import numpy as np
import torch
from torch import nn
from torch.nn import functional as F

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCES = {
    "train_images": "https://storage.googleapis.com/cvdf-datasets/mnist/train-images-idx3-ubyte.gz",
    "train_labels": "https://storage.googleapis.com/cvdf-datasets/mnist/train-labels-idx1-ubyte.gz",
    "test_images": "https://storage.googleapis.com/cvdf-datasets/mnist/t10k-images-idx3-ubyte.gz",
    "test_labels": "https://storage.googleapis.com/cvdf-datasets/mnist/t10k-labels-idx1-ubyte.gz",
}


def download(url: str, path: Path) -> None:
    if path.is_file() and path.stat().st_size:
        try:
            with gzip.open(path, "rb") as stream:
                while stream.read(1024 * 1024):
                    pass
            return
        except (EOFError, OSError):
            path.unlink()
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_suffix(path.suffix + ".partial")
    for attempt in range(10):
        offset = temporary.stat().st_size if temporary.exists() else 0
        headers = {"User-Agent": "tflm-onchip-learning/1.0"}
        if offset:
            headers["Range"] = f"bytes={offset}-"
        request = urllib.request.Request(url, headers=headers)
        try:
            with urllib.request.urlopen(request, timeout=120) as response:
                status = getattr(response, "status", response.getcode())
                content_range = response.headers.get("Content-Range", "")
                if offset and status == 206:
                    match = re.fullmatch(r"bytes (\d+)-(\d+)/(\d+|\*)", content_range)
                    if not match or int(match.group(1)) != offset:
                        raise IOError(f"invalid range response: {content_range!r}")
                    expected = int(match.group(3)) if match.group(3) != "*" else 0
                    mode = "ab"
                else:
                    offset = 0
                    expected = int(response.headers.get("Content-Length", "0"))
                    mode = "wb"
                with temporary.open(mode) as output:
                    while chunk := response.read(1024 * 1024):
                        output.write(chunk)
                received = temporary.stat().st_size
                if expected and received != expected:
                    raise IOError(f"download size {received} differs from expected size {expected}")
            with gzip.open(temporary, "rb") as stream:
                while stream.read(1024 * 1024):
                    pass
            temporary.replace(path)
            return
        except (OSError, EOFError, http.client.HTTPException, urllib.error.URLError):
            if attempt == 9:
                raise
            time.sleep(min(2 ** attempt, 30))


def read_idx(path: Path, image: bool) -> np.ndarray:
    with gzip.open(path, "rb") as stream:
        payload = stream.read()
    if image:
        magic, count, rows, cols = struct.unpack_from(">IIII", payload)
        if magic != 2051 or rows != 28 or cols != 28:
            raise ValueError(f"invalid MNIST image file: {path}")
        return np.frombuffer(payload, dtype=np.uint8, offset=16).reshape(count, rows, cols).copy()
    magic, count = struct.unpack_from(">II", payload)
    if magic != 2049:
        raise ValueError(f"invalid MNIST label file: {path}")
    return np.frombuffer(payload, dtype=np.uint8, offset=8, count=count).copy()


def sha256(path: Path) -> str:
    value = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            value.update(chunk)
    return value.hexdigest()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--raw", type=Path, required=True)
    parser.add_argument("--gxx", default="g++")
    args = parser.parse_args()
    out = args.out.resolve()
    raw = args.raw.resolve()
    raw.mkdir(parents=True, exist_ok=True)
    out.mkdir(parents=True, exist_ok=True)
    files = {name: raw / f"mnist-{name}.gz" for name in SOURCES}
    for name, url in SOURCES.items():
        download(url, files[name])

    train_images = read_idx(files["train_images"], True)
    train_labels = read_idx(files["train_labels"], False)
    test_images = read_idx(files["test_images"], True)
    test_labels = read_idx(files["test_labels"], False)
    torch.set_num_threads(2)
    torch.manual_seed(20261209)
    train_x = torch.from_numpy(train_images).unsqueeze(1).float().div_(255.0)
    test_x = torch.from_numpy(test_images).unsqueeze(1).float().div_(255.0)
    train_x = F.interpolate(train_x, size=(8, 8), mode="bilinear", align_corners=False)
    test_x = F.interpolate(test_x, size=(8, 8), mode="bilinear", align_corners=False)
    train_x = train_x.flatten(1).mul_(2.0).sub_(1.0)
    test_x = test_x.flatten(1).mul_(2.0).sub_(1.0)
    train_x = torch.round(train_x * 127.0).clamp(-127, 127).div_(127.0)
    test_x = torch.round(test_x * 127.0).clamp(-127, 127).div_(127.0)
    train_y = torch.from_numpy(train_labels.astype(np.int64))
    test_y = torch.from_numpy(test_labels.astype(np.int64))

    model = nn.Linear(64, 10)
    optimizer = torch.optim.Adam(model.parameters(), lr=0.02)
    order_generator = torch.Generator().manual_seed(20261209)
    for epoch in range(15):
        order = torch.randperm(train_x.shape[0], generator=order_generator)
        for start in range(0, train_x.shape[0], 512):
            indices = order[start : start + 512]
            optimizer.zero_grad(set_to_none=True)
            loss = F.cross_entropy(model(train_x[indices]), train_y[indices])
            loss.backward()
            optimizer.step()
    with torch.no_grad():
        source_accuracy = (model(test_x).argmax(1) == test_y).float().mean().item()

    parameters = model.weight.detach().cpu().numpy().astype(np.float64)
    bias = model.bias.detach().cpu().numpy().astype(np.float64)
    weight_scale = float(np.max(np.abs(parameters)) / 127.0)
    weights_i8 = np.rint(parameters / weight_scale).clip(-127, 127).astype(np.int8)
    bias_scale = (1.0 / 127.0) * weight_scale
    bias_i32 = np.rint(bias / bias_scale).clip(-(2**31), 2**31 - 1).astype("<i4")
    weight_path = out / "weights.i8"
    bias_path = out / "bias.i32"
    weight_path.write_bytes(weights_i8.tobytes(order="C"))
    bias_path.write_bytes(bias_i32.tobytes(order="C"))

    tflm_root = ROOT / "drivers/tflm/tflm/tflite-micro"
    flatbuffers_include = (
        tflm_root / "tensorflow/lite/micro/tools/make/downloads/flatbuffers/include"
    )
    if not flatbuffers_include.is_dir():
        raise FileNotFoundError("TFLite Micro FlatBuffers headers were not found")
    builder = out / "model_builder"
    subprocess.run(
        [args.gxx, "-std=c++17", "-O2", f"-I{tflm_root}",
         f"-I{flatbuffers_include}", str(HERE / "model_builder.cc"), "-o", str(builder)],
        check=True,
    )
    model_path = out / "mnist_8x8_fc_int8.tflite"
    generated = subprocess.run(
        [str(builder), str(model_path), str(weight_path), str(bias_path),
         f"{weight_scale:.10g}"], check=True, text=True, capture_output=True,
    )
    print(generated.stdout, end="")
    weight_offset = int(
        next(line.split("=", 1)[1] for line in generated.stdout.splitlines()
             if line.startswith("TFLITE_WEIGHT_OFFSET="))
    )
    metadata = {
        "name": "mnist_8x8_fc_int8",
        "source": "MNIST 60,000-image training split, CVDF mirror of the original database",
        "source_urls": SOURCES,
        "source_train_images": int(train_images.shape[0]),
        "source_test_images": int(test_images.shape[0]),
        "source_test_accuracy_float": source_accuracy,
        "architecture": {"input": [1, 64], "fully_connected": [10, 64], "softmax": 10},
        "quantization": {
            "input_scale": 1.0 / 127.0,
            "input_zero_point": 0,
            "weight_scale": weight_scale,
            "weight_zero_point": 0,
            "bias_scale": bias_scale,
            "output_logit_scale": 1.0 / 16.0,
            "softmax_scale": 1.0 / 256.0,
            "softmax_zero_point": -128,
        },
        "weight_bytes": int(weights_i8.size),
        "weight_data_offset": weight_offset,
        "model_bytes": model_path.stat().st_size,
        "sha256": {
            "model": sha256(model_path),
            "weights": sha256(weight_path),
            "bias": sha256(bias_path),
        },
    }
    (out / "metadata.json").write_text(json.dumps(metadata, indent=2) + "\n")
    print(json.dumps(metadata, indent=2))


if __name__ == "__main__":
    main()
