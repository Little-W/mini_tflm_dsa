#!/usr/bin/env python3
"""为现有验证入口提供绝对源码路径和构建目录。"""
import argparse
import json
import os
from pathlib import Path
import shlex
import shutil
import sys

sys.dont_write_bytecode = True

SIM_SOURCE = Path(__file__).resolve().parent
ROOT = SIM_SOURCE.parent.parent


def suite_root(path=None):
    from build_paths import resolve_build_directory
    owned = ROOT / "build/verification/uvm"
    root = resolve_build_directory(path or os.environ.get("UVM_BUILD_ROOT", owned))
    if owned.resolve() != owned or not root.is_relative_to(owned):
        raise ValueError(f"UVM 输出目录必须位于 {owned}")
    return root


def work_directory():
    from build_paths import resolve_build_directory
    root = suite_root()
    work = resolve_build_directory(root / "work")
    work.mkdir(parents=True, exist_ok=True)
    resolve_build_directory(root / "tmp").mkdir(parents=True, exist_ok=True)
    return work


def output_path(path):
    from build_paths import resolve_build_directory
    path = Path(path)
    path = path if path.is_absolute() else work_directory() / path
    return resolve_build_directory(path)


def make_command(*args):
    return ["make", "-f", str(SIM_SOURCE / "Makefile"), *args]


def absolute_path(text, base):
    path = Path(os.path.expandvars(text))
    return str(path.resolve() if path.is_absolute() else (base / path).resolve())


def remove_outputs(paths, check_only=False):
    """先检查全部目标，再删除明确指定的构建输出。"""
    from build_paths import resolve_build_directory, resolve_cleanup_directory
    root = suite_root()
    protected = {(ROOT / "build").resolve(), root, (root / "work").resolve()}
    targets = [resolve_cleanup_directory(Path(path).absolute(), root) for path in paths]
    if any(path in protected or not path.is_relative_to(root) for path in targets):
        raise ValueError("不能删除构建根目录或验证工作目录")
    if check_only:
        return
    for original, resolved in zip(paths, targets):
        original = Path(original).absolute()
        if original.is_symlink():
            print(f"删除构建输出链接：{original}，目标：{resolved}")
            original.unlink()
        elif resolved.is_dir():
            print(f"删除构建输出目录：{resolved}")
            shutil.rmtree(resolved)
        elif resolved.exists():
            print(f"删除构建输出文件：{resolved}")
            resolved.unlink()


def resolve_filelist(source, base, stack=()):
    """-f 使用调用目录；-F 使用所属文件目录，并保持文件内选项顺序。"""
    source = Path(absolute_path(str(source), base))
    if source in stack:
        raise ValueError(f"filelist 存在循环引用: {source}")
    dependencies = [source]
    options = []
    text = "\n".join(line.split("//", 1)[0] for line in source.read_text().splitlines())
    tokens = shlex.split(text, comments=True)
    index = 0
    while index < len(tokens):
        token = tokens[index]
        if token in ("-f", "-F"):
            index += 1
            if index >= len(tokens):
                raise ValueError(f"{source}: {token} 缺少文件名")
            nested_path = Path(absolute_path(tokens[index], base))
            nested_base = nested_path.parent if token == "-F" else base
            nested_options, nested_deps = resolve_filelist(nested_path, nested_base, (*stack, source))
            options.extend(nested_options)
            dependencies.extend(nested_deps)
        elif token.startswith("+incdir+"):
            options.append("+incdir+" + "+".join(absolute_path(p, base) for p in token[8:].split("+")))
        elif token in ("-y", "-v", "-I"):
            index += 1
            options.extend((token, absolute_path(tokens[index], base)))
            if token == "-v":
                dependencies.append(Path(options[-1]))
        elif token.startswith(("+", "-")):
            options.append(token)
        else:
            path = Path(absolute_path(token, base))
            options.append(str(path))
            dependencies.append(path)
        index += 1
    return options, list(dict.fromkeys(dependencies))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("filelist", "deps", "validate", "remove", "check-clean", "suite-root"))
    parser.add_argument("source", nargs="*", type=Path)
    parser.add_argument("--base", type=Path, default=SIM_SOURCE)
    parser.add_argument("--output", type=Path)
    args = parser.parse_intermixed_args()
    if args.action == "suite-root":
        if len(args.source) != 1:
            parser.error("需要一个 UVM 输出目录")
        print(suite_root(args.source[0]))
        return
    if args.action in ("remove", "check-clean"):
        remove_outputs(args.source, check_only=args.action == "check-clean")
        return
    if args.action == "validate":
        from build_paths import resolve_build_directory
        for path in args.source:
            resolved = resolve_build_directory(path if path.is_absolute() else Path.cwd() / path)
            if resolved == (ROOT / "build").resolve():
                raise ValueError("需要指定 build 下的专属输出目录")
        print("valid")
        return
    if len(args.source) != 1:
        parser.error("需要一个源 filelist")
    options, dependencies = resolve_filelist(args.source[0], args.base.resolve())
    if args.action == "deps":
        def make_path(path):
            return str(path).replace("\\", "\\\\").replace("$", "$$").replace("#", "\\#").replace(" ", "\\ ")
        print(" ".join(make_path(path) for path in dependencies))
    else:
        destination = output_path(args.output)
        destination.parent.mkdir(parents=True, exist_ok=True)
        content = "\n".join(json.dumps(option, ensure_ascii=False)
                            if any(char.isspace() or char in '\\"' for char in option) else option
                            for option in options) + "\n"
        if not destination.exists() or destination.read_text() != content:
            destination.write_text(content)


if __name__ == "__main__":
    main()
