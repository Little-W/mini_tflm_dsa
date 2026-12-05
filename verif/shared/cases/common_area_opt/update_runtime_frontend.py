from pathlib import Path
import sys

root = Path(__file__).resolve().parents[2]
dst = Path(sys.argv[1]).resolve() / "candidate/rtl/npu/conv/im2col/control"
candidate = (root / "build/common_area_opt_runtime_miter/runtime_candidate.sv").read_text()
candidate = candidate.replace("module runtime_candidate #(\n", "module conv_im2col_runtime_registers #(\n", 1)
source = (root / "test/common_area_opt/runtime_decode_shared.sv").read_text()
combined = dst / "conv_im2col_runtime_registers.sv"
if combined.read_text() != candidate + "\n" + source:
    raise ValueError("candidate snapshot differs from the generated input")
helper = dst / "runtime_decode_candidate.sv"
if helper.exists():
    raise FileExistsError(helper)
combined.write_text(candidate)
helper.write_text("`default_nettype none\n" + source[source.index("module runtime_decode_candidate #("):])
print("split generated candidate into separately named modules")
