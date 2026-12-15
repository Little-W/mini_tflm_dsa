from hashlib import sha256
from pathlib import Path
import runpy
import subprocess
import sys

root=Path(__file__).resolve().parents[3]
candidate=Path(__file__).parent/"v2"
lanes=int(sys.argv[1]) if len(sys.argv)>1 else 2
output=root/"build/verification/requant"/f"cycle_equivalence_{lanes}"
output.mkdir(parents=True,exist_ok=True)
baseline=root/"rtl/npu/writeback/requant"
original=(baseline/"vec_requant.sv").read_text()
original=original.replace("module vec_requant #( ","module vec_requant_reference #( ") if "module vec_requant #( " in original else original.replace("module vec_requant #(","module vec_requant_reference #(",1)
original=original.replace("requant_compute_lane #(","requant_compute_lane_reference #(").replace("requant_compute_lane u_lane", "requant_compute_lane_reference u_lane")
(output/"vec_requant_reference.sv").write_text(original)
lane=(baseline/"requant_compute_lane.sv").read_text().replace("module requant_compute_lane #(","module requant_compute_lane_reference #(",1)
(output/"requant_compute_lane_reference.sv").write_text(lane)
tb=(root/"test/requant_time_share/tb.sv").read_text()
begin=tb.index("        vec_requant #(")
end=tb.index("\n        );",begin)+len("\n        );")
instance=tb[begin:end].replace("variant==0 ? p_vlen : p_lanes","p_lanes")
replacement="        if(variant==0) begin : g_reference\n"+instance.replace("vec_requant #( ","vec_requant_reference #( ").replace("vec_requant #(","vec_requant_reference #(",1)+"\n        end else begin : g_candidate\n"+instance+"\n        end"
(output/"tb.sv").write_text(tb[:begin]+replacement+tb[end:])
main=(root/"test/requant_time_share/main.cpp").read_text()
anchor="        if(!dut.rst_n || dut.init_cfg){"
check='''        if(dut.rst_n && !dut.init_cfg) {
            require((dut.group_ready & 1U)==((dut.group_ready>>1)&1U),"group ready cycle mismatch");
            require((dut.output_valid & 1U)==((dut.output_valid>>1)&1U),"output valid cycle mismatch");
            require((dut.output_tile_done & 1U)==((dut.output_tile_done>>1)&1U),"tile done cycle mismatch");
            if((dut.output_valid&3U)==3U)for(unsigned lane=0;lane<N;lane++){
                require(dut.output_s8[0][lane]==dut.output_s8[1][lane],"S8 cycle mismatch");
                require(dut.output_s16[0][lane]==dut.output_s16[1][lane],"S16 cycle mismatch");
            }
        }
'''
if main.count(anchor)!=1:raise RuntimeError("test driver anchor changed")
(output/"main.cpp").write_text(main.replace(anchor,check+anchor))
sources=[root/"rtl/npu/writeback/requant/requant_pkg.sv",output/"vec_requant_reference.sv",
         output/"requant_compute_lane_reference.sv",candidate/"vec_requant.sv",candidate/"requant_compute_lane.sv",
         candidate/"requant_shared_multiplier.sv",candidate/"requant_group_buffer.sv",output/"tb.sv",output/"main.cpp",
         root/"test/monitors/requant_group_buffer_observer.sv"]
sources=runpy.run_path(str(root/"scripts/rtl/source_files.py"))["with_dependencies"](sources,root)
sources.append(Path(__file__).resolve())
hashes={str(path):sha256(path.read_bytes()).hexdigest() for path in sources}
(output/"inputs.sha256").write_text("".join(f"{digest}  {path}\n" for path,digest in hashes.items()))
flags=f"-std=c++20 -O1 -DTEST_VLEN=16 -DTEST_LANES={lanes} -DTEST_REUSE=32 -DTEST_BUS=64"
command=["verilator","--cc","--exe","--build","-j","1","--assert","-Wno-fatal","--top-module","requant_time_share_tb",
         "--Mdir",str(output/"obj"),"-Gp_vlen=16",f"-Gp_lanes={lanes}","-Gp_reuse=32","-Gp_bus_width=64","-CFLAGS",flags,*map(str,sources)]
command.remove(str(Path(__file__).resolve()))
try:
    with (output/"build.log").open("w") as log:
        subprocess.run(command,cwd=root,stdout=log,stderr=subprocess.STDOUT,check=True)
    with (output/"run.log").open("w") as log:
        subprocess.run([str(output/"obj/Vrequant_time_share_tb")],cwd=root,stdout=log,stderr=subprocess.STDOUT,check=True)
    if hashes!={str(path):sha256(path.read_bytes()).hexdigest() for path in sources}:
        raise RuntimeError("测试期间输入文件发生变化")
except (subprocess.CalledProcessError,RuntimeError):
    status=f"FAIL case=SHARED_CYCLE_EQUIVALENCE_{lanes} seed=0x6198ac43 reference=production-RTL"
    (output/"status.log").write_text(status+"\n")
    print(status,file=sys.stderr)
    raise
status=f"PASS case=SHARED_CYCLE_EQUIVALENCE_{lanes} seed=0x6198ac43 reference=production-RTL"
(output/"status.log").write_text(status+"\n")
print(status)
