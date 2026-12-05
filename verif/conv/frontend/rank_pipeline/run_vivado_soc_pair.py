#!/usr/bin/env python3
"""在相同约束下综合参考SoC和独立候选。"""
import argparse
import hashlib
import json
import os
from pathlib import Path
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
    parser.add_argument('--vivado',required=True)
    parser.add_argument('--out',type=Path)
    args=parser.parse_args();exe=shutil.which(args.vivado)
    if not exe: parser.error('Vivado executable not found')
    vivado=Path(exe).resolve();manifest_path=args.manifest.resolve(strict=True)
    manifest=json.loads(manifest_path.read_text());inputs=manifest['reference_files_sha256']
    modified=manifest['candidate_modified_sha256']
    source=[Path(manifest['reference']).resolve(strict=True),Path(manifest['candidate']).resolve(strict=True)]
    for name,digest in inputs.items():
        if sha(source[0]/name)!=digest or sha(source[1]/name)!=modified.get(name,digest):
            raise RuntimeError(f'Source snapshot changed: {name}')
    extra_dirs=('fpga/vivado/tflm_ai_dsa_soc','picorv32','verif/compute/cases/pe_dsp_boundary')
    extras={str(p.relative_to(ROOT)):sha(p) for d in extra_dirs for p in (ROOT/d).rglob('*')
            if p.is_file() and '.git' not in p.parts and '__pycache__' not in p.parts and p.suffix!='.pyc'}
    out,work,env=prepare_output(parser,args.out,'vivado_soc_pair',group='conv')
    snapshots=[]
    for label,root in zip(('reference','candidate'),source):
        dest=out/'sources'/label
        shutil.copytree(root,dest,ignore=shutil.ignore_patterns('.git','build','__pycache__','*.pyc'))
        (dest/'.git').symlink_to(ROOT/'.git',target_is_directory=True)
        for directory in extra_dirs:
            shutil.copytree(ROOT/directory,dest/directory,
                            ignore=shutil.ignore_patterns('.git','__pycache__','*.pyc'))
        script=dest/'scripts/fpga/vivado_synth_soc.tcl';text=script.read_text()
        before='set_param general.maxThreads 2'
        if text.count(before)!=1: raise RuntimeError('Synthesis thread setting changed')
        text=text.replace(before,'set_param general.maxThreads 1',1)
        before='puts $xdc_fh "create_clock -name clk -period $clock_period_ns \\[get_ports clk\\]"'
        after=before+'''\nputs $xdc_fh {set_input_delay -clock clk 0 [remove_from_collection [all_inputs] [get_ports clk]]}
puts $xdc_fh {set_output_delay -clock clk 0 [all_outputs]}'''
        if text.count(before)!=1: raise RuntimeError('Clock constraint construction changed')
        script.write_text(text.replace(before,after,1));snapshots.append(dest)
    if any(sha(ROOT/name)!=digest for name,digest in extras.items()): raise RuntimeError('Synthesis dependencies changed')
    if any(sha(source[0]/name)!=digest or sha(source[1]/name)!=modified.get(name,digest)
           for name,digest in inputs.items()): raise RuntimeError('Source changed while creating snapshots')
    for i,dest in enumerate(snapshots):
        for name,digest in inputs.items():
            if name=='scripts/fpga/vivado_synth_soc.tcl': continue
            if sha(dest/name)!=(modified.get(name,digest) if i else digest):
                raise RuntimeError(f'Unexpected synthesis input: {name}')
        for name,digest in extras.items():
            if sha(dest/name)!=digest: raise RuntimeError(f'Unexpected synthesis dependency: {name}')
    scripts=[path/'scripts/fpga/vivado_synth_soc.tcl' for path in snapshots]
    if sha(scripts[0])!=sha(scripts[1]): raise RuntimeError('Synthesis scripts differ')
    home=out/'home';home.mkdir();env.update(HOME=str(home),XILINX_LOCAL_USER_DATA=str(home))
    results=[]
    for label,repo in zip(('reference','candidate'),snapshots):
        if shutil.disk_usage(out).free < 2*1024**3: raise RuntimeError('Insufficient free space for synthesis')
        target=out/'results'/label;target.mkdir(parents=True)
        command=[str(vivado),'-mode','batch','-nojournal','-nolog','-source',
                 str(repo/'scripts/fpga/vivado_synth_soc.tcl'),'-tclargs',str(target)]
        with (target/'driver.log').open('w') as log:
            log.write('COMMAND: '+repr(command)+'\n');log.flush()
            proc=subprocess.run(command,cwd=work,env=env,stdout=log,stderr=subprocess.STDOUT,timeout=7200)
        measurement=target/'measurement.json'
        if proc.returncode or not measurement.is_file(): raise RuntimeError(f'Synthesis failed: {target / "driver.log"}')
        data=json.loads(measurement.read_text());config=data['configuration']
        if config['part']!='xc7a200tfbg484-3' or config['top']!='soc_top' or not data['inputs_unchanged']:
            raise RuntimeError(f'Unexpected synthesis configuration: {target}')
        if abs(float(config['clock_period_ns'])-1000/150)>1e-9: raise RuntimeError('Unexpected clock period')
        xdc=(target/'soc_top_150mhz.xdc').read_text()
        if 'set_input_delay -clock clk 0' not in xdc or 'set_output_delay -clock clk 0' not in xdc:
            raise RuntimeError('I/O delay constraints missing')
        results.append({'variant':label,'wns_ns':data['timing']['max']['wns_ns'],
                        'tns_ns':data['timing']['max']['tns_ns'],'resources':data['resources'],
                        'measurement':str(measurement),'measurement_sha256':sha(measurement),
                        'source_manifest_sha256':sha(target/'source_manifest.json')})
        print(label,'WNS',results[-1]['wns_ns'],'TNS',results[-1]['tns_ns'],flush=True)
    if any(sha(ROOT/name)!=digest for name,digest in extras.items()): raise RuntimeError('Synthesis dependencies changed')
    if any(sha(source[0]/name)!=digest or sha(source[1]/name)!=modified.get(name,digest)
           for name,digest in inputs.items()): raise RuntimeError('Source changed during synthesis')
    delta=results[1]['wns_ns']-results[0]['wns_ns']
    summary={'passed':delta>=0,'stage':'synthesized','part':'xc7a200tfbg484-3','clock_period_ns':1000/150,
             'io_delay_ns':0,'threads':1,'results':results,'wns_change_ns':delta,
             'source_manifest_sha256':sha(manifest_path),'script_sha256':sha(scripts[0]),
             'vivado_sha256':sha(vivado),'extra_sources_sha256':extras,'runner_sha256':sha(Path(__file__))}
    (out/'summary.json').write_text(json.dumps(summary,indent=2)+'\n')
    print('VIVADO_SOC_PAIR_'+('PASS' if summary['passed'] else 'WNS_DEGRADED'),flush=True)
    return 0 if summary['passed'] else 1


if __name__=='__main__':
    raise SystemExit(main())
