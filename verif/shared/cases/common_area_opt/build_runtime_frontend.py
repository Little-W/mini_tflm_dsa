from pathlib import Path
import shutil
import sys

root = Path(__file__).resolve().parents[2]
out = Path(sys.argv[1]).resolve()
candidate = (root / "build/common_area_opt_runtime_miter/runtime_candidate.sv").read_text()
candidate = candidate.replace("module runtime_candidate #(\n", "module conv_im2col_runtime_registers #(\n", 1)
if "module conv_im2col_runtime_registers #(\n" not in candidate:
    raise ValueError("candidate module name was not replaced")
helper_source = (root / "test/common_area_opt/runtime_decode_shared.sv").read_text()
helper = "`default_nettype none\n" + helper_source[helper_source.index("module runtime_decode_candidate #("):]
for variant in ("reference", "candidate"):
    dst = out / variant
    if dst.exists():
        raise FileExistsError(dst)
    for name in ("rtl", "include", "scripts/capacity", "test/conv_frontend", "test/monitors", "config"):
        shutil.copytree(root / name, dst / name)
    if variant == "candidate":
        path = dst / "rtl/npu/conv/im2col/control/conv_im2col_runtime_registers.sv"
        path.write_text(candidate)
        (path.parent / "runtime_decode_candidate.sv").write_text(helper)
print(f"created independent frontend sources under {out}")
