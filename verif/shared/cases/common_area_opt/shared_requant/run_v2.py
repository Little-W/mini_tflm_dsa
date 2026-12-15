from pathlib import Path
from hashlib import sha256
import runpy
import subprocess
import sys

root=Path(__file__).resolve().parents[3]
directory=Path(__file__).parent/"v2"
lanes=int(sys.argv[1]) if len(sys.argv)>1 else 2
sources=[root/"rtl/npu/writeback/requant/requant_pkg.sv",directory/"vec_requant.sv",directory/"requant_compute_lane.sv",
         directory/"requant_group_buffer.sv",directory/"requant_shared_multiplier.sv",directory/"tb_shared_dw.sv"]
sources=runpy.run_path(str(root/"scripts/rtl/source_files.py"))["with_dependencies"](sources,root)
output=root/"build/verification/requant"/f"v2_dw_lanes_{lanes}"
output.mkdir(parents=True,exist_ok=True)
inputs=[*sources,Path(__file__).resolve(),root/"build/verification/requant/nmsis_vectors.txt"]
hashes={path:sha256(path.read_bytes()).hexdigest() for path in inputs}
(output/"inputs.sha256").write_text("".join(f"{digest}  {path.relative_to(root)}\n" for path,digest in hashes.items()))
command=["verilator","--binary","--timing","--assert","-Wno-fatal","--top-module","tb_shared_dw",
         f"-GLANES={lanes}","--Mdir",str(output),*map(str,sources)]
try:
    with (output/"build.log").open("w") as log:
        subprocess.run(command,cwd=root,check=True,stdout=log,stderr=subprocess.STDOUT)
    with (output/"run.log").open("w") as log:
        subprocess.run([str(output/"Vtb_shared_dw"),"+verilator+seed+978451",
                        f"+NMSIS={root/'build/verification/requant/nmsis_vectors.txt'}"],
                       cwd=root,check=True,stdout=log,stderr=subprocess.STDOUT)
    if hashes!={path:sha256(path.read_bytes()).hexdigest() for path in inputs}:
        raise RuntimeError("测试期间输入文件发生变化")
except (subprocess.CalledProcessError,RuntimeError):
    status=f"FAIL case=SHARED_V2_DW_{lanes} lanes={lanes} seed=978451 reference=NMSIS_S16"
    (output/"status.log").write_text(status+"\n")
    print(status,file=sys.stderr)
    raise
status=f"PASS case=SHARED_V2_DW_{lanes} lanes={lanes} seed=978451 reference=NMSIS_S16 samples=201784"
(output/"status.log").write_text(status+"\n")
print(status)
