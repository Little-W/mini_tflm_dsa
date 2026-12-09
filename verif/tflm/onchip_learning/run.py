#!/usr/bin/env python3
"""Build and simulate three TFLM/NPU digit fine-tuning cases."""
from __future__ import annotations

import argparse
from datetime import datetime
import hashlib
import json
import os
from pathlib import Path
import shutil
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
DATASETS = ("usps", "mnist_m", "svhn")
DEFAULT_GCC = Path(
    "/home/yusen/opt/Xilinx/Vivado/2024.2/gnu/riscv/lin/"
    "riscv64-unknown-elf/bin/riscv64-unknown-elf-gcc"
)


def execute(command: list[str]) -> None:
    subprocess.run(command, cwd=ROOT, check=True)


def decode_result(path: Path) -> dict:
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
    if result["changed_weight_count"] == 0 or result["update_commands"] != 50:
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


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--cache", type=Path, default=Path("build/zo_onchip_learning/cache"))
    parser.add_argument("--gcc", type=Path, default=Path(os.environ.get("RISCV_GCC", DEFAULT_GCC)))
    parser.add_argument("--jobs", type=int, default=min(8, os.cpu_count() or 1))
    args = parser.parse_args()
    out = args.out or Path("build/zo_onchip_learning") / datetime.now().strftime("run_%Y%m%d_%H%M%S")
    out = (ROOT / out).resolve() if not out.is_absolute() else out.resolve()
    cache = (ROOT / args.cache).resolve() if not args.cache.is_absolute() else args.cache.resolve()
    if not out.is_relative_to(ROOT / "build") or not cache.is_relative_to(ROOT / "build"):
        raise ValueError("run and cache directories must remain under build/")
    out.mkdir(parents=True, exist_ok=False)
    cache.mkdir(parents=True, exist_ok=True)
    if not args.gcc.is_file():
        raise FileNotFoundError(f"RISC-V GCC executable was not found: {args.gcc}")

    model_dir = cache / "base_model"
    model_path = model_dir / "mnist_8x8_fc_int8.tflite"
    model_metadata = model_dir / "metadata.json"
    raw_mnist = cache / "raw/mnist"
    if not model_path.is_file() or not model_metadata.is_file():
        execute([sys.executable, str(HERE / "build_base.py"), "--out", str(model_dir),
                 "--raw", str(raw_mnist)])

    data_dir = cache / "datasets"
    datasets_manifest = data_dir / "datasets.json"
    if not datasets_manifest.is_file():
        execute([sys.executable, str(HERE / "prepare_data.py"), "--out", str(data_dir),
                 "--raw", str(cache / "raw/domains"), "--model", str(model_path)])
    dataset_metadata = json.loads(datasets_manifest.read_text())["datasets"]
    by_name = {item["name"]: item for item in dataset_metadata}
    if set(by_name) != set(DATASETS):
        raise ValueError("prepared dataset manifest does not contain all three cases")

    storage = build_sim.shared_configuration()
    firmware_dir = out / "firmware"
    firmware_manifest = build_firmware.build_firmware(
        firmware_dir,
        str(args.gcc.resolve()),
        hardware=True,
        jobs=args.jobs,
        object_cache=cache / "firmware_objects",
        arena_bytes=96 * 1024,
        ps_pool_bytes=storage["ps_pool_bytes"],
        force_raw=storage["hardware_raw"],
        ia_cache_blocks=storage["ia_cache_blocks"],
        ps_frame_count=storage["ps_frame_count"],
        application_source=HERE / "firmware.c",
        extra_sources=(HERE / "tflm_bridge.cc",),
        extra_compile_flags=("-DDSA_NN_PACKED_WEIGHTS=0",),
    )
    sim_binary = build_sim.build_sim(out / "simulator", jobs=args.jobs)
    result_address = firmware_manifest["symbols"]["ocl_result"]
    model_bytes = int(json.loads(model_metadata.read_text())["model_bytes"])
    case_results = []
    for name in DATASETS:
        metadata = by_name[name]
        case_out = out / name
        case_out.mkdir()
        sim_out = case_out / "sim"
        model_address = int(metadata["model_address"])
        report = build_sim.run_sim(
            sim_binary,
            sim_out,
            firmware_dir / "cpu.mem",
            data_mem=Path(metadata["memory_image"]),
            result_addr=result_address,
            result_words=RESULT_WORDS,
            timeout_cycles=4_000_000_000,
            timeout_seconds=7200,
            extra_plusargs=(
                f"+MODEL_ADDR={model_address:08x}",
                f"+MODEL_BYTES={model_bytes}",
                "+MODEL_FILE=final_model.tflite",
            ),
        )
        if not report.get("passed"):
            raise RuntimeError(f"PicoRV32/NPU simulation failed for {name}: {sim_out / 'summary.json'}")
        result = decode_result(sim_out / "result.bin")
        if result["case_id"] != metadata["case_id"] or not (sim_out / "final_model.tflite").is_file():
            raise ValueError(f"simulation output does not match the selected dataset: {name}")
        counters = network_counters(report)
        final_model_sha256 = hashlib.sha256(
            (sim_out / "final_model.tflite").read_bytes()).hexdigest()
        result.update({
            "dataset": name,
            "dataset_source": metadata["source_urls"],
            "train_per_class": metadata["train_per_class"],
            "evaluation_per_class": metadata["evaluation_per_class"],
            "final_model": str(sim_out / "final_model.tflite"),
            "final_model_sha256": final_model_sha256,
            "simulation_cycles": counters.get("cycles", 0),
            "npu_jobs": counters.get("jobs", 0),
            "simulation_summary": str(sim_out / "summary.json"),
        })
        (case_out / "result.json").write_text(json.dumps(result, indent=2) + "\n")
        case_results.append(result)
        print(
            f"{name:8s} loss {result['before_loss']:.4f} -> {result['after_loss']:.4f} "
            f"({result['loss_change_percent']:+.2f}%), accuracy "
            f"{result['before_accuracy_percent']:.2f}% -> "
            f"{result['after_accuracy_percent']:.2f}%, "
            f"changed weights {result['changed_weight_count']}/{result['weight_bytes']}"
        )

    summary = {
        "passed": all(item["changed_weight_count"] > 0 for item in case_results),
        "model": str(model_path),
        "model_metadata": str(model_metadata),
        "firmware": str(firmware_dir / "firmware.json"),
        "simulator": str(out / "simulator" / "Vtb_model_benchmark"),
        "training_cases": case_results,
    }
    (out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    print(f"RESULT_SUMMARY={out / 'summary.json'}")
    return 0 if summary["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
