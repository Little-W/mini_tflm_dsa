#!/usr/bin/env python3
"""从完整参考与生产缓存中提取最终元数据事件，比较二态与四态行为。"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import shlex
import subprocess
import sys

sys.dont_write_bytecode=True
ROOT=Path(__file__).resolve().parents[2]
HERE=Path(__file__).resolve().parent
parser=argparse.ArgumentParser(description=__doc__)
parser.add_argument('--out',type=Path,required=True)
args=parser.parse_args()
RESULTS=args.out.resolve();RESULTS.mkdir(parents=True,exist_ok=True)
ENV=dict(os.environ,PYTHONDONTWRITEBYTECODE='1')
sys.path.insert(0,str(ROOT/'test/cache_pipeline'))
common=runpy.run_path(str(ROOT/'test/cache_pipeline/check_metadata_hit_selection.py'))
configuration=runpy.run_path(str(HERE/'cases.py'))['cases'](ROOT)
cases={'original':configuration['reference'],'ready':configuration['current']}
hashes={path:hashlib.sha256(Path(path).read_bytes()).hexdigest() for case in cases.values() for path in case['sources']}
sources={name:'\n'.join(Path(path).read_text() for path in case['sources']) for name,case in cases.items()}
PORTS=common['PORTS']+',\ninput logic lookup_hit,\ninput logic [WI-1:0] lookup_way'
NAMES=common['NAMES']+('lookup_hit','lookup_way')


def run(command,log):
    with log.open('w') as stream:
        subprocess.run(list(map(str,command)),cwd=ROOT,env=ENV,stdout=stream,
                       stderr=subprocess.STDOUT,check=True,timeout=240)


def model(name,packed):
    source=common['controller_module'](packed)
    metadata=re.search(r'wire\s+metadata_hit\s*=\s*(.*?);',source,re.S)[1]
    match=re.search(r'  logic metadata_work_(?:eligible|ready), metadata_demand_(?:eligible|ready);',source)
    assert match
    eligible=source[match.start():source.index('  for (genvar metadata_way',match.start())]
    start=re.search(r'    logic selected_metadata_(?:hit|ready),',source).start()
    selected=source[start:source.index('    conv_cache_metadata_way #(',start)]
    return f'''module {name} #(parameter integer WAYS=2,WI=(WAYS==1?1:$clog2(WAYS)))(
{PORTS},output logic [WAYS-1:0] observed);
localparam logic [1:0] FG_IDLE=0,FG_MISS=1,FG_RESP=2;
logic metadata_hit;
assign metadata_hit={metadata};
{eligible}
for(genvar metadata_way=0;metadata_way<WAYS;metadata_way++)begin:g_way
{selected}
assign observed[metadata_way]=({common['connection'](source,'i_metadata_hit')}) && ({common['connection'](source,'i_hit_selected')});
end
endmodule
'''


guards=[]
for packed in sources.values():
    source=common['controller_module'](packed)
    start=source.index('      case (^{fg_state, bypass_q, demand_filled, work_lookup_ready, demand_lookup_ready,')
    guards.append(source[start:source.index('      endcase',start)+len('      endcase')].replace('selected_metadata_ready','selected_metadata_hit'))
assert guards[0]==guards[1]
support='\n'.join(common['module_definition'](sources['original'],name) for name in
    ('conv_cache_metadata_eligibility','conv_cache_metadata_hit_select','conv_cache_metadata_hit_finish'))
modules=model('reference',sources['original'])+model('candidate',sources['ready'])+support+'\n'
connections=','.join(f'.{name}({name})' for name in NAMES)
proof=RESULTS/'comparison.sv'
proof.write_text(modules+f'''module comparison #(parameter integer WAYS=2,WI=(WAYS==1?1:$clog2(WAYS)))(
{PORTS},output logic equivalent);
logic [WAYS-1:0] expected,actual;
reference #(.WAYS(WAYS)) u_reference({connections},.observed(expected));
candidate #(.WAYS(WAYS)) u_candidate({connections},.observed(actual));
assign equivalent=expected==actual;
endmodule
''')
summary=dict(input_constraints=[],actual_rtl_expressions=True,unknown_guard_and_fallback_identical=True,
    unknown_guard_sha256=hashlib.sha256(guards[0].encode()).hexdigest(),sat=[],four_state=[],passed=False)
for ways in (1,2,3,4):
    script=RESULTS/f'ways{ways}.ys'
    script.write_text(f'read_slang --top comparison -GWAYS={ways} '+shlex.quote(str(proof))+
        '\nsetattr -mod -unset keep_hierarchy\nsetattr -unset keep_hierarchy\n'
        'prep -top comparison -flatten\nsat -verify -prove equivalent 1 -show-inputs -show-outputs\n')
    log=RESULTS/f'ways{ways}.log'
    run([sys.executable,ROOT/'scripts/fpga/open_fpga_synth.py','--worker',script],log)
    assert 'SAT proof finished - no model found: SUCCESS!' in log.read_text()
    summary['sat'].append(dict(ways=ways,passed=True,log_sha256=hashlib.sha256(log.read_bytes()).hexdigest()))

common['bench'].__globals__['PORTS']=PORTS
common['bench'].__globals__['NAMES']=NAMES
bench=common['bench']().replace('W=8+WI+2*WAYS','W=9+2*WI+2*WAYS')
bench=bench.replace('  integer checks=0;',"  integer checks=0;\n  bit [W-1:0] seen_zero='0,seen_one='0,seen_x='0,seen_z='0;")
bench=bench.replace('    checks++;', '''    for(integer b=0;b<W;b++)case(stimulus[b])
      1'b0:seen_zero[b]=1;1'b1:seen_one[b]=1;1'bx:seen_x[b]=1;1'bz:seen_z[b]=1;
    endcase
    checks++;''')
bench=bench.replace('    $display("METADATA_HIT_FOUR_STATE_PASS', '''    if(!(&seen_zero)||!(&seen_one)||!(&seen_x)||!(&seen_z))$fatal(1,"METADATA_INPUT_COVERAGE");
    $display("METADATA_HIT_FOUR_STATE_PASS''')
tb=RESULTS/'four_state.sv'
tb.write_text(modules+bench)
for mode,flags in [('generic',[]),('synthesis',['-DSYNTHESIS=1','-DXILINX_FPGA=1'])]:
    binary=RESULTS/(mode+'.vvp')
    run(['iverilog','-g2012',*flags,'-s','tb','-o',binary,tb],RESULTS/(mode+'_compile.log'))
    log=RESULTS/(mode+'_four_state.log')
    run(['vvp',binary],log)
    match=re.search(r'METADATA_HIT_FOUR_STATE_PASS checks=(\d+)',log.read_text())
    assert match and int(match[1])==524536
    summary['four_state'].append(dict(mode=mode,ways=2,passed=True,checks=int(match[1]),
        every_input_bit_all_four_states=True,exhaustive_eight_control_four_state_patterns_per_background=65536,
        backgrounds=8,log_sha256=hashlib.sha256(log.read_bytes()).hexdigest()))
    print('CACHE_METADATA_FUNCTION_PASS '+mode,flush=True)
assert all(hashlib.sha256(Path(path).read_bytes()).hexdigest()==expected for path,expected in hashes.items())
summary['source_sha256']=hashes
summary['passed']=True
(RESULTS/'summary.json').write_text(json.dumps(summary,indent=2)+'\n')
print('CACHE_METADATA_FUNCTION_VERIFICATION_PASS',flush=True)
