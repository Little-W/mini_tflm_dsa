#!/usr/bin/env python3
"""Check declared-array widths against elaborated SystemVerilog $bits values."""
import argparse
import hashlib
import json
import math
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory, tool_environment

from inspect_resources import dtype_shape, extent, walk


SOURCE = """
module resource_types;
  typedef logic [4:0] code_t;
  typedef enum logic [2:0] {STATE_A, STATE_B} state_t;
  typedef logic [1:0][3:0] pair_t;
  typedef struct packed {
    logic [31:0] address, index, epoch, retire, progress;
    logic index_valid, geometry, event_first;
  } demand_t;
  typedef struct packed {code_t code; state_t state; pair_t pair;} extra_t;
  typedef struct packed {demand_t request; extra_t extra;} packet_t;
  typedef union packed {logic [178:0] data; packet_t packet;} overlay_t;
  typedef demand_t demand_array_t [2:0];

  demand_t requests [4];
  state_t states [2];
  packet_t packets [2][3];
  overlay_t overlays [2];
  pair_t pairs [5];
  demand_array_t aliases;
  logic [$bits(requests)-1:0] bits_requests;
  logic [$bits(states)-1:0] bits_states;
  logic [$bits(packets)-1:0] bits_packets;
  logic [$bits(overlays)-1:0] bits_overlays;
  logic [$bits(pairs)-1:0] bits_pairs;
  logic [$bits(aliases)-1:0] bits_aliases;
endmodule
"""

EXPECTED = {
    "requests": {"dimensions": [4], "element_bits": 163},
    "states": {"dimensions": [2], "element_bits": 3},
    "packets": {"dimensions": [2, 3], "element_bits": 179},
    "overlays": {"dimensions": [2], "element_bits": 179},
    "pairs": {"dimensions": [5], "element_bits": 8},
    "aliases": {"dimensions": [3], "element_bits": 163},
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--verilator", default="verilator")
    parser.add_argument("--out", required=True, type=Path)
    args = parser.parse_args()
    out = resolve_build_directory(args.out)
    if out == (ROOT / 'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
        parser.error('输出目录必须为空')
    out.mkdir(parents=True, exist_ok=True)
    inputs = [Path(__file__).resolve(), ROOT / 'verif/vector/engine/inspect_resources.py',
              ROOT / 'veri/sim/build_paths.py']
    hashes = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in inputs}
    source, tree = out / 'resource_types.sv', out / 'design.tree.json'
    source.write_text(SOURCE)
    command = [args.verilator, '--json-only', '--flatten', '--json-only-output', str(tree),
               '--top-module', 'resource_types', str(source)]
    result = subprocess.run(command, cwd=out, env=tool_environment(out), capture_output=True, text=True)
    (out / 'run.log').write_text(result.stdout + result.stderr)
    if result.returncode:
        raise RuntimeError(f'Verilator 执行失败: {result.returncode}')
    nodes = list(walk(json.loads(tree.read_text())))
    types = {node['addr']: node for node in nodes if 'addr' in node}
    variables = {node['name'].removeprefix('resource_types.'): node
                 for node in nodes if node.get('type') == 'VAR'}
    for name, expected in EXPECTED.items():
        actual = dtype_shape(variables[name]['dtypep'], types)
        oracle = types[variables['bits_' + name]['dtypep']]
        if (actual != expected or oracle['type'] != 'BASICDTYPE' or
                math.prod(actual['dimensions']) * actual['element_bits'] != extent(oracle['range'])):
            raise ValueError(f'数组类型或位宽不匹配: {name}')
    if any(hashlib.sha256(path.read_bytes()).hexdigest() != hashes[str(path)] for path in inputs):
        raise ValueError('测试输入在执行期间发生变化')
    report = {'passed': True, 'arrays': EXPECTED, 'input_sha256': hashes, 'command': command}
    (out / 'summary.json').write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
