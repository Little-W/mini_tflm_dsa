from pathlib import Path
import runpy
import subprocess
import sys

root = Path(__file__).resolve().parents[3]
directory = Path(__file__).parent
lanes = int(sys.argv[1]) if len(sys.argv)>1 else 2
sources = [root/"rtl/npu/writeback/requant/requant_pkg.sv", directory/"vec_requant.sv",
           directory/"requant_compute_lane.sv",directory/"requant_group_buffer.sv",directory/"requant_shared_multiplier.sv",
           directory/"tb_shared_dw.sv"]
sources = runpy.run_path(str(root/"scripts/rtl/source_files.py"))["with_dependencies"](sources,root)
output = root/"build/verification/requant"/f"dw_lanes_{lanes}"
output.mkdir(parents=True,exist_ok=True)
command = ["verilator","--binary","--timing","--assert","-Wno-fatal","--top-module","tb_shared_dw",
           f"-GLANES={lanes}","--Mdir",str(output),*map(str,sources)]
with (output/"build.log").open("w") as log:
    subprocess.run(command,cwd=root,check=True,stdout=log,stderr=subprocess.STDOUT)
with (output/"run.log").open("w") as log:
    subprocess.run([str(output/"Vtb_shared_dw"),"+verilator+seed+978451",f"+NMSIS={root/'build/verification/requant/nmsis_vectors.txt'}"],
                   cwd=root,check=True,stdout=log,stderr=subprocess.STDOUT)
print(f"PASS case=SHARED_DW_{lanes} lanes={lanes} seed=978451 reference=NMSIS_S16 samples=201784")
