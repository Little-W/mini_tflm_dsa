#!/usr/bin/env python3
"""在构建目录运行仿真，并检查退出状态与通过信息。"""

import argparse
from pathlib import Path
import re
import subprocess
import sys
import shutil

sys.dont_write_bytecode = True
from build_paths import resolve_build_directory, tool_environment


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--log", type=Path, required=True)
    parser.add_argument("--cwd", type=Path, help="工具工作目录，默认使用日志所在目录")
    parser.add_argument("--pass", dest="success")
    parser.add_argument("--uvm", action="store_true")
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    command = args.command[1:] if args.command[:1] == ["--"] else args.command
    if not command:
        parser.error("a simulation command is required")
    if not args.uvm and not args.success:
        parser.error("--pass or --uvm is required")
    original_cwd = Path.cwd()
    try:
        args.log = resolve_build_directory(original_cwd / args.log)
        work = resolve_build_directory(original_cwd / args.cwd) if args.cwd else args.log.parent
    except ValueError as error:
        parser.error(str(error))
    if "/" in command[0]:
        command[0] = str((original_cwd / command[0]).resolve())
    else:
        executable = shutil.which(command[0])
        if executable:
            command[0] = str(Path(executable).resolve())
    args.log.parent.mkdir(parents=True, exist_ok=True)
    work.mkdir(parents=True, exist_ok=True)
    environment = tool_environment(work)
    lines = []
    with args.log.open("w", encoding="utf-8") as log:
        process = subprocess.Popen(command, cwd=work, env=environment, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                   text=True, errors="replace", bufsize=1)
        for line in process.stdout:
            sys.stdout.write(line)
            sys.stdout.flush()
            log.write(line)
            log.flush()
            lines.append(line)
        status = process.wait()
    output = "".join(lines)
    if args.uvm:
        counts = {
            kind: re.findall(r"^" + kind + r"\s*:\s*(\d+)\s*$", output, re.MULTILINE)
            for kind in ("UVM_ERROR", "UVM_FATAL")
        }
        failed = any(not values or int(values[-1]) != 0 for values in counts.values())
        failed |= bool(re.search(r"^UVM_(?:ERROR|FATAL)\s+[^:]", output, re.MULTILINE))
    else:
        failed = args.success not in output or any(
            token in output for token in ("FAIL", "FATAL", "[TB] ERROR", "TIMEOUT")
        )
    if status or failed:
        print(f"Simulation failed; see {args.log}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
