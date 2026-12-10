#!/usr/bin/env python3
"""Build and simulate TFLM/NPU on-chip fine-tuning cases (digits + MLPerf Tiny real_nn)."""
from __future__ import annotations

import argparse
from datetime import datetime
import hashlib
import json
import os
from pathlib import Path
import struct
import subprocess
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SUPPORT = ROOT / "verif/tflm/model_benchmark/support"
sys.path.insert(0, str(SUPPORT))
sys.path.insert(0, str(ROOT / "veri/sim"))
import build_firmware
import build_sim

RESULT_WORDS = 16
RESULT_MAGIC = 0x314C434F
DIGIT_DATASETS = ("usps", "mnist_m", "svhn")
REAL_NN_DATASETS = ("resnet8_cifar10", "resnet8_svhn", "dscnn_kws")
ALL_DATASETS = DIGIT_DATASETS + REAL_NN_DATASETS
DEFAULT_GCC = Path(
    "/home/yusen/opt/Xilinx/Vivado/2024.2/gnu/riscv/lin/"
    "riscv64-unknown-elf/bin/riscv64-unknown-elf-gcc"
)
BASELINE_KEYS = (
    "source_base_test_accuracy_percent",
    "mezo_rge_fp32_accuracy_percent",
    "spsa_fp32_accuracy_percent",
    "fo_sgd_same_steps_accuracy_percent",
    "linear_probe_oracle_accuracy_percent",
)


def execute(command: list[str]) -> None:
    subprocess.run(command, cwd=ROOT, check=True)


def decode_result(path: Path, expected_updates: int = 50) -> dict:
    raw = path.read_bytes()
    if len(raw) != RESULT_WORDS * 4:
        raise ValueError(f"training result must contain {RESULT_WORDS} words")
    values = struct.unpack("<16I", raw)
    keys = (
        "magic", "version", "complete", "error", "case_id", "train_count",
        "eval_count", "steps", "weight_bytes", "before_loss_q8",
        "after_loss_q8", "before_accuracy_q8", "after_accuracy_q8", "cycles",
        "changed_weight_count", "update_commands",
    )
    result = dict(zip(keys, values))
    if result["magic"] != RESULT_MAGIC or result["version"] != 1 or not result["complete"]:
        raise ValueError(f"invalid or incomplete training result: {result}")
    if result["error"]:
        raise ValueError(f"firmware reported error {result['error']}")
    if result["changed_weight_count"] == 0 or result["update_commands"] < expected_updates:
        raise ValueError(f"NPU did not complete the expected weight updates: {result}")
    result["before_loss"] = result["before_loss_q8"] / 255.0
    result["after_loss"] = result["after_loss_q8"] / 255.0
    result["before_accuracy_percent"] = result["before_accuracy_q8"] * 100.0 / 256.0
    result["after_accuracy_percent"] = result["after_accuracy_q8"] * 100.0 / 256.0
    result["loss_change_percent"] = (
        (result["before_loss_q8"] - result["after_loss_q8"]) * 100.0 /
        max(1, result["before_loss_q8"])
    )
    return result


def network_counters(report: dict) -> dict:
    matches = [item for item in report.get("counters", []) if item.get("scope") == "network"]
    return matches[-1] if matches else {}


