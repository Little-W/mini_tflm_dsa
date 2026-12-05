#!/usr/bin/env python3
"""将真实 NMSIS 内核结果组成不同通道数量的测试像素。"""
from pathlib import Path

root = Path(__file__).resolve().parents[5]
samples = []
for name in ("nmsis_dw_vectors.txt", "nmsis_dw_midpoints.txt"):
    source = root / "test/matrix_area_opt/s16_driver" / name
    with source.open(encoding="ascii") as stream:
        for index, line in enumerate(stream):
            if index < 96 or index % 97 == 0:
                samples.append(line.split())
target = Path(__file__).with_name("s16_nmsis_var_cases.txt")
position = 0
cases = 0
with target.open("w", encoding="ascii") as out:
    while position < len(samples):
        count = min(1 + cases % 16, len(samples) - position)
        out.write(f"{count:02x} 01 8000 7fff\n")
        for activation, weight, bias, multiplier, _, shift, expected in samples[position:position+count]:
            out.write(f"{bias} {multiplier} {shift} {expected}\n{activation} {weight}\n")
        position += count
        cases += 1
print(f"{cases} pixels and {position} channels: {target}")
