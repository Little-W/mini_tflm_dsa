#!/usr/bin/env python3
"""Compare complete frontend/cache behavior and synthesize each version."""
from collections import Counter
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import subprocess
import sys
import tempfile

ROOT=Path(__file__).resolve().parents[4]
HERE=Path(__file__).resolve().parent
REFERENCE=ROOT/'rtl/npu/conv/im2col/descriptor/address/conv_descriptor_read_state.sv'
CANDIDATE=HERE/'conv_descriptor_read_state.sv'
COMMON={REFERENCE:CANDIDATE,
        ROOT/'rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_pipeline.sv':HERE/'conv_im2col_request_pipeline.sv',
        ROOT/'rtl/npu/conv/im2col/conv_im2col_frontend.sv':HERE/'conv_im2col_frontend.sv'}
RAM_REFERENCE=ROOT/'rtl/npu/dma/cache/conv_sdp_ram.sv'
RAM_CANDIDATE=HERE/'conv_sdp_ram.sv'
TB=HERE/'tb_frontend_compare.sv'
ORIGINAL_TB=ROOT/'verif/conv/frontend/tests/tb_conv_im2col_frontend.sv'
VCS=Path('/usr/local/bin/vcs');WRAPPER=ROOT/'veri/sim/run_simv_lxc.sh'
VERILATOR=ROOT/'perf_lab/performance_environment_20261125/tools/verilator/bin/verilator'
VIVADO=Path('/home/yusen/opt/Xilinx/Vivado/2024.2/bin/vivado')
PARAMS={'SIZE':16,'CACHE_SETS':16,'CACHE_WAYS':2,'LINE_BYTES':128,'USE_TILE_PATH':0,
        'LANES':8,'BUS_WIDTH':64,'NARROW_MODE':0,'PREFETCH':1,'WINDOWED':1,
        'NATIVE_SCHED_R':0,'NATIVE_SCHED_GROUPS':0,'EXPECT_GEOMETRY_PREDICTIONS':-1,
        'MAX_CYCLES':100000000}


