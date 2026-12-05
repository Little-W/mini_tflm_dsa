from pathlib import Path
import runpy
import sys

root = Path(__file__).resolve().parents[3]
snapshot = Path(__file__).parent / "engine_frozen"
test_directory = snapshot / "test/vector_engine"
sys.path.insert(0, str(test_directory))
module = runpy.run_path(str(test_directory / "run.py"))
module["main"].__globals__["ROOT"] = root
raise SystemExit(module["main"]())
