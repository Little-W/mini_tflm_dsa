#!/usr/bin/env python3
"""Download and convert three public handwritten/scene-digit domains."""
from __future__ import annotations

import argparse
import csv
import gzip
import hashlib
import http.client
import io
import json
import pickle
import re
import struct
import time
import urllib.request
from pathlib import Path

import numpy as np
from PIL import Image
from scipy.io import loadmat

HERE = Path(__file__).resolve().parent
SOURCES = {
    "usps": "https://openml.org/data/v1/download/19329737/USPS.arff",
    "mnist_m": "https://github.com/zumpchke/keras_mnistm/releases/download/1.0/keras_mnistm.pkl.gz",
    "svhn_train": "https://ufldl.stanford.edu/housenumbers/train_32x32.mat",
    "svhn_test": "https://ufldl.stanford.edu/housenumbers/test_32x32.mat",
}
TRAIN_PER_CLASS = 10
EVAL_PER_CLASS = 24
CLASS_COUNT = 10
INPUT_SIDE = 8
INPUT_BYTES = INPUT_SIDE * INPUT_SIDE
USPS_MD5 = "fdd9239e4d7bc2c12ef6e3ac4d6b3e6b"


def download(url: str, path: Path) -> None:
    sidecar = path.with_suffix(path.suffix + ".download.json")
    if path.is_file() and path.stat().st_size:
        try:
            if path.suffix == ".gz":
                with gzip.open(path, "rb") as stream:
                    while stream.read(1024 * 1024):
                        pass
                return
            if sidecar.is_file():
                record = json.loads(sidecar.read_text())
                if record.get("url") == url and record.get("bytes") == path.stat().st_size:
                    return
        except (EOFError, OSError, ValueError, json.JSONDecodeError):
            pass
        path.unlink(missing_ok=True)
        sidecar.unlink(missing_ok=True)
    path.parent.mkdir(parents=True, exist_ok=True)
    partial = path.with_suffix(path.suffix + ".partial")
    for attempt in range(10):
        offset = partial.stat().st_size if partial.exists() else 0
        headers = {"User-Agent": "tflm-onchip-learning/1.0"}
        if offset:
            headers["Range"] = f"bytes={offset}-"
        request = urllib.request.Request(url, headers=headers)
        try:
            with urllib.request.urlopen(request, timeout=180) as response:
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
                with partial.open(mode) as output:
                    while chunk := response.read(1024 * 1024):
                        output.write(chunk)
                received = partial.stat().st_size
                if expected and received != expected:
                    raise IOError(f"download size {received} differs from expected size {expected}")
            if path.suffix == ".gz":
                with gzip.open(partial, "rb") as stream:
                    while stream.read(1024 * 1024):
                        pass
            partial.replace(path)
            sidecar.write_text(json.dumps({
                "url": url,
                "bytes": path.stat().st_size,
                "sha256": digest(path),
            }, indent=2) + "\n")
            return
        except (OSError, EOFError, http.client.HTTPException, urllib.error.URLError):
            if attempt == 9:
                raise
            time.sleep(min(2 ** attempt, 30))


def digest(path: Path, algorithm: str = "sha256") -> str:
    value = hashlib.new(algorithm)
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            value.update(chunk)
    return value.hexdigest()


def parse_usps(path: Path) -> tuple[np.ndarray, np.ndarray]:
    attributes: list[str] = []
    rows: list[list[float]] = []
    with path.open("r", encoding="utf-8", errors="replace") as stream:
        for raw in stream:
            line = raw.strip()
            if not line or line.startswith("%"):
                continue
            if line.lower().startswith("@attribute"):
                fields = line.split()
                attributes.append(fields[1].strip("'\""))
            elif line.lower() == "@data":
                continue
            elif not line.startswith("@"):
                if line.startswith("{"):
                    raise ValueError("sparse USPS ARFF records are not supported")
                rows.append([float(item) for item in next(csv.reader([line]))])
    if not rows or len(attributes) != len(rows[0]):
        raise ValueError("USPS ARFF columns are missing or inconsistent")
    target_index = attributes.index("int0") if "int0" in attributes else len(attributes) - 1
    matrix = np.asarray(rows, dtype=np.float32)
    labels = np.rint(matrix[:, target_index]).astype(np.int32)
    pixels = np.delete(matrix, target_index, axis=1)
    if pixels.shape[1] != 256:
        raise ValueError(f"USPS image width must be 256, got {pixels.shape[1]}")
    if labels.min() == 1 and labels.max() == 10:
        labels = labels % 10
    if labels.min() < 0 or labels.max() > 9:
        raise ValueError("USPS labels must encode the digits 0 through 9")
    if float(pixels.min()) < 0:
        pixels = np.rint((1.0 - pixels) * 127.5)
    elif float(pixels.max()) <= 1.0:
        pixels = np.rint(pixels * 255.0)
    pixels = np.clip(pixels, 0, 255).astype(np.uint8).reshape(-1, 16, 16)
    return pixels, labels.astype(np.uint8)


