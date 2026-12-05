#!/usr/bin/env python3
"""对比真实窗口队列在增加响应缓冲前后的综合结果。"""
import argparse
import hashlib
import json
from pathlib import Path
import runpy
import shutil
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[4]
HERE=Path(__file__).resolve().parent
SNAPSHOT=ROOT/'build/verification/soc_synthesis_snapshots/snapshot-u8ncx_h8'
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'verif/capacity'))
from capacity_test_paths import prepare_output


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path)
    parser.add_argument('--vivado',default='vivado')
    parser.add_argument('--candidate-manifest',type=Path,required=True)
    args=parser.parse_args()
    executable=shutil.which(args.vivado)
    if not executable: parser.error('Vivado executable not found')
    executable=Path(executable).resolve()
    manifest_path=args.candidate_manifest.resolve(strict=True)
    manifest=json.loads(manifest_path.read_text())
    fifo=Path(manifest['fifo']).resolve(strict=True)
    if sha(fifo)!=manifest['fifo_sha256']: raise RuntimeError('FIFO digest differs from manifest')
    out,work,env=prepare_output(parser,args.out,'window_queue_fifo_synth',group='conv')
    resolver=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))
    sources=resolver['with_dependencies']([SNAPSHOT/'rtl/npu/dma/window/conv_window_queue.sv',fifo,
                                           HERE/'window_queue_fifo_ooc.sv'],SNAPSHOT)
    tracked=resolver['input_files'](sources,SNAPSHOT,include_dirs=[SNAPSHOT/'include'])
    tcl=HERE/'synth_window_queue_fifo.tcl'
    tracked += [tcl,Path(__file__).resolve(),manifest_path,ROOT/'scripts/rtl/source_files.py',
                ROOT/'verif/capacity/capacity_test_paths.py',executable]
    hashes={str(path.resolve()):sha(path) for path in tracked}
    (out/'inputs.json').write_text(json.dumps(hashes,indent=2)+'\n')
    profiles=[]
    for name,buffered in [('reference',0),('candidate',1)]:
        target=out/name;target.mkdir()
        command=[executable,'-mode','batch','-notrace','-source',tcl,'-log',target/'vivado.log',
                 '-journal',target/'vivado.jou','-tclargs',target,buffered,*sources]
        with (target/'driver.log').open('w') as log:
            log.write('COMMAND: '+repr([str(part) for part in command])+'\n');log.flush()
            proc=subprocess.run([str(part) for part in command],cwd=work,env=env,stdout=log,
                                stderr=subprocess.STDOUT,timeout=1800)
        if proc.returncode: raise RuntimeError(f'Vivado synthesis failed: {target / "driver.log"}')
        log_text=(target/'driver.log').read_text(errors='replace')
        if 'CRITICAL WARNING:' in log_text or 'ERROR:' in log_text:
            raise RuntimeError(f'Vivado reported an error or critical warning: {target / "driver.log"}')
        warnings=[line for line in log_text.splitlines() if line.startswith('WARNING:')]
        artifacts=[target/'utilization.rpt',target/'timing_summary.rpt',target/'error_to_descriptor.rpt',
                   target/'consumer_to_descriptor.rpt',target/'synth.dcp']
        if any(not path.is_file() or path.stat().st_size==0 for path in artifacts):
            raise RuntimeError('Vivado did not produce all expected reports')
        if any(sha(path)!=value for path,value in hashes.items()):
            raise RuntimeError('Inputs changed during synthesis')
        profiles.append({'name':name,'warnings':warnings,
                         'artifact_sha256':{str(path):sha(path) for path in artifacts}})
    (out/'summary.json').write_text(json.dumps({'passed':True,
        'scope':'out-of-context window queue and modeled consumer readiness',
        'source_sha256':hashes,'profiles':profiles},indent=2)+'\n')
    print('WINDOW_QUEUE_FIFO_SYNTH_RESULT PASS',flush=True)


if __name__=='__main__':
    main()
