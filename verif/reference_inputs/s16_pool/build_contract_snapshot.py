from pathlib import Path
import shutil
import sys

root = Path(__file__).resolve().parents[3]
out = Path(sys.argv[1]).resolve()
if out.exists():
    raise FileExistsError(out)
for name in ("rtl", "include", "test/monitors"):
    shutil.copytree(root / name, out / name)
observer = out / "test/monitors/vector_engine_observer.sv"
with observer.open("a") as target:
    target.write("\n" + (root / "test/common_area_opt/s16_pool/s16_window_coverage.sv").read_text())
    target.write("\n" + (root / "test/common_area_opt/s16_pool/vector_pool_contract_observer.sv").read_text())
    if "--prefetch" in sys.argv[2:]:
        for name in ("s16_prefetch_coverage.sv", "vector_prefetch_contract_observer.sv"):
            target.write("\n" + (root / "test/common_area_opt/s16_pool" / name).read_text())
    if "--adapter" in sys.argv[2:]:
        for name in ("s16_avg_pool_divider.sv", "s16_avg_pool_pipelined.sv",
                     "s16_avg_pool_parallel.sv", "s16_pool_shared_finish.sv",
                     "s16_spatial_pool_adapter.sv", "vector_spatial_adapter_observer.sv"):
            target.write("\n" + (root / "test/common_area_opt/s16_pool" / name).read_text())
print(f"created isolated contract observation sources in {out}")