class RestrictedUnpickler(pickle.Unpickler):
    """Allow only NumPy array reconstruction used by the public data archive."""

    _allowed = {
        ("numpy", "ndarray"),
        ("numpy", "dtype"),
        ("numpy.core.multiarray", "_reconstruct"),
        ("numpy.core.multiarray", "scalar"),
        ("numpy.core.numeric", "_frombuffer"),
        ("numpy._core.multiarray", "_reconstruct"),
        ("numpy._core.multiarray", "scalar"),
        ("numpy._core.numeric", "_frombuffer"),
    }

    def find_class(self, module: str, name: str):
        if (module, name) not in self._allowed:
            raise pickle.UnpicklingError(f"unsupported pickle global {module}.{name}")
        value = __import__(module, fromlist=[name])
        return getattr(value, name)


def load_mnist_m(path: Path):
    with gzip.open(path, "rb") as stream:
        value = RestrictedUnpickler(stream, encoding="latin1").load()
    if isinstance(value, dict):
        normalized = {
            (key.decode("latin1") if isinstance(key, bytes) else str(key)).lower(): item
            for key, item in value.items()
        }
        def find(*names):
            for name in names:
                if name in normalized:
                    return normalized[name]
            return None
        train_images = find("x_train", "train_images", "train")
        train_labels = find("y_train", "train_labels", "train_label")
        test_images = find("x_test", "test_images", "test")
        test_labels = find("y_test", "test_labels", "test_label")
        if train_images is None or train_labels is None or test_images is None or test_labels is None:
            raise ValueError(f"unrecognized MNIST-M archive fields: {sorted(normalized)}")
    elif isinstance(value, (tuple, list)) and len(value) == 4:
        arrays = [np.asarray(item) for item in value]
        image_arrays = [item for item in arrays if item.ndim >= 3]
        label_arrays = [item for item in arrays if item.ndim == 1]
        if len(image_arrays) != 2 or len(label_arrays) != 2:
            raise ValueError("unrecognized four-array MNIST-M archive")
        train_images, test_images = image_arrays
        train_labels, test_labels = label_arrays
    else:
        raise ValueError(f"unrecognized MNIST-M archive type: {type(value).__name__}")
    return normalize_images(train_images), np.asarray(train_labels, dtype=np.uint8), \
        normalize_images(test_images), np.asarray(test_labels, dtype=np.uint8)


def normalize_images(images) -> np.ndarray:
    result = np.asarray(images)
    if result.ndim == 4 and result.shape[1] in (1, 3, 4) and result.shape[-1] not in (1, 3, 4):
        result = np.moveaxis(result, 1, -1)
    if result.ndim == 4 and result.shape[-1] == 1:
        result = result[..., 0]
    if result.ndim not in (3, 4):
        raise ValueError(f"image array must be NHW or NHWC, got {result.shape}")
    return result.astype(np.uint8, copy=False)


def load_svhn(path: Path) -> tuple[np.ndarray, np.ndarray]:
    value = loadmat(path)
    images = np.moveaxis(value["X"], -1, 0)
    labels = np.asarray(value["y"], dtype=np.int32).reshape(-1)
    labels[labels == 10] = 0
    if images.shape[0] != labels.shape[0]:
        raise ValueError("SVHN image and label counts differ")
    return normalize_images(images), labels.astype(np.uint8)


