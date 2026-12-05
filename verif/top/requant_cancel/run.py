#!/usr/bin/env python3
"""验证共享重量化初始化与向量任务的互斥关系。"""
import argparse
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
FILELIST = ROOT / "veri/flist/dut_axil.f"
TEST = Path(__file__).with_name("tb_requant_cancel.sv")
DEFAULT_TOOL = ROOT / "perf_lab/performance_environment_20261125/tools/verilator/bin/verilator"


def digest(paths):
    return {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in paths}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--verilator", type=Path, default=DEFAULT_TOOL)
    parser.add_argument("--lanes", type=int, nargs="+", choices=(2, 16), default=(2, 16))
    args = parser.parse_args()
    tool = args.verilator.resolve(strict=True)
    version = subprocess.check_output([str(tool), "--version"], text=True).strip()
    if not version.startswith("Verilator 5.054 "):
        raise RuntimeError(f"需要 Verilator 5.054，实际版本为 {version}")
    base = ROOT / "build/verification/top/requant_cancel"
    base.mkdir(parents=True, exist_ok=True)
    out = Path(tempfile.mkdtemp(prefix="run-", dir=base))
    env = os.environ.copy()
    for key in ("VERILATOR_ROOT", "VERILATOR_BIN", "VERILATOR_TEST_FLAGS", "VERILATOR_GDB", "VERILATOR_VALGRIND"):
        env.pop(key, None)
    env.update(TMPDIR=str(out), TMP=str(out), TEMP=str(out), VERILATOR_BIN="verilator_bin")
    paths = [FILELIST, TEST, Path(__file__).resolve(), tool, tool.with_name("verilator_bin")]
    paths += [(FILELIST.parent / line.strip()).resolve() for line in FILELIST.read_text().splitlines()
              if line.strip() and not line.lstrip().startswith(("#", "//", "+"))]
    paths += list((ROOT / "include").rglob("*.svh")) + list((ROOT / "rtl/npu/ps_compact").rglob("*.svh"))
    before = digest(paths)
    (out / "sources.before").write_text("".join(f"{v}  {k}\n" for k, v in before.items()))
    (out / "version.txt").write_text(version + "\n")
    print(out, flush=True)
    try:
        for lanes in args.lanes:
            obj = out / f"obj-{lanes}"
            command = [str(tool), "--binary", "--timing", "--assert", "-sv", "-Wall", "-Wno-fatal",
                       "--error-limit", "0", "--top-module", "tb_requant_cancel", "--Mdir", str(obj), "-j", "1",
                       "-DNPU_SIM_ASSERT", f"-GLANES={lanes}", f"-I{ROOT / 'include'}",
                       f"-I{ROOT / 'rtl/npu/ps_compact'}", "-F", str(FILELIST), str(TEST)]
            with (out / f"build-{lanes}.log").open("w") as log:
                subprocess.run(command, cwd=out, env=env, stdout=log, stderr=subprocess.STDOUT, check=True)
            with (out / f"run-{lanes}.log").open("w") as log:
                subprocess.run([str(obj / "Vtb_requant_cancel")], cwd=out, env=env,
                               stdout=log, stderr=subprocess.STDOUT, check=True)
    finally:
        after = digest(paths)
        (out / "sources.after").write_text("".join(f"{v}  {k}\n" for k, v in after.items()))
        if before != after:
            raise RuntimeError(f"运行期间输入发生变化：{out}")
    print(out)


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, subprocess.CalledProcessError) as exc:
        print(f"验证失败：{exc}", file=sys.stderr)
        raise SystemExit(1)
