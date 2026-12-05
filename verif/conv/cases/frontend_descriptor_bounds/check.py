#!/usr/bin/env python3
"""检查描述符范围和保存位置比较的完整输出、保存状态及四态输入覆盖。"""
import argparse
import hashlib
import json
from pathlib import Path
import runpy
import shlex
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT / 'test/frontend_pipeline'))
import four_state_coverage as coverage


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def cases():
    for width in (1, 4, 5, 6, 16, 31, 32, 33):
        yield dict(name=f'extent_{width}', module='conv_descriptor_extent',
            parameters={'p_rw': width}, ports=[('i_tile_p0',32),('i_tile_q0',32),
            ('i_tile_rows',width),('i_reduction_len',32),('i_position_count',32),
            ('i_position_high_minus_one_q',32-min(width,31))],
            outputs=[('o_tile_rows_in_range',1),('o_tile_q_before_end',1)], sequential=False)
    for width in (1, 5, 6, 16):
        yield dict(name=f'position_{width}', module='conv_descriptor_position',
            parameters={'p_count_width':width}, ports=[('rst_n',1),('i_configure',1),
            ('i_commit',1),('i_invalid',1),('i_commit_position',32),('i_commit_rows',width),
            ('i_position',32),('i_rows',width),('i_target',32)],
            outputs=[('o_equal',1)], sequential=True)


def module_text(case):
    ports = ['input logic clk'] if case['sequential'] else []
    ports += [f'input logic [{width-1}:0] {name}' for name,width in case['ports']]
    result = 'module comparison(\n'+',\n'.join(ports)+',\noutput logic equivalent);\n'
    connections = ['.clk'] if case['sequential'] else []
    connections += ['.'+name for name,_ in case['ports']]
    parameters = ','.join(f'.{name}({value})' for name,value in case['parameters'].items())
    for side,suffix in (('actual',''),('reference','_reference')):
        result += '\n'.join(f'logic [{width-1}:0] {side}_{name};' for name,width in case['outputs'])+'\n'
        output_connections = [f'.{name}({side}_{name})' for name,_ in case['outputs']]
        result += f'{case["module"]}{suffix} #({parameters}) u_{side}('+','.join(connections+output_connections)+');\n'
    comparisons = [f'(actual_{name}===reference_{name})' for name,_ in case['outputs']]
    if case['sequential']:
        comparisons.append('(u_actual.position_end===u_reference.position_end)')
    return result+'assign equivalent='+' && '.join(comparisons)+';\nendmodule\n'


def testbench(case):
    width = sum(width for _,width in case['ports'])
    names = ','.join(name for name,_ in case['ports'])
    text = 'module tb;\nlogic clk=0,equivalent;\n'
    text += '\n'.join(f'logic [{bits-1}:0] {name};' for name,bits in case['ports'])+'\n'
    text += f'logic [{width-1}:0] stimulus;\nassign {{{names}}}=stimulus;\n'
    text += ('comparison dut('+('.clk,' if case['sequential'] else '')+
        ','.join('.'+name for name,_ in case['ports'])+',.equivalent);\n')
    text += '''integer rng=32'h64af193d;
integer comparisons=0;
function automatic integer random_word;
 rng=rng^(rng<<13);rng=rng^(rng>>17);rng=rng^(rng<<5);return rng;
endfunction
'''+coverage.declarations(width)+'\ninitial begin\n'+coverage.initialize(width,names)
    text += "stimulus='0;#1;clk=1;#1;clk=0;\n"
    text += f'''for(integer sample=0;sample<8192;sample++)begin
 for(integer bit_index=0;bit_index<{width};bit_index++)stimulus[bit_index]=1'(random_word());
 case(sample%16)
  0:stimulus='0;1:stimulus='1;2:stimulus='x;3:stimulus='z;
  4,5:stimulus[sample%{width}]=1'bx;
  6,7:stimulus[sample%{width}]=1'bz;
  default:begin end
 endcase
 #1;
 if(equivalent!==1'b1)$fatal(1,"Descriptor comparison input=%h sample=%0d before edge",stimulus,sample);
 comparisons++;
'''+coverage.sample(width)
    if case['sequential']:
        text += '''clk=1;#1;
 if(equivalent!==1'b1)$fatal(1,"Descriptor comparison input=%h sample=%0d after edge",stimulus,sample);
 comparisons++;clk=0;
'''
    text += 'end\n'+coverage.finish(width)
    return text+'$display("DESCRIPTOR_BOUNDS_PASS comparisons=%0d",comparisons);$finish;\nend\nendmodule\n'


