from hashlib import sha256
from pathlib import Path
import runpy
import shutil
import sys

root=Path(__file__).resolve().parents[3]
directory=Path(__file__).parent
candidate=directory/"v2"
version=int(sys.argv[1]) if len(sys.argv)>1 else 2
output=root/"build/verification/requant"/f"frozen_v{version}"
output.mkdir(parents=True,exist_ok=False)
names=("vec_requant.sv","requant_compute_lane.sv","requant_shared_multiplier.sv","requant_group_buffer.sv",
       "tb_shared_dw.sv","tb_shared_lane.sv")
for name in names:
    shutil.copy2(candidate/name,output/name)
for name in ("nmsis_lane_vectors.cpp","tb_shared_multiplier.sv"):
    shutil.copy2(directory/name,output/name)
sources=[root/"rtl/npu/writeback/requant/requant_pkg.sv",output/"vec_requant.sv",output/"requant_compute_lane.sv",
         output/"requant_shared_multiplier.sv",output/"requant_group_buffer.sv",output/"tb_shared_dw.sv"]
sources=runpy.run_path(str(root/"scripts/rtl/source_files.py"))["with_dependencies"](sources,root)
sources+=list(output.glob("*.cpp"))+[output/"tb_shared_lane.sv",output/"tb_shared_multiplier.sv",
    directory/"run_v2.py",directory/"run_conv_compare.py",directory/"run_cycle_equivalence.py",directory/"generate_nmsis.py",
    root/"test/requant_time_share/tb.sv",root/"test/requant_time_share/main.cpp",
    root/"rtl/npu/writeback/requant/vec_requant.sv",root/"rtl/npu/writeback/requant/requant_compute_lane.sv",
    root/"drivers/tflm/NMSIS/NN/Include/riscv_nnsupportfunctions.h",
    root/"test/matrix_area_opt/s16_driver/host_nmsis_compat.h",root/"build/verification/requant/nmsis_vectors.txt"]
with (output/"inputs.sha256").open("w") as manifest:
    for path in sorted(set(sources)):
        manifest.write(f"{sha256(path.read_bytes()).hexdigest()}  {path.relative_to(root)}\n")
print(f"PASS case=FREEZE_SHARED_REQUANT_V{version} seed=978451")
