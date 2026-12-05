from hashlib import sha256
from pathlib import Path
import shutil

root = Path(__file__).resolve().parents[3]
directory = Path(__file__).parent
source = directory / "engine_work"
destination = directory / "engine_frozen"
if destination.exists():
    raise FileExistsError(destination)
shutil.copytree(source, destination)
shutil.copy2("/tmp/s16_pool_engine_vectors.txt", destination / "nmsis_engine_vectors.txt")
inputs = [directory / "nmsis_engine_vectors.cpp",
          root / "test/matrix_area_opt/s16_driver/host_nmsis_compat.h",
          root / "drivers/tflm/NMSIS/NN/Source/PoolingFunctions/riscv_avgpool_s16.c",
          root / "drivers/tflm/NMSIS/NN/Source/PoolingFunctions/riscv_max_pool_s16.c"]
inputs += [path for path in destination.rglob("*") if path.is_file() and
           (path.suffix in (".sv", ".v", ".svh", ".h", ".c", ".cpp", ".py", ".vlt", ".txt")) and
           "__pycache__" not in path.parts]
with (destination / "frozen_sources.sha256").open("w") as output:
    for path in sorted(inputs):
        output.write(f"{sha256(path.read_bytes()).hexdigest()}  {path.relative_to(root)}\n")
print(destination)
