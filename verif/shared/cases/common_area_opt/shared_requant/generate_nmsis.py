from hashlib import sha256
from pathlib import Path
import subprocess

root=Path(__file__).resolve().parents[3]
directory=Path(__file__).parent
output=root/"build/verification/requant"
output.mkdir(parents=True,exist_ok=True)
binary=output/"nmsis_generator"
vectors=output/"nmsis_vectors.txt"
command=["g++","-std=gnu++17","-O2","-D__GNUC_PYTHON__","-include",
         str(root/"test/matrix_area_opt/s16_driver/host_nmsis_compat.h"),
         "-I"+str(root/"drivers/tflm/NMSIS/NN/Include"),str(directory/"nmsis_lane_vectors.cpp"),"-o",str(binary)]
with (output/"nmsis_build.log").open("w") as log:
    subprocess.run(command,cwd=root,stdout=log,stderr=subprocess.STDOUT,check=True)
with vectors.open("w") as data:
    subprocess.run([str(binary)],cwd=root,stdout=data,check=True)
digest=sha256(vectors.read_bytes()).hexdigest()
if digest!="6e6be226b0f398c4f7cf9a21eb4c699dc559e727ee2463170fac910604524473":
    raise RuntimeError("NMSIS reference data differs from the recorded seed")
print(f"PASS case=NMSIS_REFERENCE seed=978451 samples=201784 sha256={digest}")
