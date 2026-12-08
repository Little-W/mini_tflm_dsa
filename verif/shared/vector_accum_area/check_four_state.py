from itertools import product

values = "01xz"

def and4(a, b):
    if "0" in (a, b):
        return "0"
    return "1" if a == b == "1" else "x"

def or4(a, b):
    if "1" in (a, b):
        return "1"
    return "0" if a == b == "0" else "x"

count = 0
for cf, bw, cw, pe, bias, const in product(values, repeat=6):
    a, b, c = and4(cf, pe), and4(bw, bias), and4(cw, const)
    assert or4(or4(a, b), c) == or4(or4(a, c), b)
    count += 1
print(f"four-state bit truth table passed: {count} cases")