def execute(command, path):
    with path.open('w') as output:
        subprocess.run(list(map(str,command)),cwd=ROOT,stdout=output,stderr=subprocess.STDOUT,
                       check=True,timeout=240)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path,required=True)
    args=parser.parse_args()
    out=args.out.resolve();out.mkdir(parents=True,exist_ok=True)
    resolve=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))['with_dependencies']
    records=[];hashes={}
    for case in cases():
        folder=out/case['name'];folder.mkdir(exist_ok=True)
        source=folder/'comparison.sv';source.write_text(module_text(case))
        bench=folder/'tb.sv';bench.write_text(testbench(case))
        sources=resolve([source,HERE/'reference'/(case['module']+'_reference.sv')],ROOT)
        hashes.update({str(path.relative_to(ROOT)):digest(path) for path in sources if path.is_relative_to(ROOT)})
        for mode,defines in (('generic',[]),('synthesis',['-DSYNTHESIS=1'])):
            script=folder/(mode+'.ys')
            script.write_text(shlex.join(['read_slang','--top','comparison',*defines,*map(str,sources)])+'\n'
                'setattr -mod -unset keep_hierarchy\nsetattr -unset keep_hierarchy\n'
                'prep -top comparison -flatten\ncheck -assert\n'+
                ('async2sync\ndffunmap\nsat -verify -seq 2 -tempinduct -maxsteps 8 -set-init-zero -prove equivalent 1\n'
                 if case['sequential'] else 'sat -verify -prove equivalent 1\n'))
            formal_log=folder/(mode+'_formal.log')
            execute([sys.executable,ROOT/'scripts/fpga/open_fpga_synth.py','--worker',script],formal_log)
            binary=folder/(mode+'.vvp')
            execute(['iverilog','-g2012',*defines,'-s','tb','-o',binary,*sources,bench],folder/(mode+'_build.log'))
            run_log=folder/(mode+'_four_state.log')
            execute(['vvp',binary],run_log)
            if 'DESCRIPTOR_BOUNDS_PASS' not in run_log.read_text():
                raise RuntimeError(str(run_log))
            record=dict(name=case['name'],mode=mode,formal_passed=True,
                four_state_comparisons=8192*(2 if case['sequential'] else 1),
                coverage=coverage.result(run_log,dict(case['ports'])),
                formal_log_sha256=digest(formal_log),four_state_log_sha256=digest(run_log))
            records.append(record)
            print('DESCRIPTOR_BOUNDS_PASS',case['name'],mode,flush=True)
    if any(digest(ROOT/name)!=expected for name,expected in hashes.items()):
        raise RuntimeError('验证期间源文件发生变化')
    report=dict(passed=True,reference_revision='a7bb9221',source_sha256=hashes,cases=records,
        formal_checks=len(records),four_state_comparisons=sum(row['four_state_comparisons'] for row in records),
        initial_state='Position comparison registers start at reset values; all subsequent inputs are unrestricted.',
        scope='All public outputs and the complete saved position; independent high-limit-minus-one input.')
    (out/'summary.json').write_text(json.dumps(report,ensure_ascii=False,indent=2)+'\n')
    print(json.dumps({key:report[key] for key in ('passed','formal_checks','four_state_comparisons')}))


if __name__=='__main__':
    main()
