#!/usr/bin/env python3
"""Enumerate the coefficient decoding under four-state reuse inputs."""
from itertools import product

codes = {2: 1, 4: 2, 8: 3, 16: 4, 32: 5, 64: 6}
known_controls = unknown_controls = comparisons = 0
for digits in product('01xz', repeat=7):
    known = all(bit in '01' for bit in digits)
    value = int(''.join(digits), 2) if known else None
    if known: known_controls += 1
    else: unknown_controls += 1
    factor = value if value in (*codes, 25) else 1
    shift = codes.get(value, 0)
    for tile in range(128):
        old = tile * factor & 127
        new = (25 * tile if value == 25 else tile << shift) & 127
        assert old == new
        comparisons += 1
print(f'FOUR_STATE_DECODE_PASS width=7 controls={known_controls+unknown_controls} '
      f'unknown_controls={unknown_controls} known_tile_values=128 comparisons={comparisons}')
