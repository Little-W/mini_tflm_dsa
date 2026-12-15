#!/usr/bin/env python3
"""比较完整请求流水级的状态、公开输出及六输入字段写入许可。"""
from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path
import re
import runpy
import shlex
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
PROFILES = [
    dict(p_size=8, p_word_shift=3, p_response_depth=2, p_registered=1, p_lookahead=1),
    dict(p_size=16, p_word_shift=4, p_response_depth=2, p_registered=1, p_lookahead=1),
    dict(p_size=32, p_word_shift=5, p_response_depth=4, p_registered=1, p_lookahead=1),
    dict(p_size=16, p_word_shift=4, p_response_depth=2, p_registered=1, p_lookahead=0),
    dict(p_size=16, p_word_shift=4, p_response_depth=2, p_registered=0, p_lookahead=1),
    dict(p_size=16, p_word_shift=4, p_response_depth=1, p_registered=1, p_lookahead=1),
    dict(p_size=16, p_word_shift=3, p_response_depth=2, p_registered=1, p_lookahead=1),
    dict(p_size=16, p_word_shift=4, p_response_depth=2, p_registered=1, p_lookahead=1,
         p_count_width=6),
]
STATE = [
    ('o_pending', 1), ('o_preview_valid', 1), ('o_address', 32), ('o_index_valid', 1),
    ('o_geometry', 1), ('o_event_first', 1), ('o_epoch', 32), ('o_y', 16), ('o_progress', 32),
    ('u_request_index_register.pixel_q', 32), ('u_request_index_register.reference_q', 32),
    ('u_request_index_register.known_q', 1), ('u_request_index_register.shift_q', 5),
    ('u_lookahead.active_q', 1), ('u_lookahead.issued_row_q', 'count'),
    ('u_lookahead.following_input_x', 17), ('u_lookahead.following_output_x', 17),
]


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def execute(command, log):
    with log.open('w') as stream:
        subprocess.run(list(map(str, command)), stdout=stream, stderr=subprocess.STDOUT,
                       cwd=ROOT, check=True, timeout=240)


def reference_pipeline(out):
    """为默认关闭的提前读取输入补齐参考端口，参考状态和输出表达式保持完整。"""
    original = HERE / 'reference/conv_im2col_request_pipeline_reference.sv'
    header = (ROOT / 'rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_pipeline.sv').read_text().split(');', 1)[0]
    additions = []
    for name in ('i_wait', 'i_future', 'i_advance'):
        match = re.search(r'^\s*input wire [^\n]*\b' + name + r',?\s*//[^\n]*$', header, re.M)
        if match is not None:
            additions.append(match.group(0).lstrip('\n'))
    if not additions:
        return original
    text = original.read_text()
    anchor = '  input wire logic i_stream,'
    assert text.count(anchor) == 1
    result = out / original.name
    result.write_text(text.replace(anchor, '\n'.join(additions) + '\n' + anchor))
    return result


def proof(out, sources, parameters, mode):
    name = mode + '_' + '_'.join(str(value) for value in parameters.values())
    flags = ['-DSYNTHESIS=1', '-DXILINX_FPGA=1'] if mode == 'fpga' else ['-USYNTHESIS', '-UXILINX_FPGA']
    options = flags + [f'-G{key}={value}' for key, value in parameters.items()]
    options += list(map(str, sources))
    commands = []
    for label, top in [('reference', 'conv_im2col_request_pipeline_reference'),
                       ('current', 'conv_im2col_request_pipeline')]:
        commands += ['read_slang --top ' + top + ' ' + shlex.join(options),
                     'setattr -mod -unset keep_hierarchy', 'setattr -unset keep_hierarchy',
                     'prep -top ' + top + ' -flatten', 'async2sync', 'opt -full',
                     'rename -top ' + label, 'design -stash ' + label]
    commands += ['design -copy-from reference -as reference reference',
                 'design -copy-from current -as current current',
                 'equiv_make reference current proof', 'hierarchy -top proof',
                 'opt -full', 'equiv_simple -seq 1', 'equiv_induct -seq 3',
                 'equiv_simple -seq 1', 'opt_clean', 'equiv_status -assert']
    script, log = out / (name + '.ys'), out / (name + '.log')
    script.write_text('\n'.join(commands) + '\n')
    execute([sys.executable, ROOT / 'scripts/fpga/open_fpga_synth.py', '--worker', script], log)
    counts = re.findall(r'Found (\d+) \$equiv cells', log.read_text())
    assert counts and 'Equivalence successfully proven!' in log.read_text()
    result = dict(mode=mode, parameters=parameters, passed=True, compared_bits=int(counts[-1]),
                  log_sha256=digest(log))
    print('REQUEST_WRITE_FORMAL_PASS ' + name, flush=True)
    return result


