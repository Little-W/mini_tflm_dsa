from pathlib import Path
import hashlib
import json
import shutil
import subprocess
import sys
import tempfile

source=Path('/home/yusen/work/conv-range-front-ajqziY')
baseline=Path('/home/yusen/work/dsh-ps-ready-group-row-20261207/candidate')
manifest=json.loads((source/'manifest.json').read_text())
out=Path(tempfile.mkdtemp(prefix='conv-range-common-front-',dir='/home/yusen/work'))
print('OUTPUT',out,flush=True)
sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
changed=[]
for name,digest in manifest['files'].items():
    original=source/name
    if sha(original)!=digest:raise RuntimeError('source snapshot changed: '+name)
    other=baseline/name
    choice=other if other.is_file() else original
    if sha(choice)!=digest:changed.append(name)
    dest=out/name;dest.parent.mkdir(parents=True,exist_ok=True)
    shutil.copyfile(choice,dest)
    manifest['files'][name]=sha(dest)
expected={
    'rtl/npu/conv/im2col/conv_im2col_frontend.sv',
    'rtl/npu/conv/im2col/descriptor/address/conv_descriptor_read_state.sv',
    'rtl/npu/conv/im2col/request/pipeline/conv_im2col_rank_stage.sv',
    'rtl/npu/conv/im2col/shared/conv_geometry_movement_add.sv',
    'rtl/npu/conv/im2col/stream/group_ranges/conv_im2col_group_ranges.sv',
}
if set(changed)!=expected:raise RuntimeError(f'unexpected baseline differences: {changed}')
shutil.copyfile(source/'vectors.txt',out/'vectors.txt')
if sha(out/'vectors.txt')!=manifest['vectors_sha256']:raise RuntimeError('vector hash mismatch')
(out/'manifest.json').write_text(json.dumps(manifest,indent=2))
print('CHANGED',*changed,flush=True)
command=[sys.executable,str(out/'verif/shared/conv_range_area/remote_frontend_run.py')]
(out/'launcher.json').write_text(json.dumps(command,indent=2))
with (out/'driver.log').open('w') as log:
    result=subprocess.run(command,cwd=out,stdout=log,stderr=subprocess.STDOUT,timeout=14400)
(out/'exit.txt').write_text(str(result.returncode)+'\n')
if result.returncode:raise RuntimeError(f'frontend validation exit {result.returncode}: {out}/driver.log')
print('FRONTEND_COMPLETE',out,flush=True)
