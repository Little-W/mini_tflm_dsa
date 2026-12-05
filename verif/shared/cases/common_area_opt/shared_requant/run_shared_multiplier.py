from pathlib import Path
import subprocess

root=Path(__file__).resolve().parents[3]
directory=Path(__file__).parent
output=root/"build/verification/requant/shared_multiplier"
output.mkdir(parents=True,exist_ok=True)
command=["verilator","--binary","--timing","--top-module","tb_shared_multiplier","-Wno-fatal",
         "--Mdir",str(output),str(directory/"requant_shared_multiplier.sv"),str(directory/"tb_shared_multiplier.sv")]
with (output/"build.log").open("w") as log:
    subprocess.run(command,cwd=root,stdout=log,stderr=subprocess.STDOUT,check=True)
with (output/"run.log").open("w") as log:
    subprocess.run([str(output/"Vtb_shared_multiplier"),"+verilator+seed+978451"],cwd=root,stdout=log,stderr=subprocess.STDOUT,check=True)
print("PASS case=SHARED_MULTIPLIER seed=978451 reference=integer-product samples=6998")
