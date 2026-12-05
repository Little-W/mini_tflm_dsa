#!/usr/bin/env bash
set -euo pipefail

root="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
build="${QUANT_PARAMS_OUT:-$root/build/verif/vector/quant_params_area/official_xsim}"
mkdir -p "$build/tmp"
cd "$build"
export TMPDIR="$build/tmp" TMP="$build/tmp" TEMP="$build/tmp"

inputs=(
    "$root/rtl/common/memory/regfile.v"
    "$root/rtl/npu/conv/vector/operand/vector_quant_params.sv"
    "$root/verif/vector/quant_params_area/vector_quant_params_reference.sv"
    "$root/verif/vector/quant_params_area/compare_tb.sv"
    "$root/verif/vector/quant_params_area/run_official_xsim.sh"
    "$root/veri/sim/build_paths.py"
)
if [[ -n "${QUANT_PARAMS_RUNNER:-}" ]]; then
    inputs+=("$QUANT_PARAMS_RUNNER")
fi
tools=()
for tool in xvlog xelab xsim; do
    tools+=("$(command -v "$tool")")
done
sha256sum "${inputs[@]}" "${tools[@]}" > input_tool_sha256_before.txt
record_final() {
    status=$?
    trap - EXIT
    sha256sum "${inputs[@]}" "${tools[@]}" > input_tool_sha256_after.txt || status=1
    if ! cmp -s input_tool_sha256_before.txt input_tool_sha256_after.txt; then
        echo '输入文件或工具在运行期间发生变化' >&2
        status=1
    fi
    printf '%s\n' "$status" > exit_status.txt
    exit "$status"
}
trap record_final EXIT

# 复用同一组激励，仅替换测试台中两个模块的名称。
python3 - "$root/verif/vector/quant_params_area/compare_tb.sv" "$build/compare_official_tb.sv" <<'PY'
import pathlib
import sys

source = pathlib.Path(sys.argv[1]).read_text()
assert source.count('    vector_quant_params #(') == 1
assert source.count('    vector_quant_params_candidate #(') == 1
source = source.replace('    vector_quant_params #(', '    vector_quant_params_reference #(')
source = source.replace('    vector_quant_params_candidate #(', '    vector_quant_params #(')
pathlib.Path(sys.argv[2]).write_text(source)
PY

xvlog --sv "$root/rtl/common/memory/regfile.v" \
    "$root/verif/vector/quant_params_area/vector_quant_params_reference.sv" \
    "$root/rtl/npu/conv/vector/operand/vector_quant_params.sv" \
    "$build/compare_official_tb.sv" 2>&1 | tee xvlog_output.log
xelab -mt off -timescale 1ns/1ps compare_tb -s quant_params_official_compare 2>&1 | tee xelab_output.log
xsim quant_params_official_compare -runall 2>&1 | tee xsim_output.log

python3 - <<'PY' 2>&1 | tee verification_output.log
from collections import Counter
from pathlib import Path
import re

expected = {
    f'PASS case={case} entries={entries} bus={bus} parallel={parallel} cycles=2200'
    for case, entries, bus, parallel in [
        (0, 16, 64, 1), (1, 16, 32, 1), (2, 16, 64, 0), (3, 16, 32, 0),
        (4, 5, 64, 1), (5, 5, 32, 1), (6, 1, 32, 1), (7, 3, 64, 0),
    ]
}
expected.add('PASS all configurations')
lines = Path('xsim_output.log').read_text(errors='replace').splitlines()
observed = Counter(line.strip() for line in lines if line.strip().startswith('PASS '))
if observed != Counter({line: 1 for line in expected}):
    raise SystemExit(f'通过标志不符合预期: {observed}')

# 只接受已审阅的信息代码，任何警告、错误及其他诊断均需复核。
allowed_info = {'VRFC 10-2263', 'VRFC 10-311', 'Common 17-206'}
diagnostic = re.compile(r'\b(INFO|WARNING|CRITICAL WARNING|ERROR|FATAL)\s*:\s*(?:\[([^]]+)\])?', re.I)
for name in ('xvlog_output.log', 'xelab_output.log', 'xsim_output.log'):
    for number, line in enumerate(Path(name).read_text(errors='replace').splitlines(), 1):
        for match in diagnostic.finditer(line):
            if match.group(1).upper() != 'INFO' or match.group(2) not in allowed_info:
                raise SystemExit(f'未审核诊断 {name}:{number}: {line}')
print('已核对八种配置、总通过标志及诊断')
PY
