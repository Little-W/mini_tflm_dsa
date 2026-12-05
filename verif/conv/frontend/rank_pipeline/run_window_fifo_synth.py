#!/usr/bin/env python3
"""综合已记录的窗口响应缓冲候选。"""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[4]
HERE=Path(__file__).resolve().parent
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'verif/capacity'))
from capacity_test_paths import prepare_output


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path)
    parser.add_argument('--vivado',default='vivado')
    parser.add_argument('--candidate-manifest',type=Path,required=True)
    args=parser.parse_args()
    tool=shutil.which(args.vivado)
    if not tool: parser.error('Vivado executable not found')
    tool=Path(tool).resolve()
    manifest_path=args.candidate_manifest.resolve(strict=True)
    manifest=json.loads(manifest_path.read_text())
    source=Path(manifest['fifo']).resolve(strict=True)
    if digest(source)!=manifest['fifo_sha256']:
        raise RuntimeError('Candidate digest does not match its manifest')
    out,work,env=prepare_output(parser,args.out,'window_response_fifo_synth',group='conv')
    tcl=HERE/'synth_window_fifo.tcl'
    inputs=[source,manifest_path,tcl,Path(__file__).resolve(),tool]
    hashes={str(path):digest(path) for path in inputs}
    (out/'inputs.json').write_text(json.dumps(hashes,indent=2)+'\n')
    command=[tool,'-mode','batch','-notrace','-source',tcl,'-log',out/'vivado.log',
             '-journal',out/'vivado.jou','-tclargs',out,source]
    with (out/'driver.log').open('w') as log:
        log.write('COMMAND: '+repr([str(part) for part in command])+'\n');log.flush()
        proc=subprocess.run([str(part) for part in command],cwd=work,env=env,stdout=log,
                            stderr=subprocess.STDOUT,timeout=1800)
    if proc.returncode:
        raise RuntimeError(f'Vivado synthesis failed: {out / "driver.log"}')
    reports=[out/'utilization.rpt',out/'timing_summary.rpt',out/'timing_paths.rpt',out/'fifo_synth.dcp']
    if any(not path.is_file() or path.stat().st_size==0 for path in reports):
        raise RuntimeError('Vivado synthesis did not produce all expected artifacts')
    if any(digest(path)!=value for path,value in hashes.items()):
        raise RuntimeError('Input changed during synthesis')
    summary={'passed':True,'scope':'out-of-context synthesized response buffer','payload_width':144,
             'source_sha256':hashes,'artifact_sha256':{str(path):digest(path) for path in reports}}
    (out/'summary.json').write_text(json.dumps(summary,indent=2)+'\n')
    print('WINDOW_FIFO_SYNTH_RESULT PASS',flush=True)


if __name__=='__main__':
    main()
