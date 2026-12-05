"""Constrain check script output and temporary files to the build tree."""
import argparse
import os
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "veri" / "sim"))
from build_paths import resolve_build_directory, tool_environment


def configure_output():
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--out")
    args, _ = parser.parse_known_args()
    if args.out is None:
        return
    try:
        output = resolve_build_directory(args.out)
        temporary_root = output if output == ROOT / "build" else output.parent
        env = tool_environment(temporary_root)
    except ValueError as error:
        parser.error(str(error))
    os.environ.update(env)
    sys.dont_write_bytecode = True
    for index, value in enumerate(sys.argv[1:], 1):
        option, separator, _ = value.partition("=")
        if not option.startswith("--") or not "--out".startswith(option):
            continue
        if not separator and index + 1 < len(sys.argv):
            sys.argv[index + 1] = str(output)
        elif separator:
            sys.argv[index] = option + "=" + str(output)
