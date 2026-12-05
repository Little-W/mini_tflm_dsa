from pathlib import Path
import shutil

root = Path(__file__).resolve().parents[3]
source = root / "test/vector_timing_opt/int16_engine_work_v5"
destination = root / "test/common_area_opt/s16_pool/engine_work"
if destination.exists():
    raise FileExistsError(destination)
shutil.copytree(source, destination)
module_directory = destination / "rtl/npu/conv/vector/s16_pool"
module_directory.mkdir(parents=True)
for name in ("s16_avg_pool_divider.sv", "s16_avg_pool_pipelined.sv",
             "s16_avg_pool_parallel.sv", "s16_pool_shared_finish.sv",
             "s16_window_coverage.sv", "s16_prefetch_coverage.sv",
             "s16_spatial_pool_control.sv"):
    shutil.copy2(Path(__file__).parent / name, module_directory / name)
print(destination)
