from hashlib import sha256
from pathlib import Path
import shutil

root = Path(__file__).resolve().parents[3]
directory = Path(__file__).parent
vector = root / "test/vector_timing_opt/int16_engine_work_v9"
pool = directory / "engine_frozen"
merged = directory / "merged_engine"
if merged.exists():
    raise FileExistsError(merged)
pool_names = ("s16_avg_pool_divider.sv", "s16_avg_pool_pipelined.sv",
              "s16_avg_pool_parallel.sv", "s16_pool_shared_finish.sv",
              "s16_window_coverage.sv", "s16_prefetch_coverage.sv",
              "s16_spatial_pool_control.sv")
inputs = [path for path in vector.rglob("*") if path.is_file() and
          path.suffix in (".sv", ".v", ".svh", ".h", ".c", ".cpp", ".py", ".vlt") and
          "__pycache__" not in path.parts]
inputs += [pool / "rtl/npu/conv/vector/s16_pool" / name for name in pool_names]
inputs += [pool / "nmsis_engine_vectors.txt", pool / "test/vector_engine/main.cpp"]
digests = [(sha256(path.read_bytes()).hexdigest(), path.relative_to(root)) for path in sorted(inputs)]
shutil.copytree(vector, merged)
module_directory = merged / "rtl/npu/conv/vector/s16_pool"
module_directory.mkdir(parents=True)
for name in pool_names:
    shutil.copy2(pool / "rtl/npu/conv/vector/s16_pool" / name, module_directory / name)
shutil.copy2(pool / "nmsis_engine_vectors.txt", merged / "nmsis_engine_vectors.txt")
with (merged / "merge_inputs.sha256").open("w") as output:
    for digest,path in digests:
        output.write(f"{digest}  {path}\n")
print(merged)
