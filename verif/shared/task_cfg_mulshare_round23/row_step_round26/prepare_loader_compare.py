#!/usr/bin/env python3
import argparse
import re
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[4]
parser = argparse.ArgumentParser()
parser.add_argument('--out', type=Path, required=True)
args = parser.parse_args()
out = args.out.resolve()
out.mkdir(exist_ok=True)
loader = (root/'rtl/npu/loaders/ia/ia_loader.sv').read_text()
ctrl = (root/'rtl/npu/loaders/ia/ia_loader_ctrl.sv').read_text()
header = loader.split(') (', 1)[1].split('\n);', 1)[0]
header = re.sub(r'/\*.*?\*/|//[^\n]*', '', header, flags=re.S)
entries, start, depth = [], 0, 0
for index, char in enumerate(header):
    if char in '([{': depth += 1
    elif char in ')]}': depth -= 1
    elif char == ',' and depth == 0:
        entries.append(header[start:index]); start = index + 1
entries.append(header[start:])
ports = []
for entry in entries:
    entry = re.split(r'(?<![<>=!])=(?!=)', entry, maxsplit=1)[0].strip()
    match = re.fullmatch(r'(input|output)\s+(.*?)\b([A-Za-z_]\w*)\s*((?:\[[^\]]*\]\s*)*)', entry, flags=re.S)
    if not match: raise RuntimeError('unparsed port: '+entry)
    ports.append(match.groups())
if sum(port[0] == 'output' for port in ports) != 53:
    raise RuntimeError('ia_loader 公开输出数量已变化，请重新核对比较范围')
params = re.findall(r'(?<!local)parameter\s+(?:int\s+unsigned|int|bit|integer)\s+(\w+)\s*=', loader[:loader.index(') (')])
reference = re.sub(r'\bmodule\s+ia_loader\b', 'module ia_loader_reference', loader, count=1)
(out/'ia_loader_reference.sv').write_text(reference)
(out/'ia_loader_ctrl_candidate.sv').write_text(re.sub(r'\bia_row_step_register\b', 'ia_row_step_register_candidate',
    re.sub(r'\bmodule\s+ia_loader_ctrl\b', 'module ia_loader_ctrl_candidate', ctrl, count=1)))
candidate = re.sub(r'\bia_loader_ctrl\b', 'ia_loader_ctrl_candidate', loader)
lines = []
for direction, dtype, name, dims in ports:
    if direction == 'output': lines.append(f'  {dtype} ref_{name} {dims};\n')
lines.append('  ia_loader_reference #(\n'+',\n'.join(f'    .{name}({name})' for name in params)+ '\n  ) compare_reference (\n')
lines.append(',\n'.join(f'    .{name}({"ref_" if direction=="output" else ""}{name})' for direction, _, name, _ in ports))
lines.append('\n  );\n  always @(posedge clk) begin\n    if (rst_n) begin\n')
for direction, _, name, dims in ports:
    if direction != 'output': continue
    if dims:
        d = re.fullmatch(r'\[([^\]]+)\]', dims).group(1)
        a, b = d.split(':') if ':' in d else ('0', f'({d})-1')
        lines.append(f'      for (int j={a};j<=({b});j++) if ({name}[j] !== ref_{name}[j]) $fatal(1,"LOADER_MISMATCH {name}");\n')
    else:
        lines.append(f'      if ({name} !== ref_{name}) $fatal(1,"LOADER_MISMATCH {name}");\n')
lines.append('    end\n  end\n')
if candidate.count('\nendmodule') != 1: raise RuntimeError('loader endmodule count')
(out/'ia_loader_candidate.sv').write_text(candidate.replace('\nendmodule','\n'+''.join(lines)+'endmodule'))
bench = (root/'verif/ia/cases/ia_compact/loader_tb.sv').read_text()
marker = '        .*, .ext_dma_is_write(), .ext_dma_linear_read_mode(),'
if bench.count(marker) != 1: raise RuntimeError('无法定位加载器测试台连接')
bench = bench.replace(marker,
    '''        .*, .ext_dma_is_write(), .ext_dma_linear_read_mode(),
        .i_coord_hint_ready(1'b0), .i_coord_hint_ready_early(1'b0),
        .i_coord_final_ready(1'b0), .i_coord_abort(1'b0),
        .o_coord_hint_valid(), .o_coord_hint_id(), .o_coord_hint_config(),
        .o_coord_hint_p0(), .o_coord_hint_q0(), .o_coord_final_valid(),
        .o_coord_final_id(), .o_coord_final_config(), .o_coord_final_fields(),
        .o_coord_cancel_valid(), .o_coord_cancel_id(), .o_coord_cancel_config(), .o_coord_cancel_all(),''')
(out/'loader_tb.sv').write_text(bench)
sys.path.insert(0,str(root/'scripts/rtl'))
from source_files import with_dependencies
sources = [out/'ia_loader_candidate.sv', out/'ia_loader_reference.sv', out/'ia_loader_ctrl_candidate.sv',
           Path(__file__).resolve().parent/'row_step_candidate.sv', out/'loader_tb.sv',
           root/'verif/support/models/ia_shared_ram_model.sv']
sources = with_dependencies(sources,root)
(out/'sources.txt').write_text(''.join(str(p)+'\n' for p in sources))
print('outputs',sum(p[0]=='output' for p in ports),'sources',len(sources))
