from pathlib import Path
import shutil
import sys

root = Path(__file__).resolve().parents[2]
out = Path(sys.argv[1]).resolve()
for variant in ("reference", "candidate"):
    shutil.copytree(root / "scripts/rtl", out / variant / "scripts/rtl")
print("added frontend source-discovery scripts")
