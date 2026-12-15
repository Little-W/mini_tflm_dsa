#!/usr/bin/env python3
"""运行矩阵和深度卷积共用重量化的独立验证。"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import sys

HERE=Path(__file__).resolve().parent
ROOT=next((p for p in HERE.parents if (p/"rtl/npu/writeback/requant/requant_pkg.sv").is_file()),None)
if ROOT is None:
    raise SystemExit("FAIL: 无法找到项目根目录")
CATALOG=json.loads((HERE/"cases.json").read_text())
CASES={case["id"]:case for case in CATALOG["cases"]}
GOLDEN=HERE/"golden_cycles_v2.json"
BUILD_PATHS=ROOT/"veri/sim/build_paths.py"
tool_environment=runpy.run_path(str(BUILD_PATHS))["tool_environment"]

def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def rtl_directory(root):
    root=root.resolve()
    nested=root/"rtl/npu/writeback/requant"
    return nested if nested.is_dir() else root

def checked_tool(name):
    path=shutil.which(name)
    if path is None:
        raise RuntimeError(f"无法找到工具: {name}")
    return str(Path(path).resolve())

def run_command(command,cwd,log,env=None):
    cwd=Path(cwd).resolve()
    if not cwd.is_relative_to((ROOT/"build").resolve()):
        raise RuntimeError("工具运行目录必须位于 build 下")
    environment=tool_environment(cwd,env)
    with log.open("w") as output:
        output.write("$ "+" ".join(map(str,command))+"\n");output.flush()
        subprocess.run(list(map(str,command)),cwd=cwd,stdout=output,stderr=subprocess.STDOUT,check=True,env=environment)

def select_rtl(root):
    directory=rtl_directory(root)
    names=("vec_requant.sv","requant_compute_lane.sv","requant_shared_multiplier.sv","requant_group_buffer.sv")
    files=[directory/name for name in names]
    missing=[str(path) for path in files if not path.is_file()]
    if missing:
        raise RuntimeError("共享重量化所需RTL缺失: "+", ".join(missing))
    vec=files[0].read_text()
    lane=files[1].read_text()
    for token in ("i_group_waiting","i_s16_req_valid","o_s16_cancelled_mask","o_dw_cancelled_mask"):
        if token not in vec:
            raise RuntimeError(f"共享重量化正式接口缺少 {token}: {files[0]}")
    if "i_wide_mode" not in lane:
        raise RuntimeError(f"共享重量化运算接口不完整: {files[1]}")
    return files

def resolve_sources(sources):
    resolver=runpy.run_path(str(ROOT/"scripts/rtl/source_files.py"))["with_dependencies"]
    return resolver(sources,ROOT)

def generate_reference(out,seed):
    directory=out/"reference"
    directory.mkdir(parents=True,exist_ok=True)
    source=HERE/"nmsis_lane_vectors.cpp"
    helper=HERE/"host_nmsis_compat.h"
    binary=directory/"nmsis_generator"
    vectors=directory/"nmsis_vectors.txt"
    compiler=checked_tool("g++")
    command=[compiler,"-std=gnu++17","-O2","-D__GNUC_PYTHON__","-include",helper,
             "-I"+str(ROOT/"drivers/tflm/NMSIS/NN/Include"),source,"-o",binary]
    inputs=[source,helper,HERE/"run_shared.py",BUILD_PATHS,*sorted((ROOT/"drivers/tflm/NMSIS/NN/Include").glob("*.h"))]
    before={str(p):digest(p) for p in inputs}
    environment=tool_environment(directory)
    run_command(command,directory,directory/"build.log",env=environment)
    with vectors.open("w") as data:
        subprocess.run([str(binary),str(seed)],cwd=directory,stdout=data,check=True,env=environment)
    if before!={str(p):digest(p) for p in inputs}:
        raise RuntimeError("生成参考数据期间输入发生变化")
    (directory/"manifest.json").write_text(json.dumps({"case":"nmsis_reference","seed":seed,"samples":201784,
        "inputs":before,"vectors_sha256":digest(vectors),"compiler":compiler,"compiler_sha256":digest(Path(compiler)),
        "compiler_version":subprocess.run([compiler,"--version"],cwd=directory,env=environment,text=True,capture_output=True,check=True).stdout.splitlines()[0],
        "environment":{key:environment[key] for key in ("PATH","TMPDIR","TMP","TEMP","PYTHONDONTWRITEBYTECODE")}},indent=2)+"\n")
    return vectors

def prepare_cycle_sources(directory,seed):
    tb=(ROOT/"test/requant_time_share/tb.sv").read_text()
    tb=tb.replace("variant==0 ? p_vlen : p_lanes","p_lanes")
    (directory/"tb.sv").write_text(tb)
    main=(ROOT/"test/requant_time_share/main.cpp").read_text()
    main=main.replace('#include <algorithm>','#include <algorithm>\n#include <cstdlib>\n#include <fstream>',1)
    main=main.replace("random{0x6198ac43U}",f"random{{{seed}U}}",1)
    anchor="public:\n    Vrequant_time_share_tb dut;"
    replacement='''public:
    uint64_t cycle_trace=14695981039346656037ULL;
    std::ofstream input_trace;
    Check() { const char* path=std::getenv("REQUANT_INPUT_TRACE");if(path)input_trace.open(path,std::ios::binary); }
    void trace_value(uint64_t value) { for(int index=0;index<8;index++) { cycle_trace^=(value>>(8*index))&255U;cycle_trace*=1099511628211ULL; } }
    void input_value(uint64_t value) { for(int index=0;index<8;index++) input_trace.put(char((value>>(8*index))&255U)); }
    ~Check() { std::cerr << "CYCLE_TRACE_FNV64=" << std::hex << cycle_trace << std::dec << "\\n"; }
    Vrequant_time_share_tb dut;'''
    if main.count(anchor)!=1:raise RuntimeError("周期参考测试对象发生变化")
    main=main.replace(anchor,replacement,1)
    anchor="        if(!dut.rst_n || dut.init_cfg){"
    check='''        if(dut.rst_n && !dut.init_cfg) {
            trace_value(dut.group_start && (dut.group_ready&1U));trace_value(dut.input_valid);
            trace_value(dut.group_ready&1U);trace_value(dut.output_valid&1U);trace_value(dut.output_tile_done&1U);
            if(dut.output_valid&1U)for(unsigned lane=0;lane<N;lane++){
                trace_value(dut.output_s8[0][lane]);trace_value(dut.output_s16[0][lane]);
            }
        }
        if(input_trace) {
            input_value(dut.rst_n);input_value(dut.init_cfg);input_value(dut.cfg_per_channel);input_value(dut.cfg_is);
            input_value(dut.cfg_s16);input_value(dut.cfg_min);input_value(dut.cfg_max);input_value(dut.cfg_offset);
            input_value(dut.cfg_multiplier);input_value(dut.cfg_shift);input_value(dut.cfg_rows);input_value(dut.cfg_columns);
            input_value(dut.cfg_reuse);input_value(dut.group_start);input_value(dut.group_rows);input_value(dut.input_valid);
            input_value(dut.input_tile_done);input_value(dut.dma_granted);input_value(dut.dma_raw_valid);
            input_value(dut.dma_raw_data[0]);input_value(dut.dma_raw_data[1]);
            for(unsigned lane=0;lane<N;lane++)input_value(dut.input_data[lane]);
        }
'''
    if main.count(anchor)!=1:raise RuntimeError("周期参考采样位置发生变化")
    main_file=directory/"main.cpp";main_file.write_text(main.replace(anchor,check+anchor,1))
    return directory/"tb.sv",main_file

def run_case(case,rtl,verilator,seed,out,vectors):
    directory=out/case["id"]
    directory.mkdir(parents=True,exist_ok=True)
    lanes=case["lanes"]
    package=ROOT/"rtl/npu/writeback/requant/requant_pkg.sv"
    sources=[package,*rtl]
    if case["kind"]=="shared_dw":
        sources=resolve_sources(sources+[HERE/"tb_shared_dw.sv"])
        binary=directory/"obj/Vtb_shared_dw"
        command=[verilator,"--binary","--timing","--assert","-Wno-fatal","--top-module","tb_shared_dw",
                 f"-GLANES={lanes}","--Mdir",directory/"obj",*sources]
        run=[binary,f"+verilator+seed+{seed}",f"+NMSIS={vectors}"]
        expected=("NMSIS S16量化参考通过 samples=201784","矩阵、S16和S8深度卷积切换通过",
                  "在途S16与矩阵组仲裁通过","在途S16与S8深度卷积仲裁通过")
        inputs=[*sources,vectors]
    else:
        tb,main_file=prepare_cycle_sources(directory,seed)
        sources=resolve_sources([package,*rtl,tb,main_file,ROOT/"test/monitors/requant_group_buffer_observer.sv"])
        binary=directory/"obj/Vrequant_time_share_tb"
        flags=f"-std=c++20 -O1 -DTEST_VLEN=16 -DTEST_LANES={lanes} -DTEST_REUSE=32 -DTEST_BUS=64"
        command=[verilator,"--cc","--exe","--build","-j","1","--assert","-Wno-fatal","--top-module","requant_time_share_tb",
                 "--Mdir",directory/"obj","-Gp_vlen=16",f"-Gp_lanes={lanes}","-Gp_reuse=32","-Gp_bus_width=64","-CFLAGS",flags,*sources]
        run=[binary];expected=('"passed":true',)
        inputs=[*sources,ROOT/"test/requant_time_share/tb.sv",ROOT/"test/requant_time_share/main.cpp",GOLDEN]
        golden=json.loads(GOLDEN.read_text())
        if seed==golden["seed"] and "stimulus_path" in golden["cases"][case["id"]]:
            inputs.append(HERE/golden["cases"][case["id"]]["stimulus_path"])
    inputs.extend([HERE/"run_shared.py",HERE/"cases.json",BUILD_PATHS,ROOT/"scripts/rtl/source_files.py"])
    before={str(path):digest(path) for path in inputs}
    environment=tool_environment(directory)
    result={"case":case["id"],"seed":seed,"lanes":lanes,"reference":case["reference"],
            "rtl_root":str(rtl[0].parent),"verilator":verilator,"verilator_sha256":digest(Path(verilator)),
            "verilator_version":subprocess.run([verilator,"--version"],cwd=directory,env=environment,text=True,capture_output=True,check=True).stdout.strip(),
            "environment":{key:environment[key] for key in ("PATH","TMPDIR","TMP","TEMP","PYTHONDONTWRITEBYTECODE")},
            "inputs":before,"status":"FAIL"}
    try:
        run_command(command,directory,directory/"build.log",env=environment)
        if case["kind"]=="cycle_equivalence":
            environment["REQUANT_INPUT_TRACE"]=str(directory/"stimulus.bin")
        run_command(run,directory,directory/"run.log",env=environment)
        text=(directory/"run.log").read_text()
        if any(marker not in text for marker in expected):raise RuntimeError("测试输出缺少通过标志")
        if case["kind"]=="cycle_equivalence":
            marker="CYCLE_TRACE_FNV64="
            traces=[line.split(marker,1)[1].strip() for line in text.splitlines() if marker in line]
            if len(traces)!=1:raise RuntimeError("逐周期观测摘要缺失")
            result["cycle_trace_fnv64"]=traces[0]
            stimulus=directory/"stimulus.bin"
            if not stimulus.is_file() or stimulus.stat().st_size==0:raise RuntimeError("逐拍输入记录缺失")
            result["stimulus_sha256"]=digest(stimulus)
            golden=json.loads(GOLDEN.read_text())
            if seed==golden["seed"]:
                reference=golden["cases"][case["id"]]
                reference_path=HERE/reference["stimulus_path"]
                if not reference_path.is_file() or digest(reference_path)!=reference["stimulus_compressed_sha256"]:
                    raise RuntimeError("固定逐拍输入参考缺失或摘要不符")
                if result["stimulus_sha256"]!=reference["stimulus_sha256"]:
                    raise RuntimeError("当前逐拍输入与原实现参考不一致")
                if traces[0]!=golden["cases"][case["id"]]["trace_fnv64"]:
                    raise RuntimeError("逐周期观测结果与原实现参考不一致")
                result["cycle_reference"]="fixed_original_rtl"
            else:
                result["cycle_reference"]="not_checked_for_custom_seed"
                result["reference"]="independent integer model and protocol checks"
        if before!={str(path):digest(path) for path in inputs}:raise RuntimeError("测试期间输入发生变化")
        result["binary_sha256"]=digest(binary);result["status"]="PASS"
    except (RuntimeError,subprocess.CalledProcessError) as error:
        result["error"]=str(error)
    (directory/"result.json").write_text(json.dumps(result,indent=2,ensure_ascii=False)+"\n")
    print(f"{result['status']} case={case['id']} seed={seed} lanes={lanes} reference={result['reference']}")
    return result["status"]=="PASS"

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--list",action="store_true",help="列出可运行的验证项目")
    parser.add_argument("--case",default="all",choices=["all",*CASES],help="选择验证项目")
    parser.add_argument("--seed",type=int,default=CATALOG["default_seed"])
    parser.add_argument("--out",type=Path,default=ROOT/"build/verification/requant/runs")
    parser.add_argument("--verilator",default="verilator")
    parser.add_argument("--rtl-root",type=Path,default=ROOT,help="RTL工程根目录或包含共享量化RTL的目录")
    args=parser.parse_args()
    if args.list:
        print(json.dumps(CATALOG,indent=2,ensure_ascii=False));return 0
    if not 1<=args.seed<=2147483647:raise RuntimeError("seed必须在1至2147483647之间")
    out=args.out.resolve()
    if not out.is_relative_to((ROOT/"build/verification").resolve()):
        raise RuntimeError("输出目录必须位于 build/verification 下")
    out.mkdir(parents=True,exist_ok=True)
    rtl=select_rtl(args.rtl_root);verilator=checked_tool(args.verilator)
    cases=list(CASES.values()) if args.case=="all" else [CASES[args.case]]
    vectors=generate_reference(out,args.seed) if any(case["kind"]=="shared_dw" for case in cases) else None
    return 0 if all([run_case(case,rtl,verilator,args.seed,out,vectors) for case in cases]) else 1

if __name__=="__main__":
    try:sys.exit(main())
    except (RuntimeError,OSError,subprocess.CalledProcessError) as error:
        print(f"FAIL: {error}",file=sys.stderr);sys.exit(1)