def to_gray8(image: np.ndarray, *, usps: bool = False) -> np.ndarray:
    if usps:
        gray = Image.fromarray(image.reshape(16, 16), mode="L")
    elif image.ndim == 3 and image.shape[-1] >= 3:
        gray = Image.fromarray(image[..., :3], mode="RGB").convert("L")
    elif image.ndim == 2:
        gray = Image.fromarray(image, mode="L")
    else:
        raise ValueError(f"unsupported image shape: {image.shape}")
    resized = gray.resize((INPUT_SIDE, INPUT_SIDE), Image.Resampling.BILINEAR)
    pixels = np.asarray(resized, dtype=np.float32)
    return np.rint((pixels / 255.0 * 2.0 - 1.0) * 127.0).clip(-127, 127).astype(np.int8)


def choose(records, labels, *, train_limit: int, eval_limit: int, seed: int):
    rng = np.random.default_rng(seed)
    train_indices: list[int] = []
    eval_indices: list[int] = []
    for label in range(CLASS_COUNT):
        indices = np.flatnonzero(labels == label)
        rng.shuffle(indices)
        if len(indices) < train_limit + eval_limit:
            raise ValueError(
                f"digit {label} has {len(indices)} examples, needs {train_limit + eval_limit}"
            )
        train_indices.extend(int(i) for i in indices[:train_limit])
        eval_indices.extend(int(i) for i in indices[-eval_limit:])

    def encode(indices):
        output = bytearray()
        for index in indices:
            gray = to_gray8(records[index], usps=(records.ndim == 3 and records.shape[-2:] == (16, 16)))
            output.extend(gray.tobytes())
            output.append(int(labels[index]))
        return bytes(output)

    return encode(train_indices), encode(eval_indices)


def emit_segment(stream, address: int, data: bytes) -> None:
    if address % 4:
        raise ValueError("memory segment address must be word aligned")
    padded = data + bytes((-len(data)) % 4)
    stream.write(f"@{address // 4:08x}\n")
    for offset in range(0, len(padded), 4):
        word = int.from_bytes(padded[offset : offset + 4], "little")
        stream.write(f"{word:08x}\n")


