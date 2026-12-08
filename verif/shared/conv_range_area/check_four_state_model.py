from itertools import product
from random import Random

SYMBOLS = '01xz'

def unknown(bits):
    return any(bit in 'xz' for bit in bits)

def subtract(a, b):
    assert len(a) == len(b)
    if unknown(a + b):
        return 'x' * len(a)
    return format((int(a, 2) - int(b, 2)) % (1 << len(a)), f'0{len(a)}b')

def helper(low_a, low_b, high_a, high_b, segment_width):
    low_width, high_width = len(low_a), len(high_a)
    packed_a = '0' * (segment_width - high_width) + high_a + '1' * (segment_width - low_width) + low_a
    packed_b = '0' * (segment_width - high_width) + high_b + '0' * (segment_width - low_width) + low_b
    packed = subtract(packed_a, packed_b)
    low = subtract(low_a, low_b) if unknown(high_a + high_b) else packed[-low_width:]
    high = subtract(high_a, high_b) if unknown(low_a + low_b) else packed[-segment_width-high_width:-segment_width]
    return low, high

count=0
for values in product(SYMBOLS, repeat=8):
    low_a=''.join(values[0:2]);low_b=''.join(values[2:4])
    high_a=''.join(values[4:6]);high_b=''.join(values[6:8])
    assert helper(low_a,low_b,high_a,high_b,4)==(subtract(low_a,low_b),subtract(high_a,high_b))
    count+=1
rng=Random(700234)
for _ in range(20000):
    operands=[''.join(rng.choice(SYMBOLS) for _ in range(17)) for _ in range(4)]
    assert helper(*operands,24)==(subtract(operands[0],operands[1]),subtract(operands[2],operands[3]))
for a in range(65536):
    for b in (0,1,a,max(0,a-1),min(65535,a+1),65535):
        diff=(a-b)&0x1ffff
        assert bool(diff & 0x10000)==(a<b)
print(f'abstract four-state packed subtraction: {count} exhaustive and 20000 sampled cases')
print('borrow boundary sweep passed for all 65536 values')
