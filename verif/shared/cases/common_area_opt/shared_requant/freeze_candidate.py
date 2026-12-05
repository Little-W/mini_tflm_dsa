from hashlib import sha256
from pathlib import Path
import shutil

root=Path(__file__).resolve().parents[3]
directory=Path(__file__).parent
output=root/"build/verification/requant/frozen_v1"
output.mkdir(parents=True,exist_ok=False)
names=("vec_requant.sv","requant_compute_lane.sv","requant_shared_multiplier.sv","requant_group_buffer.sv")
for name in names:
    shutil.copy2(directory/name,output/name)
with (output/"sources.sha256").open("w") as manifest:
    for name in names:
        path=output/name
        manifest.write(f"{sha256(path.read_bytes()).hexdigest()}  {path.relative_to(root)}\n")
print("PASS case=FREEZE_SHARED_REQUANT files=4")
