#!/usr/bin/env python3
"""统一列出、检查和运行已登记的项目测试。"""
import argparse
import ast
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "veri/sim"))
from build_paths import resolve_build_directory, tool_environment

CATALOG = ROOT / "verif/cases.json"


def load_cases():
    data = json.loads(CATALOG.read_text(encoding="utf-8"))
    if data.get("version") != 1 or not isinstance(data.get("cases"), list):
        raise ValueError("测试清单格式无效")
    cases = {}
    for item in data["cases"]:
        name = item["id"]
        if not name or name in cases or any(c not in "abcdefghijklmnopqrstuvwxyz0123456789._-" for c in name):
            raise ValueError(f"测试名称无效或重复: {name}")
        runner = (ROOT / item["runner"]).resolve()
        if not runner.is_relative_to(ROOT / "verif") or not runner.is_file():
            raise ValueError(f"测试入口无效: {runner}")
        covered = item.get('covers', [])
        if not isinstance(covered, list) or any(
                not isinstance(path, str) or not (ROOT / path).resolve().is_relative_to(ROOT / 'verif')
                or not (ROOT / path).is_file() for path in covered):
            raise ValueError(f'测试源码路径无效: {name}')
        arguments = item["arguments"]
        inputs = item.get("inputs", {})
        if not isinstance(inputs, dict) or any(
                not re.fullmatch(r"[a-z][a-z0-9_]*", name) or name in ("out", "seed", "bus_width", "verilator")
                or kind not in ("file", "directory")
                for name, kind in inputs.items()):
            raise ValueError(f"测试输入定义无效: {name}")
        allowed = {"{out}", "{seed}", "{bus_width}", "{verilator}"} | {"{" + key + "}" for key in inputs}
        if not isinstance(arguments, list) or not all(isinstance(arg, str) for arg in arguments):
            raise ValueError(f"测试参数无效: {name}")
        output_option=item.get("output_option", "--out")
        if output_option not in ("--out", "--out-dir"):
            raise ValueError(f"测试输出参数无效: {name}")
        if arguments.count(output_option) != 1 or arguments.count("{out}") != 1 or arguments[arguments.index(output_option) + 1:arguments.index(output_option) + 2] != ["{out}"]:
            raise ValueError(f"测试必须使用指定输出目录: {name}")
        if any(arg.startswith(("--out=", "--out-dir=")) or
               (arg in ("--out", "--out-dir") and arg != output_option) for arg in arguments):
            raise ValueError(f"测试不能重复指定输出目录: {name}")
        if any(("{" in arg or "}" in arg) and arg not in allowed for arg in arguments):
            raise ValueError(f"测试参数占位符无效: {name}")
        if any(arguments.count("{" + key + "}") != 1 for key in inputs):
            raise ValueError(f"测试输入必须各使用一次: {name}")
        if not isinstance(item["timeout"], int) or item["timeout"] <= 0:
            raise ValueError(f"超时时间无效: {name}")
        cases[name] = item
    return cases


def registered_paths(cases):
    """获取登记入口及明确纳入单元测试适配器的源码。"""
    paths = {}
    for name, item in cases.items():
        paths.setdefault(item['runner'], []).append(name)
        for path in item.get('covers', []):
            paths.setdefault(path, []).append(name)
    adapter = ROOT / 'verif/adapters/unittest_case.py'
    if adapter.is_file():
        tree = ast.parse(adapter.read_text(encoding='utf-8'), filename=str(adapter))
        tables = [node.value for node in tree.body if isinstance(node, ast.Assign)
                  and any(isinstance(target, ast.Name) and target.id == 'TESTS' for target in node.targets)]
        if len(tables) != 1 or not isinstance(tables[0], ast.Dict):
            raise ValueError('单元测试适配器清单格式无效')
        mapping = {}
        for key, value in zip(tables[0].keys, tables[0].values):
            if not (isinstance(key, ast.Constant) and isinstance(key.value, str) and
                    isinstance(value, ast.BinOp) and isinstance(value.op, ast.Div) and
                    isinstance(value.left, ast.Name) and value.left.id == 'ROOT' and
                    isinstance(value.right, ast.Constant) and isinstance(value.right.value, str)):
                raise ValueError('单元测试适配器路径格式无效')
            mapping[key.value] = value.right.value
        for name, item in cases.items():
            if item['runner'] != 'verif/adapters/unittest_case.py':
                continue
            args = item['arguments']
            if args.count('--test') != 1 or args.index('--test') + 1 >= len(args):
                raise ValueError(f'单元测试适配器参数无效: {name}')
            key = args[args.index('--test') + 1]
            if key not in mapping:
                raise ValueError(f'单元测试适配器项目不存在: {key}')
            paths.setdefault(mapping[key], []).append(name)
    suites = {'capacity': 'verif/capacity/unit', 'performance': 'verif/performance/unit'}
    for name, item in cases.items():
        if item['runner'] != 'verif/adapters/unittest_discover.py':
            continue
        args = item['arguments']
        if args.count('--suite') != 1 or args.index('--suite') + 1 >= len(args):
            raise ValueError(f'单元测试集合参数无效: {name}')
        key = args[args.index('--suite') + 1]
        if key not in suites:
            raise ValueError(f'单元测试集合不存在: {key}')
        for path in sorted((ROOT / suites[key]).glob('test_*.py')):
            paths.setdefault(str(path.relative_to(ROOT)), []).append(name)
    return paths


