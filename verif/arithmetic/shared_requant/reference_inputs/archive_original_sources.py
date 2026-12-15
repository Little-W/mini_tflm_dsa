#!/usr/bin/env python3
"""将原正式RTL逐周期参考所用源码按摘要保存在构建目录。"""
import hashlib
import json
from pathlib import Path
import shutil

here=Path(__file__).resolve().parent
root=next(p for p in here.parents if (p/"rtl/npu/writeback/requant/requant_pkg.sv").is_file())
archive=root/"build/verification/requant/original_cycle_reference_v2"
report=json.loads((archive/"golden_cycles.json").read_text())
sources={}
for case in report["cases"].values():
    for relative,digest in case["source_sha256"].items():
        if relative in sources and sources[relative]!=digest:raise RuntimeError("参考源码摘要不一致")
        sources[relative]=digest
sources[str((here/"capture_golden.py").relative_to(root))]=report["capture_script_sha256"]
sources[str((here/"run_shared.py").relative_to(root))]=report["runner_sha256"]
destination=archive/"source_snapshot"
destination.mkdir(exist_ok=False)
for relative,expected in sources.items():
    source=root/relative
    actual=hashlib.sha256(source.read_bytes()).hexdigest()
    if actual!=expected:raise RuntimeError(f"参考源码已改变: {relative}")
    target=destination/relative
    target.parent.mkdir(parents=True,exist_ok=True)
    shutil.copy2(source,target)
    if hashlib.sha256(target.read_bytes()).hexdigest()!=expected:raise RuntimeError(f"复制结果不一致: {relative}")
print(f"PASS case=ORIGINAL_SOURCE_ARCHIVE files={len(sources)}")
