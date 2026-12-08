from pathlib import Path
import hashlib
import json
import runpy
import subprocess
import sys
import tarfile
import tempfile

root=Path(__file__).resolve().parents[3]
base=root/"build/verification/conv_range_area/remote_frontend"
base.mkdir(parents=True,exist_ok=True)
out=Path(tempfile.mkdtemp(prefix="input-",dir=base))
sources=[Path(x).resolve() for x in runpy.run_path(str(root/"verif/conv/frontend/tools/run_rtl.py"))["FILES"]]
original=root/"rtl/npu/conv/im2col/geometry/coordinate_range/conv_coordinate_range.sv"
original_tb=root/"verif/conv/frontend/tests/tb_conv_im2col_frontend.sv"
bench=root/"verif/shared/conv_timing/tb_frontend_compare.sv"
candidate=root/"verif/shared/conv_range_area/conv_coordinate_range_candidate.sv"
assert sources.count(original)==1 and sources.count(original_tb)==1
sources=[bench if p==original_tb else p for p in sources]
api=runpy.run_path(str(root/"scripts/rtl/source_files.py"))
inputs=api["input_files"](sources,root,include_dirs=[root/"include"])
inputs=list(dict.fromkeys([*inputs,candidate,Path(__file__),root/"verif/shared/conv_range_area/remote_frontend_run.py"]))
sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
manifest={"files":{str(p.relative_to(root)):sha(p) for p in inputs},
          "sources":[str(p.relative_to(root)) for p in sources],
          "original":str(original.relative_to(root)),"bench":str(bench.relative_to(root)),
          "candidate":str(candidate.relative_to(root))}
vectors=out/"vectors.txt"
subprocess.run([sys.executable,str(root/"verif/conv/frontend/tests/gen_rtl_vectors.py"),"--size","16","--out",str(vectors)],check=True)
manifest["vectors_sha256"]=sha(vectors)
(out/"manifest.json").write_text(json.dumps(manifest,indent=2))
archive=out/"inputs.tar.gz"
with tarfile.open(archive,"w:gz") as tar:
    for p in inputs:tar.add(p,arcname=str(p.relative_to(root)))
    tar.add(vectors,arcname="vectors.txt")
    tar.add(out/"manifest.json",arcname="manifest.json")
print("archive",archive,"sha256",sha(archive),"files",len(inputs),flush=True)