def inventory(cases):
    """列出测试入口；对实验快照及生成目录记录排除原因。"""
    registered = set(registered_paths(cases))
    entries = []
    excluded = {"__pycache__", "obj", "obj_dir", "xsim.dir", ".Xil", "build", "csrc", "node_modules", "runs"}
    for parent, dirs, files in (entry for base in (ROOT / "test", ROOT / "verif")
                                for entry in os.walk(base, followlinks=False)):
        directory = Path(parent)
        for name in list(dirs):
            child = directory / name
            if (child.is_symlink() or name in excluded or name.endswith(("_snapshot", ".daidir", ".csrc"))
                    or ((child / "rtl").is_dir() and ((child / "drivers").is_dir() or (child / "test").is_dir()))):
                entries.append({"path": str(child.relative_to(ROOT)), "registered": False,
                                "kind": "excluded", "reason": "实验、快照或生成目录，保留待核查"})
                dirs.remove(name)
        for name in sorted(files):
            runner = directory / name
            if runner.is_symlink():
                continue
            named = ((name.startswith("run") and name.endswith((".py", ".sh")))
                     or (name.startswith("test_") and name.endswith(".py")) or name == "Makefile")
            if not named and name.endswith(".py"):
                try:
                    named = bool(re.search(r"if\s+__name__\s*==\s*['\"]__main__['\"]", runner.read_text(encoding="utf-8")))
                except (OSError, UnicodeError):
                    continue
            if named:
                path = str(runner.relative_to(ROOT))
                experimental = any(part.endswith('_opt') or 'candidate' in part or 'snapshot' in part
                                   for part in runner.relative_to(ROOT).parts[:-1])
                entries.append({"path": path, "registered": path in registered,
                                "scope": "experimental" if experimental else "project",
                                "kind": "makefile" if name == "Makefile" else
                                        ("python-test" if name.startswith("test_") else runner.suffix[1:])})
    found = {item["path"] for item in entries}
    for path in sorted(registered - found):
        entries.append({"path": path, "registered": True, "kind": "nested"})
    return entries


def describe(path, cases):
    """静态读取入口声明，不导入或执行测试脚本。"""
    candidate = (ROOT / path).resolve()
    if not (candidate.is_relative_to(ROOT / "test") or candidate.is_relative_to(ROOT / "verif")) or not candidate.is_file():
        raise ValueError(f"测试入口无效: {path}")
    relative = str(candidate.relative_to(ROOT))
    result = {"path": relative, "sha256": hashlib.sha256(candidate.read_bytes()).hexdigest(),
              "case_ids": registered_paths(cases).get(relative, [])}
    if candidate.suffix == ".py":
        tree = ast.parse(candidate.read_text(encoding="utf-8"), filename=relative)
        result["description"] = ast.get_docstring(tree)
        result["declared_options"] = sorted({arg.value for node in ast.walk(tree)
            if isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute)
            and node.func.attr == "add_argument" for arg in node.args
            if isinstance(arg, ast.Constant) and isinstance(arg.value, str)})
    return result


