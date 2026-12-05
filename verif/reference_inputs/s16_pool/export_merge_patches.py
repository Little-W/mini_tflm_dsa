from difflib import unified_diff
from hashlib import sha256
from pathlib import Path

root = Path(__file__).resolve().parents[3]
directory = Path(__file__).parent
original = root / "test/vector_timing_opt/int16_engine_work_v9"
merged = directory / "merged_engine"
out = directory / "merge_patches"
out.mkdir(exist_ok=False)
files = (
    "rtl/npu/conv/vector/vector_engine.sv",
    "rtl/npu/conv/vector/vector_config_check.sv",
    "rtl/npu/conv/vector/control/vector_engine_control.sv",
    "rtl/npu/conv/vector/address/vector_engine_address.sv",
    "rtl/npu/conv/vector/operand/vector_engine_operand_store.sv",
    "test/vector_engine/main.cpp",
)
for index, relative in enumerate(files, 1):
    old = (original / relative).read_text().splitlines(keepends=True)
    new = (merged / relative).read_text().splitlines(keepends=True)
    patch = "".join(unified_diff(old, new, fromfile="a/" + relative, tofile="b/" + relative))
    if not patch:
        raise ValueError(f"missing change: {relative}")
    (out / f"{index:02d}_{Path(relative).name}.patch").write_text(patch)
with (out / "patches.sha256").open("w") as manifest:
    for path in sorted(out.glob("*.patch")):
        manifest.write(f"{sha256(path.read_bytes()).hexdigest()}  {path.relative_to(root)}\n")
print(out)
