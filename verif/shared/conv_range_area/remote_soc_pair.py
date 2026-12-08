from pathlib import Path
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile

base=Path('/home/yusen/work/dsh-ps-ready-group-row-20261207/candidate')
candidate_range=Path('/home/yusen/work/conv-range-front-ajqziY/candidate_range.sv')
original='rtl/npu/conv/im2col/geometry/coordinate_range/conv_coordinate_range.sv'
expected_candidate='a465965b1776701b03faca0343520d7248f8d6d2e6e1e24a12b28883457c6f71'
sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
if sha(candidate_range)!=expected_candidate:raise RuntimeError('validated candidate hash changed')
out=Path(tempfile.mkdtemp(prefix='conv-range-soc-pair-',dir='/home/yusen/work'))
print('OUTPUT',out,flush=True)
for label in ('reference','candidate'):
    shutil.copytree(base,out/label)
(out/'candidate'/original).write_bytes(candidate_range.read_bytes())
def inventory(path):
    return {str(p.relative_to(path)):sha(p) for p in path.rglob('*') if p.is_file()}
ref=inventory(out/'reference');cand=inventory(out/'candidate')
if ref.keys()!=cand.keys():raise RuntimeError('snapshot file inventory mismatch')
changed=[name for name in ref if ref[name]!=cand[name]]
if changed!=[original] or cand[original]!=expected_candidate:raise RuntimeError(f'unexpected changes: {changed}')
(out/'snapshot_hashes.json').write_text(json.dumps({'reference':ref,'candidate':cand},sort_keys=True,indent=2))
env=dict(os.environ,VIVADO_JOBS='1',PYTHONDONTWRITEBYTECODE='1')
env.pop('PICORV32_ROOT',None)
results=[]
for label in ('reference','candidate'):
    root=out/label
    output=out/'output'/label
    output.mkdir(parents=True)
    env['NPU_CONFIG']=str(root/'config/npu_fpga.mk')
    command=['vivado','-mode','batch','-nolog','-nojournal','-source',
             str(root/'build/verification/round35/requant_dw_capture_candidate/soc_synth.tcl'),'-tclargs',str(output)]
    print('START',label,flush=True)
    (output/'command.json').write_text(json.dumps(command,indent=2))
    with (output/'driver.log').open('w') as log:
        result=subprocess.run(command,cwd=out,env=env,stdout=log,stderr=subprocess.STDOUT,timeout=14400)
    (output/'exit.txt').write_text(str(result.returncode)+'\n')
    if result.returncode:raise RuntimeError(f'{label} Vivado exit {result.returncode}')
    if inventory(out/'reference')!=ref or inventory(out/'candidate')!=cand:raise RuntimeError('source changed during synthesis')
    measure=json.loads((output/'measurement.json').read_text())
    if not measure['inputs_unchanged'] or measure['configuration']['vivado_version']!='2024.2':
        raise RuntimeError('unexpected measurement configuration')
    endpoints=(output/'soc_top_setup_unique_endpoints.tsv').read_text().splitlines()
    if len(endpoints)-1!=500:raise RuntimeError(f'expected 500 endpoints, found {len(endpoints)-1}')
    for delay,kind in [('max','max'),('min','min')]:
        rows=(output/f'soc_top_all_failed_{delay}_endpoints.tsv').read_text().splitlines()
        names=[row.split('\t')[0] for row in rows[1:]]
        if len(names)!=len(set(names)):raise RuntimeError(f'duplicate failed {delay} endpoint')
        expected=measure['timing'][kind]['failing_endpoints']
        if len(names)!=expected:raise RuntimeError(f'failed {delay} endpoint count {len(names)} != summary {expected}')
    dcp=output/'soc_top_synth.dcp'
    results.append({'variant':label,'measurement':measure,'measurement_sha256':sha(output/'measurement.json'),
                    'source_manifest_sha256':sha(output/'source_manifest.json'),'dcp_sha256':sha(dcp),
                    'driver_sha256':sha(output/'driver.log'),'exit_code':result.returncode})
    print('DONE',label,'LUT',measure['resources']['slice_luts'],'DSP',measure['resources']['dsps'],
          'WNS',measure['timing']['max']['wns_ns'],flush=True)
(out/'pair_summary.json').write_text(json.dumps({'changed':changed,'results':results},indent=2))
print('PAIR_COMPLETE',out,flush=True)