def sha(path):return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def run(cmd,cwd,env,timeout):
    p=subprocess.run([str(x) for x in cmd],cwd=cwd,env=env,capture_output=True,text=True,timeout=timeout)
    return p.returncode,p.stdout+p.stderr


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--sim-only',action='store_true')
    parser.add_argument('--hint-activity',action='store_true')
    parser.add_argument('--backend',choices=('both','vcs','verilator'),default='both')
    args=parser.parse_args()
    if args.hint_activity:PARAMS['HINT_ACTIVITY']=1
    backends=('vcs','verilator') if args.backend=='both' else (args.backend,)
    base=ROOT/'build/verification/conv_timing_round23/precompute_blockram/full';base.mkdir(parents=True,exist_ok=True)
    out=Path(tempfile.mkdtemp(prefix='run-',dir=base));print('OUTPUT_DIRECTORY',out,flush=True)
    api=runpy.run_path(str(ROOT/'verif/conv/frontend/tools/run_rtl.py'))
    sources=[Path(x).resolve() for x in api['FILES']]
    if any(sources.count(p)!=1 for p in [*COMMON,RAM_REFERENCE]) or sources.count(ORIGINAL_TB)!=1:raise RuntimeError('Frontend source inventory changed')
    sources=[TB if p==ORIGINAL_TB else p for p in sources]
    source_api=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))
    inputs=source_api['input_files'](sources,ROOT,include_dirs=[ROOT/'include'])
    tracked={str(p):sha(p) for p in dict.fromkeys([*inputs,*COMMON.values(),RAM_CANDIDATE,Path(__file__),VCS,VERILATOR,VIVADO,WRAPPER])}
    temp=out/'tmp';temp.mkdir();env=dict(os.environ,TMPDIR=str(temp),TMP=str(temp),TEMP=str(temp),
                                       VCS=str(VCS),PYTHONDONTWRITEBYTECODE='1')
    vectors=out/'vectors.txt';generator=ROOT/'verif/conv/frontend/tests/gen_rtl_vectors.py'
    tracked[str(generator)]=sha(generator)
    rc,text=run([sys.executable,generator,'--size','16','--out',vectors],out,env,120)
    (out/'vectors.log').write_text(text)
    if rc:raise RuntimeError('Vector generation failed')
    tracked[str(vectors)]=sha(vectors);results=[]
    for backend in backends:
        traces=[];warnings=[]
        for variant in ('reference','candidate'):
            target=out/backend/variant;target.mkdir(parents=True)
            files=[RAM_CANDIDATE if variant=='candidate' and p==RAM_REFERENCE else COMMON.get(p,p) for p in sources]
            if backend=='vcs':
                binary=target/'simv';cmd=[VCS,'-full64','-sverilog','-timescale=1ns/1ps',
                    '+incdir+'+str(ROOT/'include'),'+define+CONV_ASSERT+NPU_SIM_ASSERT','-top','tb_conv_im2col_frontend',
                    *[f'-pvalue+tb_conv_im2col_frontend.{k}={v}' for k,v in PARAMS.items()],'-o',binary,*files]
            else:
                binary=target/'obj/Vtb_conv_im2col_frontend';cmd=[VERILATOR,'--binary','--timing','--assert','-Wall','-Wno-fatal',
                    '-I'+str(ROOT/'include'),'-DCONV_ASSERT','-DNPU_SIM_ASSERT','--top-module','tb_conv_im2col_frontend',
                    *[f'-G{k}={v}' for k,v in PARAMS.items()],'--Mdir',target/'obj','-j','1',*files]
            rc,text=run(cmd,target,env,7200);(target/'build.log').write_text(text)
            if rc:raise RuntimeError(f'Build failed: {target / "build.log"}')
            normalized=[]
            for line in text.splitlines():
                if not line.startswith('%Warning'):continue
                for original,modified in {**COMMON,RAM_REFERENCE:RAM_CANDIDATE}.items():
                    line=line.replace(str(modified),str(original))
                    line=re.sub(re.escape(str(original))+r':\d+:\d+:',str(original)+':*:*:',line)
                normalized.append(line)
            warnings.append(Counter(normalized))
            cmd=[WRAPPER,binary,f'+VECTORS={vectors}'] if backend=='vcs' else [binary,f'+VECTORS={vectors}']
            rc,text=run(cmd,target,env,1800);(target/'run.log').write_text(text)
            if rc or len(re.findall(r'^RTL_FRONTEND_PASS jobs=42 ',text,re.M))!=1:
                raise RuntimeError(f'Frontend simulation failed: {target / "run.log"}')
            if args.hint_activity and not re.search(r'^HINT_COVERAGE accepts=[1-9]\d* finals=[1-9]\d* cancels=[1-9]\d*$',text,re.M):
                raise RuntimeError(f'Hint coverage missing: {target / "run.log"}')
            trace=[line for line in text.splitlines() if line.startswith('CYCLE_TRACE ')]
            traces.append(trace);results.append({'backend':backend,'variant':variant,'cycles':len(trace),
                                                  'binary_sha256':sha(binary),'log_sha256':sha(target/'run.log')})
        if not traces[0] or traces[0]!=traces[1]:raise RuntimeError(f'{backend} cycle traces differ')
        if warnings[1]-warnings[0]:raise RuntimeError(f'{backend} adds warnings: {list((warnings[1]-warnings[0]).elements())}')
        print(backend,'FRONTEND_PASS',len(traces[0]),flush=True)
    if any(sha(path)!=digest for path,digest in tracked.items()):raise RuntimeError('Simulation input changed')
    (out/'simulation.json').write_text(json.dumps({'passed':True,'backends':list(backends),
        'results':results,'input_sha256':tracked},indent=2)+'\n')
    if args.sim_only:return
    rtl=[p for p in sources if p.is_relative_to(ROOT/'rtl')]
    generics='SIZE=16 SLOT_W=3 LANES=8 BUS_WIDTH=64 CACHE_SETS=16 CACHE_WAYS=2 LINE_BYTES=128 REGISTER_CACHE_REQUEST=1 REGISTER_DESCRIPTOR=1 REGISTER_ROW_ADDRESS=1 CACHE_RESPONSE_DEPTH=2'
    synth_results=[]
    for variant in ('reference','candidate'):
        target=out/'synthesis'/variant;target.mkdir(parents=True);home=target/'home';home.mkdir()
        synthenv=dict(env,HOME=str(home),XILINX_LOCAL_USER_DATA=str(home))
        files=[RAM_CANDIDATE if variant=='candidate' and p==RAM_REFERENCE else COMMON.get(p,p) for p in rtl]
        file_list=' '.join('{'+str(p)+'}' for p in files)
        script='''set_param general.maxThreads 1
create_project -in_memory -part xc7a200tfbg484-3
set_property include_dirs [list {%s}] [current_fileset]
set_property verilog_define {SYNTHESIS=1 XILINX_FPGA=1} [current_fileset]
read_verilog -sv [list %s]
set xdc [open {%s} w]
puts $xdc {create_clock -name clk -period 6.667 [get_ports clk]}
puts $xdc {set_input_delay -clock clk 0 [get_ports -filter {DIRECTION == IN && NAME != clk}]}
puts $xdc {set_output_delay -clock clk 0 [all_outputs]}
close $xdc
read_xdc {%s}
synth_design -mode out_of_context -top conv_im2col_frontend -part xc7a200tfbg484-3 -generic {%s} -flatten_hierarchy rebuilt
report_utilization -file {%s}
report_utilization -hierarchical -file {%s}
report_timing_summary -file {%s}
report_timing -delay_type max -max_paths 1 -file {%s}
set memories [get_cells -hier -quiet -filter {NAME =~ *g_data_way* && REF_NAME =~ RAM*}]
set mf [open {%s} w]
foreach cell $memories {puts $mf "[get_property NAME $cell]\t[get_property REF_NAME $cell]"}
close $mf
set starts [get_pins -hier -quiet -filter {NAME =~ *u_request_pipeline*o_address_reg*/C}]
set ends [get_pins -hier -quiet -filter {NAME =~ *u_cache*ADDRARDADDR*}]
if {[llength $starts] && [llength $ends]} {report_timing -delay_type max -max_paths 1 -from $starts -to $ends -file {%s}}
'''%(ROOT/'include',file_list,target/'timing.xdc',target/'timing.xdc',generics,target/'utilization.rpt',target/'utilization_hier.rpt',target/'timing_summary.rpt',
     target/'timing.rpt',target/'cache_memories.tsv',target/'request_to_bram.rpt')
        tcl=target/'measure.tcl';tcl.write_text(script)
        rc,text=run([VIVADO,'-mode','batch','-notrace','-nolog','-nojournal','-source',tcl],target,synthenv,7200)
        (target/'driver.log').write_text(text)
        if rc or 'CRITICAL WARNING:' in text or 'ERROR:' in text:raise RuntimeError(f'Synthesis failed: {target / "driver.log"}')
        util=(target/'utilization.rpt').read_text();timing=(target/'timing_summary.rpt').read_text()
        lut=re.search(r'^\|\s*Slice LUTs\*?\s*\|\s*(\d+)',util,re.M)
        registers=re.search(r'^\|\s*Slice Registers\s*\|\s*(\d+)',util,re.M)
        bram=re.search(r'^\|\s*Block RAM Tile\s*\|\s*([\d.]+)',util,re.M)
        dsp=re.search(r'^\|\s*DSPs\s*\|\s*(\d+)',util,re.M)
        slack=re.search(r'WNS\(ns\).*?\n\s*-+[^\n]*\n\s*([-+\d.]+)\s+([-+\d.]+)',timing,re.S)
        if not all((lut,registers,bram,dsp,slack)):raise RuntimeError(f'Invalid timing report: {target}')
        record={'variant':variant,'lut':int(lut.group(1)),'wns_ns':float(slack.group(1)),
                'ff':int(registers.group(1)),'bram_tiles':float(bram.group(1)),'dsp':int(dsp.group(1)),
                'tns_ns':float(slack.group(2)),'target_path_report':(target/'request_to_bram.rpt').is_file(),
                'report_sha256':sha(target/'timing.rpt'),'tcl_sha256':sha(tcl),
                'cache_memories':(target/'cache_memories.tsv').read_text().splitlines()}
        synth_results.append(record);print('SYNTHESIS',record,flush=True)
    if any(sha(path)!=digest for path,digest in tracked.items()):raise RuntimeError('Synthesis input changed')
    (out/'summary.json').write_text(json.dumps({'simulation_passed':True,'synthesis':synth_results,
                                               'input_sha256':tracked},indent=2)+'\n')


if __name__=='__main__':main()
