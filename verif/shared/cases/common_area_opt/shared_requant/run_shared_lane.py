from pathlib import Path
import runpy
import subprocess

root=Path(__file__).resolve().parents[3]
directory=Path(__file__).parent
sources=[root/"rtl/npu/writeback/requant/requant_pkg.sv",directory/"requant_shared_multiplier.sv",
         directory/"requant_compute_lane.sv",directory/"tb_shared_lane.sv"]
sources=runpy.run_path(str(root/"scripts/rtl/source_files.py"))["with_dependencies"](sources,root)
output=root/"build/verification/requant/shared_lane"
output.mkdir(parents=True,exist_ok=True)
command=["verilator","--binary","--timing","--assert","-Wno-fatal","--top-module","tb_shared_lane",
         "--Mdir",str(output),*map(str,sources)]
with (output/"build.log").open("w") as log:
    subprocess.run(command,cwd=root,check=True,stdout=log,stderr=subprocess.STDOUT)
with (output/"run.log").open("w") as log:
    subprocess.run([str(output/"Vtb_shared_lane"),"+verilator+seed+978451"],cwd=root,check=True,stdout=log,stderr=subprocess.STDOUT)
print("PASS case=SHARED_LANE seed=978451 reference=integer-rne samples=1001")
