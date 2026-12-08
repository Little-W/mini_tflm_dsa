#!/usr/bin/env python3
"""Compare task-configuration outputs under the top-level start handshake."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory, tool_environment


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def prepare_bench(original, candidate, out):
    pattern = r'module\s+\w+\s*#\((.*?)\)\s*\((.*?)\n\);'
    clean = lambda text: re.sub(r'//[^\n]*|/\*.*?\*/', '', text, flags=re.S)
    reference_params, reference_header = re.search(pattern, clean(original.read_text()), re.S).groups()
    candidate_params, candidate_header = re.search(pattern, clean(candidate.read_text()), re.S).groups()
    if re.sub(r'\s+', '', reference_header) != re.sub(r'\s+', '', candidate_header) or reference_params != candidate_params:
        raise RuntimeError('parameter or port declaration differs')
    port_pattern = r'\b(input|output)\s+(?:wire\s+)?((?:logic|\w+::\w+)(?:\s+signed)?(?:\s*\[[^\]]+\])*)\s+(\w+)\s*((?:\[[^\]]+\]\s*)*)(?:,|$)'
    ports = list(re.findall(port_pattern, reference_header.strip(), re.S))
    if len(ports) != len(re.findall(r'\b(?:input|output)\b', reference_header)):
        raise RuntimeError('some ports were not parsed')
    names = re.findall(r'(?<!local)parameter\s+(?:int\s+unsigned|bit)\s+(\w+)', reference_params)
    bench_params = reference_params
    production_overrides = {'p_dim_count_width': 29, 'p_ia_compact_enable': 0,
                            'p_ia_reuse_num_max': 16, 'p_ia_reuse_w': 5,
                            'p_is_bias_valid_w': 9, 'p_ps_required_width': 14,
                            'p_ps_row_count_width': 9}
    for name, value in production_overrides.items():
        bench_params, count = re.subn(r'(parameter\s+int\s+unsigned\s+' + name + r'\s*=\s*)[^,]+',
                                      lambda match: match.group(1) + str(value), bench_params)
        if count != 1:
            raise RuntimeError('missing parameter '+name)
    lines = ['`timescale 1ns/1ps\nmodule tb_task_cfg_mulshare #(\n', bench_params, ') ();\n',
             'integer seed=32\'h19fa21b3, cycle=0, bit_index;\n',
             'integer starts=0, stage0_count=0, stage1_count=0, stalls=0, resets=0, checks=0, unknowns=0, holds=0;\n',
             'logic stage1_before, hold_before; logic [127:0] old_shared;\n']
    for direction, dtype, name, dims in ports:
        if direction == 'input':
            lines.append(f'{dtype} {name} {dims};\n')
        else:
            lines.append(f'wire {dtype} reference_{name} {dims};\nwire {dtype} candidate_{name} {dims};\n')
    params = ', '.join(f'.{name}({name})' for name in names)
    for inst, module, prefix in [('reference_dut', 'npu_task_configuration', 'reference_'),
                                 ('candidate_dut', 'npu_task_configuration_candidate', 'candidate_')]:
        lines.append(f'{module} #({params}) {inst} (\n')
        lines.append(',\n'.join(f'.{name}({prefix + name if direction == "output" else name})'
                                for direction, _, name, _ in ports))
        lines.append('\n);\n')
    lines.append('task automatic random_configuration; begin\n')
    for direction, dtype, name, _ in ports:
        if direction == 'input' and name not in ('clk', 'rst_n', 'i_cfg_start_event', 'i_ctrl_sa_ready',
                                                 'i_frame_scheduler_ready', 'i_vector_start_fire'):
            if dtype.strip() == 'logic':
                lines.append(f'{name} = 1\'($random(seed));\n')
            else:
                lines.append(f'{name}=\'0; for(bit_index=0;bit_index<$bits({name});bit_index+=32) '
                             f'{name}=({name}<<32)|$bits({name})\'($unsigned($random(seed)));\n')
    lines.append('''
    case(starts%8)
      0: begin i_n=0; i_m=0; end
      1: begin i_n=32'hffffffff; i_m=32'hffffffff; end
      2: begin i_n=32'h00010001; i_m=32'hffff0001; end
      3: begin i_n=32'h80000000; i_m=32'h00010000; end
      default: begin end
    endcase
`ifndef VERILATOR
    case(starts%16)
      0: begin i_n[starts%32]=1'bx; unknowns++; end
      1: begin i_m[starts%32]=1'bz; unknowns++; end
      2: begin i_conv_cfg_q.input_c[starts%16]=1'bx; unknowns++; end
      3: begin i_conv_cfg_q.group_c[starts%16]=1'bz; unknowns++; end
      4: begin i_conv_cfg_q.input_h[starts%16]=1'bx; unknowns++; end
      default: begin end
    endcase
`endif
  end endtask
  task automatic compare_outputs; begin
''')
    output_count = 0
    for direction, _, name, dims in ports:
        if direction != 'output':
            continue
        output_count += 1
        suffix = ''
        for index, dimension in enumerate(re.findall(r'\[([^\]]+)\]', dims)):
            if ':' in dimension:
                lo, hi = dimension.split(':')
                limit = f'({hi})+1'
            else:
                lo, limit = '0', dimension
            lines.append(f'for(integer j{index}={lo};j{index}<{limit};j{index}++)\n')
            suffix += f'[j{index}]'
        lines.append(f'if(reference_{name}{suffix} !== candidate_{name}{suffix}) '
                     f'$fatal(1,"OUTPUT_MISMATCH cycle=%0d port={name}",cycle);\n')
    lines.append('''checks++; end endtask
  initial begin
    clk=0; rst_n=0; i_cfg_start_event=0; i_ctrl_sa_ready=0;
    i_frame_scheduler_ready=0; i_vector_start_fire=0;
    random_configuration();
    for(cycle=0;cycle<50000;cycle++) begin
      #1; clk=0; rst_n=(cycle%997 != 0) && cycle>2;
      i_ctrl_sa_ready=($unsigned($random(seed))%5!=0);
      i_frame_scheduler_ready=($unsigned($random(seed))%5!=0);
      i_vector_start_fire=0;
      i_cfg_start_event=0;
      if(rst_n && reference_o_cfg_valid_q==0 && i_ctrl_sa_ready && i_frame_scheduler_ready && cycle%3!=0) begin
        random_configuration(); i_cfg_start_event=1; starts++;
      end
      #1; compare_outputs();
      if(rst_n && !$onehot0(reference_o_cfg_valid_q)) $fatal(1,"PHASE_OVERLAP cycle=%0d",cycle);
      if(i_cfg_start_event && reference_o_cfg_valid_q!=0) $fatal(1,"ILLEGAL_START cycle=%0d",cycle);
      if(!rst_n) resets++;
      if(reference_o_cfg_valid_q[0]) stage0_count++;
      stage1_before=reference_o_cfg_valid_q[1];
      hold_before=!(reference_o_cfg_valid_q[0] || reference_o_cfg_valid_q[1]);
      old_shared={candidate_dut.shared_product_q[0],candidate_dut.shared_product_q[1],candidate_dut.shared_product_q[2],candidate_dut.shared_product_q[3]};
      if(stage1_before) begin
        stage1_count++;
        if({reference_dut.rhs_product_ll,reference_dut.rhs_product_lh,reference_dut.rhs_product_hl,reference_dut.rhs_product_hh} !==
           {candidate_dut.shared_product_q[0],candidate_dut.shared_product_q[1],candidate_dut.shared_product_q[2],candidate_dut.shared_product_q[3]})
          $fatal(1,"OLD_PRODUCT_MISMATCH cycle=%0d",cycle);
      end
      if(reference_o_cfg_valid_q[2] && (!i_ctrl_sa_ready || !i_frame_scheduler_ready)) stalls++;
      #1; clk=1; #1; compare_outputs();
      if(hold_before) begin
        holds++;
        if(old_shared !== {candidate_dut.shared_product_q[0],candidate_dut.shared_product_q[1],candidate_dut.shared_product_q[2],candidate_dut.shared_product_q[3]})
          $fatal(1,"PRODUCT_HOLD_MISMATCH cycle=%0d",cycle);
      end
      if(stage1_before) begin
        if({reference_dut.conv_input_low,reference_dut.conv_input_high,reference_dut.conv_kernel_low,reference_dut.conv_kernel_high} !==
           {candidate_dut.shared_product_q[0],candidate_dut.shared_product_q[1],candidate_dut.shared_product_q[2],candidate_dut.shared_product_q[3]})
          $fatal(1,"NEW_PRODUCT_MISMATCH cycle=%0d",cycle);
      end
    end
    if(starts<500 || stage0_count<500 || stage1_count<500 || stalls<100 || resets<10 || holds<500)
      $fatal(1,"INSUFFICIENT_COVERAGE starts=%0d stage0=%0d stage1=%0d stalls=%0d resets=%0d",starts,stage0_count,stage1_count,stalls,resets);
''')
    lines.append(f'$display("TASK_MULSHARE_PASS cycles=%0d checks=%0d output_ports={output_count} starts=%0d stage0=%0d stage1=%0d stalls=%0d resets=%0d unknowns=%0d holds=%0d",cycle,checks,starts,stage0_count,stage1_count,stalls,resets,unknowns,holds);\n')
    lines.append('$finish; end\nendmodule\n')
    path = out / 'tb_task_cfg_mulshare.sv'
    path.write_text(''.join(lines))
    return path, output_count


def execute(command, out, name, env):
    command = list(map(str, command))
    result = subprocess.run(command, cwd=out, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, errors='replace', timeout=1800)
    (out / name).write_text('COMMAND: ' + json.dumps(command) + '\n' + result.stdout)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--backend', choices=('vcs', 'verilator'), required=True)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--verilator', default='verilator')
    parser.add_argument('--vcs', default='vcs')
    parser.add_argument('--synthesis-sim', action='store_true')
    args = parser.parse_args()
    out = resolve_build_directory(args.out)
    if out == (ROOT/'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
        parser.error('output must be an empty directory under build')
    tool = shutil.which(args.vcs if args.backend == 'vcs' else args.verilator)
    if not tool:
        parser.error('simulator not found')
    tool = str(Path(tool).resolve())
    out.mkdir(parents=True, exist_ok=True)
    env = tool_environment(out)
    original = ROOT/'rtl/npu/top/npu_task_configuration.sv'
    candidate = HERE/'npu_task_configuration_candidate.sv'
    bench, output_count = prepare_bench(original, candidate, out)
    sys.path.insert(0, str(ROOT/'scripts/rtl'))
    from source_files import with_dependencies, input_files
    sources = with_dependencies([original, candidate, bench], ROOT)
    inputs = input_files(sources, ROOT, [ROOT/'include']) + [Path(__file__).resolve(), Path(tool)]
    runner = ROOT/'veri/sim/run_simv_lxc.sh'
    if args.backend == 'vcs':
        inputs.append(runner)
    before = {str(path): digest(path) for path in inputs}
    defines = ['GEMMORA_PS_POOL_BYTES=49152', 'GEMMORA_PS_FORCE_RAW=1', 'GEMPACT_PS_COMPRESS=1']
    if args.synthesis_sim:
        defines.extend(['SYNTHESIS=1', 'XILINX_FPGA=1'])
    if args.backend == 'vcs':
        env['VCS'] = tool
        command = [tool, '-full64', '-sverilog', '-timescale=1ns/1ps', '-top', 'tb_task_cfg_mulshare',
                   *['+define+'+item for item in defines], '-o', out/'simv', *sources]
        simulation = ['bash', runner, out/'simv']
    else:
        command = [tool, '--binary', '--timing', '--assert', '--timescale', '1ns/1ps',
                   '--top-module', 'tb_task_cfg_mulshare', *['-D'+item for item in defines],
                   '--Mdir', out/'obj', '-j', '1', *sources]
        simulation = [out/'obj/Vtb_task_cfg_mulshare']
    built = execute(command, out, 'compile.log', env)
    result = execute(simulation, out, 'run.log', env) if built.returncode == 0 else None
    text = result.stdout if result else ''
    matches = re.findall(r'^TASK_MULSHARE_PASS .+$', text, re.M)
    unchanged = all(path.is_file() and digest(path) == before[str(path)] for path in inputs)
    passed = built.returncode == 0 and result is not None and result.returncode == 0 and len(matches) == 1 and unchanged
    report = {'passed': passed, 'backend': args.backend, 'synthesis_sim': args.synthesis_sim,
              'output_ports': output_count, 'result': matches,
              'build_returncode': built.returncode, 'run_returncode': result.returncode if result else None,
              'source_sha256': before, 'sources_unchanged': unchanged}
    (out/'summary.json').write_text(json.dumps(report, indent=2)+'\n')
    print(json.dumps({'passed': passed, 'backend': args.backend, 'result': matches}), flush=True)
    return 0 if passed else 1


if __name__ == '__main__':
    raise SystemExit(main())
