#!/usr/bin/env python3
"""按正式卷积前端配置依次综合运行寄存器参考实现与候选实现。"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import sys
import tempfile

ROOT=Path(__file__).resolve().parents[3]
HERE=Path(__file__).resolve().parent
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'veri/sim'))
from build_paths import resolve_build_directory,tool_environment

PARAMETERS={'p_size':16,'p_slot_width':2,'p_count_width':5,'p_chunk_width':4,
    'p_coord_width':35,'p_read_width':64,'p_word_shift':3,'p_row_high_width':27,
    'p_cache_sets':16,'p_cache_ways':2,'p_saved_group_lanes':8,
    'p_register_descriptor':1,'p_prepared_tile_width':550}


def sha(path):return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def resource(report,name):
    match=re.search(r'^\|\s*'+re.escape(name)+r'\*?\s*\|\s*([\d.]+)\s*\|',report,re.M)
    if not match:raise RuntimeError('缺少资源统计: '+name)
    return float(match.group(1))


def timing(report):
    match=re.search(r'WNS\(ns\)\s+TNS\(ns\)[^\n]*\n\s*-+[^\n]*\n\s*([-+\d.]+)\s+([-+\d.]+)',report)
    if not match:raise RuntimeError('缺少完整时序统计')
    return float(match.group(1)),float(match.group(2))


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--vivado',default='vivado')
    parser.add_argument('--out',type=Path,default=ROOT/'build/verification/conv_runtime_register_area_round23/ooc')
    args=parser.parse_args();tool=shutil.which(args.vivado)
    if not tool:parser.error('Vivado not found')
    tool=Path(tool).resolve();base=resolve_build_directory(args.out)
    if base==(ROOT/'build').resolve():parser.error('输出不能为build根目录')
    base.mkdir(parents=True,exist_ok=True)
    out=resolve_build_directory(tempfile.mkdtemp(prefix='run-',dir=base));env=tool_environment(out)
    formal=ROOT/'rtl/npu/conv/im2col/control/conv_im2col_runtime_registers.sv'
    reference=HERE/'reference.sv';candidate=HERE/'candidate.sv'
    if sha(formal)!=sha(reference):raise RuntimeError('正式源码与参考副本不一致')
    resolver=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))
    packages=[ROOT/'rtl/npu/conv/im2col/conv_im2col_pkg.sv',ROOT/'rtl/npu/conv/im2col/conv_im2col_frontend_pkg.sv']
    deps=resolver['with_dependencies']([*packages,formal],ROOT)
    deps=[file for file in deps if file.resolve()!=formal.resolve()]
    inputs=resolver['input_files']([*deps,formal,reference,candidate],ROOT,include_dirs=[ROOT/'include'])
    inputs.extend([Path(__file__).resolve(),ROOT/'scripts/rtl/source_files.py',ROOT/'veri/sim/build_paths.py',
                   ROOT/'rtl/npu/conv/im2col/conv_im2col_frontend.sv',ROOT/'rtl/npu/dma/block/axi_dual_block_dma.sv',
                   ROOT/'rtl/npu/top/npu_top.sv',ROOT/'build/verification/round23/final_integrated/measurement.json',tool])
    inputs=list(dict.fromkeys(Path(path).resolve() for path in inputs))
    before={str(path):sha(path) for path in inputs};results={}
    for name,source in (('reference',reference),('candidate',candidate)):
        work=out/name;work.mkdir();script=work/'synth.tcl'
        commands=['set_param general.maxThreads 1','create_project -in_memory -part xc7a200tfbg484-3',
                  'set_property include_dirs [list {'+str(ROOT/'include')+'}] [current_fileset]',
                  'set_property verilog_define {SYNTHESIS=1 XILINX_FPGA=1 XILINX_CLK_WIZ_IP=1 GEMPACT_PS_COMPRESS=1 GEMMORA_PS_POOL_BYTES=49152 GEMMORA_PS_FORCE_RAW=1} [current_fileset]']
        commands+=['read_verilog -sv {'+str(file)+'}' for file in [*deps,source]]
        generics=' '.join('-generic '+name+'='+str(value) for name,value in PARAMETERS.items())
        commands+=['synth_design -mode out_of_context -top conv_im2col_runtime_registers -part xc7a200tfbg484-3 -flatten_hierarchy rebuilt '+generics,
                   'create_clock -name clk -period 6.667 [get_ports clk]',
                   'set_input_delay 0 -clock clk [get_ports -filter {DIRECTION == IN && NAME != clk}]',
                   'set_output_delay 0 -clock clk [all_outputs]',
                   'report_utilization -file utilization.rpt',
                   'report_timing_summary -delay_type min_max -report_unconstrained -file timing_summary.rpt',
                   'report_timing -delay_type max -max_paths 20 -sort_by slack -file critical_paths.rpt',
                   'puts "RUNTIME_OOC_COMPLETE"']
        script.write_text('\n'.join(commands)+'\n')
        script_hash=sha(script)
        command=[str(tool),'-mode','batch','-nojournal','-nolog','-source',str(script)]
        try:run=subprocess.run(command,cwd=work,env=env,text=True,capture_output=True,timeout=3600)
        except subprocess.TimeoutExpired:
            (out/'failure.json').write_text(json.dumps({'passed':False,'phase':name,'process_state':'unconfirmed_after_timeout'})+'\n')
            raise
        text=run.stdout+run.stderr;(work/'run.log').write_text(text)
        if run.returncode or text.count('RUNTIME_OOC_COMPLETE')<1 or re.search(r'(?im)^\s*(?:ERROR:|CRITICAL WARNING:)',text):
            raise RuntimeError(f'综合失败：{work / "run.log"}')
        if sha(script)!=script_hash:raise RuntimeError('综合期间Tcl脚本发生变化')
        utilization=(work/'utilization.rpt').read_text();wns,tns=timing((work/'timing_summary.rpt').read_text())
        warnings=[line for line in text.splitlines() if re.match(r'^\s*WARNING:',line)]
        results[name]={'lut':int(resource(utilization,'Slice LUTs')),'ff':int(resource(utilization,'Slice Registers')),
                       'bram_tiles':resource(utilization,'Block RAM Tile'),'dsp':int(resource(utilization,'DSPs')),
                       'wns_ns':wns,'tns_ns':tns,'warnings':warnings,'command':command,
                       'tcl_sha256':script_hash,'utilization_sha256':sha(work/'utilization.rpt'),
                       'timing_sha256':sha(work/'timing_summary.rpt'),'paths_sha256':sha(work/'critical_paths.rpt')}
    if before!={str(path):sha(path) for path in inputs}:raise RuntimeError('综合期间输入发生变化')
    delta={key:results['candidate'][key]-results['reference'][key]
           for key in ('lut','ff','bram_tiles','dsp','wns_ns','tns_ns')}
    (out/'summary.json').write_text(json.dumps({'passed':True,'parameters':PARAMETERS,'part':'xc7a200tfbg484-3',
        'clock_ns':6.667,'input_delay_ns':0,'output_delay_ns':0,'inputs':before,'results':results,'delta':delta},indent=2)+'\n')
    print('RUNTIME_OOC_COMPARE_PASS output='+str(out)+' delta='+json.dumps(delta))


if __name__=='__main__':main()
