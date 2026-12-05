#!/usr/bin/env python3
"""Check the production Conv data RAM's logical synchronous 1R1W inference."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'verif/capacity'))
from capacity_test_paths import prepare_output, resolve_build_directory
SOURCE = ROOT / "rtl/npu/dma/cache/conv_sdp_ram.sv"
STORAGE = ROOT / "rtl/common/memory/regfile.v"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--yosys", default="yosys")
    parser.add_argument("--backend", choices=('yosys', 'pyosys'), default='yosys')
    parser.add_argument("--worker", type=Path)
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()
    if args.worker is not None:
        script = resolve_build_directory(args.worker)
        from pyosys import libyosys
        libyosys.run_pass(script.read_text())
        return 0
    out, work, env = prepare_output(parser, args.out, 'ram_inference', group='conv')
    status = {
        "scope": "generic Yosys memory inference; not device mapping, full-NPU synthesis, timing or power",
        "status": "FAIL",
        "source_sha256": {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest()
                          for path in (SOURCE, STORAGE)},
    }
    log = out / "yosys.log"
    netlist = out / "ram.json"
    try:
        executable = shutil.which(args.yosys) if args.backend == 'yosys' else sys.executable
        if executable is None:
            raise RuntimeError(f"Yosys executable not found: {args.yosys}")
        # Paths are quoted for Yosys's own command parser, never passed to a shell.
        quote = lambda path: '"' + str(path).replace('\\', '\\\\').replace('"', '\\"') + '"'
        if args.backend == 'pyosys' and any(any(char.isspace() for char in str(path))
                                            for path in (SOURCE, STORAGE, netlist)):
            raise RuntimeError('pyosys backend requires paths without whitespace')
        frontend = (f"read_verilog -sv {quote(SOURCE)} {quote(STORAGE)}" if args.backend == 'yosys'
                    else f"read_slang --top conv_sdp_ram {SOURCE} {STORAGE}")
        script = (
            frontend + "; hierarchy -check -top conv_sdp_ram; "
            "proc; flatten; opt; memory_dff; memory_share; memory_collect; stat; "
            f"write_json {quote(netlist) if args.backend == 'yosys' else netlist}"
        )
        if args.backend == 'pyosys':
            script_path = out / 'memory.ys'
            script_path.write_text(script + '\n')
            command = [executable, '-B', str(Path(__file__).resolve()), '--worker', str(script_path)]
        else:
            status['version'] = subprocess.check_output([executable, '-V'], cwd=work, env=env, text=True).strip()
            command = [executable, '-Q', '-T', '-p', script]
        status['backend'] = args.backend
        status["command"] = command
        with log.open("w") as stream:
            subprocess.run(command, cwd=work, env=env, stdout=stream, stderr=subprocess.STDOUT, check=True, timeout=120)
        cells = json.loads(netlist.read_text())["modules"]["conv_sdp_ram"]["cells"]
        memories = [cell for cell in cells.values() if cell["type"] == "$mem_v2"]
        if len(memories) != 1:
            raise RuntimeError(f"Expected one inferred memory, found {len(memories)}")
        memory = memories[0]
        expected = {"SIZE": 1024, "WIDTH": 32, "ABITS": 10,
                    "RD_PORTS": 1, "WR_PORTS": 1,
                    "RD_CLK_ENABLE": 1, "WR_CLK_ENABLE": 1,
                    "RD_CLK_POLARITY": 1, "WR_CLK_POLARITY": 1}
        observed = {key: int(memory["parameters"][key], 2) for key in expected}
        status["memory"] = observed
        if observed != expected:
            raise RuntimeError(f"Unexpected inferred memory parameters: {observed}")
        enables = memory["connections"]["WR_EN"]
        byte_enables = [enables[i:i + 8] for i in range(0, 32, 8)]
        if len(enables) != 32 or any(len(set(group)) != 1 for group in byte_enables):
            raise RuntimeError("Write enable does not preserve eight-bit byte lanes")
        if len({group[0] for group in byte_enables}) != 4:
            raise RuntimeError("Expected four independent write-byte enables")
        if any(hashlib.sha256(path.read_bytes()).hexdigest() != status['source_sha256'][str(path.relative_to(ROOT))]
               for path in (SOURCE, STORAGE)):
            raise RuntimeError('Sources changed during memory inference')
        status["independent_write_byte_enables"] = 4
        status["status"] = "PASS"
    except (OSError, RuntimeError, KeyError, subprocess.SubprocessError) as error:
        status["reason"] = str(error)
    (out / "status.json").write_text(json.dumps(status, indent=2) + "\n")
    print(json.dumps(status, indent=2))
    return 0 if status["status"] == "PASS" else 1


if __name__ == "__main__":
    raise SystemExit(main())
