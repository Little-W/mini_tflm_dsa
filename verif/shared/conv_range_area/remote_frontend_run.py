from pathlib import Path
import hashlib
import json
import os
import re
import subprocess
import sys

root=Path.cwd()
manifest=json.loads((root/"manifest.json").read_text())
sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
for name,digest in manifest["files"].items():
    if sha(root/name)!=digest:raise RuntimeError("input hash mismatch: "+name)
if sha(root/"vectors.txt")!=manifest["vectors_sha256"]:raise RuntimeError("vector hash mismatch")
env=dict(os.environ,TMPDIR=str(root),TMP=str(root),TEMP=str(root),
         CCACHE_DIR=str(root/"ccache"),PYTHONDONTWRITEBYTECODE="1")
candidate=(root/manifest["candidate"]).read_text().replace("module conv_coordinate_range_candidate #", "module conv_coordinate_range #",1)
(root/"candidate_range.sv").write_text(candidate)
bench=(root/manifest["bench"]).read_text()
bench=bench.replace("  conv_cfg_t cfg;", "  conv_cfg_t cfg, reset_cfg;")
bench=bench.replace("      @(negedge clk);\n      if (USE_TILE_PATH) while (!cfg_ready)",
                    "      reset_cfg=cfg;\n      @(negedge clk);\n      if (USE_TILE_PATH) while (!cfg_ready)",1)
anchor="        @(negedge clk);tile_valid=0;\n        do @(posedge clk);while(!tile_done && !tile_error);"
assert bench.count(anchor)==1
bench=bench.replace(anchor,"""        @(negedge clk);tile_valid=0;
        if (job==0 && ti==0) begin
          repeat(3) @(negedge clk);
          if (!busy) $fatal(1,"reset did not interrupt active transaction");
          rst_n=0; repeat(3) @(negedge clk); rst_n=1;
          cfg=reset_cfg; cfg_valid=1;
          do @(posedge clk); while(!cfg_ready);
          @(negedge clk);cfg_valid=0;cfg='0;cfg.windowed=WINDOWED;cfg.prefetch_enable=PREFETCH;
          job_bus_start=0;written=0;
          for(int r=0;r<SIZE;r++) for(int c=0;c<SIZE;c++) seen[r][c]=0;
          @(negedge clk);tile_valid=1;
          do @(posedge clk);while(!tile_ready);
          @(negedge clk);tile_valid=0;
          $display("ACTIVE_RESET_COVERAGE");
        end
        do @(posedge clk);while(!tile_done && !tile_error);""")
(root/"tb_frontend_reset.sv").write_text(bench)
sources=[root/p for p in manifest["sources"]]
original=root/manifest["original"]
old_bench=root/manifest["bench"]
params={"SIZE":16,"CACHE_SETS":16,"CACHE_WAYS":2,"LINE_BYTES":128,"USE_TILE_PATH":0,
        "LANES":8,"BUS_WIDTH":64,"NARROW_MODE":0,"PREFETCH":1,"HINT_ACTIVITY":1}
records=[]
for mode in (0,1):
  traces=[]
  for variant in ("reference","candidate"):
    dest=root/f"mode{mode}_{variant}"
    dest.mkdir()
    files=[root/"candidate_range.sv" if variant=="candidate" and p==original else
           root/"tb_frontend_reset.sv" if p==old_bench else p for p in sources]
    command=["verilator","--binary","--timing","--assert","-Wall","-Wno-fatal",f"-I{root/'include'}",
             "-DCONV_ASSERT","-DNPU_SIM_ASSERT","--top-module","tb_conv_im2col_frontend",
             *[f"-G{k}={v}" for k,v in params.items()],f"-GWINDOWED={mode}","--Mdir",str(dest/"obj"),"-j","1",*map(str,files)]
    print("building",mode,variant,flush=True)
    (dest/"command.json").write_text(json.dumps(command,indent=2))
    with (dest/"build.log").open("w") as log:
      result=subprocess.run(command,cwd=dest,env=env,stdout=log,stderr=subprocess.STDOUT,timeout=7200)
    if result.returncode:raise RuntimeError(f"build exit {result.returncode}: {dest/'build.log'}")
    run_command=[str(dest/"obj/Vtb_conv_im2col_frontend"),"+VECTORS="+str(root/"vectors.txt")]
    with (dest/"run.log").open("w") as log:
      result=subprocess.run(run_command,cwd=dest,env=env,stdout=log,stderr=subprocess.STDOUT,timeout=1800)
    (dest/"run_command.json").write_text(json.dumps({"command":run_command,"exit_code":result.returncode},indent=2))
    if result.returncode:raise RuntimeError(f"run exit {result.returncode}: {dest/'run.log'}")
    log=(dest/"run.log").read_text()
    for pattern in (r"^RTL_FRONTEND_PASS jobs=42 ",r"^ACTIVE_RESET_COVERAGE$",r"^HINT_COVERAGE accepts=[1-9]\d* finals=[1-9]\d* cancels=[1-9]\d*$"):
      if not re.search(pattern,log,re.M):raise RuntimeError(f"missing coverage {pattern}")
    traces.append([line for line in log.splitlines() if line.startswith("CYCLE_TRACE ")])
    records.append({"mode":mode,"variant":variant,"build_exit":0,"run_exit":0,"build_sha256":sha(dest/"build.log"),"run_sha256":sha(dest/"run.log")})
  if not traces[0] or traces[0]!=traces[1]:raise RuntimeError(f"cycle trace mismatch mode {mode}")
  print("mode",mode,"matched cycles",len(traces[0]),flush=True)
version=subprocess.check_output(["verilator","--version"],text=True).strip()
(root/"summary.json").write_text(json.dumps({"verilator":version,"records":records,"candidate_sha256":sha(root/"candidate_range.sv"),"bench_sha256":sha(root/"tb_frontend_reset.sv")},indent=2))
print("FRONTEND_COMPARE_PASS",flush=True)