def execute(item, args):
    if "{verilator}" in item["arguments"]:
        executable = shutil.which(args.verilator or "verilator")
        if not executable:
            raise ValueError(f"无法找到 Verilator: {args.verilator}")
        args.verilator = str(Path(executable).resolve())
    base = resolve_build_directory(args.out)
    base.mkdir(parents=True, exist_ok=True)
    run_dir = resolve_build_directory(tempfile.mkdtemp(prefix=item["id"] + "-", dir=base))
    env = tool_environment(run_dir)
    variables = {"seed": str(args.seed if args.seed is not None else 1),
                 "bus_width": str(args.bus_width if args.bus_width is not None else 64),
                 "verilator": args.verilator, "out": str(run_dir / "artifacts")}
    variables.update(getattr(args, 'inputs', {}))
    runner = (ROOT / item["runner"]).resolve()
    command = [sys.executable, str(runner), *(part.format_map(variables) for part in item["arguments"])]
    started = time.time()
    result = {"id": item["id"], "group": item["group"], "command": command,
              "result_policy": "runner_exit_and_unchanged_runner_catalog_manager",
              "parameters": {name: variables[name] for name in ("seed", "bus_width", "verilator")
                             if "{" + name + "}" in item["arguments"]} | getattr(args, 'inputs', {}), "runner": str(runner),
              "runner_sha256": hashlib.sha256(runner.read_bytes()).hexdigest(),
              "catalog_sha256": hashlib.sha256(CATALOG.read_bytes()).hexdigest(),
              "manager_sha256": hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
              "output_directory": str(run_dir), "timeout_seconds": item["timeout"]}
    with (run_dir / "run.log").open("w", encoding="utf-8") as log:
        try:
            process = subprocess.Popen(command, cwd=run_dir, env=env, stdout=log,
                                       stderr=subprocess.STDOUT, start_new_session=True)
            try:
                status = process.wait(timeout=item["timeout"])
            except subprocess.TimeoutExpired:
                try:
                    os.killpg(process.pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    pass
                # 即使直接子进程已经退出，也结束仍在同一进程组内的子进程。
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                process.wait()
                result["timeout"] = True
                status = process.returncode
        except OSError as error:
            result["error"] = str(error)
            status = 1
    try:
        unchanged = (result["runner_sha256"] == hashlib.sha256(runner.read_bytes()).hexdigest() and
                     result["catalog_sha256"] == hashlib.sha256(CATALOG.read_bytes()).hexdigest() and
                     result["manager_sha256"] == hashlib.sha256(Path(__file__).read_bytes()).hexdigest())
    except OSError as error:
        result["input_check_error"] = str(error)
        unchanged = False
    result.update(exit_code=status, management_inputs_unchanged=unchanged,
                  passed=status == 0 and not result.get("timeout", False) and unchanged,
                  elapsed_seconds=round(time.time() - started, 3))
    (run_dir / "result.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"{item['id']}: {'PASS' if result['passed'] else 'FAIL'} {run_dir}")
    return 0 if result["passed"] else 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="action", required=True)
    listing = sub.add_parser("list", help="列出已登记用例")
    listing.add_argument("--group")
    sub.add_parser("inventory", help="列出已发现及尚未登记的入口")
    details = sub.add_parser("describe", help="静态查看测试入口的声明")
    details.add_argument("path")
    results = sub.add_parser("results", help="查看用例运行结果")
    results.add_argument("--out", type=Path, default=ROOT / "build/verification/cases")
    results.add_argument("--case")
    run = sub.add_parser("run", help="运行一个已登记用例")
    run.add_argument("case")
    run.add_argument("--seed", type=int)
    run.add_argument("--bus-width", type=int, choices=(32, 64))
    run.add_argument("--verilator")
    run.add_argument("--input", action="append", default=[], metavar="NAME=PATH")
    run.add_argument("--out", type=Path, default=ROOT / "build/verification/cases")
    args = parser.parse_args()
    try:
        cases = load_cases()
        if args.action == "inventory":
            print(json.dumps(inventory(cases), ensure_ascii=False, indent=2))
        elif args.action == "describe":
            print(json.dumps(describe(args.path, cases), ensure_ascii=False, indent=2))
        elif args.action == "results":
            base = resolve_build_directory(args.out)
            records = []
            for path in sorted(base.glob("*/result.json")):
                resolved = resolve_build_directory(path)
                record = json.loads(resolved.read_text(encoding="utf-8"))
                if not args.case or record.get("id") == args.case:
                    records.append(record)
            print(json.dumps(records, ensure_ascii=False, indent=2))
        elif args.action == "list":
            print(json.dumps([x for x in cases.values() if not args.group or x["group"] == args.group], ensure_ascii=False, indent=2))
        else:
            if args.case not in cases:
                parser.error(f"未登记的用例: {args.case}")
            if args.seed is not None and not 0 <= args.seed <= 2147483647:
                parser.error("种子须在 0 至 2147483647 之间")
            for option, value in (("seed", args.seed), ("bus_width", args.bus_width)):
                if value is not None and "{" + option + "}" not in cases[args.case]["arguments"]:
                    parser.error(f"{args.case} 不支持参数 {option}")
            if args.verilator is not None and "{verilator}" not in cases[args.case]["arguments"]:
                parser.error(f"{args.case} 不支持指定 Verilator")
            declared = cases[args.case].get('inputs', {})
            supplied = {}
            for entry in args.input:
                name, separator, value = entry.partition('=')
                if not separator or name not in declared or name in supplied or not value:
                    parser.error(f'测试输入无效: {entry}')
                path = Path(value).resolve()
                if not (path.is_file() if declared[name] == 'file' else path.is_dir()):
                    parser.error(f'测试输入不存在或类型不符: {path}')
                supplied[name] = str(path)
            if set(supplied) != set(declared):
                parser.error('须提供测试所需输入: ' + ', '.join(sorted(set(declared) - set(supplied))))
            args.inputs = supplied
            return execute(cases[args.case], args)
    except (OSError, ValueError, KeyError, SyntaxError) as error:
        parser.error(str(error))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
