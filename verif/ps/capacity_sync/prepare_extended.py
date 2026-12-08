#!/usr/bin/env python3
import os
import re
import sys
from pathlib import Path
root=Path(os.environ['PS_CAPACITY_ROOT'])
out=Path(__file__).resolve().parent
ref=root/'rtl/npu/ps_compact/ps_frame_store.sv'
candidate=out/'candidate.sv'
reference=out/'extended_reference.sv'
current=out/'extended_candidate.sv'
reference.write_text(re.sub(r'\bmodule ps_frame_store\b','module ps_frame_store_ref',ref.read_text(),count=1))
current.write_text(re.sub(r'\bmodule ps_frame_store_candidate\b','module ps_frame_store',candidate.read_text(),count=1))
sys.path.insert(0,str(root/'scripts/rtl'))
from source_files import with_dependencies
sources=with_dependencies([root/'verif/ps/raw_store/tb.sv',current,reference],root)
(out/'extended_sources.txt').write_text(''.join(str(p)+'\n' for p in sources))
bench=(root/'verif/ps/raw_store/tb.sv').read_text()
for old,new in [('[1:0] frame_id','[3:0] frame_id'),('[39:0] read_addresses,write_addresses','[47:0] read_addresses,write_addresses'),
                ('[9:0] ram_read_addr','[11:0] ram_read_addr'),('[9:0] ref_ram_read_addr','[11:0] ref_ram_read_addr'),
                ('p*10+:10','p*12+:12'),('.FRAME_COUNT(4),.POOL_BYTES(16384),.BANK_BYTES(2048)',
                 '.FRAME_COUNT(16),.POOL_BYTES(49152),.BANK_BYTES(8192)'),
                ('.EXTERNAL_RAM(1),.DIRECTORY_ROWS(4*MAX_FRAME_ROWS),.RAM_ADDR_BITS(10)',
                 '.EXTERNAL_RAM(1),.p_fixed_ps_channels(1),.DIRECTORY_ROWS(1024),.RAM_ADDR_BITS(12)'),
                (".cfg_pool_bank_words(32'd128)",".cfg_pool_bank_words(32'd512)"),
                (".cfg_directory_stride(32'(MAX_FRAME_ROWS))",".cfg_directory_stride(32'd32)")]:
    if old not in bench: raise RuntimeError('missing bench pattern: '+old)
    bench=bench.replace(old,new)
(out/'production_tb.sv').write_text(bench)
sources=with_dependencies([out/'production_tb.sv',current,reference],root)
(out/'production_sources.txt').write_text(''.join(str(p)+'\n' for p in sources))
(out/'production_large_tb.sv').write_text(bench.replace(".cfg_directory_stride(32'd32)",".cfg_directory_stride(32'd256)"))
sources=with_dependencies([out/'production_large_tb.sv',current,reference],root)
(out/'production_large_sources.txt').write_text(''.join(str(p)+'\n' for p in sources))
cpp=(out/'concurrent.cpp').read_text()
for old,new in [('1024> mem','4096> mem'),('(10*p))&1023','(12*p))&4095'),
                ('(10*w))&1023','(12*w))&4095'),('banks*128','banks*512'),
                ('banks<=8','banks<=6'),('unsigned rows=banks*512/4;','unsigned rows=256;'),
                ('std::array<std::array<uint32_t,4>,4096> mem{};',
                 'std::array<std::array<std::array<uint32_t,4>,4096>,4> mem{};'),
                ('incoming[p]=mem[a];','incoming[p]=mem[p][a];'),
                ('if((d.ram_write_en>>w)&1)','if(w==p && ((d.ram_write_en>>w)&1))'),
                ('mem[a][w]=d.ram_write_packet','mem[p][a][w]=d.ram_write_packet')]:
    if old not in cpp:raise RuntimeError('missing C++ pattern: '+old)
    cpp=cpp.replace(old,new)
(out/'production_concurrent.cpp').write_text(cpp)
print('sources',len(sources))
