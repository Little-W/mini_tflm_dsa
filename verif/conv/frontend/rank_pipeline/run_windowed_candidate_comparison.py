#!/usr/bin/env python3
"""比较窗口前端在背压、错误和配置切换下的输出。"""
import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[4]
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'verif/capacity'))
from capacity_test_paths import prepare_output


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--manifest',type=Path,required=True)
    parser.add_argument('--verilator',required=True)
    parser.add_argument('--out',type=Path)
    args=parser.parse_args()
    executable=shutil.which(args.verilator)
    if not executable: parser.error('Verilator executable not found')
    simulator=Path(executable).resolve();manifest_path=args.manifest.resolve(strict=True)
    manifest=json.loads(manifest_path.read_text())
    repos=[Path(manifest[key]).resolve(strict=True) for key in ('reference','candidate')]
    hashes=manifest['reference_files_sha256'];changed=manifest['candidate_modified_sha256']
    for name,digest in hashes.items():
        if sha(repos[0]/name)!=digest or sha(repos[1]/name)!=changed.get(name,digest):
            raise RuntimeError(f'Candidate source changed: {name}')
    out,work,env=prepare_output(parser,args.out,'windowed_candidate_comparison',group='conv')
    original=ROOT/'verif/conv/frontend/tests/tb_conv_im2col_frontend.sv'
    text=original.read_text()
    before='    conv_im2col_frontend #(.SIZE(SIZE),.SLOT_W(3),.LANES(LANES),.BUS_WIDTH(BUS_WIDTH),.CACHE_SETS(CACHE_SETS),.CACHE_WAYS(CACHE_WAYS),.LINE_BYTES(LINE_BYTES)) dut ('
    after='    conv_im2col_frontend #(.SIZE(SIZE),.SLOT_W(3),.LANES(LANES),.BUS_WIDTH(BUS_WIDTH),.CACHE_SETS(CACHE_SETS),.CACHE_WAYS(CACHE_WAYS),.LINE_BYTES(LINE_BYTES),.REGISTER_DESCRIPTOR(1),.REGISTER_ROW_ADDRESS(1),.CACHE_RESPONSE_DEPTH(2)) dut ('
    if text.count(before)!=1: raise RuntimeError('Frontend test instance changed')
    text=text.replace(before,after,1)
    marker='endmodule\n'
    if text.count(marker)!=1: raise RuntimeError('Frontend test module changed')
    instrument='''`ifdef CANDIDATE_WINDOW_TEST
  always @(posedge clk) if (rst_n) begin
    if (g_direct.dut.request_direct_eligible && g_direct.dut.rank_stage_ready) $display("WINDOW_DIRECT_ACCEPT");
    if (g_direct.dut.request_direct_eligible && !g_direct.dut.rank_stage_ready) $display("WINDOW_DIRECT_STALL");
    if (wr_valid && !wr_ready) $display("WINDOW_OUTPUT_STALL");
    if (cfg_valid && cfg_ready) $display("WINDOW_CONFIG_ACCEPT");
    if (g_direct.dut.request_cancel) $display("WINDOW_REQUEST_CANCEL");
  end
`endif
'''
    tb=out/'tb_windowed_candidate.sv';tb.write_text(text.replace(marker,instrument+marker,1))
    vector=out/'vectors.txt';vector_source=ROOT/'verif/conv/frontend/tests/gen_rtl_vectors.py'
    proc=subprocess.run([sys.executable,str(vector_source),'--size','16','--out',str(vector)],cwd=work,env=env,
                        capture_output=True,text=True,timeout=120)
    (out/'vectors.log').write_text(proc.stdout+proc.stderr)
    if proc.returncode: raise RuntimeError('Vector generation failed')
    api=runpy.run_path(str(ROOT/'verif/conv/frontend/tools/run_rtl.py'))
    base_files=[Path(item).resolve() for item in api['FILES']]
    results=[];warning_sets=[]
    for label,repo in zip(('reference','candidate'),repos):
        files=[tb if path==original.resolve() else repo/path.relative_to(ROOT) for path in base_files]
        if any(not path.is_file() for path in files): raise RuntimeError('Frontend source missing')
        reader=runpy.run_path(str(repo/'scripts/rtl/source_files.py'))
        tracked=reader['input_files'](files,repo,include_dirs=[repo/'include'])
        tracked += [simulator,original,vector_source,vector,manifest_path,Path(__file__).resolve()]
        digests={str(path.resolve()):sha(path) for path in dict.fromkeys(tracked)}
        target=out/label;target.mkdir();binary=target/'obj/Vtb_conv_im2col_frontend'
        command=[simulator,'--binary','--timing','--assert','-Wall','-Wno-fatal',f'-I{repo / "include"}',
                 '-DCONV_ASSERT','-DNPU_SIM_ASSERT',*(['-DCANDIDATE_WINDOW_TEST'] if label=='candidate' else []),
                 '--top-module','tb_conv_im2col_frontend','-GSIZE=16','-GCACHE_SETS=256','-GCACHE_WAYS=2',
                 '-GLINE_BYTES=128','-GUSE_TILE_PATH=0','-GLANES=16','-GBUS_WIDTH=64',
                 '-GNARROW_MODE=0','-GPREFETCH=1','-GWINDOWED=1','-GNATIVE_SCHED_R=0',
                 '-GNATIVE_SCHED_GROUPS=0','-GEXPECT_GEOMETRY_PREDICTIONS=-1','-GMAX_CYCLES=100000000',
                 '--Mdir',target/'obj','-j','1',*files]
        proc=subprocess.run([str(item) for item in command],cwd=work,env=env,capture_output=True,text=True,timeout=7200)
        build=proc.stdout+proc.stderr;(target/'build.log').write_text(build)
        if proc.returncode: raise RuntimeError(f'Frontend build failed: {target / "build.log"}')
        warnings=[]
        for line in build.splitlines():
            if not line.startswith('%Warning'): continue
            match=re.fullmatch(r'%Warning-([^:]+): (.*?):(\d+):(\d+): (.*)',line)
            if not match: raise RuntimeError(f'Unrecognized warning: {line}')
            code,filename,row,column,message=match.groups();file=Path(filename).resolve()
            name=str(file.relative_to(repo)) if file.is_relative_to(repo) else str(file)
            # 修改模块的行号随实验逻辑移动，类别、文件和文本仍须一致。
            position=('', '') if name in changed else (row,column)
            warnings.append((code,name,*position,message))
        warning_sets.append(Counter(warnings))
        if len(warning_sets)==2 and warning_sets[0]!=warning_sets[1]:
            raise RuntimeError(f'Diagnostics differ: added={list((warning_sets[1]-warning_sets[0]).elements())}')
        proc=subprocess.run([str(binary),f'+VECTORS={vector}'],cwd=work,env=env,capture_output=True,text=True,timeout=600)
        output=proc.stdout+proc.stderr;(target/'run.log').write_text(output)
        pass_lines=re.findall(r'^RTL_FRONTEND_PASS jobs=42 .*$',output,re.M)
        if proc.returncode or len(pass_lines)!=1: raise RuntimeError(f'Frontend simulation failed: {target / "run.log"}')
        coverage=None
        if label=='candidate':
            markers={'accepts':'WINDOW_DIRECT_ACCEPT','stalls':'WINDOW_DIRECT_STALL',
                     'output_stalls':'WINDOW_OUTPUT_STALL','configs':'WINDOW_CONFIG_ACCEPT',
                     'cancels':'WINDOW_REQUEST_CANCEL'}
            coverage={name:sum(line==marker for line in output.splitlines()) for name,marker in markers.items()}
            if not coverage['accepts'] or not coverage['output_stalls'] or coverage['configs']!=42:
                raise RuntimeError(f'Candidate coverage incomplete: {coverage}')
        if any(sha(path)!=digest for path,digest in digests.items()): raise RuntimeError('Frontend input changed')
        results.append({'variant':label,'result':pass_lines[0],'warnings':len(warnings),
                        'coverage':coverage,'source_sha256':digests,'binary_sha256':sha(binary)})
    (out/'summary.json').write_text(json.dumps({'passed':True,'vectors_sha256':sha(vector),'results':results,
        'note':'两种测试使用相同配置和输入，并逐项比较编译诊断。'},indent=2)+'\n')
    print('WINDOWED_CANDIDATE_COMPARISON_PASS',flush=True)


if __name__=='__main__':
    main()
