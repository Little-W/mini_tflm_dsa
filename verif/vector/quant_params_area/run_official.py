#!/usr/bin/env python3
"""比较正式量化参数模块与参考模块的四态行为。"""
import argparse
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
PATHS = runpy.run_path(str(ROOT / "veri/sim/build_paths.py"))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, default=ROOT / "build/verif/vector/quant_params_area")
    args = parser.parse_args()
    try:
        base = PATHS["resolve_build_directory"](args.out)
        base.mkdir(parents=True, exist_ok=True)
        run = Path(tempfile.mkdtemp(prefix="official-xsim-", dir=base))
        env = os.environ.copy()
        env["QUANT_PARAMS_OUT"] = str(run)
        env["QUANT_PARAMS_RUNNER"] = str(Path(__file__).resolve())
        print(f"运行目录: {run}", flush=True)
        return subprocess.run(["bash", str(HERE / "run_official_xsim.sh")], cwd=ROOT, env=env, check=False).returncode
    except (OSError, ValueError) as error:
        print(f"验证失败: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
