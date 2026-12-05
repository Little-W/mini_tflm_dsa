#!/usr/bin/env python3
"""Run configured frontend structural checks and report unconfigured entries."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[4]
HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / "veri/sim"))
from build_paths import resolve_build_directory, tool_environment


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def inventory():
    paths = [HERE / "cases.json", Path(__file__).resolve(), ROOT / "veri/sim/build_paths.py",
              ROOT / "verif/support/rtl_reference.py", ROOT / "verif/conv/cases/frontend_pipeline/source_sections.py"]
    for directory, pattern in ((ROOT / "rtl/npu/conv", "*.sv"),
                               (ROOT / "rtl/common", "*.sv"),
                               (ROOT / "rtl/common", "*.v"),
                               (ROOT / "include", "*.svh"),
                               (ROOT / "scripts/fpga", "*.py"),
                               (ROOT / "scripts/rtl", "*.py"),
                               (ROOT / "verif/conv/cases/conv_frontend/tools", "check_*.py")):
        paths.extend(directory.rglob(pattern))
    return {str(path.relative_to(ROOT)): digest(path) for path in sorted(set(paths)) if path.is_file()}


def check_report(case, folder):
    report_path = folder / "summary.json"
    report = json.loads(report_path.read_text())
    if report.get("passed") is not True or not report.get("source_sha256"):
        raise ValueError("The check did not report success and source hashes")
    kind = case["report_kind"]
    if kind == "chunk_mask":
        records = report["cases"]
        expected = {(size, lanes) for size in (2, 4, 8, 16) for lanes in (1, 2, 4, 8, 16)}
        actual = {(row["size"], row["lanes"]) for row in records}
        names = [f's{row["size"]}_l{row["lanes"]}.log' for row in records]
    elif kind == "epoch_shared":
        records = report["cases"]
        expected = set(range(1, 17))
        actual = {row["lanes"] for row in records}
        names = [f'l{row["lanes"]}.log' for row in records]
    else:
        raise ValueError(f"Unknown report kind: {kind}")
    if actual != expected or len(records) != len(expected):
        raise ValueError("The reported configurations are incomplete or repeated")
    for row, name in zip(records, names):
        log = folder / name
        if row.get("passed") is not True or row.get("log_sha256") != digest(log):
            raise ValueError(f"Missing successful result or matching log digest: {name}")
        if "SUCCESS!" not in log.read_text(errors="replace"):
            raise ValueError(f"Missing proof result: {name}")
    return {"summary": str(report_path), "summary_sha256": digest(report_path),
            "configurations": len(records)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--case", action="append", help="Run a configured case by id")
    args = parser.parse_args()
    manifest = json.loads((HERE / "cases.json").read_text())
    configured = manifest["configured"]
    ids = [case["id"] for case in configured]
    selected = args.case if args.case else ids
    if len(set(ids)) != len(ids) or len(set(selected)) != len(selected) or set(selected) - set(ids):
        parser.error("Case ids must be unique configured entries")
    registered = [Path(case["script"]).name for case in configured] + manifest["requires_configuration"]
    existing = {path.name for path in (ROOT / "verif/conv/cases/conv_frontend/tools").glob("check_*.py")}
    if len(set(registered)) != len(registered) or set(registered) | {"check_build_paths.py"} != existing:
        parser.error("The explicit case inventory does not match the check scripts")
    try:
        base = resolve_build_directory(args.out)
        base.mkdir(parents=True, exist_ok=True)
        out = resolve_build_directory(tempfile.mkdtemp(prefix="run-", dir=base))
    except (OSError, ValueError) as error:
        parser.error(str(error))
    env = tool_environment(out)
    print(f"OUTPUT_DIRECTORY {out}", flush=True)
    initial = inventory()
    (out / "sources.json").write_text(json.dumps(initial, indent=2) + "\n")
    probe = [sys.executable, "-c", "from pyosys import libyosys as y; y.run_pass('help read_slang')"]
    try:
        tool = subprocess.run(probe, cwd=out, env=env, capture_output=True, text=True, timeout=60)
        tool_log = tool.stdout + tool.stderr
        available = tool.returncode == 0 and "read_slang" in tool_log and "No such command" not in tool_log
    except (OSError, subprocess.TimeoutExpired) as error:
        tool_log, available = str(error), False
    (out / "tool.log").write_text(tool_log)
    results = []
    for case in configured:
        if case["id"] not in selected:
            continue
        folder = out / case["id"]
        folder.mkdir()
        artifacts = folder / "artifacts"
        command = [sys.executable, str(ROOT / case["script"]), "--source-root", str(ROOT), "--out", str(artifacts)]
        result = {"id": case["id"], "command": command, "status": "unavailable", "passed": False}
        if available:
            try:
                with (folder / "runner.log").open("w") as log:
                    process = subprocess.Popen(command, cwd=folder, env=tool_environment(folder), stdout=log,
                                               stderr=subprocess.STDOUT, start_new_session=True)
                    try:
                        returncode = process.wait(timeout=case["timeout"])
                    except subprocess.TimeoutExpired:
                        os.killpg(process.pid, signal.SIGKILL)
                        process.wait()
                        raise
                result["returncode"] = returncode
                if returncode:
                    result["status"] = "failed"
                else:
                    result.update(check_report(case, artifacts))
                    result.update(status="passed", passed=True)
            except subprocess.TimeoutExpired:
                result["status"] = "timeout"
            except (OSError, ValueError, KeyError, TypeError, json.JSONDecodeError) as error:
                result.update(status="failed", error=str(error))
        else:
            (folder / "runner.log").write_text("Required pyosys read_slang command is unavailable; see tool.log.\n")
        result["runner_log_sha256"] = digest(folder / "runner.log")
        results.append(result)
    final = inventory()
    (out / "sources_after.json").write_text(json.dumps(final, indent=2) + "\n")
    unchanged = initial == final
    success = unchanged and len(results) == len(selected) and all(item["passed"] for item in results)
    summary = {"selected_passed": success, "source_unchanged": unchanged,
               "selected_count": len(results), "passed_count": sum(item["passed"] for item in results),
               "requires_configuration": manifest["requires_configuration"],
               "requires_configuration_count": len(manifest["requires_configuration"]),
               "aliases": manifest["aliases"],
               "tool_available": available, "tool_log_sha256": digest(out / "tool.log"),
               "source_inventory_sha256": digest(out / "sources.json"), "results": results}
    (out / "summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps(summary, ensure_ascii=False))
    return 0 if success else 1


if __name__ == "__main__":
    raise SystemExit(main())
