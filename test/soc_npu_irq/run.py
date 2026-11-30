#!/usr/bin/env python3
import os
import struct
import subprocess
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[2]
here = Path(__file__).resolve().parent
out = root / 'build/soc_npu_irq'
out.mkdir(parents=True, exist_ok=True)

def run(args, cwd, logfile):
    with (out / logfile).open('w') as log:
        log.write(' '.join(map(str, args)) + '\n')
        log.flush()
        subprocess.run(list(map(str, args)), cwd=cwd, stdout=log, stderr=subprocess.STDOUT, check=True)

production = '--production' in sys.argv
run(['clang', '--target=riscv32-unknown-elf', '-march=rv32im', '-mabi=ilp32',
     '-fuse-ld=lld', '-O2', '-ffreestanding', '-fno-builtin', '-nostdlib',
     '-ffunction-sections', '-fdata-sections', '-Wl,--gc-sections',
     '-I', root/'drivers', '-T', here/'link.ld', '-Wl,--build-id=none',
     *(['-DPRODUCTION_IRQ', '-DDSA_PICORV32_IRQ', root/'veri/soc_csrc/start.S', root/'drivers/dsa_accel.c']
       if production else [here/'start.S']), here/'firmware.c', here/'runtime.c', '-o', out/'cpu.elf'], root, 'firmware.log')
elf = (out/'cpu.elf').read_bytes()
assert elf[:5] == b'\x7fELF\x01'
phoff = struct.unpack_from('<I', elf, 28)[0]
phsize, phnum = struct.unpack_from('<HH', elf, 42)
image = bytearray(524288)
for i in range(phnum):
    typ, offset, vaddr, paddr, size, memsize, flags, align = struct.unpack_from('<8I', elf, phoff+i*phsize)
    if typ == 1 and size:
        assert paddr+size <= len(image)
        image[paddr:paddr+size] = elf[offset:offset+size]
(out/'cpu.mem').write_text(''.join(f'{w:08x}\n' for (w,) in struct.iter_unpack('<I', image)))
if '--reuse' not in sys.argv:
    run(['verilator','-O0','--binary','--timing','--assert','-sv','--top-module','tb','-Wno-fatal',
     '--Mdir',out/'obj','-j',str(min(8,os.cpu_count() or 1)),
     '--output-groups','0','--output-split','12000', '-CFLAGS','-std=c++20 -O2',
     '-MAKEFLAGS','OPT_FAST=-O2 OPT_SLOW=-O0 VK_PCH_I_FAST= VK_PCH_I_SLOW= CFG_CXXFLAGS_PCH=-E',
     '-DGEMPACT_PS_COMPRESS','-DGEMMORA_PS_POOL_BYTES=49152',
     '-f',root/'veri/flist/dut_axi_soc.f',here/'tb.sv'], root/'veri/sim','compile.log')
logname = 'production.log' if production else 'simulation.log'
run([out/'obj/Vtb', f'+EXPECTED_JOBS={7 if production else 3}'],out,logname)
print((out/logname).read_text())
