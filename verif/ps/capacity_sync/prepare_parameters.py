#!/usr/bin/env python3
from pathlib import Path
base=Path(__file__).resolve().parent
text=(base/'tb_capacity.sv').read_text()
replacements=[
 ('localparam int MAX_FRAME_ROWS=256, FRAME_COUNT=16, POOL_BYTES=49152, BANK_BYTES=8192, RAM_ADDR_BITS=12;',
  'localparam int MAX_FRAME_ROWS=47, FRAME_COUNT=6, POOL_BYTES=16384, BANK_BYTES=2048, RAM_ADDR_BITS=10;'),
 ("cfg_pool_bank_words=$urandom_range(256,512)","cfg_pool_bank_words=$urandom_range(64,128)"),
 ("cfg_directory_stride=$urandom_range(16,32)","cfg_directory_stride=$urandom_range(8,12)"),
 ('.DIRECTORY_ROWS(1024)','.DIRECTORY_ROWS(282)')]
for old,new in replacements:
    if old not in text:raise RuntimeError('missing pattern: '+old)
    text=text.replace(old,new)
(base/'tb_capacity_nonpower.sv').write_text(text)
lines=(base/'sources.txt').read_text().splitlines()
new=[str(base/'tb_capacity_nonpower.sv') if Path(p).name=='tb_capacity.sv' else p for p in lines]
(base/'sources_nonpower.txt').write_text(''.join(p+'\n' for p in new))
