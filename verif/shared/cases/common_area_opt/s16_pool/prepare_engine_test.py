from pathlib import Path
import shutil

root = Path(__file__).resolve().parents[3]
snapshot = Path(__file__).parent / "engine_work"
for relative in ("scripts/rtl", "test/monitors"):
    destination = snapshot / relative
    if not destination.exists():
        shutil.copytree(root / relative, destination)
destination = snapshot / "test/conv_npu/simulator.vlt"
destination.parent.mkdir(parents=True, exist_ok=True)
if not destination.exists():
    shutil.copy2(root / "verif/conv/npu/simulator.vlt", destination)
print(snapshot)