def port_widths(out, sources, parameters, index):
    path, script = out / f'ports_{index}.json', out / f'ports_{index}.ys'
    options = [f'-G{key}={value}' for key, value in parameters.items()] + list(map(str, sources))
    script.write_text('read_slang --top conv_im2col_request_pipeline ' + shlex.join(options) +
                      '\nwrite_json ' + str(path) + '\n')
    execute([sys.executable, ROOT / 'scripts/fpga/open_fpga_synth.py', '--worker', script],
            out / f'ports_{index}.log')
    ports = json.loads(path.read_text())['modules']['conv_im2col_request_pipeline']['ports']
    inputs = {name: len(port['bits']) for name, port in ports.items()
              if port['direction'] == 'input' and name not in ('i_clk', 'i_rst_n')}
    outputs = {name: len(port['bits']) for name, port in ports.items() if port['direction'] == 'output'}
    assert all(inputs.values()) and all(outputs.values())
    return inputs, outputs


def bench(inputs, outputs, parameters):
    width = sum(inputs.values())
    count_width = inputs['i_row']
    state_width = sum(count_width if width == 'count' else width for _, width in STATE)
    declarations = '\n'.join(
        'conv_im2col_pkg::conv_cfg_t ' + name + ';' if name == 'i_configuration'
        else f'logic [{width-1}:0] {name};' for name, width in inputs.items())
    connections = ','.join('.' + name + '(' + name + ')' for name in inputs)
    options = ','.join('.' + key + '(' + str(value) + ')' for key, value in parameters.items())
    instances = []
    for label, top in [('actual', 'conv_im2col_request_pipeline'),
                       ('expected', 'conv_im2col_request_pipeline_reference')]:
        declarations += '\n' + '\n'.join(
            f'wire [{width-1}:0] {label}_{name};' for name, width in outputs.items())
        fields = ','.join('.' + name + '(' + label + '_' + name + ')' for name in outputs)
        instances.append(top + ' #(' + options + ') u_' + label +
                         '(.i_clk(clk),.i_rst_n(rst_n),' + connections + ',' + fields + ');')
    inputs_vector = '{' + ','.join(inputs) + '}'
    state_vectors = {label: '{' + ','.join('u_' + label + '.' + name for name, _ in STATE) + '}'
                     for label in ('actual', 'expected')}
    output_vectors = {label: '{' + ','.join(label + '_' + name for name in outputs) + '}'
                      for label in ('actual', 'expected')}
    word_bytes = 1 << parameters['p_word_shift']
    enabled = parameters['p_registered'] and parameters['p_lookahead'] and parameters['p_response_depth'] > 1
    return f'''`timescale 1ns/1ps
module tb;
localparam integer W={width},S={state_width};
logic clk=0,rst_n=1;
{declarations}
logic [W-1:0] stimulus;
logic [S-1:0] state_stimulus;
bit [W-1:0] seen_zero='0,seen_one='0,seen_x='0,seen_z='0;
bit [S-1:0] state_zero='0,state_one='0,state_x='0,state_z='0;
int unsigned random_state=32'h74b93d15;
integer checks=0,issues=0,metadata_writes=0,captures=0;
{' '.join(instances)}
function automatic int unsigned random_word;
  random_state^=random_state<<13;random_state^=random_state>>17;random_state^=random_state<<5;
  return random_state;
endfunction
function automatic logic value4(input integer value);
  case(value)0:value4=0;1:value4=1;2:value4=1'bx;default:value4=1'bz;endcase
endfunction
task automatic prepare(input integer kind);
  for(integer b=0;b<W;b++)stimulus[b]=1'(random_word());
  {inputs_vector}=stimulus;
  if(kind<4)begin
    i_configure=0;i_error=0;i_response_failure=0;i_tile_commit=0;
    i_configuration='0;i_configuration.input_c=16'd{word_bytes};
    i_configuration.group_c=16'd{word_bytes};i_configuration.stride_w=1;
    i_configuration.input_w=64;i_configuration.output_w=64;
    i_stream=1;i_row_eligible=1;i_row_wrap=0;i_narrow=0;i_past_active=0;
    i_column=0;i_columns={word_bytes};i_active_columns={word_bytes};
    i_channel=0;i_initial_channel=0;i_rows={parameters['p_size']};
    i_row=1;i_next_row=2;i_next_input_x=2;i_output_x=1;
    i_cache_ready=1;i_cancel=0;i_request_valid=1;
    if(kind==1)i_cache_ready=0;
    if(kind==2)i_tile_commit=1;
    if(kind==3)i_configure=1;
  end
  stimulus={inputs_vector};
endtask
task automatic compare;
  if({output_vectors['actual']} !== {output_vectors['expected']})
    $fatal(1,"REQUEST_WRITE_OUTPUT sample=%0d",checks);
  if({state_vectors['actual']} !== {state_vectors['expected']})
    $fatal(1,"REQUEST_WRITE_STATE sample=%0d",checks);
endtask
task automatic check;
  {inputs_vector}=stimulus;
  #1;compare();
  if(u_actual.lookahead_issue===1'b1)issues++;
  if(u_actual.metadata_write===1'b1)metadata_writes++;
  if(actual_o_capture_ready===1'b1)captures++;
  clk=1;#1;compare();clk=0;#1;
  for(integer b=0;b<W;b++)case(stimulus[b])
    1'b0:seen_zero[b]=1;1'b1:seen_one[b]=1;1'bx:seen_x[b]=1;1'bz:seen_z[b]=1;
  endcase
  checks++;
endtask
initial begin
  if($bits({inputs_vector})!=W || $bits({state_vectors['actual']})!=S)
    $fatal(1,"REQUEST_WRITE_EXPLICIT_WIDTH");
  stimulus='0;{inputs_vector}=stimulus;rst_n=0;#1;clk=1;#1;clk=0;rst_n=1;
  for(integer kind=0;kind<6;kind++)for(integer b=0;b<W;b++)for(integer v=0;v<4;v++)begin
    prepare(kind);stimulus[b]=value4(v);check();
  end
  for(integer sample=0;sample<8192;sample++)begin
    prepare(sample%6);
    for(integer b=0;b<W;b++)if((random_word()&15)==0)stimulus[b]=value4(2+(random_word()&1));
    for(integer b=0;b<S;b++)state_stimulus[b]=value4(random_word()&3);
    {state_vectors['actual']}=state_stimulus;
    {state_vectors['expected']}=state_stimulus;
    for(integer b=0;b<S;b++)case(state_stimulus[b])
      1'b0:state_zero[b]=1;1'b1:state_one[b]=1;1'bx:state_x[b]=1;1'bz:state_z[b]=1;
    endcase
    check();
  end
  if(!(&seen_zero) || !(&seen_one) || !(&seen_x) || !(&seen_z) ||
     !(&state_zero) || !(&state_one) || !(&state_x) || !(&state_z))
    $fatal(1,"REQUEST_WRITE_FOUR_STATE_COVERAGE");
  if(captures==0 || metadata_writes==0 || ({int(enabled)} && issues==0))
    $fatal(1,"REQUEST_WRITE_EVENT_COVERAGE");
  $display("REQUEST_WRITE_FOUR_STATE_PASS checks=%0d input_bits=%0d state_bits=%0d issues=%0d captures=%0d metadata_writes=%0d",
    checks,W,S,issues,captures,metadata_writes);
  $finish;
end
endmodule
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--profile-index', type=int, action='append', choices=range(len(PROFILES)))
    parser.add_argument('--jobs', type=int, default=1, choices=(1, 2, 3))
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    resolve = runpy.run_path(str(ROOT / 'scripts/rtl/source_files.py'))['with_dependencies']
    sources = resolve([ROOT / 'rtl/npu/conv/im2col/conv_im2col_pkg.sv',
                       ROOT / 'rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_pipeline.sv',
                       reference_pipeline(out),
                       HERE / 'reference/conv_im2col_row_lookahead_reference.sv',
                       HERE / 'reference/conv_im2col_request_payload_reference.sv'], ROOT)
    hashes = {str(path): digest(path) for path in sources}
    report = dict(input_constraints=[], compared='complete public outputs and all stored state',
                  source_sha256=hashes, formal=[], four_state=[])
    def check_profile(item):
        index, parameters = item
        result = dict(formal=[], four_state=[])
        for mode in ('generic', 'fpga'):
            result['formal'].append(proof(out, sources, parameters, mode))
        inputs, outputs = port_widths(out, sources, parameters, index)
        path = out / f'tb_{index}.sv'
        path.write_text(bench(inputs, outputs, parameters))
        for mode, flags in [('generic', []), ('fpga', ['-DXILINX_FPGA=1']),
                            ('synthesis', ['-DSYNTHESIS=1', '-DXILINX_FPGA=1'])]:
            name = f'{mode}_{index}'
            executable, log = out / (name + '.vvp'), out / (name + '_four_state.log')
            execute(['iverilog', '-g2012', *flags, '-s', 'tb', '-o', executable, *sources, path],
                    out / (name + '_compile.log'))
            execute(['vvp', executable], log)
            assert 'REQUEST_WRITE_FOUR_STATE_PASS' in log.read_text()
            values = {key: int(value) for key, value in re.findall(r'(\w+)=(\d+)', log.read_text())}
            result['four_state'].append(dict(mode=mode, parameters=parameters, passed=True,
                **values, every_input_and_state_bit_all_four_states=True, log_sha256=digest(log)))
            print('REQUEST_WRITE_FOUR_STATE_PASS ' + name, flush=True)
        return result
    profiles = [(index, parameters) for index, parameters in enumerate(PROFILES)
                if args.profile_index is None or index in args.profile_index]
    with ThreadPoolExecutor(max_workers=args.jobs) as executor:
        for result in executor.map(check_profile, profiles):
            report['formal'].extend(result['formal'])
            report['four_state'].extend(result['four_state'])
    assert all(digest(path) == value for path, value in hashes.items())
    report['passed'] = True
    (out / 'summary.json').write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')


if __name__ == '__main__':
    main()
