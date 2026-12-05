import csv
import re
from pathlib import Path

root = Path(__file__).resolve().parents[3]
directory = Path(__file__).parent
tokens = (directory / "engine_frozen/nmsis_engine_vectors.txt").read_text().split()
count = int(tokens[0])
offset = 1
records = []
for index in range(count):
    h,w,c,kh,kw,stride,pad,lower,upper,oh,ow,mode = map(int,tokens[offset:offset+12])
    offset += 12
    input_count = h*w*c
    output_count = oh*ow*c
    offset += input_count + output_count
    records.append(dict(case=index, operation="max" if mode else "average", h=h,w=w,channels=c,
                        kernel_h=kh,kernel_w=kw,stride=stride,padding=pad,
                        output_h=oh,output_w=ow,activation_min=lower,activation_max=upper,
                        input_elements=input_count,output_elements=output_count))
if offset != len(tokens) or count != 12:
    raise ValueError("unexpected vector format")
log = (root / "build/s16_pool_frozen_e2e/pe8/functional.log").read_text()
for record in records:
    match = re.search(r"^CASE s16_nmsis_" + str(record["case"]) + r" (.+)$",log,re.MULTILINE)
    if match is None:
        raise ValueError(f"missing case {record['case']}")
    metrics = dict(item.split("=",1) for item in match.group(1).split())
    for name in ("cycles","compute","dma_wait","read_bytes","write_bytes","window_requests","window_completions"):
        record[name] = int(metrics[name])
    if record["write_bytes"] != 2*record["output_elements"]:
        raise ValueError(f"unexpected output byte count {record['case']}")
    if record["window_requests"] != record["window_completions"]:
        raise ValueError(f"window request did not drain {record['case']}")
destination = directory / "s16_pool_engine_results.csv"
with destination.open("w",newline="") as output:
    writer = csv.DictWriter(output,fieldnames=list(records[0]))
    writer.writeheader()
    writer.writerows(records)
print(destination)
for record in records:
    print(f"{record['case']:2} {record['operation']:7} {record['h']}x{record['w']}x{record['channels']:2} "
          f"kernel={record['kernel_h']}x{record['kernel_w']} output={record['output_elements']:3} "
          f"cycles={record['cycles']:5}")
