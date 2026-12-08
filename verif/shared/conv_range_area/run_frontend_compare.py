from pathlib import Path
import hashlib
import json
import os
import re
import runpy
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
BASE = ROOT / "build/verification/conv_range_area/frontend"
BASE.mkdir(parents=True, exist_ok=True)
out = Path(tempfile.mkdtemp(prefix="run-", dir=BASE))
print("output", out, flush=True)
original = ROOT / "rtl/npu/conv/im2col/geometry/coordinate_range/conv_coordinate_range.sv"
candidate = ROOT / "verif/shared/conv_range_area/conv_coordinate_range_candidate.sv"
replacement = out / "conv_coordinate_range.sv"
text = candidate.read_text().replace("module conv_coordinate_range_candidate #", "module conv_coordinate_range #", 1)
replacement.write_text(text)
api = runpy.run_path(str(ROOT / "verif/conv/frontend/tools/run_rtl.py"))
sources = [Path(s).resolve() for s in api["FILES"]]
original_tb = ROOT / "verif/conv/frontend/tests/tb_conv_im2col_frontend.sv"
bench = ROOT / "verif/shared/conv_timing/tb_frontend_compare.sv"
assert sources.count(original) == 1 and sources.count(original_tb) == 1
sources = [bench if p == original_tb else p for p in sources]
source_api = runpy.run_path(str(ROOT / "scripts/rtl/source_files.py"))
inputs = source_api["input_files"](sources, ROOT, include_dirs=[ROOT / "include"])
inputs = list(dict.fromkeys([*inputs, candidate, Path(__file__)]))
sha = lambda path: hashlib.sha256(path.read_bytes()).hexdigest()
hashes = {str(p):sha(p) for p in inputs}
vectors=out/"vectors.txt"
subprocess.run([sys.executable,str(ROOT/"verif/conv/frontend/tests/gen_rtl_vectors.py"),"--size","16","--out",str(vectors)],check=True)
params={"SIZE":16,"CACHE_SETS":16,"CACHE_WAYS":2,"LINE_BYTES":128,"USE_TILE_PATH":0,
        "LANES":8,"BUS_WIDTH":64,"NARROW_MODE":0,"PREFETCH":1,"WINDOWED":1,"HINT_ACTIVITY":1}
results=[]
env=dict(os.environ,TMPDIR=str(out),TMP=str(out),TEMP=str(out),PYTHONDONTWRITEBYTECODE="1")
for variant in ("reference","candidate"):
    target=out/variant
    target.mkdir()
    files=[replacement if variant=="candidate" and p==original else p for p in sources]
    command=["verilator","--binary","--timing","--assert","-Wall","-Wno-fatal",
             "-I"+str(ROOT/"include"),"-DCONV_ASSERT","-DNPU_SIM_ASSERT",
             "--top-module","tb_conv_im2col_frontend",*[f"-G{k}={v}" for k,v in params.items()],
             "--Mdir",str(target/"obj"),"-j","1",*map(str,files)]
    print("compiling",variant,flush=True)
    with (target/"build.log").open("w") as log:
        subprocess.run(command,cwd=target,env=env,stdout=log,stderr=subprocess.STDOUT,check=True,timeout=7200)
    with (target/"run.log").open("w") as log:
        subprocess.run([str(target/"obj/Vtb_conv_im2col_frontend"),"+VECTORS="+str(vectors)],
                       cwd=target,env=env,stdout=log,stderr=subprocess.STDOUT,check=True,timeout=1800)
    log=(target/"run.log").read_text()
    if not re.search(r"^RTL_FRONTEND_PASS jobs=42 ",log,re.M): raise RuntimeError("frontend vectors incomplete")
    if not re.search(r"^HINT_COVERAGE accepts=[1-9]\d* finals=[1-9]\d* cancels=[1-9]\d*$",log,re.M):
        raise RuntimeError("hint activity incomplete")
    results.append([line for line in log.splitlines() if line.startswith("CYCLE_TRACE ")])
if not results[0] or results[0]!=results[1]: raise RuntimeError("frontend cycle trace mismatch")
if any(sha(Path(p))!=value for p,value in hashes.items()): raise RuntimeError("source changed during run")
(out/"summary.json").write_text(json.dumps({"cycles":len(results[0]),"inputs":hashes,"vectors":sha(vectors),"parameters":params},indent=2))
print("FRONTEND_COMPARE_PASS",len(results[0]),flush=True)
