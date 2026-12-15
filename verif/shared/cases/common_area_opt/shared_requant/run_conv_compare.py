from pathlib import Path
from hashlib import sha256
import runpy
import subprocess
import sys

root=Path(__file__).resolve().parents[3]
directory=Path(__file__).parent
lanes=int(sys.argv[1]) if len(sys.argv)>1 else 2
version=sys.argv[2] if len(sys.argv)>2 else "v1"
if version not in ("v1","v2"):
    raise ValueError("unsupported candidate version")
if version=="v2": directory=directory/"v2"
sources=[root/"rtl/npu/writeback/requant/requant_pkg.sv", directory/"requant_shared_multiplier.sv",
         directory/"vec_requant.sv",directory/"requant_compute_lane.sv",directory/"requant_group_buffer.sv",
         root/"test/requant_time_share/tb.sv",root/"test/requant_time_share/main.cpp",
         root/"test/monitors/requant_group_buffer_observer.sv"]
sources=runpy.run_path(str(root/"scripts/rtl/source_files.py"))["with_dependencies"](sources,root)
output=root/"build/verification/requant"/f"{version}_conv_lanes_{lanes}"
output.mkdir(parents=True,exist_ok=True)
inputs=[*sources,Path(__file__).resolve()]
hashes={path:sha256(path.read_bytes()).hexdigest() for path in inputs}
(output/"inputs.sha256").write_text("".join(f"{digest}  {path.relative_to(root)}\n" for path,digest in hashes.items()))
flags=f"-std=c++20 -O1 -DTEST_VLEN=16 -DTEST_LANES={lanes} -DTEST_REUSE=32 -DTEST_BUS=64"
command=["verilator","--cc","--exe","--build","-j","1","--assert","-Wno-fatal",
         "--top-module","requant_time_share_tb","--Mdir",str(output),"-Gp_vlen=16",f"-Gp_lanes={lanes}",
         "-Gp_reuse=32","-Gp_bus_width=64","-CFLAGS",flags,*map(str,sources)]
try:
    with (output/"build.log").open("w") as log:
        subprocess.run(command,cwd=root,check=True,stdout=log,stderr=subprocess.STDOUT)
    with (output/"run.log").open("w") as log:
        subprocess.run([str(output/"Vrequant_time_share_tb")],cwd=root,check=True,stdout=log,stderr=subprocess.STDOUT)
    if hashes!={path:sha256(path.read_bytes()).hexdigest() for path in inputs}:
        raise RuntimeError("测试期间输入文件发生变化")
except (subprocess.CalledProcessError,RuntimeError):
    status=f"FAIL case=SHARED_{version.upper()}_CONV_{lanes} seed=0x6198ac43 reference=integer-rne"
    (output/"status.log").write_text(status+"\n")
    print(status,file=sys.stderr)
    raise
status=f"PASS case=SHARED_{version.upper()}_CONV_{lanes} seed=0x6198ac43 reference=integer-rne"
(output/"status.log").write_text(status+"\n")
print(status)
