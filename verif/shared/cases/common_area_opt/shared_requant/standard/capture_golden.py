#!/usr/bin/env python3
"""使用原正式RTL生成可复核的固定逐周期参考数据。"""
import json
import gzip
import os
import shutil
from pathlib import Path
import runpy
import subprocess

HERE=Path(__file__).resolve().parent
api=runpy.run_path(str(HERE/"run_shared.py"))
root=api["ROOT"]
out=root/"build/verification/requant/original_cycle_reference_v2"
out.mkdir(parents=True,exist_ok=True)
baseline=root/"rtl/npu/writeback/requant"
if api["digest"](baseline/"vec_requant.sv")!="2cc1cb932b439797d67ba33b3719fd3a47bb7ffffd812d685a9725cd073fe5d7":
    raise RuntimeError("正式量化RTL与原实现摘要不一致")
if api["digest"](baseline/"requant_compute_lane.sv")!="0191ad315639416ad625333f0b4ee59115b218af21e354fee0f2a8c14d351455":
    raise RuntimeError("正式量化运算RTL与原实现摘要不一致")
verilator=api["checked_tool"]("verilator")
version=subprocess.run([verilator,"--version"],cwd=out,env=api["tool_environment"](out),check=True,text=True,capture_output=True).stdout.strip()
report={"schema_version":1,"seed":978451,"algorithm":"FNV-1a-64 little-endian uint64 observations",
        "observations":["group_start and group_ready handshake","input_valid","group_ready","output_valid",
                        "out_tile_done","each valid output s8 and s16 lane"],
        "stimulus_encoding":"每周期37个小端无符号64位字段，依次为复位/初始化、配置、组输入、DMA返回和16个通道输入",
        "capture_script_sha256":api["digest"](HERE/"capture_golden.py"),
        "runner_sha256":api["digest"](HERE/"run_shared.py"),
        "verilator":version,"verilator_path":verilator,"cases":{}}
for lanes in (2,16):
    directory=out/f"lanes_{lanes}";directory.mkdir(parents=True,exist_ok=True)
    tb,main=api["prepare_cycle_sources"](directory,report["seed"])
    sources=api["resolve_sources"]([root/"rtl/npu/writeback/requant/requant_pkg.sv",baseline/"vec_requant.sv",
        baseline/"requant_compute_lane.sv",baseline/"requant_group_buffer.sv",tb,main,
        root/"test/monitors/requant_group_buffer_observer.sv"])
    hashes={str(path.relative_to(root)):api["digest"](path) for path in sources}
    flags=f"-std=c++20 -O1 -DTEST_VLEN=16 -DTEST_LANES={lanes} -DTEST_REUSE=32 -DTEST_BUS=64"
    binary=directory/"obj/Vrequant_time_share_tb"
    command=[verilator,"--cc","--exe","--build","-j","1","--assert","-Wno-fatal","--top-module","requant_time_share_tb",
             "--Mdir",directory/"obj","-Gp_vlen=16",f"-Gp_lanes={lanes}","-Gp_reuse=32","-Gp_bus_width=64","-CFLAGS",flags,*sources]
    api["run_command"](command,directory,directory/"build.log")
    input_path=directory/"stimulus.bin"
    environment=os.environ.copy();environment["REQUANT_INPUT_TRACE"]=str(input_path)
    api["run_command"]([binary],directory,directory/"run.log",env=environment)
    if not input_path.is_file() or input_path.stat().st_size==0 or input_path.stat().st_size%(37*8)!=0:
        raise RuntimeError("逐拍输入数据缺失或长度不完整")
    compressed=directory/"stimulus.bin.gz"
    with input_path.open("rb") as source,compressed.open("wb") as destination:
        with gzip.GzipFile(filename="",mode="wb",fileobj=destination,compresslevel=9,mtime=0) as encoded:
            shutil.copyfileobj(source,encoded)
    text=(directory/"run.log").read_text()
    marker="CYCLE_TRACE_FNV64="
    traces=[line.split(marker,1)[1].strip() for line in text.splitlines() if marker in line]
    if len(traces)!=1 or '"passed":true' not in text:raise RuntimeError("原实现参考测试失败")
    if hashes!={str(path.relative_to(root)):api["digest"](path) for path in sources}:raise RuntimeError("输入发生变化")
    report["cases"][f"matrix_cycle_{lanes}"]={"trace_fnv64":traces[0],"binary_sha256":api["digest"](binary),
        "stimulus_path":f"reference/matrix_cycle_{lanes}.bin.gz","stimulus_sha256":api["digest"](input_path),
        "stimulus_compressed_sha256":api["digest"](compressed),
        "stimulus_cycles":input_path.stat().st_size//(37*8),
        "parameters":{"VLEN":16,"p_compute_lanes":lanes,"MAX_IA_REUSE":32,"BUS_WIDTH":64},
        "source_sha256":hashes,"run_log_sha256":api["digest"](directory/"run.log")}
(out/"golden_cycles.json").write_text(json.dumps(report,indent=2,ensure_ascii=False)+"\n")
print("PASS case=ORIGINAL_CYCLE_REFERENCE seed=978451")
