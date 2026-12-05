import csv
import re
import sys
from pathlib import Path

directory = Path(__file__).parent
baseline = list(csv.DictReader((directory / "s16_pool_engine_results.csv").open(newline="")))
log_path = Path(sys.argv[1])
text = log_path.read_text()
if "S16_POOL_NMSIS_PASS cases=12" not in text:
    raise ValueError("missing 12-case NMSIS pass result")
for record in baseline:
    case = int(record["case"])
    match = re.search(r"^CASE s16_nmsis_" + str(case) + r" (.+)$",text,re.MULTILINE)
    if match is None:
        raise ValueError(f"missing case {case}")
    metrics = dict(item.split("=",1) for item in match.group(1).split())
    old = int(record["cycles"])
    current = int(metrics["cycles"])
    if int(metrics["write_bytes"]) != int(record["write_bytes"]):
        raise ValueError(f"output byte count mismatch in case {case}")
    if metrics["window_requests"] != metrics["window_completions"]:
        raise ValueError(f"window requests did not drain in case {case}")
    if int(metrics["window_requests"]) != int(record["window_requests"]):
        raise ValueError(f"window request count mismatch in case {case}")
    print(f"{case:2d} frozen={old:5d} merged={current:5d} delta={current-old:+5d}")