def process(name: str, source_files: dict[str, Path], out: Path) -> dict:
    if name == "usps":
        images, labels = parse_usps(source_files["usps"])
        train, evaluation = choose(
            images, labels,
            train_limit=TRAIN_PER_CLASS, eval_limit=EVAL_PER_CLASS, seed=41082,
        )
        source_description = "USPS 16x16 grayscale digits, deterministic class-balanced split"
    elif name == "mnist_m":
        train_images, train_labels, test_images, test_labels = load_mnist_m(source_files["mnist_m"])
        if train_labels.min() == 1 and train_labels.max() == 10:
            train_labels = train_labels % 10
        if test_labels.min() == 1 and test_labels.max() == 10:
            test_labels = test_labels % 10
        train, _ = choose(
            train_images, train_labels, train_limit=TRAIN_PER_CLASS,
            eval_limit=1, seed=51000,
        )
        _, evaluation = choose(
            test_images, test_labels, train_limit=1,
            eval_limit=EVAL_PER_CLASS, seed=51001,
        )
        source_description = "MNIST-M RGB digits over natural-image backgrounds"
    else:
        train_images, train_labels = load_svhn(source_files["svhn_train"])
        test_images, test_labels = load_svhn(source_files["svhn_test"])
        train, _ = choose(
            train_images, train_labels, train_limit=TRAIN_PER_CLASS,
            eval_limit=1, seed=73257,
        )
        _, evaluation = choose(
            test_images, test_labels, train_limit=1,
            eval_limit=EVAL_PER_CLASS, seed=26032,
        )
        source_description = "SVHN 32x32 RGB street-view digit crops"

    case_dir = out / name
    case_dir.mkdir(parents=True, exist_ok=True)
    train_path = case_dir / "train.bin"
    eval_path = case_dir / "eval.bin"
    train_path.write_bytes(train)
    eval_path.write_bytes(evaluation)
    metadata = {
        "name": name,
        "description": source_description,
        "source_urls": {key: SOURCES[key] for key in source_files},
        "source_sha256": {key: digest(path) for key, path in source_files.items()},
        "train_per_class": TRAIN_PER_CLASS,
        "evaluation_per_class": EVAL_PER_CLASS,
        "class_count": CLASS_COUNT,
        "input_shape": [INPUT_SIDE, INPUT_SIDE],
        "input_dtype": "int8",
        "input_scale": 1.0 / 127.0,
        "input_zero_point": 0,
        "record_bytes": INPUT_BYTES + 1,
        "train_samples": len(train) // (INPUT_BYTES + 1),
        "evaluation_samples": len(evaluation) // (INPUT_BYTES + 1),
        "train_sha256": digest(train_path),
        "evaluation_sha256": digest(eval_path),
        "preprocessing": "RGB-to-grayscale where needed, bilinear resize to 8x8, map [0,255] to signed INT8 [-127,127]",
    }
    (case_dir / "metadata.json").write_text(json.dumps(metadata, indent=2) + "\n")
    return metadata


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--raw", type=Path, required=True)
    parser.add_argument("--model", type=Path, required=True)
    args = parser.parse_args()
    out, raw = args.out.resolve(), args.raw.resolve()
    out.mkdir(parents=True, exist_ok=True)
    raw.mkdir(parents=True, exist_ok=True)
    source_files = {
        "usps": raw / "USPS.arff",
        "mnist_m": raw / "keras_mnistm.pkl.gz",
        "svhn_train": raw / "train_32x32.mat",
        "svhn_test": raw / "test_32x32.mat",
    }
    for name, path in source_files.items():
        download(SOURCES[name], path)
    actual_usps_md5 = digest(source_files["usps"], "md5")
    if actual_usps_md5 != USPS_MD5:
        raise ValueError(f"OpenML USPS checksum differs: {actual_usps_md5}")

    case_sources = {
        "usps": {"usps": source_files["usps"]},
        "mnist_m": {"mnist_m": source_files["mnist_m"]},
        "svhn": {"svhn_train": source_files["svhn_train"],
                 "svhn_test": source_files["svhn_test"]},
    }
    model = args.model.resolve().read_bytes()
    result = []
    config_address = 0x001E0000
    input_address = 0x00180000
    metadata_path = args.model.resolve().parent / "metadata.json"
    weight_offset = int(json.loads(metadata_path.read_text())["weight_data_offset"])
    model_address = ((0x00100000 + weight_offset + 63) // 64) * 64 - weight_offset
    record_bytes = INPUT_BYTES + 1
    for case_id, name in enumerate(("usps", "mnist_m", "svhn"), start=1):
        metadata = process(name, case_sources[name], out)
        train = (out / name / "train.bin").read_bytes()
        evaluation = (out / name / "eval.bin").read_bytes()
        train_count = metadata["train_samples"]
        eval_count = metadata["evaluation_samples"]
        config_words = [
            0x314C434F, 1, case_id, train_count, eval_count, 10, 10, 640,
            (-1024) & 0xFFFFFFFF, 0xA5A51001, model_address, 0, 0, 0, 0, 0,
        ]
        config = struct.pack("<16I", *config_words)
        memory = out / name / "data.mem"
        with memory.open("w", encoding="ascii") as stream:
            emit_segment(stream, model_address, model)
            emit_segment(stream, input_address, train + evaluation)
            emit_segment(stream, config_address, config)
        metadata.update({
            "case_id": case_id,
            "model_bytes": len(model),
            "memory_image": str(memory),
            "memory_image_sha256": digest(memory),
            "config_address": config_address,
            "model_address": model_address,
            "input_address": input_address,
            "train_bytes": train_count * record_bytes,
            "evaluation_bytes": eval_count * record_bytes,
            "fine_tuning_steps": 10,
            "batch_size": 10,
            "learning_rate_q8": -1024,
        })
        (out / name / "metadata.json").write_text(json.dumps(metadata, indent=2) + "\n")
        result.append(metadata)
    summary = {"datasets": result}
    (out / "datasets.json").write_text(json.dumps(summary, indent=2) + "\n")
    print(json.dumps(summary, indent=2))


if __name__ == "__main__":
    main()
