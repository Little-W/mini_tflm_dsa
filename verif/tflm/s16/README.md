# INT16 host software tests

Run from the repository root:

```sh
python3 verif/tflm/s16/run.py
```

An optional `--out` selects a directory inside `build`. Each invocation creates
an independent run directory containing object files, compiler dependency files,
logs, executables, and `summary.json`. GCC, G++, Python, the project NMSIS and
TFLM sources, and the TFLM downloaded headers are required. The summary records
compiler versions, commands, and SHA-256 hashes of all compiler-discovered
sources and headers, including system headers.

The local test sources cover simulated MMIO status and lifecycle behavior, and INT16
dispatch including global average and maximum pooling software fallback. Each
test uses assertions and a zero exit status; the runner prints a distinct PASS
marker after each successful execution.