def resolve_selected_cases(suite: str, cases: list[str] | None) -> tuple[str, ...]:
    if cases:
        unknown = [c for c in cases if c not in ALL_DATASETS]
        if unknown:
            raise ValueError(f"unknown cases: {unknown}; valid: {ALL_DATASETS}")
        return tuple(dict.fromkeys(cases))
    if suite == "digits":
        return DIGIT_DATASETS
    if suite == "real_nn":
        return REAL_NN_DATASETS
    return ALL_DATASETS


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--cache", type=Path, default=Path("build/zo_onchip_learning/cache"))
    parser.add_argument("--real-nn-dir", type=Path, default=None,
                        help="Optional prepared real_nn dataset directory.")
    parser.add_argument("--raw-dir", type=Path, default=None,
                        help="Optional raw dataset cache directory for prepare_real_nn_cases.py.")
    parser.add_argument("--sim-dir", type=Path, default=None,
                        help="Optional prebuilt simulator directory under build/ to validate and reuse.")
    parser.add_argument("--suite", choices=("all", "digits", "real_nn"), default="all")
    parser.add_argument("--cases", nargs="+", default=None,
                        help=f"Explicit subset of cases from {ALL_DATASETS}.")
    parser.add_argument("--gcc", type=Path, default=Path(os.environ.get("RISCV_GCC", DEFAULT_GCC)))
    parser.add_argument("--jobs", type=int, default=min(8, os.cpu_count() or 1))
    args = parser.parse_args()

    selected = resolve_selected_cases(args.suite, args.cases)
    out = args.out or Path("build/zo_onchip_learning") / datetime.now().strftime("run_%Y%m%d_%H%M%S")
    out = (ROOT / out).resolve() if not out.is_absolute() else out.resolve()
    cache = (ROOT / args.cache).resolve() if not args.cache.is_absolute() else args.cache.resolve()
    if not out.is_relative_to(ROOT / "build") or not cache.is_relative_to(ROOT / "build"):
        raise ValueError("run and cache directories must remain under build/")
    out.mkdir(parents=True, exist_ok=False)
    cache.mkdir(parents=True, exist_ok=True)
    if not args.gcc.is_file():
        raise FileNotFoundError(f"RISC-V GCC executable was not found: {args.gcc}")

    by_name: dict[str, dict] = {}
    need_digits = any(name in DIGIT_DATASETS for name in selected)
    need_real_nn = any(name in REAL_NN_DATASETS for name in selected)

    model_path = cache / "base_model/mnist_8x8_fc_int8.tflite"
    model_metadata = cache / "base_model/metadata.json"
    if need_digits:
        model_dir = cache / "base_model"
        raw_mnist = cache / "raw/mnist"
        if not model_path.is_file() or not model_metadata.is_file():
            execute([sys.executable, str(HERE / "build_base.py"), "--out", str(model_dir),
                     "--raw", str(raw_mnist)])
        data_dir = cache / "datasets"
        datasets_manifest = data_dir / "datasets.json"
        if not datasets_manifest.is_file():
            execute([sys.executable, str(HERE / "prepare_data.py"), "--out", str(data_dir),
                     "--raw", str(cache / "raw/domains"), "--model", str(model_path)])
        for item in json.loads(datasets_manifest.read_text())["datasets"]:
            by_name[item["name"]] = item

    if need_real_nn:
        real_nn_dir = (
            (ROOT / args.real_nn_dir).resolve()
            if args.real_nn_dir is not None and not args.real_nn_dir.is_absolute()
            else (args.real_nn_dir.resolve() if args.real_nn_dir is not None else cache / "real_nn_academic")
        )
        raw_dir = args.raw_dir.resolve() if args.raw_dir is not None else (cache / "raw/real_nn_academic")
        real_nn_manifest = real_nn_dir / "real_nn_datasets.json"
        if not real_nn_manifest.is_file():
            execute([sys.executable, str(HERE / "prepare_real_nn_cases.py"),
                     "--out", str(real_nn_dir), "--raw", str(raw_dir)])
        for item in json.loads(real_nn_manifest.read_text())["datasets"]:
            by_name[item["name"]] = item

    missing = [name for name in selected if name not in by_name]
    if missing:
        raise ValueError(f"prepared dataset manifests are missing cases: {missing}")

    storage = build_sim.shared_configuration()
    firmware_dir = out / "firmware"
    firmware_manifest = build_firmware.build_firmware(
        firmware_dir,
        str(args.gcc.resolve()),
        hardware=True,
        jobs=args.jobs,
        object_cache=cache / "firmware_objects",
        arena_bytes=224 * 1024,
        ps_pool_bytes=storage["ps_pool_bytes"],
        force_raw=storage["hardware_raw"],
        ia_cache_blocks=storage["ia_cache_blocks"],
        ps_frame_count=storage["ps_frame_count"],
        application_source=HERE / "firmware.c",
        extra_sources=(HERE / "tflm_bridge.cc",),
        extra_compile_flags=("-DDSA_NN_PACKED_WEIGHTS=0",),
    )
    if args.sim_dir is not None:
        sim_dir = (ROOT / args.sim_dir).resolve() if not args.sim_dir.is_absolute() else args.sim_dir.resolve()
        sim_binary = build_sim.build_sim(sim_dir, jobs=args.jobs, skip=True)
    else:
        sim_binary = build_sim.build_sim(out / "simulator", jobs=args.jobs)

    result_address = firmware_manifest["symbols"]["ocl_result"]
    default_model_bytes = int(json.loads(model_metadata.read_text())["model_bytes"]) if model_metadata.is_file() else 0
    case_results = []
    for name in selected:
        metadata = by_name[name]
        case_out = out / name
        case_out.mkdir()
        sim_out = case_out / "sim"
        model_address = int(metadata["model_address"])
        model_bytes = int(metadata.get("model_bytes", default_model_bytes))
        expected_updates = int(metadata.get("expected_update_commands",
                                            metadata.get("fine_tuning_steps", 10) * 5))
        report = build_sim.run_sim(
            sim_binary,
            sim_out,
            firmware_dir / "cpu.mem",
            data_mem=Path(metadata["memory_image"]),
            result_addr=result_address,
            result_words=RESULT_WORDS,
            timeout_cycles=4_000_000_000,
            timeout_seconds=14400,
            extra_plusargs=(
                f"+MODEL_ADDR={model_address:08x}",
                f"+MODEL_BYTES={model_bytes}",
                "+MODEL_FILE=final_model.tflite",
            ),
        )
        if not report.get("passed"):
            raise RuntimeError(f"PicoRV32/NPU simulation failed for {name}: {sim_out / 'summary.json'}")
        result = decode_result(sim_out / "result.bin", expected_updates=expected_updates)
        if result["case_id"] != metadata["case_id"] or not (sim_out / "final_model.tflite").is_file():
            raise ValueError(f"simulation output does not match the selected dataset: {name}")
        counters = network_counters(report)
        final_model_sha256 = hashlib.sha256(
            (sim_out / "final_model.tflite").read_bytes()).hexdigest()
        result.update({
            "dataset": name,
            "architecture": metadata.get("architecture", "FC(64->10) -> Softmax"),
            "dataset_source": metadata["source_urls"],
            "train_per_class": metadata["train_per_class"],
            "evaluation_per_class": metadata["evaluation_per_class"],
            "final_model": str(sim_out / "final_model.tflite"),
            "final_model_sha256": final_model_sha256,
            "simulation_cycles": counters.get("cycles", 0),
            "npu_jobs": counters.get("jobs", 0),
            "simulation_summary": str(sim_out / "summary.json"),
        })
        for key in BASELINE_KEYS:
            if key in metadata:
                result[key] = metadata[key]
        (case_out / "result.json").write_text(json.dumps(result, indent=2) + "\n")
        case_results.append(result)
        oracle_note = (
            f", MeZO {result['mezo_rge_fp32_accuracy_percent']:.2f}%, "
            f"SPSA {result['spsa_fp32_accuracy_percent']:.2f}%, "
            f"SGD {result['fo_sgd_same_steps_accuracy_percent']:.2f}%, "
            f"Oracle {result['linear_probe_oracle_accuracy_percent']:.2f}%"
            if "linear_probe_oracle_accuracy_percent" in result else ""
        )
        print(
            f"{name:22s} loss {result['before_loss']:.4f} -> {result['after_loss']:.4f} "
            f"({result['loss_change_percent']:+.2f}%), acc "
            f"{result['before_accuracy_percent']:.2f}% -> "
            f"{result['after_accuracy_percent']:.2f}%{oracle_note}, "
            f"changed {result['changed_weight_count']}/{result['weight_bytes']}, "
            f"jobs {result['npu_jobs']}, cycles {result['simulation_cycles']}"
        )

    summary = {
        "passed": all(item["changed_weight_count"] > 0 for item in case_results),
        "selected_cases": list(selected),
        "firmware": str(firmware_dir / "firmware.json"),
        "simulator": str(sim_binary),
        "training_cases": case_results,
    }
    (out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    print(f"RESULT_SUMMARY={out / 'summary.json'}")
    return 0 if summary["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
