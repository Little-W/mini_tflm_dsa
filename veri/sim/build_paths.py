#!/usr/bin/env python3
"""Resolve verification artifacts beneath the repository build directory."""

import os
from pathlib import Path
import argparse


ROOT = Path(__file__).resolve().parents[2]


def resolve_build_directory(path, root=ROOT):
    """Validate an output path after resolving existing symbolic links."""
    root = Path(root).resolve()
    build = (root / "build").resolve()
    if build == root or not build.is_relative_to(root):
        raise ValueError("The build directory must remain inside the repository")
    path = Path(path)
    resolved = (path if path.is_absolute() else root / path).resolve()
    if not resolved.is_relative_to(build):
        raise ValueError(f"Verification output must be beneath {build}: {resolved}")
    return resolved


def tool_environment(out, base_env=None):
    """Place temporary compiler files and Python caches in the output tree."""
    out = resolve_build_directory(out)
    temporary = resolve_build_directory(out / "tmp")
    temporary.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ if base_env is None else base_env)
    env.update(TMPDIR=str(temporary), TMP=str(temporary), TEMP=str(temporary),
               PYTHONDONTWRITEBYTECODE="1", PYTHONOPTIMIZE="0")
    return env


def resolve_cleanup_directory(path, owned_root, root=ROOT):
    """Restrict cleanup to a suite-owned directory, never the entire build tree."""
    build = (Path(root).resolve() / "build").resolve()
    owned = resolve_build_directory(owned_root, root)
    resolved = resolve_build_directory(path, root)
    if owned == build or resolved == build or not resolved.is_relative_to(owned):
        raise ValueError(f"Cleanup must remain beneath the suite directory {owned}: {resolved}")
    return resolved


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--clean-under", type=Path)
    parser.add_argument("paths", nargs="+", type=Path)
    args = parser.parse_args()
    try:
        for path in args.paths:
            if args.clean_under is not None:
                resolve_cleanup_directory(path, args.clean_under)
            else:
                resolve_build_directory(path)
    except ValueError as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
