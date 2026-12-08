#!/usr/bin/env python3
"""Prepare a fingerprinted SoC synthesis snapshot for the isolated mask candidate."""
import hashlib
import json
import shutil
from pathlib import Path

root = Path(__file__).resolve().parents[3]
pool = root / "build/verification/round46/pool_release"
source = pool / "soc_pair_stage/candidate"
prior = pool / "soc_pair_reports/output/candidate"
target = root / "build/verification/round46/shared-mask-soc-stage"
overlay = root / "verif/shared/storage_timing/s16_accum_mask_split.sv"
relative = Path("rtl/npu/conv/vector/s16_dw_vector_accum_grouped.sv")


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


manifest = json.loads((prior / "source_manifest.json").read_text())
measurement = json.loads((prior / "measurement.json").read_text())
if len(manifest["inputs"]) != 465 or not measurement["inputs_unchanged"]:
    raise RuntimeError("Prior SoC manifest is incomplete")
if digest(prior / "source_manifest.json") != measurement["source_manifest_sha256"]:
    raise RuntimeError("Prior SoC manifest digest does not match measurement")
for entry in manifest["inputs"]:
    file = source / entry["relative_path"] if entry["relative_path"] else prior / Path(entry["path"]).name
    if not file.is_file() or digest(file) != entry["sha256"]:
        raise RuntimeError(f"Prior input differs: {file}")
if digest(source / relative) != "2b2ae61e188ac53c3daf51a7a2d36662dbc06d5229c729a7cb8798b27be49854":
    raise RuntimeError("Reference differs from locally tested accumulator")
if digest(overlay) != "15de655b2853903e005da0d73b56dfc6f6cac0901d5a3e9605172892797a0dba":
    raise RuntimeError("Candidate differs from locally tested accumulator")
target.mkdir(parents=True, exist_ok=False)
shutil.copytree(source, target / "candidate")
candidate_text = overlay.read_text()
old = "module s16_accum_mask_split ("
new = "module s16_dw_vector_accum_grouped ("
if candidate_text.count(old) != 1:
    raise RuntimeError("Candidate module name is ambiguous")
(target / "candidate" / relative).write_text(candidate_text.replace(old, new, 1))


def files(directory):
    return {str(path.relative_to(directory)): digest(path) for path in directory.rglob("*") if path.is_file()}


reference_files = files(source)
candidate_files = files(target / "candidate")
if reference_files.keys() != candidate_files.keys():
    raise RuntimeError("Snapshot file list changed")
changed = [name for name in reference_files if reference_files[name] != candidate_files[name]]
if changed != [str(relative)]:
    raise RuntimeError(f"Unexpected snapshot changes: {changed}")
runner = target / "run.sh"
runner.write_text('''#!/bin/sh
set -u
root=/home/yusen/work/round46_storage_mask_soc_20261207
cd "$root" || exit 1
test ! -e output || exit 2
sha256sum -c --status INPUTS.sha256 || exit 3
mkdir output || exit 4
unset PICORV32_ROOT
export VIVADO_JOBS=1 PYTHONDONTWRITEBYTECODE=1
export NPU_CONFIG="$root/candidate/config/npu_fpga.mk"
vivado -mode batch -nolog -nojournal -source "$root/candidate/build/verification/round35/requant_dw_capture_candidate/soc_synth.tcl" -tclargs "$root/output/candidate" > "$root/output/candidate.log" 2>&1
rc=$?
printf '%s\\n' "$rc" > "$root/output/candidate.exit"
test "$rc" -eq 0 || exit "$rc"
sha256sum -c --status INPUTS.sha256 || exit 5
sha256sum output/candidate/soc_top_synth.dcp > output/candidate-dcp.sha256 || exit 6
printf 'COMPLETE\\n' > output/COMPLETED
''')
all_inputs = sorted((target / "candidate").rglob("*")) + [runner]
all_inputs = [path for path in all_inputs if path.is_file()]
(target / "INPUTS.sha256").write_text("".join(f"{digest(path)}  {path.relative_to(target)}\n" for path in all_inputs))
print(json.dumps({"prior_manifest_inputs_verified": len(manifest["inputs"]),
                  "snapshot_files": len(reference_files), "changed": changed,
                  "reference_accumulator_sha256": reference_files[str(relative)],
                  "candidate_accumulator_sha256": candidate_files[str(relative)],
                  "manifest_sha256": digest(target / "INPUTS.sha256")}, indent=2))
